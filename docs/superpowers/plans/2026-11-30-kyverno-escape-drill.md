# Kyverno fail-closed 逃生演练 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在独立可销毁 VM 上实证“控制器缺失 → 写入被拦 → 按标签删 webhook 恢复 → 控制器恢复后自愈”的完整链路，源教学集群不受影响。

**Architecture:** 复用仓库 Vagrant/Ansible 在仓库外 `<TEMP>` 起一个单 server 目标（独占 `192.168.56.10`，源 VM 关机）。目标装与源同版本 Kyverno，所有破坏性动作只针对目标；证据落仓库，清理按“目标 → `<TEMP>` → IP → 源”固定顺序。

**Tech Stack:** Vagrant + VirtualBox、Ansible、k3s `v1.30.14+k3s2`、Helm chart `kyverno/kyverno` `3.9.1`（app `v1.19.1`）、kubectl。

**Spec:** `docs/superpowers/specs/2026-11-30-kyverno-escape-drill-design.md`

## Global Constraints

- 执行方法：`native`（用户此前已确认），不使用 worktree；Vagrant 状态就在当前 checkout。
- `<TEMP>` 必须在仓库外且无 `.git`；快照/token/kubeconfig/原始日志不得入库。
- 目标 VM 名 `k3s-kyverno-demo-server-1`；IP `192.168.56.10`；源两台 VM 演练期间 poweroff。
- 禁止对源执行 `--cluster-reset`、移动 `server/db`、删除 webhook、缩容 Kyverno。
- 禁止把 `-p` / `allow_peer_url_mismatch=true` 当作修复手段。
- 证据中的时间戳、副本就绪秒数、webhook 数量以外的动态值标“会变”；不得出现 token/kubeconfig/宿主机绝对路径。
- 本地 `docs/tutorial-review-backlog.md` 由 `.git/info/exclude` 排除，只更新不提交。

## Review Focus

- 缩容后写入未被拦时，是否会误删 webhook 制造成功 → Task 3 明确 STOP 条件。
- 恢复自愈后是否只数 deployment 而未验证写入 → Task 3 要求再次写入探针。
- 源集群是否被意外改动 → Task 4 核对 webhook 数量、节点 Ready、endpoints。
- 清理顺序颠倒导致 IP 冲突 → Task 4 固定顺序。
- 证据把 fail-closed 外推到多副本/生产规则 → Task 4 写明边界。

---

### Task 1: 隔离目标 VM 与 Kyverno 安装

**Files:**
- 临时：`<TEMP>/Vagrantfile`、`<TEMP>/vagrant/nodes.yml`、`<TEMP>/ansible/`、`<TEMP>/kubeconfig.target`
- 仓库：`docs/superpowers/specs/...`、`docs/superpowers/plans/...`（本文件）

- [ ] **Step 1: 记录前置状态并停源**

```bash
cd <REPO>   # 执行时替换为仓库根目录
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
vagrant halt k3s-demo-server-1 k3s-demo-agent-1
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
```

Expected: 两台均为 `poweroff`。

- [ ] **Step 2: 建 `<TEMP>` 并改目标拓扑**

```bash
T=/tmp/opencode/k3s-kyverno-escape-20261130
mkdir -p "$T"
cp Vagrantfile "$T/Vagrantfile"
cp -a vagrant "$T/vagrant"
cp -a ansible "$T/ansible"
test ! -e "$T/.git" && echo NO_GIT_METADATA
```

把 `$T/vagrant/nodes.yml` 改为单 server：`cluster_name: k3s-kyverno-demo`、节点 `server-1` / `192.168.56.10` / 4GB；保留 `disable_traefik: true`、`disable_servicelb: true`、`taint_server: false`。同时把 `$T/ansible/roles/k3s-server/templates/config.yaml.j2` 的 `node-name` 固定为 `k3s-demo-server-1`，使目标 Kubernetes 节点名与源一致；后续 Kyverno `nodeSelector` 用该 hostname。

- [ ] **Step 3: provision 目标并取 kubeconfig**

```bash
cd "$T"
vagrant up k3s-kyverno-demo-server-1
vagrant ssh k3s-kyverno-demo-server-1 -- sudo systemctl is-active k3s
vagrant ssh k3s-kyverno-demo-server-1 -- sudo cat /etc/rancher/k3s/k3s.yaml > "$T/kubeconfig.target"
tmp_kc="$(mktemp kubeconfig.target.tmp.XXXXXX)"
sed 's/127\.0\.0\.1/192.168.56.10/g' "$T/kubeconfig.target" > "$tmp_kc" && mv "$tmp_kc" "$T/kubeconfig.target"
export KUBECONFIG="$T/kubeconfig.target"
kubectl get --raw=/readyz && echo
```

Expected: `active`、`ok`、节点 hostname = `k3s-demo-server-1`（沿用 config模板覆盖）或目标 hostname，以实测为准并写入证据。

- [ ] **Step 4: 安装 Kyverno**

```bash
helm install kyverno kyverno/kyverno -n kyverno --create-namespace \
  --set global.nodeSelector."kubernetes\.io/hostname"=<目标 hostname> \
  --wait --timeout 10m
kubectl -n kyverno get deploy
kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno --no-headers | wc -l
```

Expected: 4 个 deploy `1/1`；webhook 计数 10（7 validating + 3 mutating，数量会随环境变化，标“会变”）。失败则 STOP，不换镜像源绕过。

### Task 2: 基线与 fail-closed 负例

**Files:** `<TEMP>/baseline.log`、`<TEMP>/negative.log`

- [ ] **Step 1: 基线写入探针**

```bash
export KUBECONFIG="$T/kubeconfig.target"
kubectl create ns kyverno-escape-drill
kubectl -n kyverno-escape-drill create cm baseline --from-literal=phase=before
kubectl -n kyverno-escape-drill delete cm baseline
kubectl -n kyverno-escape-drill create cm probe-before --from-literal=phase=ok
```

Expected: 全部成功；输出重定向到 `$T/baseline.log`。

- [ ] **Step 2: 缩容控制器并确认 endpoints 消失**

```bash
kubectl -n kyverno scale deploy --all --replicas=0
for i in $(seq 1 18); do
  ep=$(kubectl -n kyverno get endpoints kyverno-svc -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)
  [ -z "$ep" ] && break
  sleep 5
done
kubectl -n kyverno get deploy
```

Expected: 4 个 deploy `0/0`；`kyverno-svc` endpoints 为空。

- [ ] **Step 3: 负例写入探针（必须被拦）**

```bash
kubectl -n kyverno-escape-drill create cm probe-negative --from-literal=phase=blocked \
  > "$T/negative.log" 2>&1
```

Expected: 非零退出，日志含 `failed calling webhook` 或 `no endpoints available`。若成功创建 → **STOP**，按设计 §5 记录“未复现”，不手工制造失败。

### Task 3: 两步逃生与自愈

**Files:** `<TEMP>/escape.log`、`<TEMP>/heal.log`

- [ ] **Step 1: 按标签删 webhook（只在目标）**

```bash
kubectl delete validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno
kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno --no-headers | wc -l
```

Expected: 计数 0。不得对源执行此命令。

- [ ] **Step 2: 写入恢复探针**

```bash
kubectl -n kyverno-escape-drill create cm probe-escaped --from-literal=phase=ok
kubectl -n kyverno-escape-drill delete cm probe-escaped
```

Expected: 成功；输出写入 `$T/escape.log`。仍失败则 STOP，保留目标现场。

- [ ] **Step 3: 控制器恢复与 webhook 自愈**

```bash
kubectl -n kyverno scale deploy --all --replicas=1
for i in $(seq 1 36); do
  ready=$(kubectl -n kyverno get deploy --no-headers | awk '{print $2}' | sort -u)
  [ "$ready" = "1/1" ] && break
  sleep 5
done
n=$(kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno --no-headers | wc -l)
kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno --no-headers > "$T/heal.log"
echo "WEBHOOK_COUNT=$n"
```

Expected: 4 个 deploy `1/1`，`WEBHOOK_COUNT` 回到 10（会变，以实测为准）。

- [ ] **Step 4: 自愈后写入探针**

```bash
kubectl -n kyverno-escape-drill create cm probe-healed --from-literal=phase=ok
kubectl -n kyverno-escape-drill delete cm probe-healed
```

Expected: 成功。

### Task 4: 清理、证据与门禁

**Files:**
- Create: `docs/k3s-kyverno-fail-closed-escape-evidence.md`
- Modify: `AGENTS.md`、`docs/k8s-tutorial/36-Kubernetes故障排查实战Runbook.md`、`docs/k8s-tutorial/43-Kyverno策略引擎.md`（仅交叉链接）
- Local only: `docs/tutorial-review-backlog.md`

- [ ] **Step 1: 固定顺序清理**

```bash
cd "$T"
vagrant destroy -f k3s-kyverno-demo-server-1
VBoxManage list vms | grep -i k3s-kyverno-demo || echo TARGET_GONE
rm -rf "$T"
test ! -e "$T" && echo TEMP_GONE
VBoxManage list vms | grep -i k3s-kyverno-demo || echo IP_FREE
```

- [ ] **Step 2: 恢复源并核对未改动**

```bash
cd <REPO>   # 执行时替换为仓库根目录
vagrant up k3s-demo-server-1 k3s-demo-agent-1
export KUBECONFIG=<REPO>/kubeconfig
# 等两节点 Ready 且 kyverno-svc endpoints 非空（脚本循环，次数会变）
kubectl get nodes -o wide
n=$(kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno --no-headers | wc -l)
echo "SOURCE_WEBHOOK_COUNT=$n"
```

Expected: 两节点 Ready；源 webhook 数量与演练前一致（10，会变）；源 controllers 副本数仍为 1。

- [ ] **Step 3: 写证据**

内容：环境/隔离不变量；AC0–AC9 表；一次真实样例输出（时间戳、秒数、webhook 数量标“会变”）；负例失败片段；逃生/自愈命令与结果；边界（单 server、未覆盖多副本/生产规则/真实升级）；不宣称源被改动。

- [ ] **Step 4: 门禁与提交**

```bash
bash scripts/privacy-check.sh
bash tests/run-all.sh
git diff --check
git add docs/k3s-kyverno-fail-closed-escape-evidence.md AGENTS.md <两章路径>
git commit -m "docs: verify Kyverno fail-closed escape on isolated target"
```

Expected: 全通过；backlog 未被暂存；不 push。

## Execution Handoff

用户已明确 `ABC 都做` 且此前选择 `native`；按 writing-plans 要求仍请确认本计划是否捕获预期，确认后由当前会话按 Task 1→4 顺序执行。
