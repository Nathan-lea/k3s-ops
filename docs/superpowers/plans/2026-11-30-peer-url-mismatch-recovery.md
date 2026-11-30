# Peer URL mismatch 人工恢复 Runbook 与隔离演练 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付一份可照着执行的 peer URL mismatch 人工恢复 runbook，并用一次仓库外隔离沙箱演练（真实复现 S2 → 按 runbook 恢复 → 验收）产出脱敏证据，全程不改动教学集群控制面。

**Architecture:** 先写 runbook 作为演练依据；随后在仓库外临时目录复制最小文件集，用独立 VM 名 `k3s-peerurl-demo-server-1` 启动单 server k3s，仅在 k3s 配置层模拟源身份（node-name/IP/版本/token）。先在目标用裸 `cluster-reset` 复现 S2，再用显式引导参数从同一快照重做恢复。源集群只在 T0 窗口短启采集后立即停机；清理顺序固定为销毁目标 → 删临时目录 → 启动源。

**Tech Stack:** Vagrant + VirtualBox、Ansible、k3s v1.30.14+k3s2、embedded etcd、`k3s etcd-snapshot save`、`k3s server --cluster-reset`、Kyverno webhook 条件清理、脱敏 Markdown 证据。

**Spec:** `docs/superpowers/specs/2026-11-30-peer-url-mismatch-recovery-design.md`

**路径记号（入库文档只写记号，不写实际宿主机路径）：** `<REPO>` = 教学仓库根目录；`<TEMP>` = 仓库外演练目录（如 `<repo-external-temp>/k3s-peerurl-drill-YYYYMMDD/`，无 `.git`），由执行者选定后全程用该记号替换。`<SNAP>` = T0 快照全名（会变，从 `k3s etcd-snapshot save` 输出读取）。

## Global Constraints

- 源 VM：`k3s-demo-server-1`（192.168.56.10）与 `k3s-demo-agent-1`（192.168.56.20），演练开始时均为 `poweroff (virtualbox)`；除 T0 采集窗口外保持停机。
- 目标 VM 名固定 `k3s-peerurl-demo-server-1`，IP `192.168.56.10`，`cpus: 2` / `memory: 4096`，**无 `port_forwards`**，拓扑副本删掉 `addons:` 块。
- 目标 k3s `node-name` 在 `<TEMP>` 模板副本中硬编码为 `k3s-demo-server-1`；k3s 版本与源 `vagrant/nodes.yml` 逐字一致（当前 `v1.30.14+k3s2`），执行时以实读为准。
- 恢复命令唯一权威：`sudo k3s server --cluster-reset --cluster-reset-restore-path=<path>`；不得用 `k3s etcd-snapshot restore`；不得用 `k3s-ops.sh restore -p`（`allow_peer_url_mismatch=true`）绕过守卫。
- 引导参数来源：`/etc/rancher/k3s/config.yaml` 的 `node-ip` / `advertise-address`；token 从 `/var/lib/rancher/k3s/server/token` 读取。`/etc/systemd/system/k3s.service` 只有 `--config`；`k3s-restore.yml` 的 service-file awk 提取在本项目是空转——runbook 写明该差距，本计划不改代码。
- token 对齐取源 `/var/lib/rancher/k3s/server/token` 与 `/var/lib/rancher/k3s/server/node-token` 两个文件，只经 `<TEMP>` 流转，绝不入库。
- 所有 kubectl 显式指定 `KUBECONFIG`：源 `<REPO>/kubeconfig`；目标 `<TEMP>/kubeconfig.target`。**每次 `cluster-reset` 后都要重新拉取目标 kubeconfig**（CA 会被替换，旧 kubeconfig 报 `x509: certificate signed by unknown authority`）。
- Kyverno webhook 选择器 `webhook.kyverno.io/managed-by=kyverno`；删除动作**只在目标**、且仅在拦写时执行；源侧 webhook 全程不改。
- 演练标识：源/目标短生命周期 namespace 固定 `peerurl-drill`，marker ConfigMap 固定 `baseline` 与 `after-snapshot`。
- 清理顺序固定：销毁目标 → 删 `<TEMP>` → 确认 VM/IP 释放 → 启动源 → 删除源侧 `peerurl-drill`。任何一步失败优先保证源可恢复。
- 证据落 `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`；非确定值（快照名、时间戳、epoch、耗时）统一标注“会变”。token、kubeconfig、原始日志、快照、db 现场只留 `<TEMP>`，随目录删除。
- `docs/tutorial-review-backlog.md` 由 `.git/info/exclude` 排除，只做本地更新、不提交；升级整体保持 NO-GO。
- 提交用 conventional commits；**不 push，除非用户显式要求**。`bash scripts/privacy-check.sh` 必须通过后方可提交。

## Review Focus

- **负例不复现**（裸 `cluster-reset` 仍 Ready，则无 S2 可恢复）：Task 5 第 2 步检查 `/readyz` 与日志；若 `ok`，按 STOP 记录并清理，不强行制造失败。
- **引导参数来源写错**（照抄 service 文件会得到空值）：Task 1 runbook 指向 `config.yaml` + `server/token`；Task 5 第 5 步恢复命令显式带 `--node-ip/--advertise-address/--token`，不臆造 `flannel-iface`。
- **恢复后 Kyverno webhook 拦写**（快照把 `failurePolicy=Fail` webhook 带进目标）：Task 5 第 4 步先尝试读 marker，拦写才按标签删除目标 webhook；删除前后均记录，源侧绝不执行。
- **cluster-reset 替换 CA 后目标 kubeconfig 失效**：Task 4 第 2 步与 Task 5 第 2/5 步均在每次 reset 后重拉 `<TEMP>/kubeconfig.target`；第 5 步验收以新 kubeconfig 的 `/readyz` 为准。
- **误操作教学集群 / 清理顺序颠倒**：Task 2 第 1–2 步与 Task 3 第 7 步断言源停机、目标 VM 唯一；Task 6 第 2–5 步按固定顺序清理并以 `TARGET_GONE`、`TEMP_GONE`、源两节点 Ready 收口。

---

## File Structure

| 文件 | 责任 | 位置 |
|---|---|---|
| `docs/k3s-peer-url-mismatch-recovery-runbook.md` | S1/S2 决策树、S2 恢复步骤、STOP/禁止项、引导参数正确来源 | 教学仓库（Task 1 创建，Task 6 可按演练回改） |
| `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md` | 脱敏演练证据、AC0–AC11 表、范围边界 | 教学仓库（Task 6 创建） |
| `docs/k3s-cross-minor-1.30-1.31-runbook.md` | §0 证据表 + §7C/§8 加交叉链接 | 教学仓库（Task 6） |
| `docs/tutorial-review-backlog.md` | 仅本地：第 34 行勾掉 peer-URL 子项，NO-GO 保留 | 教学仓库本地（不提交） |
| `<TEMP>/Vagrantfile`、`<TEMP>/vagrant/`、`<TEMP>/ansible/` | 目标 VM 生命周期与 provision（从 `<REPO>` 复制，仅改副本拓扑与 node-name） | 临时目录 |
| `<TEMP>/server.token`、`node-token`、`<SNAP>`、`checksums.txt`、`s2-negative.log`、`evidence-draft.md`、`kubeconfig.target` | 采集与证据草稿，全部随 `<TEMP>` 删除 | 临时目录 |

> `ansible.cfg` 实际位于 `<REPO>/ansible/ansible.cfg`（根目录没有），复制时带上整个 `ansible/`。

---

### Task 1: 编写人工恢复 runbook（演练前的可审查依据）

**Files:**
- Create: `docs/k3s-peer-url-mismatch-recovery-runbook.md`

**Interfaces:**
- Consumes: 设计文档 §3–§4、`docs/k3s-upgrade-r2-rollback-boundary-evidence.md`、`docs/backup/isolated-etcd-restore-drill.md`
- Produces: 演练要照着执行的 runbook；Task 5 按其步骤操作，Task 6 按演练结果回改

- [ ] **Step 1: 写 runbook 正文**

文件包含且只包含这些小节（标题逐字使用）：`## 适用范围与证据来源`、`## S1 / S2 判定`、`## S2 恢复步骤`、`## 验收`、`## STOP 与禁止项`、`## 边界`。正文必须写清：

- S1 = 快照 db 里的 peer URL 与 `restore_node_ip` 不符 → preflight fail-fast → 停自动化，仅在隔离 lab 确认身份/IP 可对齐才重跑，否则走应用层备份重建；**不改快照 db**。
- S2 = 快照正确但 `cluster-reset` 缺引导参数 → 日志 `Found ... expect ...` / `this server is a not a member of the etcd cluster` → 按 S2 恢复步骤处理。
- S2 步骤顺序：① 读 `/etc/rancher/k3s/config.yaml` 的 `node-ip`/`advertise-address` 与 `/var/lib/rancher/k3s/server/token`（不入库）；② 停 k3s、保留失败 db 现场；③ 用原快照重跑 `--cluster-reset` 并显式带 `--node-ip`、`--advertise-address`、`--token`（无 `flannel-iface` 配置则不臆造）；④ 重拉 kubeconfig、等 `/readyz`、条件清理目标 Kyverno webhook、验收 marker 与 peer URL；⑤ 任一失败 STOP。
- 明确写出 `k3s.service` 只有 `--config`、`k3s-restore.yml` 的 service awk 提取在本项目空转；`-p` 不是修复手段；不回滚 PV（引用 `docs/backup/isolated-etcd-restore-drill.md`）；多 server/HA 未覆盖。

- [ ] **Step 2: 核验 runbook 结构**

Run:
```bash
cd <REPO>
for h in '适用范围与证据来源' 'S1 / S2 判定' 'S2 恢复步骤' '验收' 'STOP 与禁止项' '边界'; do
  grep -q "^## $h$" docs/k3s-peer-url-mismatch-recovery-runbook.md || echo "MISSING: $h"
done
grep -n 'allow_peer_url_mismatch\|-p' docs/k3s-peer-url-mismatch-recovery-runbook.md
```
Expected: 无 `MISSING:`；`-p` 只出现在禁止项语境。若演练后发现步骤需修正，在 Task 6 回改并再次跑本步。

- [ ] **Step 3: 提交 runbook**

```bash
git add docs/k3s-peer-url-mismatch-recovery-runbook.md
git commit -m "docs: add peer URL mismatch recovery runbook"
```
Expected: 提交成功；演练尚未开始。

---

### Task 2: 隔离前置与临时目录搭建

**Files:**
- Create: `<TEMP>/`（仓库外，无 `.git`）
- Modify（仅在副本内）: `<TEMP>/vagrant/nodes.yml`、`<TEMP>/ansible/roles/k3s-server/templates/config.yaml.j2`
- Repo files touched: 无（仅写 `<TEMP>/repo-baseline.txt`）

**Interfaces:**
- Consumes: Task 1 的 runbook（作为恢复动作依据）
- Produces: `<TEMP>`、目标拓扑与硬编码 node-name 模板、`<TEMP>/preflight.log`

- [ ] **Step 1: 断言源 VM 停机与宿主机余量**

Run（在 `<REPO>`）:
```bash
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
free -h | head -2
df -h / | tail -1
```
Expected: 两台均 `poweroff (virtualbox)`；可用内存足以再起一台 4GB VM（源停机状态）；`/` 余量 ≥ 10G。否则 STOP。

- [ ] **Step 2: 断言 VirtualBox 无目标 VM 残留**

Run: `VBoxManage list vms | grep -i 'k3s-peerurl-demo' || echo "NO_TARGET_VM"`
Expected: `NO_TARGET_VM`；否则 STOP 并人工确认归属。

- [ ] **Step 3: 创建仓库外临时目录并复制最小文件集**

```bash
# <TEMP> 由执行者选定，必须不在 <REPO> 内
mkdir -p <TEMP>
cp <REPO>/Vagrantfile <TEMP>/Vagrantfile
cp -a <REPO>/vagrant <TEMP>/vagrant
cp -a <REPO>/ansible <TEMP>/ansible
test ! -e <TEMP>/.git && echo "NO_GIT_METADATA"
test -f <TEMP>/ansible/ansible.cfg && echo "ANSIBLE_CFG_OK"
```
Expected: `NO_GIT_METADATA`、`ANSIBLE_CFG_OK`。

- [ ] **Step 4: 改写目标拓扑**

在 `<TEMP>/vagrant/nodes.yml` 写入（网络段、`k3s_version`、`k3s_config` 从源逐字复制）：
```yaml
cluster_name: k3s-peerurl-demo
k3s_version: v1.30.14+k3s2
# network 段从源 nodes.yml 原样复制
nodes:
  - name: server-1
    role: server
    ip: 192.168.56.10
    cpus: 2
    memory: 4096
    # 不写 port_forwards
# 删掉整个 addons: 块
```
Expected: `grep -q addons <TEMP>/vagrant/nodes.yml` 为空；`grep -q port_forwards ...` 为空。

- [ ] **Step 5: 固化目标 k3s 身份**

把 `<TEMP>/ansible/roles/k3s-server/templates/config.yaml.j2` 第 2 行改为：
```jinja2
node-name: k3s-demo-server-1
```
其余行不动（`node-ip`/`advertise-address` 仍取 `node_ip` = 192.168.56.10）。

- [ ] **Step 6: 记录仓库基线并收口**

Run（在 `<REPO>`）:
```bash
git status --short > <TEMP>/repo-baseline.txt
grep -q 'port_forwards\|addons:' <TEMP>/vagrant/nodes.yml && echo "UNEXPECTED_TOPOLOGY" || echo "TARGET_TOPOLOGY_OK"
```
Expected: `TARGET_TOPOLOGY_OK`；`repo-baseline.txt` 预期为空（设计文档与 runbook 已提交，backlog 被 exclude）。

- [ ] **Step 7: 本任务不提交**

`<TEMP>` 在仓库外，无 Git 操作。

---

### Task 3: 源集群 T0 采集、T1 变更与停机

**Files（均在 `<TEMP>`）:** `source-objects-before.txt`、`source-additions.txt`、`t0-values.txt`、`<SNAP>`、`server.token`、`node-token`、`checksums.txt`
**Repo files touched:** 无（只读 `<REPO>/kubeconfig`）

**Interfaces:**
- Consumes: Task 2 的目标身份、源 `vagrant/nodes.yml` 的 `k3s_version`
- Produces: T0 快照、两份 token、T0/T1 marker 值、`cm/after-snapshot` 已注入源；采完源两台 poweroff

- [ ] **Step 1: 短启源两台 VM 并等 Kyverno endpoints 就绪**

```bash
cd <REPO>
vagrant up k3s-demo-server-1 k3s-demo-agent-1
export KUBECONFIG=<REPO>/kubeconfig
kubectl get nodes -o wide
kubectl -n kyverno get endpoints kyverno-svc -o jsonpath='{.subsets[*].addresses[*].ip}{"\n"}'
```
Expected: 两节点 Ready，版本 `v1.30.14+k3s2`；endpoints 输出非空。若 endpoints 为空，等待至非空后再写 marker；期间**不对源做任何 webhook 删除/控制器缩容**。

- [ ] **Step 2: 记录源对象基线并创建短生命周期对象**

```bash
kubectl get all,configmap -A -o name | sort > <TEMP>/source-objects-before.txt
kubectl create ns peerurl-drill
kubectl -n peerurl-drill create cm baseline --from-literal=phase="T0-old-$(date -Iseconds)"
kubectl -n peerurl-drill get cm baseline -o jsonpath='{.data.phase}{"\n"}' | tee <TEMP>/t0-values.txt
```
Expected: ConfigMap 创建成功，T0 值（会变）写入 `t0-values.txt`。若被 webhook 拒绝，等 endpoints 就绪后重试；仍失败则 STOP。

- [ ] **Step 3: 证明源零越界写入**

```bash
kubectl get all,configmap -A -o name | grep -v 'peerurl-drill' | sort > <TEMP>/source-additions.txt
diff <TEMP>/source-objects-before.txt <TEMP>/source-additions.txt && echo "ONLY_PEERURL_DRILL_ADDED"
```
Expected: `ONLY_PEERURL_DRILL_ADDED`。

- [ ] **Step 4: 保存 T0 快照、sha256 与 token（全部落到 `<TEMP>`）**

```bash
vagrant ssh k3s-demo-server-1 -- sudo k3s etcd-snapshot save --name peerurl-drill-t0
# 从输出末行记下快照全名，记为 <SNAP>（会变）
vagrant ssh k3s-demo-server-1 -- "sudo cat /var/lib/rancher/k3s/server/db/snapshots/<SNAP>" > <TEMP>/<SNAP>
vagrant ssh k3s-demo-server-1 -- sudo cat /var/lib/rancher/k3s/server/token > <TEMP>/server.token
vagrant ssh k3s-demo-server-1 -- sudo cat /var/lib/rancher/k3s/server/node-token > <TEMP>/node-token
sha256sum <TEMP>/<SNAP> > <TEMP>/checksums.txt
test -s <TEMP>/<SNAP> && test -s <TEMP>/server.token && echo "T0_CAPTURE_OK"
```
Expected: `T0_CAPTURE_OK`；快照是拷贝，未挂载源磁盘。

- [ ] **Step 5: 快照后变更源对象并立即停机**

```bash
kubectl -n peerurl-drill create cm after-snapshot --from-literal=phase="T1-new-$(date -Iseconds)"
kubectl -n peerurl-drill get cm after-snapshot -o jsonpath='{.data.phase}{"\n"}' | tee -a <TEMP>/t0-values.txt
cd <REPO> && vagrant halt k3s-demo-server-1 k3s-demo-agent-1
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
```
Expected: `after-snapshot` 存在；两台均 `poweroff (virtualbox)`。此后到 Task 6 前不得再启动源。

- [ ] **Step 6: 本任务不提交**

---

### Task 4: 目标 provision、身份/token 对齐与 preflight

**Files:** `<TEMP>/kubeconfig.target`、`<TEMP>/preflight.log`
**Repo files touched:** 无

**Interfaces:**
- Consumes: Task 2 的拓扑/模板、Task 3 的 `<SNAP>` 与两份 token
- Produces: 已对齐身份与 token 的目标 VM、`<TEMP>/kubeconfig.target`、preflight 通过记录

- [ ] **Step 1: 启动目标 VM 并等待 k3s 就绪**

```bash
cd <TEMP>
vagrant up k3s-peerurl-demo-server-1
vagrant ssh k3s-peerurl-demo-server-1 -- sudo systemctl is-active k3s
```
Expected: `active`；provision 只用 `<TEMP>` 内副本，不触碰 `<REPO>`。

- [ ] **Step 2: 拉取目标 kubeconfig（macOS 安全的 sed 替代）**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- sudo cat /etc/rancher/k3s/k3s.yaml > <TEMP>/kubeconfig.target
tmp_kc="$(mktemp <TEMP>/kubeconfig.target.tmp.XXXXXX)"
sed 's/127\.0\.0\.1/192.168.56.10/g' <TEMP>/kubeconfig.target > "$tmp_kc"
mv "$tmp_kc" <TEMP>/kubeconfig.target
grep -q '^apiVersion:' <TEMP>/kubeconfig.target && echo "TARGET_KUBECONFIG_OK"
```
Expected: `TARGET_KUBECONFIG_OK`；所有目标 kubectl 显式 `KUBECONFIG=<TEMP>/kubeconfig.target`。

- [ ] **Step 3: 断言 VM 名与 k3s 身份分离**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- hostname
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get nodes -o wide
```
Expected: hostname 为 `k3s-peerurl-demo-server-1`；node name 为 `k3s-demo-server-1`、INTERNAL-IP 为 `192.168.56.10`。任一不符 → STOP。

- [ ] **Step 4: 对齐两个 token 文件与版本**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- sudo tee /var/lib/rancher/k3s/server/token >/dev/null < <TEMP>/server.token
vagrant ssh k3s-peerurl-demo-server-1 -- sudo tee /var/lib/rancher/k3s/server/node-token >/dev/null < <TEMP>/node-token
vagrant ssh k3s-peerurl-demo-server-1 -- sudo chmod 0600 /var/lib/rancher/k3s/server/token /var/lib/rancher/k3s/server/node-token
TOKEN_LOCAL="$(sha256sum <TEMP>/server.token | cut -d' ' -f1)"
TOKEN_REMOTE="$(vagrant ssh k3s-peerurl-demo-server-1 -- sudo sha256sum /var/lib/rancher/k3s/server/token | cut -d' ' -f1)"
test "$TOKEN_LOCAL" = "$TOKEN_REMOTE" && echo "TOKEN_ALIGNED"
vagrant ssh k3s-peerurl-demo-server-1 -- sudo k3s --version
```
Expected: `TOKEN_ALIGNED`；版本与源一致。明文 token 不出现在任何入库文档。

- [ ] **Step 5: 在目标放入快照并做 preflight（不符即 STOP）**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- sudo mkdir -p /var/lib/rancher/k3s/server/db/snapshots
vagrant ssh k3s-peerurl-demo-server-1 -- "sudo tee /var/lib/rancher/k3s/server/db/snapshots/<SNAP> >/dev/null" < <TEMP>/<SNAP>
# 在本地快照副本上做 peer URL 检查，避免 vagrant ssh 参数拼接导致 strings 读空 stdin
grep -aoE 'https://[0-9.]+:2380' <TEMP>/<SNAP> | sort -u | tee -a <TEMP>/preflight.log
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get --raw=/readyz
```
Expected: peer URL 输出**仅** `https://192.168.56.10:2380`；`/readyz` → `ok`。出现其它 IP（如 `10.0.2.15`）立即 STOP，记入 `<TEMP>/evidence-draft.md` 后走 Task 6 清理，不执行 cluster-reset。

- [ ] **Step 6: 在目标预置 `after-snapshot`（用于证明 restore 会删掉它）**

```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl create ns peerurl-drill
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n peerurl-drill create cm after-snapshot --from-literal=phase="TARGET-FRESH"
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n peerurl-drill get cm after-snapshot -o jsonpath='{.data.phase}{"\n"}'
```
Expected: 输出 `TARGET-FRESH`。目标 fresh 集群此时没有 Kyverno，写入应成功。

- [ ] **Step 7: 本任务不提交**

---

### Task 5: 复现 S2 → 按 runbook 恢复 → 验收

**Files:** `<TEMP>/s2-negative.log`、`<TEMP>/evidence-draft.md`、刷新后的 `<TEMP>/kubeconfig.target`
**Repo files touched:** 无（runbook 如需回改留到 Task 6）

**Interfaces:**
- Consumes: Task 1 的 S2 步骤、Task 4 的目标与快照
- Produces: S2 复现证据、恢复后的目标、AC3–AC6/AC11 的真实结果

- [ ] **Step 1: 停目标 k3s 并备份 db（保留失败前现场）**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- sudo systemctl stop k3s
vagrant ssh k3s-peerurl-demo-server-1 -- sudo sh -c \
  "test -d /var/lib/rancher/k3s/server/db/etcd && mv /var/lib/rancher/k3s/server/db/etcd /var/lib/rancher/k3s/server/db/etcd.bak.pre-negative-\$(date +%s) || true"
```
Expected: 命令退出码 0；原 db 目录已改名（若原本不存在则跳过）。

- [ ] **Step 2: 裸 `cluster-reset` 复现 S2，并记录失败证据**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- sudo k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<SNAP>
vagrant ssh k3s-peerurl-demo-server-1 -- sudo systemctl start k3s
sleep 60
vagrant ssh k3s-peerurl-demo-server-1 -- sudo journalctl -u k3s --no-pager -n 300 > <TEMP>/s2-negative.log
grep -E 'not a member of the etcd cluster|Found .*expect:|peer URL' <TEMP>/s2-negative.log || true
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get --raw=/readyz || echo "READYZ_FAILED"
```
Expected: `cluster-reset` 本身退出 0；日志出现 `Found ... expect ...` / `not a member of the etcd cluster` 类 mismatch；`/readyz` 非 `ok`（`READYZ_FAILED`）。**若 `/readyz` 仍为 `ok`，按设计 §6 STOP：把现象写进草稿并直接进入 Task 6 清理，不强行制造失败。** 源集群全程未操作。

- [ ] **Step 3: 重拉目标 kubeconfig 并保留失败 db 现场**

```bash
vagrant ssh k3s-peerurl-demo-server-1 -- sudo systemctl stop k3s
vagrant ssh k3s-peerurl-demo-server-1 -- sudo cat /etc/rancher/k3s/k3s.yaml > <TEMP>/kubeconfig.target
tmp_kc="$(mktemp <TEMP>/kubeconfig.target.tmp.XXXXXX)"
sed 's/127\.0\.0\.1/192.168.56.10/g' <TEMP>/kubeconfig.target > "$tmp_kc"
mv "$tmp_kc" <TEMP>/kubeconfig.target
vagrant ssh k3s-peerurl-demo-server-1 -- sudo sh -c \
  "mv /var/lib/rancher/k3s/server/db/etcd /var/lib/rancher/k3s/server/db/etcd.bak.peerurl-failed-\$(date +%s)"
```
Expected: kubeconfig 刷新成功；失败 db 已改名保存，未覆盖。

- [ ] **Step 4: 按 runbook 用显式引导参数从同一快照重做恢复**

```bash
RTO_START=$(date +%s)
vagrant ssh k3s-peerurl-demo-server-1 -- sudo sh -c \
  'TOKEN=$(cat /var/lib/rancher/k3s/server/token); k3s server --cluster-reset --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<SNAP> --node-ip=192.168.56.10 --advertise-address=192.168.56.10 --token="$TOKEN"'
vagrant ssh k3s-peerurl-demo-server-1 -- sudo systemctl start k3s
vagrant ssh k3s-peerurl-demo-server-1 -- sudo cat /etc/rancher/k3s/k3s.yaml > <TEMP>/kubeconfig.target
tmp_kc="$(mktemp <TEMP>/kubeconfig.target.tmp.XXXXXX)"
sed 's/127\.0\.0\.1/192.168.56.10/g' <TEMP>/kubeconfig.target > "$tmp_kc"
mv "$tmp_kc" <TEMP>/kubeconfig.target
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get --raw=/readyz
```
Expected: `cluster-reset` 退出 0；**新** kubeconfig 下 `/readyz` → `ok`。出现 `x509` 或 503 时先确认 kubeconfig 已重拉；仍失败则 STOP。不传 `-p`，不臆造 `--flannel-iface`。

- [ ] **Step 5: 条件清理目标 Kyverno webhook（拦写才执行，仅目标）**

```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n peerurl-drill get cm baseline || echo "WRITE_BLOCKED_OR_MISSING"
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno
```
若上一步报 `failed calling webhook ...` / `no endpoints available`，执行：
```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl delete \
  validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno
```
Expected: 是否实际执行删除、`deleted` 数量记入 `<TEMP>/evidence-draft.md`；未拦写则不删。源侧绝不执行该命令。

- [ ] **Step 6: 验收 AC3–AC6 与 peer URL**

```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get nodes -o wide
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n kube-system get deploy coredns
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n peerurl-drill get cm baseline -o jsonpath='{.data.phase}{"\n"}'
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n peerurl-drill get cm after-snapshot 2>&1 || echo "AFTER_SNAPSHOT_GONE"
vagrant ssh k3s-peerurl-demo-server-1 -- sudo sh -c \
  "grep -aoE 'https://[0-9.]+:2380' /var/lib/rancher/k3s/server/db/etcd/member/snap/db | sort -u"
printf 'RTO_SECONDS=%s\n' "$(( $(date +%s) - RTO_START ))" | tee -a <TEMP>/evidence-draft.md
```
Expected: server 节点 Ready（源 agent-1 NotReady 属预期）；CoreDNS Available；`baseline` 回到 T0 值（会变）；`AFTER_SNAPSHOT_GONE`；db 中 peer URL 仅 `https://192.168.56.10:2380`。RTO（会变）含排障时间，不作为生产基准。

- [ ] **Step 7: 形成脱敏证据草稿**

把 Task 2–5 的关键命令与真实输出整理到 `<TEMP>/evidence-draft.md`：T0/T1 值、快照名、epoch、RTO 都标“会变”；S2 日志只留 `Found ... expect ...` 片段；**不写 token、kubeconfig 内容、宿主机绝对路径**。把 AC0–AC6、AC11 的 PASS/FAIL 逐项写入。

- [ ] **Step 8: 本任务不提交**

---

### Task 6: 清理、证据入库、交叉链接、门禁与提交

**Files:**
- Create: `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`
- Modify: `docs/k3s-cross-minor-1.30-1.31-runbook.md`（§0 表 + §7C + §8）、本地 `docs/tutorial-review-backlog.md` 第 34 行、`docs/k3s-peer-url-mismatch-recovery-runbook.md`（仅当演练发现步骤需修正）
- Delete: `<TEMP>`
- Repo files touched: 上述文件；无其它

**Interfaces:**
- Consumes: Task 5 的 `<TEMP>/evidence-draft.md`、Task 2 的 `repo-baseline.txt`
- Produces: 恢复原状的源集群、已清理宿主机、已提交（未 push）的证据链

- [ ] **Step 1: 把草稿落成仓库证据文档（此时不提交）**

将 `<TEMP>/evidence-draft.md` 整理为 `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`，包含：实测环境与隔离拓扑；一次真实样例值（会变）；S2 失败片段；按 runbook 恢复的命令与 `/readyz`/peer URL/对象输出；AC0–AC11 表；结论（S2 根因是引导参数漂移、`-p` 不是修复、目标 Kyverno 条件逃生、PV 边界引用已有证据）；未覆盖范围（S1 未演练、多 server/quorum、无实际升级窗口、RTO 非生产基准）。若 Task 1 的 runbook 有步骤偏差，现在回改并重跑 Task 1 第 2 步。

- [ ] **Step 2: 销毁目标 VM 并核验**

```bash
cd <TEMP>
vagrant destroy -f k3s-peerurl-demo-server-1
VBoxManage list vms | grep -i 'k3s-peerurl-demo' || echo "TARGET_GONE"
```
Expected: `TARGET_GONE`。

- [ ] **Step 3: 删除临时目录并核验**

```bash
rm -rf <TEMP>
test ! -e <TEMP> && echo "TEMP_GONE"
```
Expected: `TEMP_GONE`；快照、token、db 现场、目标 kubeconfig、原始日志全部随之删除。

- [ ] **Step 4: 确认 IP 释放后启动教学集群**

```bash
VBoxManage list vms | grep -i 'k3s-peerurl-demo' || echo "IP_FREE"
cd <REPO>
vagrant up k3s-demo-server-1 k3s-demo-agent-1
export KUBECONFIG=<REPO>/kubeconfig
kubectl get nodes -o wide
```
Expected: `IP_FREE`；两节点 Ready。

- [ ] **Step 5: 删除源侧演练 namespace 并核对零残留**

```bash
kubectl -n peerurl-drill get cm after-snapshot -o jsonpath='{.data.phase}{"\n"}' || true
kubectl delete ns peerurl-drill --ignore-not-found
kubectl get ns | grep peerurl-drill || echo "PEERURL_NS_GONE"
git status --short
```
Expected: 删除前 `after-snapshot` 仍是 T1 值（证明源从未被 restore）；`PEERURL_NS_GONE`；`git status` 相对 `repo-baseline.txt` 只多出本任务的文档改动，无快照/token/kubeconfig 等敏感新增。若删除被源侧 Kyverno `no endpoints available` 拦住，只等待 `kyverno-svc` endpoints 就绪后重试，**不对源删除 webhook 或缩容控制器**。

- [ ] **Step 6: 加交叉链接并本地更新 backlog**

- `docs/k3s-cross-minor-1.30-1.31-runbook.md` §0 表新增两行：`docs/k3s-peer-url-mismatch-recovery-runbook.md`（S1/S2 判定与 S2 恢复步骤）、`docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`（隔离演练证据）。
- §7 C 的“仅在隔离环境演练过的单节点人工 runbook 下操作”后补链接到新 runbook 与证据。
- §8 的 `-p` 禁止项补一句：禁止项与 S2 恢复步骤见新 runbook。
- `docs/tutorial-review-backlog.md` 第 34 行：把“peer URL mismatch 人工恢复 runbook+演练”从 NO-GO 列表移到已完成部分，注明 2026-11-30 和证据路径；**其余 NO-GO 项原文不动，条目仍为 `[~]`**。该文件不提交。

- [ ] **Step 7: 质量门禁**

```bash
cd <REPO>
bash scripts/privacy-check.sh
bash tests/run-all.sh
```
Expected: 隐私检查 `✅ 未发现隐私泄漏风险`；测试全通过。任一失败先修复再提交，不跳过钩子。

- [ ] **Step 8: 提交（不 push）**

```bash
git add docs/k3s-peer-url-mismatch-recovery-runbook.md \
        docs/k3s-peer-url-mismatch-recovery-drill-evidence.md \
        docs/k3s-cross-minor-1.30-1.31-runbook.md
git commit -m "docs: add peer URL recovery runbook and drill evidence"
git status --short
```
Expected: 提交成功；`git status` 只剩被 exclude 的本地 backlog（预期一行 `?? docs/tutorial-review-backlog.md` 或为空）。**不 push，除非用户显式要求。**

---

## Self-Review

- **Spec coverage:** §1/§2 → Task 1/5/6；§3 约束 → Global Constraints + Task 2/4；§4.1 交付物 → Task 1/6；§4.2 runbook 骨架 → Task 1；§4.3 拓扑与身份 → Task 2/4；§4.4 演练流程 → Task 3/4/5；§4.5 证据与清理 → Task 5/6；§4.6 不改源控制面 → Global Constraints + Task 3/6；§4.9 隔离不变量 → Task 2/3/4/5/6；§5 AC0–AC11 → Task 2(AC0)、Task 3(AC1)、Task 4(AC2)、Task 5(AC3–AC6/AC11)、Task 6(AC7–AC10)、Task 6 Step 7(AC9)。无遗漏。
- **Step scan:** 每步都是单一动作 + 可判定输出；STOP 条件（快照 peer URL 不符、目标名不符、负例不复现、Kyverno 源侧拦写、readyz/x509 失败）均写明具体处置，没有“视情况处理”。
- **Type consistency:** `<TEMP>`、`<SNAP>`、`peerurl-drill`、`baseline`、`after-snapshot`、`TARGET-FRESH`、`RTO_START` 全程同名；两个 token 文件名与源路径一一对应。
- **Review Focus:** 五项风险分别由 Task 5 第 2 步、Task 1 第 1 步 + Task 5 第 4 步、Task 5 第 5 步、Task 4 第 2 步 + Task 5 第 2/4 步、Task 2 第 1–2 步 + Task 6 第 2–5 步覆盖。
- **Proportion:** 计划以可执行的 shell 命令与判定条件为主（演练本身即交付物），未把证据文档全文写入计划。
