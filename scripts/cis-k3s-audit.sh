#!/bin/bash
# k3s CIS Section 1 自动化复核
# 从 k3s 节点 journald 提取组件实际启动参数，按 k3s-cis-1.7 的 Section 1 FAIL 清单逐项核对。
# 用于替代 kube-bench 容器内 hostPath journalctl 缺库导致的误报，不做完整 CIS benchmark。
#
# Usage:
#   bash scripts/cis-k3s-audit.sh [node] [--local | --input FILE] [-o REPORT.md]
#
#   node          短名 (server-1) 或完整主机名 (k3s-demo-server-1)，默认 server-1
#   --local       在本机直接读 journalctl -u k3s（需在 k3s server 节点上以 root 运行）
#   --input FILE  从已捕获的 journald 'Running kube-*' 文本复核（离线/CI 回归）
#   -o FILE       输出 Markdown 报告；原始参数另存为 <FILE 去扩展名>.args.txt
#
# 退出码: 0 = 全部 PASS（允许 SKIP）; 1 = 存在 FAIL; 2 = 取参失败/用法错误

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_DIR}" || exit 2

# shellcheck source=lib/logging.sh
source lib/logging.sh
# shellcheck source=lib/nodes.sh
source lib/nodes.sh

NODE=""
MODE="vagrant"
INPUT_FILE=""
OUTPUT_FILE=""

usage() {
  sed -n '2,17p' "$0"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --local)
      MODE="local"; shift ;;
    --input)
      [ $# -ge 2 ] || { echo "--input needs a file" >&2; exit 2; }
      MODE="input"; INPUT_FILE="$2"; shift 2 ;;
    -o)
      [ $# -ge 2 ] || { echo "-o needs a path" >&2; exit 2; }
      OUTPUT_FILE="$2"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    -*)
      echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    *)
      [ -z "$NODE" ] || { echo "Only one node allowed" >&2; exit 2; }
      NODE="$1"; shift ;;
  esac
done

if [ "$MODE" = "input" ]; then
  [ -f "$INPUT_FILE" ] || { echo "Input file not found: $INPUT_FILE" >&2; exit 2; }
  HOST_LABEL="${NODE:-offline-capture}"
else
  command -v vagrant >/dev/null 2>&1 || { echo "vagrant not found" >&2; exit 2; }
  [ -n "$NODE" ] || NODE="server-1"
  resolve_host "$NODE"
  HOST_LABEL="$RESOLVED_HOST"
fi

RAW_FILE="${LOG_DIR}/cis-k3s-audit-raw.$$.txt"
REPORT_FILE="${LOG_DIR}/cis-k3s-audit-report.$$.md"
trap 'rm -f "$RAW_FILE" "$REPORT_FILE"' EXIT

log_init

# 取参：只保留 4 个组件的 'Running kube-*' 启动日志（最后 50 行足以覆盖最新一次启动）
REMOTE_FILTER='Running (kube-apiserver|kube-controller-manager|kube-scheduler|kubelet)'
case "$MODE" in
  vagrant)
    log_info "读取 ${HOST_LABEL} 的 k3s journald 启动参数"
    vagrant ssh "$HOST_LABEL" -c \
      "sudo journalctl -u k3s --no-pager | grep -E '${REMOTE_FILTER}' | tail -n 50 || true" \
      > "$RAW_FILE" || { log_error "vagrant ssh 取参失败"; exit 2; }
    ;;
  local)
    log_info "读取本机 k3s journald 启动参数"
    sudo journalctl -u k3s --no-pager | grep -E "$REMOTE_FILTER" | tail -n 50 > "$RAW_FILE" \
      || { log_error "本机 journalctl 取参失败"; exit 2; }
    ;;
  input)
    log_info "从 ${INPUT_FILE} 读取已捕获的启动参数"
    grep -E "$REMOTE_FILTER" "$INPUT_FILE" > "$RAW_FILE" || true
    ;;
esac

if [ ! -s "$RAW_FILE" ]; then
  log_error "未捕获到任何 'Running kube-*' 启动参数，无法复核"
  exit 2
fi

# 按组件提取最新一条日志的参数 token（去掉 journald msg 末尾的引号）
component_tokens() {
  local comp="$1"
  grep -F "Running ${comp} " "$RAW_FILE" | tail -n 1 \
    | sed "s/.*Running ${comp} //" \
    | tr -d '\r' \
    | sed 's/"[[:space:]]*$//' \
    | tr ' ' '\n' \
    | grep '^--' || true
}

APISERVER_ARGS="$(component_tokens kube-apiserver)"
CONTROLLER_ARGS="$(component_tokens kube-controller-manager)"
SCHEDULER_ARGS="$(component_tokens kube-scheduler)"
KUBELET_ARGS="$(component_tokens kubelet)"

tokens_for() {
  case "$1" in
    kube-apiserver)         printf '%s\n' "$APISERVER_ARGS" ;;
    kube-controller-manager) printf '%s\n' "$CONTROLLER_ARGS" ;;
    kube-scheduler)         printf '%s\n' "$SCHEDULER_ARGS" ;;
    kubelet)                printf '%s\n' "$KUBELET_ARGS" ;;
  esac
}

comma_has() {
  local csv="$1" want="$2" item
  local -a items=()
  IFS=',' read -r -a items <<<"$csv"
  for item in "${items[@]}"; do
    [ "$item" = "$want" ] && return 0
  done
  return 1
}

flag_value() {
  local tokens="$1" flag="$2"
  grep -F -- "${flag}=" <<<"$tokens" | head -n 1 | cut -d= -f2-
}

EXPECTED_CIPHERS=(
  TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384
  TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384
  TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256
  TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256
  TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305
  TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305
)

COUNT_PASS=0
COUNT_FAIL=0
COUNT_SKIP=0

check_one() {
  local id="$1" comp="$2" kind="$3" arg="$4" expect="${5:-}"
  local tokens status="" actual="" expect_display="$expect" val a b aa bb ok

  tokens="$(tokens_for "$comp")"
  if [ -z "$tokens" ]; then
    status="SKIP"
    actual="未在 ${HOST_LABEL} 捕获 Running ${comp} 参数"
  else
    case "$kind" in
      exact)
        if grep -qxF -- "$arg" <<<"$tokens"; then
          status="PASS"; actual="$arg"
        else
          status="FAIL"; actual="缺少 ${arg}"
        fi
        ;;
      present)
        aa="$(flag_value "$tokens" "$arg")"
        if [ -n "$aa" ]; then
          status="PASS"; actual="${arg}=${aa}"
        else
          status="FAIL"; actual="缺少 ${arg}"
        fi
        ;;
      both)
        IFS=',' read -r a b <<<"$arg"
        aa="$(flag_value "$tokens" "$a")"
        bb="$(flag_value "$tokens" "$b")"
        if [ -n "$aa" ] && [ -n "$bb" ]; then
          status="PASS"; actual="${a}=${aa}; ${b}=${bb}"
        else
          status="FAIL"; actual="缺少 ${a} 或 ${b}"
        fi
        ;;
      not_includes)
        val="$(flag_value "$tokens" "$arg")"
        if [ -z "$val" ]; then
          status="FAIL"; actual="缺少 ${arg}"
        elif comma_has "$val" "$expect"; then
          status="FAIL"; actual="含禁用值 ${expect}: ${val}"
        else
          status="PASS"; actual="${arg}=${val}"
        fi
        ;;
      includes)
        val="$(flag_value "$tokens" "$arg")"
        if [ -z "$val" ]; then
          status="FAIL"; actual="缺少 ${arg}"
        elif comma_has "$val" "$expect"; then
          status="PASS"; actual="${arg}=${val}"
        else
          status="FAIL"; actual="${arg}=${val} 不含 ${expect}"
        fi
        ;;
      excludes)
        val="$(flag_value "$tokens" "$arg")"
        if [ -z "$val" ]; then
          status="FAIL"; actual="缺少 ${arg}"
        elif comma_has "$val" "$expect"; then
          status="FAIL"; actual="${arg}=${val} 含禁用值 ${expect}"
        else
          status="PASS"; actual="${arg}=${val}"
        fi
        ;;
      nonzero)
        val="$(flag_value "$tokens" "$arg")"
        if [ -z "$val" ] || [ "$val" = "0" ]; then
          status="FAIL"; actual="${arg}=${val:-未设置}"
        else
          status="PASS"; actual="${arg}=${val}"
        fi
        ;;
      ciphers)
        val="$(flag_value "$tokens" --tls-cipher-suites)"
        ok=1
        if [ -z "$val" ]; then
          ok=0
        else
          for a in "${EXPECTED_CIPHERS[@]}"; do
            comma_has "$val" "$a" || ok=0
          done
        fi
        if grep -qE 'TLS_RSA_WITH|CBC|3DES|NULL|MD5' <<<"$val"; then ok=0; fi
        if [ "$ok" -eq 1 ]; then
          status="PASS"
          actual="tls-cipher-suites: 6 项 ECDHE+GCM/ChaCha20 齐全，无 TLS_RSA/CBC/3DES/NULL/MD5"
        else
          status="FAIL"; actual="套件不满足强加密期望: ${val:-未设置}"
        fi
        ;;
      *)
        status="FAIL"; actual="未知检查类型 ${kind}"
        ;;
    esac
  fi

  if [ -z "$expect_display" ]; then
    case "$kind" in
      exact)        expect_display="$arg" ;;
      present)      expect_display="${arg} 存在" ;;
      both)         expect_display="${arg} 均存在" ;;
      nonzero)      expect_display="${arg} != 0" ;;
    esac
  fi

  case "$status" in
    PASS) COUNT_PASS=$((COUNT_PASS + 1)) ;;
    FAIL) COUNT_FAIL=$((COUNT_FAIL + 1)) ;;
    SKIP) COUNT_SKIP=$((COUNT_SKIP + 1)) ;;
  esac

  # Markdown 表格安全：转义竖线、压缩空白、截断超长值
  actual="${actual//|/\\|}"
  actual="$(printf '%s' "$actual" | tr '\n' ' ' | sed 's/[[:space:]][[:space:]]*/ /g')"
  [ "${#actual}" -le 160 ] || actual="${actual:0:157}..."
  printf '| %s | %s | %s | %s | %s |\n' "$id" "$comp" "$expect_display" "$actual" "$status"
}

{
  echo "# k3s CIS 自动化复核报告（Section 1 + 4.2.9）"
  echo
  echo "> 生成时间：$(date '+%Y-%m-%d %H:%M:%S %z')  "
  echo "> 取参来源：${MODE} / ${HOST_LABEL}  "
  echo "> 原始参数：随报告保存为 \`*.args.txt\`  "
  echo "> 说明：只复核 23 项已识别的 k3s 审计适配问题（原 22 项误报 + 原生运行的 1.3.7），不是完整 CIS benchmark；不修改集群配置。"
  echo
  echo "| Check | 组件 | CIS 期望 | 实际参数 | 结果 |"
  echo "|---|---|---|---|---|"

  while IFS='|' read -r id comp kind arg expect; do
    [ -z "$id" ] && continue
    case "$id" in \#*) continue ;; esac
    check_one "$id" "$comp" "$kind" "$arg" "$expect"
  done <<'CHECKS'
1.2.1|kube-apiserver|exact|--anonymous-auth=false|
1.2.4|kube-apiserver|both|--kubelet-client-certificate,--kubelet-client-key|
1.2.5|kube-apiserver|present|--kubelet-certificate-authority|
1.2.6|kube-apiserver|not_includes|--authorization-mode|AlwaysAllow
1.2.7|kube-apiserver|includes|--authorization-mode|Node
1.2.8|kube-apiserver|includes|--authorization-mode|RBAC
1.2.10|kube-apiserver|excludes|--enable-admission-plugins|AlwaysAdmit
1.2.15|kube-apiserver|includes|--enable-admission-plugins|NodeRestriction
1.2.16|kube-apiserver|nonzero|--secure-port|
1.2.17|kube-apiserver|exact|--profiling=false|
1.2.24|kube-apiserver|present|--service-account-key-file|
1.2.26|kube-apiserver|both|--tls-cert-file,--tls-private-key-file|
1.2.27|kube-apiserver|present|--client-ca-file|
1.2.28|kube-apiserver|present|--etcd-cafile|
1.2.31|kube-apiserver|ciphers|--tls-cipher-suites|ECDHE + GCM/ChaCha20
1.3.2|kube-controller-manager|exact|--profiling=false|
1.3.3|kube-controller-manager|exact|--use-service-account-credentials=true|
1.3.4|kube-controller-manager|present|--service-account-private-key-file|
1.3.5|kube-controller-manager|present|--root-ca-file|
1.3.7|kube-controller-manager|exact|--bind-address=127.0.0.1|
1.4.1|kube-scheduler|exact|--profiling=false|
1.4.2|kube-scheduler|exact|--bind-address=127.0.0.1|
4.2.9|kubelet|both|--tls-cert-file,--tls-private-key-file|
CHECKS

  echo
  echo "## 汇总"
  echo
  echo "- PASS: ${COUNT_PASS}"
  echo "- FAIL: ${COUNT_FAIL}"
  echo "- SKIP: ${COUNT_SKIP}"
  echo
  if [ "$COUNT_FAIL" -eq 0 ]; then
    echo "结论：本次复核无 FAIL，kube-bench 容器内审计的失败为工具误报。"
  else
    echo "结论：存在 ${COUNT_FAIL} 项 FAIL，需核对原始参数与配置后再判定。"
  fi
} > "$REPORT_FILE"

cat "$REPORT_FILE"

if [ -n "$OUTPUT_FILE" ]; then
  mkdir -p "$(dirname "$OUTPUT_FILE")" || { log_error "无法创建报告目录"; exit 2; }
  cp "$REPORT_FILE" "$OUTPUT_FILE"
  cp "$RAW_FILE" "${OUTPUT_FILE%.*}.args.txt"
  log_info "报告已写入 ${OUTPUT_FILE}"
fi

log_info "复核完成 PASS=${COUNT_PASS} FAIL=${COUNT_FAIL} SKIP=${COUNT_SKIP}"
[ "$COUNT_FAIL" -eq 0 ]
