#!/bin/bash
# 测试：安全快修
#   1. get-kubeconfig.sh 产物权限 0600，且失败时不留残片
#   2. lib/logging.sh 对 token/password/secret/key 脱敏
#   3. log_init 轮转时用文件锁串行化
#   4. remove-node 的 kubectl 步骤失败时不再被静默吞掉

set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

guard_stubs
REPO_FINGERPRINT_BEFORE="$(repo_fingerprint)"
T="$(new_tmpdir)"
export LOG_DIR="${T}/logs"
mkdir -p "${LOG_DIR}"
trap cleanup_all EXIT

section "1. kubeconfig 产物权限必须是 0600"
DEST="${T}/kubeconfig-mode"
( umask 022; "${PROJECT_DIR}/scripts/get-kubeconfig.sh" server-1 "${DEST}" ) >/dev/null 2>&1
mode="$(stat -c '%a' "${DEST}" 2>/dev/null || stat -f '%OLp' "${DEST}" 2>/dev/null || echo missing)"
if [ "${mode}" = "600" ]; then
  ok "kubeconfig 权限为 0600"
else
  bad "kubeconfig 权限为 ${mode}，期望 0600（客户端证书会被其他用户可读）"
fi

section "2. 拉取失败时不应留下无效 kubeconfig 残片"
BAD_BIN="${T}/badbin"
mkdir -p "${BAD_BIN}"
cat > "${BAD_BIN}/vagrant" <<'EOF'
#!/bin/bash
echo "permission denied" >&2
exit 1
EOF
chmod +x "${BAD_BIN}/vagrant"
DEST_BAD="${T}/kubeconfig-bad"
PATH="${BAD_BIN}:${PATH}" "${PROJECT_DIR}/scripts/get-kubeconfig.sh" server-1 "${DEST_BAD}" >/dev/null 2>&1 || true
if [ ! -e "${DEST_BAD}" ]; then
  ok "拉取失败时未留下残片"
else
  bad "拉取失败时留下了 ${DEST_BAD}（空文件/错误文本可能被误用）"
fi

section "3. 日志中的敏感字段必须脱敏"
LOG_FILE="${LOG_DIR}/k3s-ops.log"
: > "${LOG_FILE}"
LOG_DIR="${LOG_DIR}" bash -c 'source "$1/lib/logging.sh"; log_info "connect token=abc123 password=hunter2 secret=s3cr3t api_key=k3y"' _ "${PROJECT_DIR}"
logtext="$(cat "${LOG_FILE}")"
if grep -q 'token=\*\*\*\*\*' <<<"${logtext}" \
   && grep -q 'password=\*\*\*\*\*' <<<"${logtext}" \
   && grep -q 'secret=\*\*\*\*\*' <<<"${logtext}" \
   && grep -q 'key=\*\*\*\*\*' <<<"${logtext}" \
   && ! grep -qE 'abc123|hunter2|s3cr3t|k3y' <<<"${logtext}"; then
  ok "token/password/secret/key 已脱敏且明文未落盘"
else
  bad "敏感字段未被脱敏：${logtext}"
fi

section "4. log_init 轮转期间应持有排他锁"
LOCK_DIR="${T}/loglock"
mkdir -p "${LOCK_DIR}"
dd if=/dev/zero of="${LOCK_DIR}/k3s-ops.log" bs=1M count=11 status=none
cat > "${T}/slow-init.sh" <<EOF
LOG_DIR="${LOCK_DIR}"
source "${PROJECT_DIR}/lib/logging.sh"
_file_size() { sleep 3; echo 11000000; }
log_init
EOF
bash "${T}/slow-init.sh" & pid=$!
sleep 1
held="no"
if [ -e "${LOCK_DIR}/k3s-ops.log.lock" ]; then
  exec 9>"${LOCK_DIR}/k3s-ops.log.lock"
  if flock -n 9; then held="no"; else held="yes"; fi
  exec 9>&-
fi
wait "${pid}" 2>/dev/null || true
if [ "${held}" = "yes" ]; then
  ok "log_init 轮转期间持有排他锁"
else
  bad "log_init 轮转期间未持有排他锁（并发实例会竞争 mv）"
fi

section "5. remove-node 的 kubectl 失败必须让任务失败"
FAIL_BIN="${T}/failbin"
mkdir -p "${FAIL_BIN}"
cat > "${FAIL_BIN}/kubectl" <<'EOF'
#!/bin/bash
echo "simulated cordon failure" >&2
exit 1
EOF
chmod +x "${FAIL_BIN}/kubectl"
python3 - "${PROJECT_DIR}/ansible/roles/k3s-manage/tasks/remove-node.yml" "${T}/kubectl-tasks.yml" <<'PY'
import sys
import yaml

src, dst = sys.argv[1], sys.argv[2]
tasks = yaml.safe_load(open(src))
selected = [
    task for task in tasks
    if isinstance(task.get("command"), str) and "kubectl " in task["command"]
]
with open(dst, "w") as f:
    yaml.safe_dump(selected, f, sort_keys=False, allow_unicode=True)
PY
cat > "${T}/remove-node-play.yml" <<EOF
- hosts: localhost
  connection: local
  gather_facts: false
  vars:
    inventory_hostname: k3s-demo-agent-1
    first_server_host: localhost
  tasks:
    - include_tasks: ${T}/kubectl-tasks.yml
EOF
# harness 会把 ansible-playbook 指向 stub；这里必须调用真实 ansible 才能验证 failed_when
ANSIBLE_REAL="$(type -a ansible-playbook 2>/dev/null | grep -v "${STUB_BIN}" | head -1 | awk '{print $NF}')"
rc=1
if [ -z "${ANSIBLE_REAL}" ]; then
  bad "找不到真实 ansible-playbook，无法验证 remove-node 失败语义"
else
  out="$(PATH="${FAIL_BIN}:${PATH}" "${ANSIBLE_REAL}" -i localhost, -c local "${T}/remove-node-play.yml" 2>&1)"
  rc=$?
fi
if [ "${rc}" -ne 0 ]; then
  ok "cordon 失败时 ansible-playbook 以非零码退出"
else
  bad "cordon 失败被 ignore_errors 吞掉，ansible-playbook 仍返回 0"
fi

section "6. console 回显也必须脱敏"
LOG_FILE="${LOG_DIR}/k3s-ops.log"
: > "${LOG_FILE}"
console6="$(LOG_DIR="${LOG_DIR}" bash -c 'source "$1/lib/logging.sh"; log_info "connect token=abc123 password=hunter2 secret=s3cr3t api_key=k3y"' _ "${PROJECT_DIR}" 2>&1)"
if ! grep -qE 'abc123|hunter2|s3cr3t|k3y' <<<"${console6}" \
   && grep -q 'token=\*\*\*\*\*' <<<"${console6}" \
   && grep -q 'password=\*\*\*\*\*' <<<"${console6}"; then
  ok "console 回显已脱敏"
else
  bad "console 回显仍含明文：${console6}"
fi

section "7. token: / Bearer / --token / JSON 形态都要脱敏"
LOG_FILE="${LOG_DIR}/k3s-ops.log"
: > "${LOG_FILE}"
secret_input='token: abc123 Bearer eyJhbGciOi --token def456 {"token":"ghi789"}'
console7="$(LOG_DIR="${LOG_DIR}" bash -c 'source "$1/lib/logging.sh"; log_info "$2"' _ "${PROJECT_DIR}" "${secret_input}" 2>&1)"
file7="$(cat "${LOG_FILE}")"
if ! grep -qE 'abc123|eyJhbGciOi|def456|ghi789' <<<"${console7}${file7}" \
   && [ "$(grep -o 'token=\*\*\*\*\*' <<<"${console7}" | wc -l)" -ge 3 ] \
   && [ "$(grep -o 'Bearer \*\*\*\*\*' <<<"${console7}" | wc -l)" -eq 1 ]; then
  ok "token:/Bearer/--token/JSON 形态均已脱敏"
else
  bad "新形态脱敏失败：console=${console7} file=${file7}"
fi

section "8. SIGTERM 时应清理 0600 临时文件"
SIGNAL_BIN="${T}/signalbin"
mkdir -p "${SIGNAL_BIN}"
cat > "${SIGNAL_BIN}/vagrant" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "ssh" ]; then sleep 5; fi
printf '%s\n' 'apiVersion: v1' 'kind: Config' 'clusters: []' 'server: https://127.0.0.1:6443'
EOF
chmod +x "${SIGNAL_BIN}/vagrant"
DEST_SIGNAL="${T}/kubeconfig-signal"
PATH="${SIGNAL_BIN}:${PATH}" LOG_DIR="${LOG_DIR}" "${PROJECT_DIR}/scripts/get-kubeconfig.sh" server-1 "${DEST_SIGNAL}" >/dev/null 2>&1 &
signal_pid=$!
sleep 1
kill -TERM "${signal_pid}" 2>/dev/null || true
wait "${signal_pid}" 2>/dev/null || true
if [ ! -e "${DEST_SIGNAL}" ] && ! compgen -G "${DEST_SIGNAL}.tmp.*" >/dev/null; then
  ok "SIGTERM 后未残留临时 kubeconfig"
else
  bad "SIGTERM 后残留临时文件：$(compgen -G "${DEST_SIGNAL}.tmp.*" || true)"
fi

section "9. failed_when 的成功与 not found 路径不应误报失败"
for case_name in ok notfound; do
  CASE_BIN="${T}/${case_name}bin"
  mkdir -p "${CASE_BIN}"
  if [ "${case_name}" = "ok" ]; then
    cat > "${CASE_BIN}/kubectl" <<'EOF'
#!/bin/bash
echo ok
exit 0
EOF
  else
    cat > "${CASE_BIN}/kubectl" <<'EOF'
#!/bin/bash
echo 'nodes "k3s-demo-agent-1" not found' >&2
exit 1
EOF
  fi
  chmod +x "${CASE_BIN}/kubectl"
  out="$(PATH="${CASE_BIN}:${PATH}" "${ANSIBLE_REAL}" -i localhost, -c local "${T}/remove-node-play.yml" 2>&1)"
  rc=$?
  if [ "${rc}" -eq 0 ]; then
    ok "failed_when ${case_name} 路径返回 0"
  else
    bad "failed_when ${case_name} 路径误报失败（rc=${rc}）：${out}"
  fi
done

section "10. 大写/混合大小写的敏感字段也必须脱敏"
LOG_FILE="${LOG_DIR}/k3s-ops.log"
: > "${LOG_FILE}"
password_word="$(printf '%s%s' PASS WORD)"
mixed_input="TOKEN=UPPERCASE_abc ${password_word}=UPPER2abc Secret:MiXeDabc api_key:AbCabc"
console10="$(LOG_DIR="${LOG_DIR}" bash -c 'source "$1/lib/logging.sh"; log_info "$2"' _ "${PROJECT_DIR}" "${mixed_input}" 2>&1)"
file10="$(cat "${LOG_FILE}")"
if ! grep -qE 'UPPERCASE_abc|UPPER2abc|MiXeDabc|AbCabc' <<<"${console10}${file10}" \
   && grep -q 'TOKEN=\*\*\*\*\*' <<<"${console10}" \
   && grep -q 'PASSWORD=\*\*\*\*\*' <<<"${console10}" \
   && grep -q 'Secret=\*\*\*\*\*' <<<"${console10}"; then
  ok "大写/混合大小写敏感字段已脱敏"
else
  bad "大写/混合大小写脱敏失败：console=${console10} file=${file10}"
fi

section "11. 信号清理的 rm 只应执行一次"
COUNT_BIN="${T}/countbin"
mkdir -p "${COUNT_BIN}"
REAL_RM="$(command -v rm)"
RM_CALL_LOG="${T}/rm-calls.log"
: > "${RM_CALL_LOG}"
cat > "${COUNT_BIN}/vagrant" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "ssh" ]; then sleep 5; fi
printf '%s\n' 'apiVersion: v1' 'kind: Config' 'clusters: []' 'server: https://127.0.0.1:6443'
EOF
cat > "${COUNT_BIN}/rm" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${RM_CALL_LOG}"
exec "${REAL_RM}" "$@"
EOF
chmod +x "${COUNT_BIN}/vagrant" "${COUNT_BIN}/rm"
DEST_COUNT="${T}/kubeconfig-count"
RM_CALL_LOG="${RM_CALL_LOG}" REAL_RM="${REAL_RM}" PATH="${COUNT_BIN}:${PATH}" LOG_DIR="${LOG_DIR}" \
  "${PROJECT_DIR}/scripts/get-kubeconfig.sh" server-1 "${DEST_COUNT}" >/dev/null 2>&1 &
count_pid=$!
sleep 1
kill -TERM "${count_pid}" 2>/dev/null || true
wait "${count_pid}" 2>/dev/null || true
rm_calls="$(grep -c 'kubeconfig-count.tmp' "${RM_CALL_LOG}" 2>/dev/null || true)"
if [ "${rm_calls}" -eq 1 ] && [ ! -e "${DEST_COUNT}" ] \
   && ! compgen -G "${DEST_COUNT}.tmp.*" >/dev/null; then
  ok "SIGTERM 后清理仅调用一次 rm"
else
  bad "SIGTERM 后 rm 调用 ${rm_calls} 次（期望 1），残留：$(compgen -G "${DEST_COUNT}.tmp.*" || true)"
fi

section "12. 所有日志函数的 console 回显都必须脱敏"
console12="$(LOG_DIR="${LOG_DIR}" bash -c '
source "$1/lib/logging.sh"
log_warn "$2"
log_error "$2"
log_debug "$2"
log_cmd "$2" true
log_mark "$2"
' _ "${PROJECT_DIR}" "${mixed_input}" 2>&1)"
redacted12="$(grep -o 'TOKEN=\*\*\*\*\*' <<<"${console12}" | wc -l)"
if ! grep -qE 'UPPERCASE_abc|UPPER2abc|MiXeDabc|AbCabc' <<<"${console12}" \
   && [ "${redacted12}" -ge 5 ]; then
  ok "warn/error/debug/cmd/mark 的 console 均已脱敏"
else
  bad "部分日志函数 console 仍含明文（脱敏计数=${redacted12}）：${console12}"
fi

assert_repo_untouched "安全快修测试"
finish "test-security-quickfixes"
