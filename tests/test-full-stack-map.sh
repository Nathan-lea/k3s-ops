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

# 把 OK|描述|细节 逐行喂给 harness 的 ok/bad（python/node 断言共用）
feed_assertions() {
  local line status desc detail
  while IFS='|' read -r status desc detail; do
    [ -z "${status}" ] && continue
    if [ "${status}" = "OK" ]; then
      ok "${desc}"
    else
      bad "${desc}${detail:+（${detail}）}"
    fi
  done
}

run_py_assertions() {
  feed_assertions < <(python3 - "${HTML}" "${PROJECT_DIR}" <<'PY'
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
          'advice', 'evidence', 'pitfall', 'tier', 'contexts', 'priority']
CONTENT = ['role', 'tools', 'upstream', 'downstream', 'advice', 'evidence', 'pitfall']
missing = [n.get('id', '?') for n in nodes
           if not isinstance(n, dict) or any(f not in n for f in FIELDS)]
emit(not missing, '所有节点含 13 个字段', '缺字段节点：%s' % ','.join(missing[:10]))
emit(all(n.get('priority') in ('P0', 'P1', 'P2') for n in nodes if isinstance(n, dict)),
     '所有节点优先级为 P0/P1/P2')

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

# ---- Task 6: DOM 装配 ----
bm = re.search(r'<script id="map-boot">(.*?)</script>', html, re.S)
boot = bm.group(1) if bm else ''
for token in ['map-data', 'renderLayered', 'renderNetwork', 'renderLifecycle',
              'renderDetail', 'renderChecklist', 'STATE_KEY',
              'safeGetState', 'safeSetState', 'exportChecklist']:
    emit(token in boot, 'map-boot 引用 %s' % token)
emit(not re.search(r'https?://|fetch\(|XMLHttpRequest|src=', boot), 'map-boot 无网络与外部资源')
emit("closest(ev.target, 'data-node')) && t.tagName === 'BUTTON'" in boot,
     '节点点击只响应按钮，避免 L3 行误跳 L2')
css = re.search(r'<style>(.*?)</style>', html, re.S)
css = css.group(1) if css else ''
for token in ['.network-svg', '.net-hub', '.net-spoke', 'position: absolute',
              '.net-viewport', '.net-canvas', '.edge-side', '.group-skeleton',
              '.edge-row.kind-提供', '.edge-row.kind-兜底']:
    emit(token in css, '折叠关系网样式含 %s' % token)
emit(bool(re.search(r'\.status-badge\[data-status="不适用"\][^{]*\{[^}]*background', css)),
     '不适用状态为灰实心（区别于未评估灰空心）')
for term in ['PXE', 'IPMI', 'Grafana']:
    emit(term in html, '外围域枚举含 %s' % term)
emit('data-edge-group-toggle' in boot, 'map-boot 处理边分组折叠')
emit('toggle-edge-groups' in boot, 'map-boot 处理边说明全部折叠')
emit('data-stage-toggle' in boot, 'map-boot 处理阶段折叠')
emit('.group-skeleton.open { grid-column: 1 / -1; }' in css, '分层地图展开组横向铺满整行')
emit('.edge-group.collapsed .edge-rows' in css, '边分组收缩样式存在')
emit('data-gaps"' not in boot, '只看缺口复选框属性无多余引号')
emit('手动选择上方文本' in boot, '导出失败时提示手动复制')
emit('finally {' in boot and 'removeChild(ta)' in boot, '导出的临时 textarea 必定清理')
logic_txt = re.search(r'<script id="map-logic">(.*?)</script>', html, re.S)
logic_txt = logic_txt.group(1) if logic_txt else ''
emit(('localStorage' not in boot or ('safeGetState' in boot and 'safeSetState' in boot))
     and 'try {' in logic_txt, '状态访问经安全封装')
PY
  )
}

# 抽出 map-data + map-logic，在 node 里执行纯函数断言
run_node_assertions() {
  local tmpdir
  tmpdir="$(new_tmpdir)"
  python3 - "${HTML}" "${tmpdir}/app.js" <<'PY'
import re, sys, pathlib
html = pathlib.Path(sys.argv[1]).read_text(encoding='utf-8')
data = re.search(r'<script type="application/json" id="map-data">(.*?)</script>', html, re.S).group(1)
logic = re.search(r'<script id="map-logic">(.*?)</script>', html, re.S).group(1)
header = ('var data = ' + data + ';\nvar state = {};\n'
          'var localStorage = { getItem: function () { throw new Error("blocked"); },\n'
          '  setItem: function () { throw new Error("blocked"); } };\n')
pathlib.Path(sys.argv[2]).write_text(header + logic + '\n', encoding='utf-8')
PY
  cat >> "${tmpdir}/app.js" <<'JS'
function emit(cond, desc, detail) {
  console.log((cond ? 'OK' : 'FAIL') + '|' + desc + '|' + (detail || ''));
}
var allOpts = {expandAll: true};
var views = {
  layered: renderLayered(data, state, allOpts),
  network: renderNetwork(data, state, allOpts),
  lifecycle: renderLifecycle(data, state, allOpts)
};
var collapsedLayered = renderLayered(data, state, {});
var collapsedNetwork = renderNetwork(data, state, {});
var collapsedLifecycle = renderLifecycle(data, state, {});
Object.keys(views).forEach(function (key) {
  var html = views[key];
  var missing = data.nodes.filter(function (n) { return html.indexOf(n.name) === -1; });
  emit(missing.length === 0, key + ' 视图含全部节点名', '缺：' + missing.slice(0, 5).map(function (n) { return n.id; }).join(','));
  var count = (html.match(/data-node=/g) || []).length;
  if (key === 'lifecycle') {
    emit(count >= data.nodes.length, '生命周期节点可出现在多个阶段', '合计 ' + count);
  } else {
    emit(count === data.nodes.length, key + ' 视图节点出现次数一致', '实际 ' + count + ' / ' + data.nodes.length);
  }
});
var missingGroups = data.groups.filter(function (g) { return views.layered.indexOf(g.name) === -1; });
emit(missingGroups.length === 0, '分层地图含 17 个组名', '缺：' + missingGroups.length);

// 折叠骨架：默认只露两层与域中心，点单个域才展开该域子项
emit(collapsedLayered.indexOf('>核心<') !== -1 && collapsedLayered.indexOf('>外围<') !== -1,
     '分层地图默认显示核心/外围两层');
emit((collapsedLayered.match(/data-node=/g) || []).length === 0, '分层地图默认不露节点');
emit(data.groups.every(function (g) {
  return collapsedLayered.indexOf('data-group-toggle="' + g.id + '"') !== -1;
}), '分层地图每个域有展开按钮');
var oneLayered = renderLayered(data, state, {expanded: ['core-control']});
var coreCount = data.nodes.filter(function (n) { return n.group === 'core-control'; }).length;
emit((oneLayered.match(/data-node=/g) || []).length === coreCount,
     '点单个域只展开该域子项', '实际 ' + (oneLayered.match(/data-node=/g) || []).length);
emit(collapsedLayered.indexOf('data-action="toggle-groups"') !== -1 &&
     collapsedLayered.indexOf('展开全部') !== -1, '分层地图有单按钮切换');
emit(views.layered.indexOf('收缩全部') !== -1, '全部展开时切换按钮变收缩全部');

emit((collapsedNetwork.match(/data-node=/g) || []).length === 0, '关系网默认不露节点');
emit(collapsedNetwork.indexOf('内核组件') !== -1 && collapsedNetwork.indexOf('外围体系') !== -1,
     '关系网标出内外两层');
emit(collapsedNetwork.indexOf('data-net-viewport') !== -1 &&
     collapsedNetwork.indexOf('data-action="zoom-in"') !== -1, '关系网提供平移缩放控件');
emit((collapsedNetwork.match(/class="edge-row /g) || []).length === data.edges.length,
     '右侧边说明列出全部边', '实际 ' + (collapsedNetwork.match(/class="edge-row /g) || []).length);
emit((collapsedNetwork.match(/data-edge-group="/g) || []).length > 1, '边说明按源域分组');
emit((collapsedNetwork.match(/data-edge-key=/g) || []).length >= data.edges.length,
     '边行与连线共享 key', '实际 ' + (collapsedNetwork.match(/data-edge-key=/g) || []).length);
emit((renderNetwork(data, state, {expandAll: true}).match(/data-node=/g) || []).length === data.nodes.length,
     '关系网全部展开含全部节点');
emit((collapsedLifecycle.match(/data-node=/g) || []).length === 0, '生命周期默认不露节点');
emit(data.stages.every(function (s) {
  return collapsedLifecycle.indexOf('data-stage-toggle="' + s.id + '"') !== -1;
}), '生命周期每个阶段有展开按钮');
emit(collapsedLifecycle.indexOf('data-action="toggle-groups"') !== -1 &&
     collapsedLifecycle.indexOf('展开全部') !== -1, '生命周期有单按钮切换');
emit(views.lifecycle.indexOf('收缩全部') !== -1, '生命周期全部展开时按钮变收缩全部');
var oneStage = renderLifecycle(data, state, {expanded: ['build']});
var buildCount = data.nodes.filter(function (n) {
  return (n.contexts || []).indexOf('build') !== -1;
}).length;
emit((oneStage.match(/data-node=/g) || []).length === buildCount,
     '单阶段展开只露该阶段节点', '实际 ' + (oneStage.match(/data-node=/g) || []).length);
var svgMatch = collapsedNetwork.match(/<svg class="network-svg"[^>]*>([\s\S]*?)<\/svg>/);
emit(!!svgMatch && (svgMatch[1].match(/<circle class="ring"/g) || []).length === 2,
     '内外两层虚线环绘制在 SVG 内',
     svgMatch ? '实际 ' + (svgMatch[1].match(/<circle class="ring"/g) || []).length : '未找到 SVG');
emit(!!svgMatch && (svgMatch[1].match(/<line class="spoke-line"/g) || []).length === data.groups.length,
     '中心到域的放射线绘制在 SVG 内',
     svgMatch ? '实际 ' + (svgMatch[1].match(/<line class="spoke-line"/g) || []).length : '未找到 SVG');
emit(collapsedNetwork.indexOf('<div class="net-canvas"><circle') === -1,
     '环线未错放在 SVG 外');
emit(data.groups.filter(function (g) {
  return collapsedNetwork.indexOf('data-edge-group-toggle="' + g.id + '"') !== -1;
}).length > 1, '右侧边分组有展开/收缩按钮');
emit(collapsedNetwork.indexOf('data-action="toggle-edge-groups"') !== -1 &&
     collapsedNetwork.indexOf('收缩全部') !== -1,
     '右侧边说明有单按钮收缩/展开全部');
var edgeClosed = renderNetwork(data, state, {edgeOpen: {'ext-infra': false}});
emit(edgeClosed.indexOf('class="edge-group collapsed" data-edge-group="ext-infra"') !== -1,
     '单个边分组可预置为收缩');
emit(edgeToggleOpens([false, false]) === true &&
     edgeToggleOpens([true, false]) === true &&
     edgeToggleOpens([true, true]) === false,
     '只要存在收缩组，按钮就展开全部');
var kinds = ['提供', '依赖', '替代', '兜底'];
emit(kinds.every(function (k) { return views.network.indexOf(k) !== -1; }), '关系网含四种边标签');
var missingStages = data.stages.filter(function (s) { return views.lifecycle.indexOf(s.name) === -1; });
emit(missingStages.length === 0, '生命周期含 7 个阶段名', '缺：' + missingStages.length);

// 关系网：中心 + 同级域中心 + 放射连线，而不是扁平列表
var hubs = views.network.match(/data-hub="/g) || [];
emit(hubs.length === data.groups.length, '无过滤时关系网含 17 个同级域中心', '实际 ' + hubs.length);
emit(data.groups.every(function (g) {
  return views.network.indexOf('data-hub="' + g.id + '"') !== -1;
}), '每个域在关系网中都有自己的中心');
var oneGroup = renderNetwork(data, {}, {group: 'core-control'});
var oneHubs = oneGroup.match(/data-hub="/g) || [];
emit(oneHubs.length === 1, '按域过滤后只显示该域中心', '实际 ' + oneHubs.length);
emit(oneGroup.indexOf('无节点') === -1, '按域过滤后不显示空域中心');
emit(kinds.every(function (k) {
  return views.network.indexOf('kind-' + k) !== -1;
}), '四种边类型在图与右侧说明中可辨');
emit(views.network.indexOf('外围体系') !== -1, '关系网标出内核与外围两层');
var lines = views.network.match(/<line /g) || [];
emit(lines.length >= data.groups.length, '关系网绘制中心到域中心的连线', '实际 ' + lines.length);
var positioned = views.network.match(/style="left:[\d.]+%;top:[\d.]+%"/g) || [];
emit(positioned.length >= data.groups.length, '关系网节点按坐标放射布局', '实际 ' + positioned.length);

// 生命周期阶段归属：治理标签并入最后的“升级 / 治理”阶段
var stageHtml = {};
data.stages.forEach(function (s) {
  var re = new RegExp('<section class="stage[^"]*" data-stage="' + s.id + '">([\\s\\S]*?)</section>');
  var hit = views.lifecycle.match(re);
  stageHtml[s.id] = hit ? hit[1] : '';
});
var stageBad = [];
data.stages.forEach(function (s) {
  var alias = s.id === 'upgrade' ? ['upgrade', 'governance'] : [s.id];
  data.nodes.forEach(function (n) {
    var tagged = (n.contexts || []).some(function (c) { return alias.indexOf(c) !== -1; });
    if (tagged && stageHtml[s.id].indexOf('data-node="' + n.id + '"') === -1) {
      stageBad.push(s.id + ':' + n.id);
    }
  });
});
emit(stageBad.length === 0, '生命周期各阶段含全部标记节点', '缺 ' + stageBad.length);
emit(views.lifecycle.indexOf('data-stage="other"') === -1, '生命周期无其他兜底阶段');

// L1 状态标签与档位
var layeredStatus = renderLayered(data, {etcd: '部分'}, {expandAll: true});
emit(layeredStatus.indexOf('现状：部分') !== -1 && layeredStatus.indexOf('参考：应有') !== -1,
     'L1 节点分列显示参考档与读者现状');
var minimalView = renderLayered(data, {}, {tier: 'minimal'});
emit(minimalView.indexOf('参考：不适用') !== -1 &&
     minimalView.indexOf('data-node="cert-manager"') !== -1,
     '最小可用档保留 full 节点并标注不适用');
var gapState = {};
data.nodes.forEach(function (n) { gapState[n.id] = '已覆盖'; });
gapState.etcd = '部分';
var renderers = {
  renderLayered: renderLayered, renderNetwork: renderNetwork,
  renderLifecycle: renderLifecycle
};
['renderLayered', 'renderNetwork', 'renderLifecycle'].forEach(function (name) {
  var gapView = renderers[name](data, gapState, {gapsOnly: true, state: gapState});
  emit(gapView.indexOf('data-node="etcd"') !== -1 &&
       gapView.indexOf('data-node="kube-apiserver"') === -1,
       name + ' 只看缺口过滤已覆盖节点');
});

var scoped = renderLayered(data, state, {group: 'ext-secret'});
var expected = data.nodes.filter(function (n) { return n.group === 'ext-secret'; });
var leaked = data.nodes.filter(function (n) {
  return n.group !== 'ext-secret' && scoped.indexOf('data-node="' + n.id + '"') !== -1;
});
emit(expected.every(function (n) { return scoped.indexOf('data-node="' + n.id + '"') !== -1; }) && leaked.length === 0,
     'opts.group 只显示指定域节点', '泄漏 ' + leaked.length);

var queried = renderLayered(data, state, {query: 'etcd'});
var badHits = data.nodes.filter(function (n) {
  return queried.indexOf('data-node="' + n.id + '"') !== -1 &&
    [n.name, n.id, n.tools, n.role].every(function (f) {
      return String(f || '').toLowerCase().indexOf('etcd') === -1;
    });
});
emit(queried.indexOf('data-node="etcd"') !== -1 && badHits.length === 0,
     'opts.query 只显示命中节点', '误命中 ' + badHits.length);

// Task 5: L2 详情 / L3 自查 / 状态过滤
var node = data.nodes.find(function (n) { return n.id === 'etcd'; });
var detail = renderDetail(node, {etcd: '部分'});
var labels = ['作用', '主流工具', '上游依赖', '下游影响', '建议补法', '证据链接', '常见坑'];
emit(labels.every(function (l) { return detail.indexOf(l) !== -1; }),
     'renderDetail 含 7 个内容字段标签');

// L2 加固项：每个节点都有可照着做的参数、命令与验证方法
var badHardening = data.nodes.filter(function (n) {
  if (!Array.isArray(n.hardening) || n.hardening.length < 2) return true;
  return n.hardening.some(function (h) {
    return !h.item || !h.param || !h.cmd || !h.check;
  });
});
emit(badHardening.length === 0, '每个节点至少 2 条含参数/命令/验证的加固项',
     '不合格 ' + badHardening.length);
var etcdNode = data.nodes.find(function (n) { return n.id === 'etcd'; });
var etcdDetail = renderDetail(etcdNode, {});
var h0 = (etcdNode.hardening || [])[0] || {cmd: '#missing', param: '#missing'};
function escTest(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;')
    .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}
emit(etcdDetail.indexOf('加固项') !== -1 &&
     etcdDetail.indexOf(escTest(h0.cmd)) !== -1 &&
     etcdDetail.indexOf(escTest(h0.param)) !== -1,
     'L2 详情展示具体参数与可执行命令');
emit(detail.indexOf('你的现状') !== -1 && detail.indexOf('部分') !== -1,
     'renderDetail 含现状与回显状态');

var statuses = ['未评估', '未覆盖', '部分', '已覆盖', '不适用'];
var check = renderChecklist(data, {}, {});
emit(data.nodes.every(function (n) { return check.indexOf('data-node="' + n.id + '"') !== -1; }),
     'renderChecklist 含全部节点 id');
emit(statuses.every(function (s) { return check.indexOf(s) !== -1; }),
     'renderChecklist 含 5 种状态枚举');
emit(check.indexOf('优先级') !== -1, 'L3 自查表显示优先级');
var order = [];
check.replace(/data-node="([^"]+)"/g, function (m, id) { order.push(id); return m; });
var byId = {};
data.nodes.forEach(function (n) { byId[n.id] = n; });
var prios = order.map(function (id) { return byId[id] && byId[id].priority; });
emit(JSON.stringify(prios) === JSON.stringify(prios.slice().sort()), 'L3 按优先级 P0→P2 排序');
['Trivy', 'Kyverno'].forEach(function (q) {
  emit(filterNodes(data, {query: q}).length > 0, '搜索工具名 ' + q + ' 命中节点');
});

var st = {};
data.nodes.forEach(function (n, i) {
  st[n.id] = i === 0 ? '部分' : (i < 4 ? '已覆盖' : '不适用');
});
var gaps = renderChecklist(data, st, {gapsOnly: true});
var expectedGaps = data.nodes.filter(function (n) {
  return ['未评估', '未覆盖', '部分'].indexOf(st[n.id]) !== -1;
});
var leakedGaps = data.nodes.filter(function (n) {
  return expectedGaps.indexOf(n) === -1 && gaps.indexOf('data-node="' + n.id + '"') !== -1;
});
emit(expectedGaps.every(function (n) { return gaps.indexOf('data-node="' + n.id + '"') !== -1; }) && leakedGaps.length === 0,
     'gapsOnly 只显示待处理节点', '泄漏 ' + leakedGaps.length);

emit(filterNodes(data, {tier: 'minimal'}).length === data.nodes.length,
     'filterNodes minimal 保留全部节点由视图标注不适用');
emit(filterNodes(data, {tier: 'full'}).length === data.nodes.length,
     'filterNodes full 含全部节点');
emit(detail.indexOf('<a href="../docs/') !== -1,
     '证据字段渲染为可点击的相对链接');
var fullNode = data.nodes.find(function (n) { return n.tier === 'full'; });
emit(renderDetail(fullNode, {}, {tier: 'minimal'}).indexOf('参考：不适用') !== -1,
     'L2 详情在最小档显示不适用');
var checklistMin = renderChecklist(data, {}, {tier: 'minimal'});
emit(checklistMin.indexOf('参考：不适用') !== -1 &&
     checklistMin.indexOf('参考：应有') !== -1,
     'L3 自查在最小档分列显示参考档');

var loaded = safeGetState();
var threw = false;
try { safeSetState('etcd', '部分'); } catch (e) { threw = true; }
emit(!threw && safeGetState().etcd === '部分' && Object.keys(loaded).length === 0,
     'localStorage 抛异常时安全读写与内存兜底');

var savedGet = localStorage.getItem;
['null', '[]', '"x"', '42', 'true'].forEach(function (raw) {
  localStorage.getItem = function () { return raw; };
  var valOk = true;
  try {
    var parsed = safeGetState();
    valOk = !!parsed && typeof parsed === 'object' && !Array.isArray(parsed);
    safeSetState('probe-' + raw, '部分');
  } catch (e) { valOk = false; }
  emit(valOk, 'localStorage 异常内容归一化：' + raw);
});
localStorage.getItem = function () { return JSON.stringify({etcd: '已覆盖'}); };
var fallback = filterNodes(data, {gapsOnly: true});
localStorage.getItem = savedGet;
emit(fallback.length === data.nodes.length - 1 &&
     fallback.every(function (n) { return n.id !== 'etcd'; }),
     'filterNodes gapsOnly 回退到持久化状态');

var text = exportChecklist(data, {etcd: '部分'});
emit(text.indexOf('etcd') !== -1 && text.indexOf('部分') !== -1,
     'exportChecklist 输出节点 id 与状态文本');
emit(STATE_KEY === 'k8s-full-stack-map.status.v1', 'STATE_KEY 固定');
JS
  local out rc lines
  out="$(node "${tmpdir}/app.js" 2>&1)"; rc=$?
  if [ "${rc}" -ne 0 ]; then
    lines="FAIL|node 断言执行失败|$(printf '%s' "${out}" | tail -2 | tr '\n' ' ')"
  else
    lines="${out}"
  fi
  feed_assertions < <(printf '%s\n' "${lines}")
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

section "4/5. L1 三视图与 L2/L3 纯函数"
if command -v node >/dev/null 2>&1; then
  run_node_assertions
else
  bad "node 不可用，无法执行纯函数断言"
fi

assert_repo_untouched "全景图测试"
finish "test-full-stack-map"
