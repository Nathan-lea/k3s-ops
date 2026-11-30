# k3s/k8s 正规军全景关系图 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付一个离线可开的单文件 HTML，把"正规军"参考体系（内核 5 组 + 外围 12 域）画成三视图同源、节点可下钻、可对照自查的关系图。

**Architecture:** 所有内容内联在一个 HTML 文件：数据放 `<script id="map-data" type="application/json">`，纯函数放 `<script id="map-logic">`（无顶层 DOM 访问，便于 node 单测），DOM 装配放 `<script id="map-boot">`。三视图和自查表都是从同一份节点数据派生的纯函数输出；读者状态只存本机 `localStorage`。

**Tech Stack:** 单文件 HTML + 内联 CSS/JS/SVG；测试用 Bash + `python3`（解析 JSON）+ `node`（执行纯函数）；仓库测试脚手架 `tests/lib/harness.sh`。

**Spec:** `docs/superpowers/specs/2026-11-30-k8s-full-stack-map-design.md`

## Global Constraints

- 交付形式：仓库内单个自包含 HTML 文件，中文界面，双击可离线打开；无 CDN、无外部字体/脚本、无网络请求、无遥测。
- 参考档默认且权威为"正规军"；"最小可用"仅为辅助视角。
- 读者自查状态只写本机 `localStorage`，不上传；必须有"清空"按钮；首次打开状态为"未评估"。
- 不出现 token、kubeconfig、私钥、宿主机绝对路径；非确定值标"会变"。
- 证据链接只允许指向仓库中已跟踪的文件；本地排除文件不设链接，正文标注"本地清单（不入库）"。
- 同一概念只有一个规范节点，用 `contexts` 标签在多视图出现，不复制节点。
- 提交前门禁：`bash tests/run-all.sh`、`bash scripts/privacy-check.sh`、`git diff --check`。
- 不 push，除非用户显式要求。
- 测试文件命名为 `tests/test-*.sh`，`tests/run-all.sh` 按 glob 自动发现，无需修改它。

## Review Focus

- 断网 / `file://` 打开时外链与网络请求会失败 → Task 1 断言无任何外部资源引用，Task 6 断言无 `fetch`/`XHR`。
- 同一概念在多视图出现若复制节点会让自查状态分叉 → Task 2/3 钉死唯一 `id` + `contexts`，Task 4 断言三视图节点数一致，Task 5 状态按 `id` 存储。
- 证据链接指向本地排除文件在其他 clone 会断链 → Task 2/3 断言每个 `href` 指向已跟踪文件。
- 切到"最小可用"时 `full` 节点应显示"不适用"，不能被误读为"缺失" → Task 5 的 `filterNodes` 测试。
- 隐私模式下 `localStorage` 抛异常时页面不能崩 → Task 5 的 `safeGetState/safeSetState` 测试（node 注入会抛异常的 stub）。

---

### Task 1: 骨架与结构测试

**Files:**
- Create: `docs/k3s-k8s-full-stack-map.html`
- Create: `tests/test-full-stack-map.sh`
- Modify: `README.md`（`## 文档` 段落加入口）

**Interfaces:**
- Produces: 三个 script 块 id 固定为 `map-data`（`type="application/json"`）、`map-logic`、`map-boot`；`map-logic` 顶层不访问 DOM。

- [ ] **Step 1: 写失败的结构测试**

`tests/test-full-stack-map.sh` 用 `source tests/lib/harness.sh`，断言：
- HTML 文件存在；含 `id="map-data"` 且 `type="application/json"`、`id="map-logic"`、`id="map-boot"` 三个块。
- 无外部资源：不得出现 `http://`、`https://`、`src=`、`@import`、`fetch(`、`XMLHttpRequest`。
- 含 `@media print`。
- `README.md` 含 `docs/k3s-k8s-full-stack-map.html` 链接。
- 全文无本地绝对路径：与 `scripts/privacy-check.sh` 规则 1 使用同一套前缀模式（家目录、macOS 用户目录、data 挂载、root 目录）。

- [ ] **Step 2: 运行确认 RED**

Run: `bash tests/test-full-stack-map.sh`
Expected: FAIL（HTML 文件不存在）

- [ ] **Step 3: 建骨架**

写 HTML：doctype、中文 `lang="zh-CN"`、内联基础 CSS（含 `@media print`）、三个空 script 块（`map-data` 内容为 `{"groups":[],"nodes":[],"edges":[],"stages":[]}`，`map-logic` 与 `map-boot` 暂时为空但语法合法）。README `## 文档` 段落加一行链接。

- [ ] **Step 4: 运行确认 GREEN**

Run: `bash tests/test-full-stack-map.sh && bash tests/run-all.sh`
Expected: 全 PASS；`run-all` 自动包含新测试。

- [ ] **Step 5: Commit**

```bash
git add docs/k3s-k8s-full-stack-map.html tests/test-full-stack-map.sh README.md
git commit -m "test: add full-stack map skeleton and structural test"
```

### Task 2: 节点 schema 与内核层数据

**Files:**
- Modify: `docs/k3s-k8s-full-stack-map.html`（`map-data` 块）
- Modify: `tests/test-full-stack-map.sh`

**Interfaces:**
- Consumes: Task 1 的 `map-data` JSON 块。
- Produces: 节点对象字段固定为 `id,name,group,role,tools,upstream,downstream,advice,evidence,pitfall,tier,contexts`；`tier` ∈ `minimal|full`；`contexts` 为视图/阶段标签数组；内核组 id 为 `core-control`、`core-node`、`core-addon`、`core-k3s`、`core-harden`。

- [ ] **Step 1: 写失败的 schema 测试**

用 `python3` 解析 `map-data`，断言：
- 五个 `core-*` 组均存在，每组节点数 ≥ 3。
- 每个节点都有全部 12 个字段；7 个内容字段（`role/tools/upstream/downstream/advice/evidence/pitfall`）为非空字符串。
- `tier` 只取 `minimal|full`；`contexts` 非空数组；`id` 在整个数据中唯一。
- `evidence` 若是相对路径链接，目标必须是 `git ls-files` 中的已跟踪文件；本地绝对路径前缀同样按 privacy-check 规则 1 禁止。

- [ ] **Step 2: 运行确认 RED**

Run: `bash tests/test-full-stack-map.sh`
Expected: FAIL（节点数为 0）

- [ ] **Step 3: 填充内核层节点**

按设计 §5.2 五组填充节点（控制面、节点面、内置 addon、k3s 封装差异、加固面），每节点 12 字段齐全；`contexts` 用标签标明出现的视图/阶段；`evidence` 只链到已跟踪文档（如 `docs/architecture.md`、`docs/k8s-tutorial/` 章节、`docs/k3s-peer-url-mismatch-recovery-runbook.md`），无合适证据时写空串并在 `role` 末尾标注"待补证据"。

- [ ] **Step 4: 运行确认 GREEN**

Run: `bash tests/test-full-stack-map.sh`
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add docs/k3s-k8s-full-stack-map.html tests/test-full-stack-map.sh
git commit -m "feat: add core-layer nodes to full-stack map"
```

### Task 3: 外围 12 域数据与边

**Files:**
- Modify: `docs/k3s-k8s-full-stack-map.html`（`map-data` 块）
- Modify: `tests/test-full-stack-map.sh`

**Interfaces:**
- Consumes: Task 2 的节点 schema。
- Produces: 外围组 id 固定为 `ext-infra`、`ext-supply`、`ext-fleet`、`ext-network`、`ext-identity`、`ext-governance`、`ext-supplychain`、`ext-secret`、`ext-observability`、`ext-resilience`、`ext-delivery`、`ext-org`（共 12）；`edges` 元素为 `{from,to,kind}`，`kind` ∈ `提供|依赖|替代|兜底`；`stages` 固定 7 个 id：`build,deploy,expose,secure,observe,recover,upgrade`。

- [ ] **Step 1: 写失败的数据测试**

断言：
- 12 个 `ext-*` 组全部存在，每组节点数 ≥ 1；节点总数在 60–100 之间。
- 每个节点仍满足 Task 2 的全部 schema 断言（复用同一检查函数）。
- 每条边的 `from`/`to` 都指向存在的 `id`，`kind` 在枚举内。
- `stages` 恰好含固定 7 个 id；每个 stage id 至少被一个节点的 `contexts` 引用。
- `evidence` 链接全部指向已跟踪文件；出现具体数值/数量的文本必须含"会变"。

- [ ] **Step 2: 运行确认 RED**

Run: `bash tests/test-full-stack-map.sh`
Expected: FAIL（外围组缺失、节点总数不足）

- [ ] **Step 3: 填充外围 12 域与边**

按设计 §5.3 填充；`edges` 表达上下游（如镜像仓库→CI→准入、etcd→备份、Vault→工作负载）；`contexts` 复用已有节点概念时不新建重复 id。涉及本仓库演练结论时只写隔离 lab 结论，正文标注"会变"。

- [ ] **Step 4: 运行确认 GREEN**

Run: `bash tests/test-full-stack-map.sh`
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add docs/k3s-k8s-full-stack-map.html tests/test-full-stack-map.sh
git commit -m "feat: add peripheral domains and edges to full-stack map"
```

### Task 4: L1 三视图纯函数

**Files:**
- Modify: `docs/k3s-k8s-full-stack-map.html`（`map-logic` 块）
- Modify: `tests/test-full-stack-map.sh`

**Interfaces:**
- Consumes: Task 3 的 `data` 与 `state`。
- Produces: 纯函数 `renderLayered(data,state,opts)`、`renderNetwork(data,state,opts)`、`renderLifecycle(data,state,opts)`，均返回 HTML 字符串；`opts` 形如 `{tier:'minimal'|'full',group:'all'|group_id,query:'',gapsOnly:false,expanded:[ids],expandAll:bool,edgeOpen:{gid:bool}}`；省略或默认 `opts` 时三视图都只显示骨架（0 节点），`expandAll:true` 时显示全部节点。

- [ ] **Step 1: 写失败的渲染测试**

用 `python3` 抽出 `map-logic` 与 `map-data`，写临时 js 让 `node` 执行：定义全局 `data`/`state` 后调用三个渲染函数并断言：
- 默认参数下三个返回字符串都**不含**任何 `data-node=`（骨架首屏），但都含对应骨架：分层 17 个组名（5 core + 12 ext）、关系网 17 个 `data-hub` 且 45 条边说明在右侧、生命周期 7 个阶段名。
- `expandAll:true` 时三个返回字符串都含全部节点 `name`，且节点出现次数一致（同源、无复制）。
- 关系网虚线环与放射线必须在 `<svg class="network-svg">` 内部；`提供/依赖/替代/兜底` 四种边类型在右侧清单中体现。
- `opts.group` / `opts.query` 指定时只含命中节点；单域/单阶段 `expanded` 只展开命中项。

- [ ] **Step 2: 运行确认 RED**

Run: `bash tests/test-full-stack-map.sh`
Expected: FAIL（渲染函数未定义）

- [ ] **Step 3: 实现三个渲染函数**

按设计 §5.5 与 §10 实现：三视图默认渲染骨架、0 节点；`expanded`/`expandAll` 控制展开；分层展开组横向铺满整行；关系网边说明放右侧并按源域分组（可逐组/全局折叠），环线与放射线在 SVG 内，同域边只入清单；生命周期按 `stages` 分组并支持阶段折叠。函数只拼字符串，不访问 `document`。空字段渲染文字"待补"。

- [ ] **Step 4: 运行确认 GREEN**

Run: `bash tests/test-full-stack-map.sh`
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add docs/k3s-k8s-full-stack-map.html tests/test-full-stack-map.sh
git commit -m "feat: render three views from shared map data"
```

### Task 5: L2 详情、L3 自查与状态过滤

**Files:**
- Modify: `docs/k3s-k8s-full-stack-map.html`（`map-logic` 块）
- Modify: `tests/test-full-stack-map.sh`

**Interfaces:**
- Consumes: Task 4 的渲染函数与 `data`。
- Produces: 纯函数 `renderDetail(node,state)`、`renderChecklist(data,state,opts)`、`filterNodes(data,opts)`、`safeGetState()`、`safeSetState(id,status)`、`exportChecklist(data,state)`；常量 `STATE_KEY='k8s-full-stack-map.status.v1'`；读者状态枚举 `未评估|未覆盖|部分|已覆盖|不适用`。

- [ ] **Step 1: 写失败的自查测试**

node 中执行：
- `renderDetail(node,state)` 含 7 个内容字段标签、"你的现状"和状态选项；`state[id]='部分'` 时回显"部分"。
- `renderChecklist` 含全部节点 `id` 与 5 个状态枚举；`opts.gapsOnly=true` 时只含状态为 `未评估/未覆盖/部分` 的节点。
- `filterNodes(data,{tier:'minimal'})` 不含 `tier:'full'` 节点；`filterNodes(data,{tier:'full'})` 含全部节点。
- 注入会抛异常的 `localStorage` stub，`safeGetState()` 返回空对象、`safeSetState` 不抛异常（内存兜底）。
- `exportChecklist` 返回含节点 `id` 与状态文本的纯文本。

- [ ] **Step 2: 运行确认 RED**

Run: `bash tests/test-full-stack-map.sh`
Expected: FAIL（函数未定义）

- [ ] **Step 3: 实现详情/自查/状态函数**

按设计 §5.4–5.6 实现；`safeGetState/safeSetState` 用 try/catch 包住 `localStorage`，失败时退化到模块内变量；状态按 node `id` 存储；`未评估` 显示为灰色空心 + 文字标签。

- [ ] **Step 4: 运行确认 GREEN**

Run: `bash tests/test-full-stack-map.sh`
Expected: 全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add docs/k3s-k8s-full-stack-map.html tests/test-full-stack-map.sh
git commit -m "feat: add node detail and self-check checklist"
```

### Task 6: DOM 装配与最终门禁

**Files:**
- Modify: `docs/k3s-k8s-full-stack-map.html`（`map-boot` 块）

**Interfaces:**
- Consumes: Task 5 的全部纯函数与常量。
- Produces: `map-boot` 在 DOM 加载后读取 `map-data`、调用渲染函数、绑定三视图切换 / L1-L2-L3 切换 / 域过滤 / 搜索 / 节点点击 / 状态勾选 / 只看缺口 / 导出 / 清空。

- [ ] **Step 1: 写失败的装配测试**

断言 `map-boot` 代码块文本：引用 `map-data`、三个渲染函数、`renderDetail`、`renderChecklist`、`STATE_KEY`、`safeGetState`、`safeSetState`；不得出现 `fetch(`、`XMLHttpRequest`、`http://`、`https://`；出现 `localStorage` 时必须在 `safeGetState/safeSetState` 调用链内（允许直接搜索 `try {` 兜底标志）。

- [ ] **Step 2: 运行确认 RED**

Run: `bash tests/test-full-stack-map.sh`
Expected: FAIL（boot 为空）

- [ ] **Step 3: 实现装配**

写 `map-boot`：解析 JSON；渲染默认视图；事件委托处理切换/过滤/点击/勾选；状态写入前调用 `safeSetState`；"清空"调用 `safeSetState` 逐项置为 `未评估`；导出用 `exportChecklist` 生成文本并复制到剪贴板（失败时提示手动复制）。

- [ ] **Step 4: 运行全部门禁**

Run: `bash tests/run-all.sh && bash scripts/privacy-check.sh && git diff --check`
Expected: `run-all` 全绿（含新测试）；privacy ✅；diff --check 干净。

- [ ] **Step 5: Commit**

```bash
git add docs/k3s-k8s-full-stack-map.html tests/test-full-stack-map.sh
git commit -m "feat: wire full-stack map UI and pass final gates"
```
