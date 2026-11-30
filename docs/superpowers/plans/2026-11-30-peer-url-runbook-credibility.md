# Peer URL Runbook Credibility Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用隔离可销毁 VM 把 peer URL 恢复 runbook 的 S1 与多 server 两处「STOP / 不适用」声明升级为有证据的边界，并清掉上一轮评审的 4 个 P0 小尾巴；不开真实升级窗口。

**Architecture:** P0 在仓库内走 TDD 小提交。两组演练各自在仓库外 `<TEMP>` 复制 Vagrant/Ansible 拓扑，源 VM 全程关机只为释放 IP/内存；S1 用「快照来自 .11、恢复到 .10」构造快照层不一致，多 server 用隔离 2-server 拓扑做负例。证据落仓库、原始制品只留 `<TEMP>`，清理按「目标 VM → `<TEMP>` → IP 检查 → 源 VM 恢复」固定顺序。

**Tech Stack:** Vagrant + VirtualBox、Ansible 2.15+、k3s `v1.30.14+k3s2`（embedded etcd）、kubectl、`k3s etcdctl`、bash 测试脚手架。

**Spec:** `docs/superpowers/specs/2026-11-30-peer-url-runbook-credibility-design.md`

## Global Constraints

- 执行方法：`native`（用户已确认），当前 checkout，不用 worktree；Vagrant 状态在本目录。
- 不 push，除非用户显式要求；`docs/tutorial-review-backlog.md` 由 `.git/info/exclude` 排除，只更新不提交。
- 源 VM（`k3s-demo-server-1` / `k3s-demo-agent-1`）演练期间 `poweroff`，结束恢复并核对 2 节点 Ready、4 Kyverno deploy `1/1`、webhook 7V+3M、endpoints 非空、无演练 namespace。
- 禁止对源执行 `--cluster-reset`、移动 `server/db`、删 webhook、缩容 Kyverno；禁止 `-p` / `allow_peer_url_mismatch=true` 当修复捷径。
- `<TEMP>` 在 `/tmp/opencode/` 下、仓库外、无 `.git`；快照、token、kubeconfig、原始日志只在 `<TEMP>` / 目标 VM，演练后删除。
- 证据可用 IP 仅 `192.168.56.10` / `.11` / `.20`（privacy-check 白名单）；时间戳、epoch、sha256、耗时、数量一律标“会变”；不得出现 token、kubeconfig、宿主机绝对路径。
- 每组演练结束固定清理顺序：目标 VM → `<TEMP>` → 确认 IP 空闲 → 源 VM 开机 → 源侧核对。
- 每次提交前门禁：`bash scripts/privacy-check.sh`、`bash tests/run-all.sh`、`git diff --check`。

## Review Focus

- S1 快照层不一致时 preflight 是否真的 fail-fast、快照 db 是否保持原样 → Task 2 断言失败信息含 `Snapshot etcd peer URL mismatch risk` 且 sha256 前后一致。
- S1 对齐实验是否只看 `/readyz` 就宣布成功 → Task 2 要求 marker 回到 T0、快照后标记消失、k3s 重启后仍稳定，否则维持 STOP。
- 多 server 负例是否把「`/readyz=ok` 但成员塌缩成 1」误判成 PASS → Task 3 要求 `k3s etcdctl member list` 与 server-2 rejoin 双重观测；两成员都健康且能 rejoin 则触发 STOP。
- 源集群是否被意外改动 → Task 2/3 前置与收尾都核对源 VM 状态，Task 3 收尾跑零影响清单。
- 清理顺序颠倒导致 IP 冲突 → Task 2/3 都在源开机前用 `VBoxManage list vms` + `ip` 确认目标已销毁、`.10/.11` 无占用。
- P0 脱敏是否只管文件不管 console、是否只覆盖 `key=value` → Task 1 新增 stdout 断言与 `token:` / `Bearer` / JSON / `--token` 四种形态。
- P0 `failed_when` 是否只在失败路径被验证 → Task 1 新增 rc=0 与 stderr 含 `not found` 两个路径。

---

### Task 1: P0 四项小修（TDD，一个提交）

**Files:**
- Modify: `tests/test-security-quickfixes.sh`（新增 §6–§9）
- Modify: `scripts/get-kubeconfig.sh`（临时文件 trap）
- Modify: `lib/logging.sh`（统一 `_redact`，文件与 console 共用）
- Modify: `docs/k8s-tutorial/36-Kubernetes故障排查实战Runbook.md:75`（措辞条件化）

- [ ] **Step 1: 写失败测试**

在 `tests/test-security-quickfixes.sh` 的 `assert_repo_untouched` 之前追加四段：

- §6 console 回显脱敏：`LOG_DIR="${LOG_DIR}" bash -c 'source "$1/lib/logging.sh"; log_info "connect token=abc123 password=hunter2 secret=s3cr3t api_key=k3y"' _ "${PROJECT_DIR}"` 捕获 stdout；断言明文四个值都不出现且 `token=*****`、`password=*****` 出现。
- §7 新形态脱敏：同样捕获 stdout 与 `LOG_FILE`，输入 `token: abc123 Bearer eyJhbGciOi --token def456 {"token":"ghi789"}`；断言 `abc123|eyJhbGciOi|def456|ghi789` 均不出现，且 `token=*****` 出现至少 3 次、`Bearer *****` 出现 1 次。
- §8 SIGTERM 清理临时文件：建一个 stub `vagrant`，其 `ssh` 分支 `sleep 5` 后输出合法 kubeconfig；后台运行 `scripts/get-kubeconfig.sh server-1 <T>/kubeconfig-signal`（`LOG_DIR` 指向 `${T}/logs`），`sleep 1` 后 `kill -TERM`，`wait`；断言 `${T}/kubeconfig-signal.tmp.*` 全部不存在、目标文件不存在。
- §9 `failed_when` 两条路径：复用 §5 的 `<T>/kubectl-tasks.yml` 与 `<T>/remove-node-play.yml`，分别用 `OK_BIN/kubectl`（`echo ok; exit 0`）和 `NOTFOUND_BIN/kubectl`（`echo 'nodes "k3s-demo-agent-1" not found' >&2; exit 1`）跑真实 ansible-playbook；断言两者 rc 均为 0。

- [ ] **Step 2: 确认 RED**

Run: `bash tests/test-security-quickfixes.sh`
Expected: §6/§7 出现明文泄漏 FAIL；§8 残留 `kubeconfig-signal.tmp.*` FAIL；§9 两个路径 FAIL；总览非全绿。

- [ ] **Step 3: 实现四项修复**

- `lib/logging.sh`：新增 `_redact()`，用一条 `sed -E` 管道依次执行四条规则（字面量照抄，注意不用 `i` 大小写标志以兼容 macOS）：
  `s/"(password|token|secret|key)"/\1/g`；
  `s/--(password|token|secret|key)[[:space:]]+("[^"]*"|[^ ,;}]+)/--\1=*****/g`；
  `s/(password|token|secret|key)[[:space:]]*[:=][[:space:]]*("[^"]*"|[^ ,;}]+)/\1=*****/g`；
  `s/Bearer[[:space:]]+[A-Za-z0-9._~+\/=-]+/Bearer *****/g`。
  `_log_write` 改调用 `_redact`；`log_info/warn/error/debug`、`log_cmd` 的 4 处 `echo -e`、`log_mark` 的 `echo -e` 全部改为回显 `_redact` 后的字符串（日志与 console 同一函数，不允许两套正则）。
- `scripts/get-kubeconfig.sh`：第一次 `mktemp` 后立即 `cleanup_tmp() { rm -f "$TMP_KUBECONFIG"; exit 1; }` 并 `trap cleanup_tmp EXIT HUP INT TERM`；第二次 `mktemp`（SERVER_IP 替换）复用同一变量 `TMP_KUBECONFIG`，最后 `mv` 成功后 `trap - EXIT HUP INT TERM`；原有两处显式 `rm -f` 保留。
- `docs/k8s-tutorial/36-Kubernetes故障排查实战Runbook.md:75`：把“因此只有非优雅失效才会真正拦写”改为“本环境 v1.19.1 的实测如此；其他版本/环境需先验证缩容是否会自清 Webhook”。

- [ ] **Step 4: 确认 GREEN**

Run: `bash tests/test-security-quickfixes.sh`
Expected: 9 段全部 PASS，`assert_repo_untouched` PASS。

- [ ] **Step 5: 全量门禁并提交**

```bash
bash tests/run-all.sh && bash scripts/privacy-check.sh && git diff --check
git add tests/test-security-quickfixes.sh scripts/get-kubeconfig.sh lib/logging.sh docs/k8s-tutorial/36-Kubernetes故障排查实战Runbook.md
git commit -m "fix: cover remaining security quickfix edge cases"
```

Expected: 5/5 测试通过、隐私检查通过、diff check 干净；不 push。

---

### Task 2: S1 快照层不一致演练

**Files:**
- 临时：`<TEMP_S1>=/tmp/opencode/k3s-peerurl-cred-s1-20261130`、`kubeconfig.target`、`source.token`、`snap`、`preflight.yml`、`*.log`
- Create: `docs/k3s-peer-url-s1-drill-evidence.md`
- Modify: `docs/tutorial-review-backlog.md`（本地，不提交）

- [ ] **Step 1: 停源并记录前置状态**

```bash
cd <REPO>   # 执行时替换为仓库根目录
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
vagrant halt k3s-demo-server-1 k3s-demo-agent-1
vagrant status | grep -E 'k3s-demo-(server|agent)-1'
```

Expected: 两台 `poweroff`；输出摘录进 `<TEMP_S1>/source-before.log`。

- [ ] **Step 2: 建 `<TEMP_S1>` 与快照源拓扑**

```bash
T=/tmp/opencode/k3s-peerurl-cred-s1-20261130
mkdir -p "$T"
```

复制 `Vagrantfile`、`vagrant/`、`ansible/` 到该目录，确认无 `.git`。把 `vagrant/nodes.yml` 改为 `cluster_name: k3s-peerurl-src`、单 server `server-1` / `192.168.56.11` / 4GB、`addons` 全删；保留 `disable_traefik: true`、`disable_servicelb: true`、`taint_server: false`。把 `ansible/roles/k3s-server/templates/config.yaml.j2` 的 `node-name` 固定为 `k3s-demo-server-1`（模拟快照身份）。

- [ ] **Step 3: provision 快照源并采快照**

```bash
cd "$T"
vagrant up k3s-peerurl-src-server-1
vagrant ssh k3s-peerurl-src-server-1 -- sudo systemctl is-active k3s
vagrant ssh k3s-peerurl-src-server-1 -- sudo cat /etc/rancher/k3s/k3s.yaml > "$T/kubeconfig.src"
sed 's/127\.0\.0\.1/192.168.56.11/g' "$T/kubeconfig.src" > "$T/kubeconfig.src.new" && mv "$T/kubeconfig.src.new" "$T/kubeconfig.src"
export KUBECONFIG="$T/kubeconfig.src"
kubectl get --raw=/readyz
kubectl create ns peerurl-drill
kubectl -n peerurl-drill create cm baseline --from-literal=value=T0-old
kubectl -n peerurl-drill create cm after-snapshot --from-literal=value=T1-new
vagrant ssh k3s-peerurl-src-server-1 -- sudo cat /var/lib/rancher/k3s/server/token > "$T/source.token"
chmod 600 "$T/source.token"
vagrant ssh k3s-peerurl-src-server-1 -- "sudo k3s etcd-snapshot save --name s1-drill-t0 --dir /var/lib/rancher/k3s/server/db/snapshots"
vagrant ssh k3s-peerurl-src-server-1 -- sudo cat /var/lib/rancher/k3s/server/db/snapshots/s1-drill-t0-k3s-demo-server-1* > "$T/snap"
sha256sum "$T/snap" > "$T/snap.sha256.before"
strings "$T/snap" | grep -Eo 'https://[0-9.]+:2380' | sort -u
```

Expected: `active`、`ok`、peer URL 唯一 `https://192.168.56.11:2380`（会变：快照名与 sha256）；输出落 `$T/phaseA.log`。记录 T0 marker 值（会变）。随后 `vagrant halt k3s-peerurl-src-server-1`。

- [ ] **Step 4: 在 .10 目标上验证 preflight fail-fast**

新建第二套拓扑 `cluster_name: k3s-peerurl-s1`、单 server `192.168.56.10`，config 同样固定 node-name `k3s-demo-server-1`；`vagrant up k3s-peerurl-s1-server-1`。把 `$T/snap` 放进目标 `/var/lib/rancher/k3s/server/db/snapshots/`。用 python 从 `ansible/playbooks/k3s-restore.yml` 截取到 `Preflight - fail on snapshot peer URL mismatch` 为止（含该 task，不含其后的版本 guard），保存为 `$T/preflight.yml`，并把 `hosts:` 改为 `all`。用 `scripts/gen-inventory.py --nodes "$T/vagrant/nodes.yml" --key-mode vagrant --vagrant-dir "$T/.vagrant" --stdout > "$T/inventory.yml"` 生成清单，执行：

```bash
ANSIBLE_CONFIG="$T/ansible/ansible.cfg" ansible-playbook -i "$T/inventory.yml" "$T/preflight.yml" \
  -e snapshot_file=<目标上的快照绝对路径> -e restore_node_ip=192.168.56.10
```

Expected: 非零退出，输出含 `Snapshot etcd peer URL mismatch risk`；**不得**带 `allow_peer_url_mismatch=true` 重跑。目标快照 sha256 与 `$T/snap.sha256.before` 一致；未执行 `k3s server --cluster-reset`；db 目录未改名。任一项不符 → STOP 并记录，不手工制造成功。

- [ ] **Step 5: 隔离 lab 的对齐尝试（新目标 VM）**

销毁 `k3s-peerurl-s1-server-1`，在 `.11` 上新起 `cluster_name: k3s-peerurl-align` 单 server（node-name 仍 `k3s-demo-server-1`，token 从 `$T/source.token` 读取，**不入库**）。先确认 preflight 用 `restore_node_ip=192.168.56.11` 通过，再执行权威命令：

```bash
sudo systemctl stop k3s
sudo sh -c 'TOKEN=$(cat <一次性路径>); \
  k3s server --cluster-reset --cluster-reset-restore-path=<目标快照> \
  --node-ip=192.168.56.11 --advertise-address=192.168.56.11 --token="$TOKEN"'
sudo systemctl start k3s
```

重新拉取 kubeconfig 并把 `127.0.0.1` 换成 `192.168.56.11`；核对 `/readyz=ok`、`kubectl -n peerurl-drill get cm baseline` 回到 T0、`after-snapshot` NotFound、`strings <db> | grep peer` 唯一 `https://192.168.56.11:2380`；`sudo systemctl restart k3s` 后再核对一次。用完即删 `$T/source.token`。

Expected（全部才叫“对齐可证明”）：上述五项全通过且重启后仍通过。任一失败 → 维持 S1 STOP，记为负例；**不得**改快照 db 或加 `-p`。

- [ ] **Step 6: 写证据并提交**

创建 `docs/k3s-peer-url-s1-drill-evidence.md`，按既有证据文档格式写：环境与隔离不变量、一次真实样例（会变）、preflight fail-fast 输出摘录、快照 sha256 前后一致、对齐尝试的五项验收逐项结果、边界（单节点隔离 lab，非生产 HA，不外推到真实升级窗口）、源侧未改动。若 Step 5 全通过，在证据里写“隔离 lab 证明可对齐”，供 Task 4 决定是否给 runbook 增加条件分支。

```bash
bash scripts/privacy-check.sh && git diff --check
git add docs/k3s-peer-url-s1-drill-evidence.md
git commit -m "docs: evidence for S1 snapshot peer URL mismatch drill"
```

- [ ] **Step 7: 清理本任务目标**

`vagrant destroy -f k3s-peerurl-align-server-1`；确认 `VBoxManage list vms` 无 `k3s-peerurl-`；源 VM 仍 poweroff（本任务不恢复源，留到 Task 3 收尾）。

---

### Task 3: 多 server「不适用 / STOP」负例演练

**Files:**
- 临时：`T=/tmp/opencode/k3s-peerurl-cred-ha-20261130`（下称 `<TEMP_HA>`）、`kubeconfig.ha`、`source.token`、`snap`、`*.log`
- Create: `docs/k3s-peer-url-multi-server-boundary-evidence.md`

- [ ] **Step 1: 建隔离 HA 拓扑并采双成员快照**

`<TEMP_HA>` 复制 `Vagrantfile` / `vagrant/` / `ansible/`，无 `.git`。`cluster_name: k3s-peerurl-ha`，两台 server：`server-1` `192.168.56.10` / 4GB、`server-2` `192.168.56.11` / 2GB，`addons` 全删；config.yaml.j2 不固定 node-name（用各自 hostname）。确保源 VM 与 Task 2 目标均 poweroff。`vagrant up k3s-peerurl-ha-server-1 k3s-peerurl-ha-server-2`，取 kubeconfig、改 `127.0.0.1` → `192.168.56.10`。

Expected: 2 节点 Ready；`vagrant ssh k3s-peerurl-ha-server-1 -- sudo k3s etcdctl member list` 的 member 数为 2（会变：成员 ID）。

- [ ] **Step 2: 双成员时采快照与 marker**

```bash
export KUBECONFIG="$T/kubeconfig.ha"
kubectl create ns peerurl-drill
kubectl -n peerurl-drill create cm baseline --from-literal=value=T0-HA
kubectl -n peerurl-drill create cm after-snapshot --from-literal=value=T1-HA
vagrant ssh k3s-peerurl-ha-server-1 -- sudo cat /var/lib/rancher/k3s/server/token > "$T/source.token"
chmod 600 "$T/source.token"
vagrant ssh k3s-peerurl-ha-server-1 -- "sudo k3s etcd-snapshot save --name ha-drill-t0 --dir /var/lib/rancher/k3s/server/db/snapshots"
vagrant ssh k3s-peerurl-ha-server-1 -- sudo cat /var/lib/rancher/k3s/server/db/snapshots/ha-drill-t0-* > "$T/snap"
strings "$T/snap" | grep -Eo 'https://[0-9.]+:2380' | sort -u
```

Expected: peer URL 唯一值数量为 2（会变）；落 `$T/phaseA.log`。随后 `vagrant halt k3s-peerurl-ha-server-2` 模拟成员缺失。

- [ ] **Step 3: 单节点恢复的负例观测**

在 server-1 上用快照做权威恢复（显式 `--node-ip=192.168.56.10 --advertise-address=192.168.56.10 --token=<$T/source.token>`，不带绕过开关），`systemctl start k3s`，重拉 kubeconfig。逐项记录：

```bash
kubectl get --raw=/readyz
kubectl get nodes -o wide
vagrant ssh k3s-peerurl-ha-server-1 -- sudo k3s etcdctl member list
vagrant up k3s-peerurl-ha-server-2
kubectl get nodes -o wide
```

Expected（Task 2 设计的“预期不一致”定义）：恢复后 member 数 ≠ 快照中的 2（典型为只剩 1 投票成员），或 server-2 开起来后无法 rejoin/保持 NotReady；即使 `/readyz=ok` 但成员静默塌缩仍算预期不一致。若出现“2 成员都健康且 server-2 能 rejoin”，按 STOP 条件处理：记录边界未被证实，**不**写“已实证 STOP 正确”，不伪造失败。用完删 `$T/source.token`。

> 执行备注：Step 1/3 中的 `k3s etcdctl member list` 在 k3s `v1.30.14+k3s2` 上不可用（无 `etcdctl` 子命令）；实测替代方案为 `apt-get install -y etcd-client` 后用 `/usr/bin/etcdctl` 配 k3s TLS 三件套做成员观测，详见 `docs/k3s-peer-url-multi-server-boundary-evidence.md` §5。

- [ ] **Step 4: 写证据并提交**

创建 `docs/k3s-peer-url-multi-server-boundary-evidence.md`，写清：隔离新建集群、非源派生；一次真实样例（会变）；成员数与 rejoin 双重观测；结论限定为“本 runbook 不适用多 server / quorum，遇事 STOP 并走应用层备份重建”；明确未研究成员变更/quorum 修复、不外推生产 HA 与升级窗口。

```bash
bash scripts/privacy-check.sh && git diff --check
git add docs/k3s-peer-url-multi-server-boundary-evidence.md
git commit -m "docs: evidence for multi-server STOP boundary"
```

- [ ] **Step 5: 按固定顺序清理并恢复源**

```bash
vagrant destroy -f k3s-peerurl-ha-server-1 k3s-peerurl-ha-server-2
VBoxManage list vms | grep -qi k3s-peerurl && exit 1
rm -rf /tmp/opencode/k3s-peerurl-cred-s1-20261130 /tmp/opencode/k3s-peerurl-cred-ha-20261130
```

确认 `.10` / `.11` 无目标占用后，回源目录 `vagrant up k3s-demo-server-1 k3s-demo-agent-1`，用仓库 `kubeconfig` 核对：2 节点 Ready、4 个 Kyverno deploy `1/1`、`kyverno-svc` endpoints 非空、受管 webhook 7V+3M、无 `peerurl-drill` namespace。输出落仓库外 `/tmp/opencode/k3s-peerurl-cred-source-check.log`（不入库，仅执行时核对）。任一不符 → STOP 并报告，不擅自修复源。

---

### Task 4: runbook 收口、backlog 与最终门禁

**Files:**
- Modify: `docs/k3s-peer-url-mismatch-recovery-runbook.md`（状态行、S1 处置、边界、证据链接）
- Modify: `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`（交叉链接）
- Modify: `docs/tutorial-review-backlog.md`（本地，不提交）
- 必要时 Modify: Task 2 证据文档（仅在 Step 5 全通过时给 runbook 加 S1 条件分支）

- [ ] **Step 1: 更新 runbook 与已有证据**

状态行追加两份新证据；S1 行按 Task 2 实测结果二选一：对齐未证明 → 保持“一律 STOP、不改快照 db”，注明已实证；对齐全部通过 → 增加一条**仅限隔离/单节点、快照身份与 IP 显式对齐**的条件分支，并写明禁止 `-p`、不得外推多 server。边界段把“S1 与多 server 仍未演练”改为“已演练并给出边界证据”，保留“不覆盖成员变更/quorum 修复/真实升级窗口”。在旧证据文档末尾加两行交叉链接。

- [ ] **Step 2: 更新本地 backlog（不提交）**

在集群升级项补记：S1 与多 server 边界证据已落盘、升级整体仍 NO-GO、真实窗口另行安排。确认 `git status` 中 backlog 不出现。

- [ ] **Step 3: 最终门禁与提交**

```bash
bash tests/run-all.sh && bash scripts/privacy-check.sh && git diff --check
git add docs/k3s-peer-url-mismatch-recovery-runbook.md docs/k3s-peer-url-mismatch-recovery-drill-evidence.md docs/k3s-peer-url-s1-drill-evidence.md docs/k3s-peer-url-multi-server-boundary-evidence.md
git commit -m "docs: close peer URL runbook credibility gaps"
```

Expected: 门禁全绿；`git status --short` 干净；未 push。

- [ ] **Step 4: 全分支新上下文评审**

按 `executing-plans` 的要求生成 review package 并派新上下文评审者只读检查本计划 BASE..HEAD 的全部提交；记录 Critical/Important/Minor 与 Ruling 到 ledger。存在 Critical/Important 才回到对应 Task 修复。

- [ ] **Step 5: 收尾**

调用 `finishing-a-development-branch`，在用户选择前不 push。
