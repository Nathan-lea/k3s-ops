# 隔离沙箱 etcd + PV 全量恢复演练 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在教学集群停机的前提下，用一台隔离的目标 VM 真实完成「etcd 快照恢复 + PV 数据恢复」闭环，实证 etcd 快照不含 PV 文件内容，并产出可追溯的脱敏证据。

**Architecture:** 在仓库外独立临时目录复制最小运行集，用不同的 Vagrant/VirtualBox 名（`k3s-dr-demo-server-1`）起单节点 k3s；只在 k3s 配置层把 node-name/IP/token/版本模拟成源身份以满足快照 peer URL 约束。源集群仅短启采集 T0/T1，采完即停；目标上执行 `--cluster-reset` 恢复并逐项验收，最后先销毁目标再启动源。

**Tech Stack:** Vagrant + VirtualBox、Ansible、k3s v1.30.14+k3s2（以源 `vagrant/nodes.yml` 为准）、嵌入式 etcd、`k3s etcd-snapshot save`、`k3s server --cluster-reset`、local-path PV、Kyverno webhook 清理。

**Spec:** `docs/superpowers/specs/2026-11-29-isolated-etcd-restore-drill-design.md`

**路径记号（不在入库文档中写实际宿主机路径）：** `<REPO>` = 教学仓库根目录；`<TEMP>` = 仓库外、无 `.git` 的演练临时目录（如 `<repo-external-temp>/k3s-dr-drill-YYYYMMDD/`）。

## Global Constraints

- 源 VM：`k3s-demo-server-1`（192.168.56.10）与 `k3s-demo-agent-1`（192.168.56.20），演练开始时均为 poweroff；除 T0 采集窗口外保持 poweroff。
- 目标 VM 名固定 `k3s-dr-demo-server-1`（与教学 VM 绝不重名），IP `192.168.56.10`，`cpus: 2` / `memory: 2048`，**无 `port_forwards`**。
- `<TEMP>` 必须位于 `<REPO>` 之外且不含 `.git`；不共享 `.vagrant`、kubeconfig、`nodes.yml`、`ansible/`。
- k3s 版本必须与源 `vagrant/nodes.yml` 的 `k3s_version` 逐字一致（提交时为 `v1.30.14+k3s2`），执行时以读到的值为准。
- 目标 k3s `node-name` 固定为源实际节点名（提交时预期 `k3s-demo-server-1`），由 `<TEMP>/ansible/roles/k3s-server/templates/config.yaml.j2` 第 2 行硬编码实现；Task 2 必须核实该值，不符则中止演练。
- 恢复命令唯一权威：`sudo k3s server --cluster-reset --cluster-reset-restore-path=<snapshot-path>`；不得用 `k3s etcd-snapshot restore`。
- token 对齐取源 `/var/lib/rancher/k3s/server/token` 与 `/var/lib/rancher/k3s/server/node-token` 两个文件，只经 `<TEMP>` 流转，绝不入库。
- Kyverno webhook 选择器：`webhook.kyverno.io/managed-by=kyverno`；删除动作**只在目标**执行。
- local-path PV 路径形如 `/var/lib/rancher/k3s/storage/pvc-<uid>_<ns>_<pvc>`；每次都从 `kubectl get pv ... -o jsonpath='{.spec.local.path}'` 实读，不硬编码。
- 所有 kubectl 显式指定 `KUBECONFIG`：源用 `<REPO>/kubeconfig`，目标用 `<TEMP>/kubeconfig.target`；绝不混用。
- 清理顺序固定：销毁目标 → 删 `<TEMP>` → 确认 VM/IP 释放 → 才启动源。任何步骤失败，优先保证源可恢复。
- 证据：`docs/backup/isolated-etcd-restore-drill.md`；第 48 章仅加交叉链接。非确定性值（时间戳/Pod 名/snapshot 名/UID/RTO）统一标注“会变”。
- 提交用 conventional commits；**不 push，除非用户显式要求**。`docs/tutorial-review-backlog.md` 保持本地状态，不提交。
- `bash scripts/privacy-check.sh` 必须通过后方可提交。

## Review Focus

- **快照 peer URL 与源身份漂移**（node-name/IP/版本任一不符 → 恢复后启动循环）：Task 4 第 1 步的 `strings <snapshot> | grep -Eo 'https://[0-9.]+:2380'` preflight 断言，期望恰为 `https://192.168.56.10:2380`，不符即 STOP。
- **local-path PV 的 nodeAffinity 指向源 agent-1，单节点目标无此节点 → Pod 挂不上卷**：Task 2 第 3 步用 `nodeSelector` 把演练 Pod 钉在 `k3s-demo-server-1`，Task 5 第 2 步用 Pod exec 验证卷可读。
- **恢复后 Kyverno `failurePolicy=Fail` webhook 在目标无控制器自愈 → 写入被拦**：Task 4 第 3 步显式删除目标 webhook，Task 5 第 2 步验证节点/CoreDNS Ready 与 Pod exec 成功。
- **误操作教学 VM**（VM 名撞名、kubeconfig 混用）：Task 1 第 5 步与 Task 3 第 3 步分别断言 VM 名唯一、`vagrant ssh` 目标 hostname ≠ k3s node name；所有 kubectl 带显式 `KUBECONFIG`。
- **token 未对齐导致恢复后 Secret 无法解密**：Task 3 第 4 步对齐两个 token 文件并写 `config.yaml` 的 `token:`，Task 5 第 2 步以 CoreDNS Ready + 演练 Pod 可读作为间接验收。

---

## File Structure

| 文件 | 责任 | 所在位置 |
|---|---|---|
| `<TEMP>/Vagrantfile`、`<TEMP>/vagrant/Vagrantfile` | 目标 VM 生命周期（复制自 `<REPO>`，不改逻辑） | 临时目录 |
| `<TEMP>/vagrant/nodes.yml` | 目标拓扑：不同 VM 名、单 server、2GB、无端口转发 | 临时目录 |
| `<TEMP>/ansible/roles/k3s-server/templates/config.yaml.j2` | 把 `node-name` 硬编码为源节点名 | 临时目录 |
| `<TEMP>/ansible/`（playbooks/roles/group_vars/files/ansible.cfg） | 目标 provision 与 restore playbook 依赖 | 临时目录 |
| `<TEMP>/t0-values.txt`、`pv-meta.txt`、`pv-t0.tar`、`pv-t1.tar`、`<snapshot>`、`server.token`、`node-token`、`kubeconfig.target`、`evidence-draft.md` | 采集产物与证据草稿（全部随 `<TEMP>` 删除） | 临时目录 |
| `docs/backup/isolated-etcd-restore-drill.md` | 入库的脱敏证据与结论 | 教学仓库 |
| `docs/k8s-tutorial/48-备份恢复演练.md` | 增加指向证据文档的交叉链接 | 教学仓库 |

> 注意：本项目的 `ansible.cfg` 实际位于 `ansible/ansible.cfg`（根目录没有），复制时要带上。

---

### Task 1: 隔离前置与临时目录搭建

**Files:**
- Create: `<TEMP>/`（仓库外，无 `.git`）
- Modify（仅在副本内）: `<TEMP>/vagrant/nodes.yml`, `<TEMP>/ansible/roles/k3s-server/templates/config.yaml.j2`
- Repo files touched: 无（仅记录 baseline，不写入）

**Interfaces:**
- Consumes: 无
- Produces: `<TEMP>` 路径、目标拓扑文件、硬编码 node-name 的模板副本、`<TEMP>/preflight.log`

- [ ] **Step 1: 断言源 VM 停机与宿主机余量**

Run（在 `<REPO>`）:
```bash
cd <REPO>
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
free -h | head -2
df -h / | tail -1
```
Expected: 两台均为 `poweroff (virtualbox)`；可用内存足以再起一台 2GB VM；`/` 余量 ≥ 10G。若不满足，停止演练。

- [ ] **Step 2: 断言 VirtualBox 无目标 VM 残留**

Run: `VBoxManage list vms | grep -i 'k3s-dr-demo' || echo "NO_TARGET_VM"`
Expected: `NO_TARGET_VM`。若已存在同名 VM，停止演练并人工确认归属。

- [ ] **Step 3: 创建仓库外临时目录并复制最小文件集**

Run:
```bash
# <TEMP> 由执行者选定，必须不在 <REPO> 内
mkdir -p <TEMP>
cp <REPO>/Vagrantfile <TEMP>/Vagrantfile
cp -a <REPO>/vagrant <TEMP>/vagrant
cp -a <REPO>/ansible <TEMP>/ansible
test ! -e <TEMP>/.git && echo "NO_GIT_METADATA"
```
Expected: `NO_GIT_METADATA`；`<TEMP>/Vagrantfile`、`<TEMP>/vagrant/Vagrantfile`、`<TEMP>/ansible/ansible.cfg` 均存在。

- [ ] **Step 4: 改写目标拓扑**

在 `<TEMP>/vagrant/nodes.yml` 写入：
```yaml
cluster_name: k3s-dr-demo
# network 段从源 nodes.yml 原样复制（box/subnet/provider/box_architecture 不变）
nodes:
  - name: server-1
    role: server
    ip: 192.168.56.10
    cpus: 2
    memory: 2048
    # 不写 port_forwards
```
`k3s_version` 与 `k3s_config` 从源 `vagrant/nodes.yml` 逐字复制。`cluster-init` 由 Vagrantfile 依据 `first_server_ip` 自动注入，无需手加。

- [ ] **Step 5: 固化目标 k3s 身份**

把 `<TEMP>/ansible/roles/k3s-server/templates/config.yaml.j2` 第 2 行改为：
```jinja2
node-name: k3s-demo-server-1
```
其余行不动（`node-ip`/`advertise-address` 仍取 `node_ip`，即 192.168.56.10）。

- [ ] **Step 6: 记录仓库基线并收口**

Run（在 `<REPO>`）:
```bash
git status --short > <TEMP>/repo-baseline.txt
grep -q 'port_forwards' <TEMP>/vagrant/nodes.yml && echo "UNEXPECTED_PORT_FORWARD" || echo "NO_PORT_FORWARD"
```
Expected: `NO_PORT_FORWARD`；`repo-baseline.txt` 记录当前未提交状态（预期只有 `docs/tutorial-review-backlog.md` 等本地文件），演练中不得新增其它改动。

- [ ] **Step 7: 本任务不提交**

`<TEMP>` 在仓库外，无 Git 操作。

---

### Task 2: 源集群 T0 采集与 T1 变更注入

**Files:**
- Create（在 `<TEMP>`）: `t0-values.txt`, `pv-meta.txt`, `pv-t0.tar`, `pv-t1.tar`, `<snapshot>`, `server.token`, `node-token`, `source-objects-before.txt`, `source-additions.txt`
- Repo files touched: 无（只读 `<REPO>/kubeconfig`）

**Interfaces:**
- Consumes: Task 1 的 `<TEMP>`、目标硬编码 node-name `k3s-demo-server-1`
- Produces: T0/T1 值、快照、两份 PV 目录副本、两个 token 文件、`pv-meta.txt`（供 Task 3/4/5 使用）

- [ ] **Step 1: 短启源集群并等待 Ready**

Run:
```bash
cd <REPO>
vagrant up k3s-demo-server-1 k3s-demo-agent-1
export KUBECONFIG=<REPO>/kubeconfig
kubectl get nodes -o wide
```
Expected: 两节点 Ready；记录 `VERSION` 列值，必须与 Task 1 复制的 `k3s_version` 一致。**核实节点名为 `k3s-demo-server-1`；若不同，停止演练并回改 Task 1 第 5 步。**

- [ ] **Step 2: 记录源对象基线**

Run:
```bash
kubectl get all,configmap,pvc,pv -A -o name | sort > <TEMP>/source-objects-before.txt
```

- [ ] **Step 3: 创建隔离演练对象（钉在 server-1）**

`kubectl apply -f -` 以下清单（namespace/configmap/pvc/deployment，namespace 名统一 `dr-drill`）：
- `ConfigMap/dr-marker`：`data.phase: "T0-old-<UTC 时间戳>"`
- `PVC/dr-data`：1Gi、`ReadWriteOnce`、`storageClassName: local-path`
- `Deployment/dr-writer`：1 副本，`image: busybox:1.36`，`command: ["sh","-c","sleep 365000"]`，挂载 `/data`，`nodeSelector: {"kubernetes.io/hostname": "k3s-demo-server-1"}`

Run:
```bash
kubectl -n dr-drill rollout status deploy/dr-writer --timeout=180s
kubectl -n dr-drill get pod -l app=dr-writer -o wide
```
Expected: Pod Running 且 `NODE` 为 `k3s-demo-server-1`。

**Kyverno 拦截处理**：若 apply 被 webhook 拒绝，优先给 namespace 加放行标签后重试；若仍被拒，**终止演练**，不得对源集群做 webhook 降级或控制器缩容（隔离优先于完整性）。

- [ ] **Step 4: 证明源集群零越界写入**

Run:
```bash
kubectl get all,configmap,pvc,pv -A -o name \
  | grep -v 'dr-drill' | sort > <TEMP>/source-additions.txt
diff <TEMP>/source-objects-before.txt <TEMP>/source-additions.txt && echo "ONLY_DR_DRILL_ADDED"
```
Expected: `ONLY_DR_DRILL_ADDED`。

- [ ] **Step 5: 写入 T0 标记并记录**

Run:
```bash
T0="T0-old-$(date -Iseconds)"
kubectl -n dr-drill exec deploy/dr-writer -- sh -c "echo '$T0' > /data/important.txt; sync; cat /data/important.txt"
printf 'T0=%s\nCM_PHASE=%s\n' "$T0" "$T0" > <TEMP>/t0-values.txt
```
Expected: 输出即 `$T0`；时间戳标注“会变”，但本次演练内必须一致可比。

- [ ] **Step 6: 定位 PV 元数据**

Run:
```bash
PV=$(kubectl -n dr-drill get pvc dr-data -o jsonpath='{.spec.volumeName}')
kubectl get pv "$PV" -o jsonpath='{.spec.local.path}{"\n"}{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}{"\n"}' \
  > <TEMP>/pv-meta.txt
```
Expected: 路径形如 `/var/lib/rancher/k3s/storage/pvc-<uid>_dr-drill_dr-data`，节点名为 `k3s-demo-server-1`。Task 4/5 一律从该文件读取路径，不硬编码 UID。

- [ ] **Step 7: 采集 T0 快照、PV 副本与 token（全部落到 `<TEMP>`）**

Run（`PV_PATH` 取自 `pv-meta.txt` 第一行）：
```bash
vagrant ssh k3s-demo-server-1 -- sudo k3s etcd-snapshot save --name dr-drill-t0
# 从输出末行记下快照名（会变），记为 <SNAP>
vagrant ssh k3s-demo-server-1 -- \
  "sudo cat /var/lib/rancher/k3s/server/db/snapshots/<SNAP>" > <TEMP>/<SNAP>
vagrant ssh k3s-demo-server-1 -- "sudo tar -C '$PV_PATH' -cf - ." > <TEMP>/pv-t0.tar
vagrant ssh k3s-demo-server-1 -- sudo cat /var/lib/rancher/k3s/server/token > <TEMP>/server.token
vagrant ssh k3s-demo-server-1 -- sudo cat /var/lib/rancher/k3s/server/node-token > <TEMP>/node-token
```
Verify:
```bash
tar -tf <TEMP>/pv-t0.tar | grep -q './important.txt' && \
test -s <TEMP>/<SNAP> && test -s <TEMP>/server.token && echo "T0_CAPTURE_OK"
sha256sum <TEMP>/<SNAP> <TEMP>/pv-t0.tar > <TEMP>/checksums.txt
```
Expected: `T0_CAPTURE_OK`；四个文件均非空。快照/PV 副本是**拷贝**，未挂载源磁盘。

- [ ] **Step 8: 注入 T1 变更并验证**

Run:
```bash
T1="T1-new-$(date -Iseconds)"
kubectl -n dr-drill patch cm dr-marker --type merge -p "{\"data\":{\"phase\":\"$T1\"}}"
kubectl -n dr-drill exec deploy/dr-writer -- sh -c "echo '$T1' > /data/important.txt; sync"
kubectl -n dr-drill get cm dr-marker -o jsonpath='{.data.phase}{"\n"}'
kubectl -n dr-drill exec deploy/dr-writer -- cat /data/important.txt
printf 'T1=%s\n' "$T1" >> <TEMP>/t0-values.txt
```
Expected: 两处均输出 `$T1`，与 T0 不同。

- [ ] **Step 9: 采集 T1 PV 副本并立即停源**

Run:
```bash
vagrant ssh k3s-demo-server-1 -- "sudo tar -C '$PV_PATH' -cf - ." > <TEMP>/pv-t1.tar
tar -xOf <TEMP>/pv-t1.tar ./important.txt
cd <REPO> && vagrant halt k3s-demo-server-1 k3s-demo-agent-1
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
```
Expected: tar 中 marker 为 `$T1`；两台均 `poweroff`。**此后到 Task 6 前不得再启动源。**

- [ ] **Step 10: 本任务不提交**

---

### Task 3: 目标 VM provision 与身份/token/PV 预置

**Files:**
- Modify（在 `<TEMP>`）: `<TEMP>/kubeconfig.target`
- Repo files touched: 无

**Interfaces:**
- Consumes: Task 1 的拓扑与模板副本；Task 2 的 `<TEMP>/server.token`、`node-token`、`pv-t1.tar`、`pv-meta.txt`
- Produces: `<TEMP>/kubeconfig.target`、已对齐身份/token 的目标 VM、目标 PV 目录（内容为 T1 新值）

- [ ] **Step 1: 启动目标 VM 并等待 k3s 就绪**

Run（在 `<TEMP>`）:
```bash
cd <TEMP>
vagrant up k3s-dr-demo-server-1
vagrant ssh k3s-dr-demo-server-1 -- sudo systemctl is-active k3s
```
Expected: `active`。provision 使用副本内的 ansible playbook，不触碰 `<REPO>`。

- [ ] **Step 2: 拉取目标 kubeconfig（macOS 安全的 sed 替代）**

Run:
```bash
vagrant ssh k3s-dr-demo-server-1 -- sudo cat /etc/rancher/k3s/k3s.yaml > <TEMP>/kubeconfig.target
tmp_kc="$(mktemp <TEMP>/kubeconfig.target.tmp.XXXXXX)"
sed 's/127\.0\.0\.1/192.168.56.10/g' <TEMP>/kubeconfig.target > "$tmp_kc"
mv "$tmp_kc" <TEMP>/kubeconfig.target
grep -q '^apiVersion:' <TEMP>/kubeconfig.target && echo "TARGET_KUBECONFIG_OK"
```
Expected: `TARGET_KUBECONFIG_OK`；此文件只在 `<TEMP>`，所有目标 kubectl 显式 `KUBECONFIG=<TEMP>/kubeconfig.target`。

- [ ] **Step 3: 断言 VM 身份与 k3s 身份分离（隔离核心）**

Run:
```bash
vagrant ssh k3s-dr-demo-server-1 -- hostname
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get nodes -o wide
```
Expected: hostname 为 `k3s-dr-demo-server-1`（VM 名不同）；node name 为 `k3s-demo-server-1`、INTERNAL-IP 为 `192.168.56.10`（k3s 身份与源一致）。任一项不符 → 停止演练。

- [ ] **Step 4: 对齐 token 与 k3s 版本**

Run（用 `vagrant ssh` 的 stdin 转发，把本地 token 文件写入目标）：
```bash
vagrant ssh k3s-dr-demo-server-1 -- sudo tee /var/lib/rancher/k3s/server/token >/dev/null < <TEMP>/server.token
vagrant ssh k3s-dr-demo-server-1 -- sudo tee /var/lib/rancher/k3s/server/node-token >/dev/null < <TEMP>/node-token
vagrant ssh k3s-dr-demo-server-1 -- sudo chmod 0600 \
  /var/lib/rancher/k3s/server/token /var/lib/rancher/k3s/server/node-token

TOKEN_VALUE="$(cat <TEMP>/server.token)"
vagrant ssh k3s-dr-demo-server-1 -- sudo sh -c \
  "grep -q '^token:' /etc/rancher/k3s/config.yaml || printf 'token: %s\n' '$TOKEN_VALUE' >> /etc/rancher/k3s/config.yaml"

vagrant ssh k3s-dr-demo-server-1 -- sudo systemctl restart k3s
vagrant ssh k3s-dr-demo-server-1 -- sudo k3s --version
```
Expected: 版本与 Task 2 第 1 步记录一致；两个 token 文件路径均存在且权限 0600；`config.yaml` 含一行 `token:`。token 明文不出现在任何入库文档。

- [ ] **Step 5: 在目标预置 T1 PV 内容**

Run（`PV_PATH` 取自 `<TEMP>/pv-meta.txt` 第一行）:
```bash
vagrant ssh k3s-dr-demo-server-1 -- sudo mkdir -p "'$PV_PATH'"
vagrant ssh k3s-dr-demo-server-1 -- "sudo tar -C '$PV_PATH' -xf -" < <TEMP>/pv-t1.tar
vagrant ssh k3s-dr-demo-server-1 -- sudo cat "'$PV_PATH'/important.txt"
```
Expected: 输出为 T1 新值。**必须先放 T1 数据再 restore**，否则无法实证“etcd 恢复不动 PV 文件”。

- [ ] **Step 6: 本任务不提交**

---

### Task 4: 目标侧 preflight 与 etcd 恢复（不改源）

**Files:**
- Repo files touched: 无

**Interfaces:**
- Consumes: Task 2 的 `<TEMP>/<SNAP>`、`pv-meta.txt`；Task 3 的目标 VM 与 kubeconfig
- Produces: 恢复后的目标 etcd（对象回到 T0）、目标上被清除的 Kyverno webhook、RTO 起点

- [ ] **Step 1: preflight（快照/版本/peer URL，任一不符即 STOP）**

Run:
```bash
# 把快照放到目标的既定目录
vagrant ssh k3s-dr-demo-server-1 -- sudo mkdir -p /var/lib/rancher/k3s/server/db/snapshots
vagrant ssh k3s-dr-demo-server-1 -- "sudo tee /var/lib/rancher/k3s/server/db/snapshots/<SNAP> >/dev/null" < <TEMP>/<SNAP>

# 镜像 k3s-restore.yml 的 peer URL 检查：直接在本地快照副本上做
# 不要经 vagrant ssh 传 strings —— 参数拼接会让 strings 读空 stdin，给出假的 STOP 信号
grep -aoE 'https://[0-9.]+:2380' <TEMP>/<SNAP> | sort -u
vagrant ssh k3s-dr-demo-server-1 -- sudo k3s --version
```
Expected: 输出含 `https://192.168.56.10:2380`（会变但应与源 IP 一致）；版本与源一致。若出现其它 IP（如 `10.0.2.15`），**立即停止**，不得执行 cluster-reset；把失败记入证据草稿并进入 Task 6 清理。

- [ ] **Step 2: 执行 cluster-reset 恢复并记录 RTO 起点**

Run:
```bash
RTO_START=$(date +%s)
vagrant ssh k3s-dr-demo-server-1 -- sudo systemctl stop k3s
vagrant ssh k3s-dr-demo-server-1 -- sudo sh -c \
  "mv /var/lib/rancher/k3s/server/db/etcd /var/lib/rancher/k3s/server/db/etcd.bak.dr-drill-\$(date +%s)"
vagrant ssh k3s-dr-demo-server-1 -- sudo k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<SNAP> \
  --node-ip=192.168.56.10 \
  --advertise-address=192.168.56.10
vagrant ssh k3s-dr-demo-server-1 -- sudo systemctl start k3s
# 等待 API
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get --raw=/readyz
```
Expected: cluster-reset 退出码 0；`/readyz` 返回 `ok`。

- [ ] **Step 3: 目标侧清除 Kyverno webhook（只在目标）**

Run:
```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl delete \
  validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno
```
Expected: 相关 webhook 被删除（可能显示 `NotFound` 也可接受）。**不得在源集群执行此步。**

- [ ] **Step 4: 验收对象回滚与 PV 边界**

Run:
```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n dr-drill get cm dr-marker -o jsonpath='{.data.phase}{"\n"}'
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n dr-drill get pvc dr-data
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get pv
vagrant ssh k3s-dr-demo-server-1 -- sudo cat "'$PV_PATH'/important.txt"
```
Expected: ConfigMap phase 回到 T0 旧值（T1 新值消失）；PVC/PV 对象存在；**PV 目录里的 marker 仍是 T1 新值**——这就是“etcd 快照不含 PV 数据”的实证。

- [ ] **Step 5: 生成证据草稿并汇总脱敏输出**

把本任务与 Task 2/3 的关键命令和真实输出写入 `<TEMP>/evidence-draft.md`：只保留 T0/T1 值（标注“会变”）、snapshot 名（会变）、PV 路径（脱敏 UID 或标注会变）、AC 结果；**不写 token、kubeconfig、宿主机绝对路径**。

- [ ] **Step 6: 本任务不提交**

---

### Task 5: PV 数据恢复与最终验收

**Files:**
- Repo files touched: 无

**Interfaces:**
- Consumes: Task 4 的恢复后目标、`pv-meta.txt`、`pv-t0.tar`、`t0-values.txt`
- Produces: AC5/AC6/AC7 结果、`<TEMP>/evidence-draft.md` 更新版

- [ ] **Step 1: 拷回 T0 PV 副本并重建 Pod 挂载**

Run:
```bash
vagrant ssh k3s-dr-demo-server-1 -- "sudo tar -C '$PV_PATH' -xf -" < <TEMP>/pv-t0.tar
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n dr-drill delete pod -l app=dr-writer
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n dr-drill rollout status deploy/dr-writer --timeout=180s
```
Expected: Pod 重新 Running。

- [ ] **Step 2: 验收数据回滚、集群可用、webhook 清除**

Run:
```bash
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n dr-drill exec deploy/dr-writer -- cat /data/important.txt
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get nodes -o wide
KUBECONFIG=<TEMP>/kubeconfig.target kubectl -n kube-system get deploy coredns
KUBECONFIG=<TEMP>/kubeconfig.target kubectl get \
  validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno
```
Expected: Pod 内 marker 回到 T0 旧值；节点 Ready；CoreDNS Available；webhook 查询为空（`No resources found`）。

- [ ] **Step 3: 记录 RTO 并定稿证据草稿**

Run:
```bash
printf 'RTO_SECONDS=%s\n' "$(( $(date +%s) - RTO_START ))" >> <TEMP>/evidence-draft.md
```
Expected: RTO 有数字记录，标注“会变”。把 AC3–AC7 的 PASS/FAIL 全部补进草稿。

- [ ] **Step 4: 本任务不提交**

---

### Task 6: 先销毁目标、再恢复教学集群

**Files:**
- Create: `docs/backup/isolated-etcd-restore-drill.md`（从 `<TEMP>/evidence-draft.md` 内容定稿，**此时不提交**）
- Delete: `<TEMP>`（含全部敏感产物）
- Repo files touched: 仅上述证据文档

**Interfaces:**
- Consumes: Task 5 的 `<TEMP>/evidence-draft.md`、Task 1 的 `repo-baseline.txt`
- Produces: 恢复原状的源集群、已清理的宿主机、入库证据文档（待提交）

- [ ] **Step 1: 把证据草稿落成仓库文档（不提交）**

将 `<TEMP>/evidence-draft.md` 内容整理为 `docs/backup/isolated-etcd-restore-drill.md`，包含：实测环境、隔离拓扑、T0/T1 值（会变）、逐步命令与脱敏输出、AC 表（AC0–AC12 结果）、RTO（会变）、结论（etcd 快照不含 PV 数据；身份/token/peer URL 前提）、未覆盖范围（多 server/quorum、Rancher/Ingress 全量重建）。

- [ ] **Step 2: 销毁目标 VM 并核验**

Run（在 `<TEMP>`）:
```bash
cd <TEMP>
vagrant destroy -f k3s-dr-demo-server-1
VBoxManage list vms | grep -i 'k3s-dr-demo' || echo "TARGET_GONE"
```
Expected: `TARGET_GONE`。

- [ ] **Step 3: 删除临时目录并核验**

Run:
```bash
rm -rf <TEMP>
test ! -e <TEMP> && echo "TEMP_GONE"
```
Expected: `TEMP_GONE`。快照、PV 副本、token、目标 kubeconfig、原始日志全部随之删除，不入库。

- [ ] **Step 4: 确认 VM 名/IP 释放后启动教学集群**

Run:
```bash
VBoxManage list vms | grep -i 'k3s-dr-demo' || echo "IP_FREE"
cd <REPO>
vagrant up k3s-demo-server-1 k3s-demo-agent-1
export KUBECONFIG=<REPO>/kubeconfig
kubectl get nodes -o wide
```
Expected: `IP_FREE`；两节点 Ready。

- [ ] **Step 5: 清理源侧演练 namespace 并做最终核对**

Run:
```bash
kubectl -n dr-drill get cm dr-marker -o jsonpath='{.data.phase}{"\n"}' || true
kubectl delete ns dr-drill --ignore-not-found
kubectl get ns | grep dr-drill || echo "DR_NS_GONE"
git status --short
```
Expected: 删除前 ConfigMap 仍是 T1 新值（证明源从未被 restore）；`DR_NS_GONE`；`git status` 相对 `repo-baseline.txt` 只多出 `docs/backup/isolated-etcd-restore-drill.md`，无快照/token/kubeconfig 等敏感新增。

- [ ] **Step 6: 本任务不提交（留到 Task 7 一起提交）**

---

### Task 7: 第 48 章交叉链接、隐私检查与提交

**Files:**
- Modify: `docs/k8s-tutorial/48-备份恢复演练.md`（第 6 节）
- Verify: `docs/backup/isolated-etcd-restore-drill.md`

**Interfaces:**
- Consumes: Task 6 创建的证据文档
- Produces: 已提交（未 push）的证据链

- [ ] **Step 1: 加交叉链接**

在 `docs/k8s-tutorial/48-备份恢复演练.md` 第 6 节“只讲流程和检查清单，不在本集群实跑”处补一句：本次已在仓库外隔离沙箱完成真实 `--cluster-reset` 演练，证据见 `docs/backup/isolated-etcd-restore-drill.md`；教学集群仍未执行 restore。

- [ ] **Step 2: 隐私检查**

Run: `cd <REPO> && bash scripts/privacy-check.sh`
Expected: `✅ 未发现隐私泄漏风险`。若失败，按提示脱敏后重跑，不跳过钩子。

- [ ] **Step 3: 提交（不 push）**

```bash
cd <REPO>
git add docs/backup/isolated-etcd-restore-drill.md docs/k8s-tutorial/48-备份恢复演练.md
git commit -m "docs: record isolated etcd and PV restore drill"
git status --short
```
Expected: 提交成功；工作区仅剩原有本地文件（如 `docs/tutorial-review-backlog.md`）。**不 push，除非用户显式要求。**

---

## Self-Review

- **Spec coverage:** §1（闭环证据）→ Task 4/5/7；§2 目标/非目标/反目标 → Global Constraints + Task 6；§3 约束 → Task 1/3/4；§4.1–4.8 方案 → Task 1–6；§4.9 隔离不变量 → Task 1/2/3/4/6；§5 AC0–AC12 → Task 3(AC0)、Task 2(AC1/AC2/AC11)、Task 4(AC3/AC4)、Task 5(AC5/AC6/AC7)、Task 6(AC8/AC12)、Task 7(AC9)、Task 1(AC10)。无遗漏。
- **Step scan:** 每步只给一个可执行动作 + 可判定结果；中止条件（peer URL 不符、Kyverno 拦截、节点名不符）显式写出，不做“视情况处理”。
- **Type consistency:** `<SNAP>`、`<TEMP>`、`PV_PATH`、`T0/T1`、`RTO_START` 在 Task 2–6 中命名一致；token 文件名 `server.token`/`node-token` 与源路径一一对应。
- **Review Focus:** 五个风险各有对应验收步骤（见 Review Focus 段内引用）。
- **Proportion:** 计划篇幅与演练的命令数量相称，命令即交付物；没有把 shell 脚本全文写进计划。
