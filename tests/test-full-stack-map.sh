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

# 把 python 输出的 OK|描述|细节 逐行喂给 harness 的 ok/bad
run_py_assertions() {
  local line status desc detail
  while IFS='|' read -r status desc detail; do
    [ -z "${status}" ] && continue
    if [ "${status}" = "OK" ]; then
      ok "${desc}"
    else
      bad "${desc}${detail:+（${detail}）}"
    fi
  done < <(python3 - "${HTML}" "${PROJECT_DIR}" <<'PY'
import json, re, subprocess, sys, pathlib

html_path = pathlib.Path(sys.argv[1])
project = sys.argv[2]
html = html_path.read_text(encoding='utf-8') if html_path.exists() else ''
m = re.search(r'<script type="application/json" id="map-data">(.*?)</script>', html, re.S)
try:
    data = json.loads(m.group(1)) if m else {}
except Exception as e:
    data = {}
    print('FAIL|map-data 是合法 JSON|%s' % e)

def emit(cond, desc, detail=''):
    print(('OK' if cond else 'FAIL') + '|' + desc + '|' + str(detail))

tracked = set(subprocess.run(['git', '-C', project, 'ls-files'],
                             capture_output=True, text=True).stdout.splitlines())
nodes = data.get('nodes', [])
groups = data.get('groups', [])
emit(bool(m) and bool(data), 'map-data 可解析为 JSON 对象')

# ---- Task 2: 内核层 schema ----
CORE = ['core-control', 'core-node', 'core-addon', 'core-k3s', 'core-harden']
group_ids = {g.get('id') for g in groups if isinstance(g, dict)}
for gid in CORE:
    emit(gid in group_ids, '内核组存在：%s' % gid)
    count = sum(1 for n in nodes if isinstance(n, dict) and n.get('group') == gid)
    emit(count >= 3, '内核组节点数 >= 3：%s' % gid, '实际 %d' % count)

FIELDS = ['id', 'name', 'group', 'role', 'tools', 'upstream', 'downstream',
          'advice', 'evidence', 'pitfall', 'tier', 'contexts']
CONTENT = ['role', 'tools', 'upstream', 'downstream', 'advice', 'evidence', 'pitfall']
missing = [n.get('id', '?') for n in nodes
           if not isinstance(n, dict) or any(f not in n for f in FIELDS)]
emit(not missing, '所有节点含 12 个字段', '缺字段节点：%s' % ','.join(missing[:10]))

empty = [n.get('id', '?') for n in nodes if isinstance(n, dict)
         and any(not isinstance(n.get(f), str) or not n.get(f).strip() for f in CONTENT)]
emit(not empty, '7 个内容字段为非空字符串', '空字段节点：%s' % ','.join(empty[:10]))

bad_tier = [n.get('id', '?') for n in nodes if isinstance(n, dict)
            and n.get('tier') not in ('minimal', 'full')]
emit(not bad_tier, 'tier 只取 minimal|full', '异常节点：%s' % ','.join(bad_tier[:10]))

bad_ctx = [n.get('id', '?') for n in nodes if isinstance(n, dict)
           and (not isinstance(n.get('contexts'), list) or not n.get('contexts'))]
emit(not bad_ctx, 'contexts 为非空数组', '异常节点：%s' % ','.join(bad_ctx[:10]))

ids = [n.get('id') for n in nodes if isinstance(n, dict)]
dups = sorted({i for i in ids if ids.count(i) > 1})
emit(not dups, '节点 id 全局唯一', '重复：%s' % ','.join(dups[:10]))

ABS_PREFIXES = ('/' + 'home' + '/', '/' + 'Users' + '/', '/' + 'data' + '/', '/' + 'root' + '/')
abs_hits = []
for n in nodes:
    if not isinstance(n, dict):
        continue
    for f in FIELDS:
        v = n.get(f)
        if isinstance(v, str) and any(p in v for p in ABS_PREFIXES):
            abs_hits.append('%s.%s' % (n.get('id', '?'), f))
emit(not abs_hits, '节点字段无本地绝对路径', '命中：%s' % ','.join(abs_hits[:10]))

bad_ev = []
for n in nodes:
    if not isinstance(n, dict):
        continue
    ev = n.get('evidence')
    if not isinstance(ev, str) or not ev.strip():
        continue
    for token in re.findall(r'[\w./-]+\.(?:md|html|sh|yml|yaml)', ev):
        if token not in tracked:
            bad_ev.append('%s:%s' % (n.get('id', '?'), token))
emit(not bad_ev, 'evidence 相对链接指向已跟踪文件', '未跟踪：%s' % ','.join(bad_ev[:10]))

# ---- Task 3: 外围 12 域与边 ----
EXT = ['ext-infra', 'ext-supply', 'ext-fleet', 'ext-network', 'ext-identity',
       'ext-governance', 'ext-supplychain', 'ext-secret', 'ext-observability',
       'ext-resilience', 'ext-delivery', 'ext-org']
for gid in EXT:
    emit(gid in group_ids, '外围组存在：%s' % gid)
    count = sum(1 for n in nodes if isinstance(n, dict) and n.get('group') == gid)
    emit(count >= 1, '外围组节点数 >= 1：%s' % gid, '实际 %d' % count)

emit(60 <= len(nodes) <= 100, '节点总数在 60-100 之间', '实际 %d' % len(nodes))

edges = data.get('edges', [])
known = set(ids)
bad_edges = []
for e in edges:
    if not isinstance(e, dict) or e.get('from') not in known or e.get('to') not in known \
            or e.get('kind') not in ('提供', '依赖', '替代', '兜底'):
        bad_edges.append(str(e)[:60])
emit(bool(edges) and not bad_edges, '边的端点与类型合法', '异常：%s' % ','.join(bad_edges[:5]))

STAGES = ['build', 'deploy', 'expose', 'secure', 'observe', 'recover', 'upgrade']
stage_ids = [s.get('id') if isinstance(s, dict) else s for s in data.get('stages', [])]
emit(stage_ids == STAGES, 'stages 恰好含 7 个固定阶段', '实际 %s' % stage_ids)
ctx_values = set()
for nn in nodes:
    if isinstance(nn, dict) and isinstance(nn.get('contexts'), list):
        ctx_values.update(nn['contexts'])
uncovered = [s for s in STAGES if s not in ctx_values]
emit(not uncovered, '每个阶段至少被一个节点引用', '未覆盖：%s' % uncovered)

nondet = []
for nn in nodes:
    if not isinstance(nn, dict):
        continue
    for f in FIELDS:
        v = nn.get(f)
        if isinstance(v, str) and ('实测' in v or '样例' in v) and '会变' not in v:
            nondet.append('%s.%s' % (nn.get('id', '?'), f))
emit(not nondet, '实测/样例文本标注会变', '未标注：%s' % ','.join(nondet[:10]))
PY
)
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

section "2. 内核层节点数据"
run_py_assertions

assert_repo_untouched "全景图测试"
finish "test-full-stack-map"
