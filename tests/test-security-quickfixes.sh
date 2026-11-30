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

assert_repo_untouched "安全快修测试"
finish "test-security-quickfixes"
