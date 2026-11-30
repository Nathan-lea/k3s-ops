#!/bin/bash
# 测试：k3s/k8s 正规军全景关系图（单文件 HTML）
#   1. 骨架：三个固定 script 块、无外部资源、可打印、入口已挂到 README
#   2. 内核层节点 schema 与数据（Task 2）
#   3. 外围 12 域与边（Task 3）
#   4. L1 三视图纯函数（Task 4）
#   5. L2 详情 / L3 自查 / 状态过滤（Task 5）
#   6. DOM 装配（Task 6）

set -uo pipefail
source "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

REPO_FINGERPRINT_BEFORE="$(repo_fingerprint)"
HTML="${PROJECT_DIR}/docs/k3s-k8s-full-stack-map.html"

has_text() {
  local pattern="$1" desc="$2"
  if [ ! -f "${HTML}" ]; then
    bad "${desc}（HTML 文件不存在）"
  elif grep -qE "${pattern}" "${HTML}"; then
    ok "${desc}"
  else
    bad "${desc}"
  fi
}

no_text() {
  local pattern="$1" desc="$2"
  if [ ! -f "${HTML}" ]; then
    bad "${desc}（HTML 文件不存在）"
  else
    local hits
    hits="$(grep -aoE "${pattern}" "${HTML}" 2>/dev/null | sort -u | tr '\n' ' ')"
    if [ -z "${hits}" ]; then
      ok "${desc}"
    else
      bad "${desc}（命中：${hits}）"
    fi
  fi
}

section "1. 骨架与离线约束"
if [ -f "${HTML}" ]; then
  ok "HTML 文件存在"
else
  bad "HTML 文件不存在：${HTML}"
fi
has_text 'id="map-data"' '存在 map-data 数据块'
has_text 'type="application/json"' 'map-data 声明为 JSON'
has_text 'id="map-logic"' '存在 map-logic 逻辑块'
has_text 'id="map-boot"' '存在 map-boot 装配块'
has_text '@media print' '含打印样式'
no_text 'https?://|src=|@import|fetch\(|XMLHttpRequest' '无外部资源与网络请求'
if grep -q 'docs/k3s-k8s-full-stack-map.html' "${PROJECT_DIR}/README.md"; then
  ok "README 有入口链接"
else
  bad "README 缺少入口链接"
fi

# 本地绝对路径：与 privacy-check 规则 1 同一套前缀，运行时拼接避免误伤本测试文件
HOME_PREFIX="$(printf '/%s/' 'home')"
USER_PREFIX="$(printf '/%s/' 'Users')"
DATA_PREFIX="$(printf '/%s/' 'data')"
ROOT_PREFIX="$(printf '/%s/' 'root')"
no_text "${HOME_PREFIX}|${USER_PREFIX}|${DATA_PREFIX}|${ROOT_PREFIX}" '无本地绝对路径'

assert_repo_untouched "全景图测试"
finish "test-full-stack-map"
