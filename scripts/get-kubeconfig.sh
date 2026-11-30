#!/bin/bash
# Get kubeconfig from the first server node
set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${SELF_DIR}/lib/logging.sh"
source "${SELF_DIR}/lib/nodes.sh"
log_init

# 第一个参数为节点名（短名或完整主机名都接受），第二个为输出路径
NODE="${1:-server-1}"
KUBECONFIG_DEST="${2:-./kubeconfig}"

resolve_host "${NODE}"
SERVER_HOST="${RESOLVED_HOST}"

log_info "Fetching kubeconfig from ${SERVER_HOST}..."
# 注意：这里不能用 log_cmd 包裹 —— 它的进度输出会随 stdout 重定向
# 一起写进 kubeconfig 文件，导致 YAML 损坏。
# 先落到 0600 临时文件：拉取失败/内容非法时不留下可被误用的残片，
# 也避免目标文件短暂以默认 0644 暴露客户端证书。
TMP_KUBECONFIG="$(mktemp "${KUBECONFIG_DEST}.tmp.XXXXXX")"
chmod 600 "${TMP_KUBECONFIG}"
# 信号/异常退出也要清掉 0600 临时文件，避免残留被隐私钩子拦下。
# EXIT 陷阱与信号陷阱分开：信号处理器先解绑全部陷阱再退出，避免 exit 再次
# 触发 EXIT 陷阱导致 rm 执行两次；退出码沿用 128+signum。
cleanup_tmp() { rm -f "${TMP_KUBECONFIG}"; }
on_signal() {
  local sig="$1"
  trap - EXIT HUP INT TERM
  rm -f "${TMP_KUBECONFIG}"
  case "${sig}" in
    HUP) exit 129 ;;
    INT) exit 130 ;;
    TERM) exit 143 ;;
    *) exit 1 ;;
  esac
}
trap cleanup_tmp EXIT
trap 'on_signal HUP' HUP
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
if ! vagrant ssh "${SERVER_HOST}" -- sudo cat /etc/rancher/k3s/k3s.yaml > "${TMP_KUBECONFIG}"; then
  rm -f "${TMP_KUBECONFIG}"
  log_error "Failed to get kubeconfig from ${SERVER_HOST}"
  exit 1
fi

# 校验拉到的确实是 kubeconfig（权限/命令出错时会拿到空文件或报错文本）
if ! grep -q '^apiVersion:' "${TMP_KUBECONFIG}" || ! grep -q 'server:' "${TMP_KUBECONFIG}"; then
  rm -f "${TMP_KUBECONFIG}"
  log_error "Fetched content is not a valid kubeconfig: ${KUBECONFIG_DEST}"
  exit 1
fi

mv "${TMP_KUBECONFIG}" "${KUBECONFIG_DEST}"
log_info "Kubeconfig saved to ${KUBECONFIG_DEST}"

# Replace localhost with server IP
SERVER_IP=$(vagrant ssh "${SERVER_HOST}" -- ip addr show eth1 2>/dev/null | grep 'inet ' | awk '{print $2}' | cut -d/ -f1)
if [ -n "$SERVER_IP" ]; then
  TMP_KUBECONFIG="$(mktemp "${KUBECONFIG_DEST}.tmp.XXXXXX")"
  chmod 600 "${TMP_KUBECONFIG}"
  sed "s/127.0.0.1/${SERVER_IP}/g" "$KUBECONFIG_DEST" > "${TMP_KUBECONFIG}"
  mv "${TMP_KUBECONFIG}" "${KUBECONFIG_DEST}"
  trap - EXIT HUP INT TERM
  log_info "Server address updated to ${SERVER_IP}"
fi

# SERVER_IP 为空时没有第二段临时文件，这里兜底解除 trap。
trap - EXIT HUP INT TERM
