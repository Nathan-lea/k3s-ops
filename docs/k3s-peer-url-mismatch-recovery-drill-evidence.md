# Peer URL mismatch 隔离演练证据

> 日期：2026-11-30  
> 依据：`docs/superpowers/specs/2026-11-30-peer-url-mismatch-recovery-design.md`、计划 `docs/superpowers/plans/2026-11-30-peer-url-mismatch-recovery.md`  
> 结论摘要：runbook 已落盘；第一次裸 `cluster-reset` 未复现 S2（config.yaml 被 k3s 自动读取，`/readyz=ok`），按设计 §6 STOP。随后在**变体演练**中临时中和目标 config.yaml，成功复现 NAT peer URL + token 不一致，并按 runbook 显式参数恢复成功——S2 恢复路径已实证。S1 未演练，升级整体仍 NO-GO。

## 1. 环境与隔离不变量

- `<TEMP>`：仓库外演练目录（无 `.git`），只复制 `Vagrantfile`、`vagrant/`、`ansible/`；快照、token、kubeconfig、db 现场与原始日志只在 `<TEMP>` / 目标 VM，演练后删除。
- 目标 VM：`k3s-peerurl-demo-server-1`（`192.168.56.10`，4GB，无 port forward，拓扑副本无 `addons:`）。
- 目标 k3s node-name 在模板副本中固定为 `k3s-demo-server-1`，与 VM hostname `k3s-peerurl-demo-server-1` 分离，模拟快照身份。
- 源 VM：`k3s-demo-server-1` / `k3s-demo-agent-1` 在 T0 窗口一起短启，采完立即停机；演练全程保持 `poweroff (virtualbox)`。
- 所有目标 kubectl 显式 `KUBECONFIG=<TEMP>/kubeconfig.target`；教学仓库的 `vagrant/`、`ansible/`、根 `kubeconfig` 未作为操作目标。
- 快照内期望 peer URL：`https://192.168.56.10:2380`。

## 2. 一次真实样例（会变）

- 快照名：`<SNAP>` = `peerurl-drill-t0-k3s-demo-server-1-<epoch>`（会变）。
- 快照 sha256：`7e6549aa9bcea6e2535d1600116fe47bfe65ef95988e45572d94fa7d33bd2fec`（会变）。
- 快照内 peer URL（唯一）：`https://192.168.56.10:2380`。
- 源 `cm/baseline`：`T0-old-2026-11-30T09:01:27+08:00`（会变）。
- 源快照后 `cm/after-snapshot`：`T1-new-2026-11-30T09:03:03+08:00`（会变）。
- 目标 fresh 预置 `cm/after-snapshot=TARGET-FRESH`。
- Kyverno endpoints 就绪后（会变）才创建 marker；源侧未删除 webhook、未缩容控制器。
- RTO：不适用（未执行 S2 恢复）；任何后续演练耗时也不作生产基准（会变）。

## 3. 目标 provision 与 preflight

```text
hostname                 = k3s-peerurl-demo-server-1
k3s node name            = k3s-demo-server-1
INTERNAL-IP              = 192.168.56.10
k3s --version            = v1.30.14+k3s2
preflight peer URL       = https://192.168.56.10:2380   (唯一)
/readyz                  = ok
cm/after-snapshot        = TARGET-FRESH
```

Token 对齐记录（明文不入库）：演练为验证对齐，在目标 `config.yaml` **手工追加**了 `token:` 行（`config.yaml.j2` 只给非首节点生成该行，真实首节点拓扑没有）；该行与源 T0 token 哈希一致是这次手工编辑的结果，不是默认拓扑属性。目标 fresh etcd 重建后 `/var/lib/rancher/k3s/server/token` 被 k3s 改写为另一个值。**演练发现**：恢复命令的 `--token` 必须以灾前捕获的源 token 副本为准，既不能依赖首节点 `config.yaml`（无 `token:`），也不能只看被改写的 `server/token` 文件；runbook 已据此修正。

## 4. 第一轮负例：S2 未复现（设计 §6 STOP）

执行的负例命令（不带 `--config` / `--node-ip` / `--advertise-address` / `--token`）：

```bash
sudo k3s server --cluster-reset --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<SNAP>
```

实测输出：

```text
time="..." level=info msg="Managed etcd cluster membership has been reset, restart without --cluster-reset flag now..."
```

启动 k3s 并刷新 kubeconfig 后：

```text
/readyz                  = ok
journal 全文扫描         = 无 "Found ... expect ..."、无 "not a member of the etcd cluster"
恢复后 db peer URL       = https://192.168.56.10:2380   (唯一)
cm/baseline              = T0 值（会变，见 §2）
cm/after-snapshot        = NotFound
```

**失败片段：未取得。** 本 VM 上 k3s 即使未传 `--config`，仍读取了默认 `/etc/rancher/k3s/config.yaml`（node-name 与 node-ip 均来自该文件），设计 §4「CLI 不自动读取 config.yaml」的假设在本环境不成立。按设计 §6：记录现象后 STOP，**不**中和 config.yaml 强行制造失败，**不**执行 S2 恢复命令。

影响：`docs/k3s-peer-url-mismatch-recovery-runbook.md` 的 S2 恢复命令在本轮**未执行、未验证**；它仍是依据 R2 失败样本与跨 minor 彩排证据的人工方案。后续若要实证，需单独评审“中和 config.yaml 的变体演练”。

## 5. 条件化 Kyverno 逃生范围

目标恢复出的 webhook（标签 `webhook.kyverno.io/managed-by=kyverno`）：7 个 validating + 3 个 mutating webhookconfiguration。本轮未触发拦写，因此**未执行删除**；源集群 webhook 全程未改。若后续 S2 恢复中出现 `failed calling webhook ...` / `no endpoints available`，只在目标按标签删除。

源侧清理 `peerurl-drill` namespace 时短暂被源 Kyverno `validate.kyverno.svc-fail` 拦住（`no endpoints available`）；按计划只等待 `kyverno-svc` endpoints 就绪后重试，第 4 次成功（重试次数会变），**未**对源删除 webhook 或缩容控制器。删除前 `cm/after-snapshot` 仍为 T1 值（会变，见 §2），证明源从未被 restore。

## 6. AC 判定

| AC | 结果 | 依据 |
|---|---|---|
| AC0 隔离前置 | PASS | `<TEMP>` 仓库外无 `.git`；目标 VM 名唯一无残留；源两台 poweroff；仓库文件未改 |
| AC1 T0 证据 | PASS | 两源 VM 同启、等 Kyverno endpoints 非空后写 marker；快照+sha256 留 `<TEMP>`；采完两台停机 |
| AC2 目标身份/token | PASS（附注） | node-name/IP/版本一致；config token 与源 token 哈希一致（演练手工写入，见 §3）；`server/token` 被 k3s 改写 |
| AC3 S2 复现 | PASS（变体演练） | 第一次裸 reset 未复现（§4，§6 STOP）；临时中和 config.yaml 后复现 NAT peer URL `https://10.0.2.15:2380` + bootstrap token 不一致（§8） |
| AC4 Runbook 恢复有效 | PASS（变体演练） | 显式 `--node-ip/--advertise-address/--token=<灾前源 token>` 重做 reset 后 `/readyz=ok`、peer URL 唯一 `192.168.56.10`、节点 Ready（§8） |
| AC5 对象回到快照时点 | PASS（§4 来自裸 reset；§8 来自 runbook 恢复） | 两次均为 `baseline` = T0 值、`after-snapshot` NotFound |
| AC6 未绕过守卫 | PASS | 全程未用 `-p` / `allow_peer_url_mismatch`；runbook 明令禁止 |
| AC7 文档闭环 | PASS | runbook + 本证据入库；升级 runbook §0/§7C/§8 加交叉链接；本地 backlog 更新 |
| AC8 清理完成 | PASS | 目标 VM 销毁、`<TEMP>` 删除、无 `k3s-peerurl-*` 残留；源两节点 Ready；源侧临时 namespace 删除；`git status` 无意外残留 |
| AC9 质量门禁 | PASS | `bash scripts/privacy-check.sh` 与 `bash tests/run-all.sh` 均通过 |
| AC10 范围边界 | PASS | 见 §7 |
| AC11 Kyverno 条件逃生 | N/A（附注） | 两次演练目标均存在 7+3 个 webhookconfiguration，写入探针成功、未拦写、未删除；源侧 webhook 全程未改 |

## 7. 结论与边界

- S1（快照层 peer URL 与 `restore_node_ip` 不符）**未演练**；runbook 只给 STOP 与隔离 lab 对齐原则，不改快照 db。
- 多 server / etcd quorum、成员变更、**实际升级窗口**均未覆盖；本演练不能外推为 HA 或生产结论。
- 恢复耗时含排障，非生产 RTO 基准。
- etcd restore **不回滚 PV 数据**；PV 边界实证见 `docs/backup/isolated-etcd-restore-drill.md`。
- `-p` / `allow_peer_url_mismatch=true` 是守卫绕过开关，**不是修复手段**；runbook 明确禁止。
- 已批准的 `docs/superpowers/specs/2026-11-30-peer-url-mismatch-recovery-design.md` 与计划文档中 `TOKEN=$(cat /var/lib/rancher/k3s/server/token)` 的写法已被本演练结果推翻（该路径在目标会被 k3s 改写；首节点 config.yaml 也没有 `token:`）。这两份文件作为历史审批记录保留；后续任何变体演练以修正后的 runbook 的“灾前源 token 副本”为准。
- 升级整体仍 NO-GO（ingress-nginx 1.31、多 server/PV 语义、真实升级窗口未完成）；本轮只交付 peer URL mismatch 的人工依据与隔离证据。

## 8. 变体演练：S2 复现与 runbook 恢复（2026-11-30 追加）

第一轮因 k3s 自动读取默认 config.yaml 未能复现 S2；经用户确认后做了一次**目标专用变体演练**，只在负例前把目标 `/etc/rancher/k3s/config.yaml` 临时改名为 `config.yaml.s2var-saved`（启动 systemd 前改回），其余隔离拓扑、T0 采集、token 副本、清理顺序不变。源集群仍只短启采快照，未改控制面。

复现步骤与实测输出：

```text
# 停 k3s、备份 db、中和 config.yaml 后执行裸 reset
sudo k3s server --cluster-reset --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<SNAP>
```

- reset 日志：`initial-advertise-peer-urls=["https://10.0.2.15:2380"]`、`added-peer-peer-urls=["https://10.0.2.15:2380"]`；恢复后 db 中 peer URL 唯一为 `https://10.0.2.15:2380`。
- 改回 config.yaml 后 `systemctl start k3s` 失败：`Failed to reconcile with temporary etcd: bootstrap data already found and encrypted with different token`。
- 本变体未出现 `Found ... expect ...` 字面日志：失败在 token reconcile 阶段就发生了；S2 的“引导参数漂移”由 NAT peer URL + token 不一致共同体现。

按 runbook 恢复（同一快照，显式参数，token 取灾前源副本）：

```bash
# <source-token-copy> 为恢复前放到目标的一次性源 token 文件，用完删除
sudo sh -c 'TOKEN=$(cat <source-token-copy>); \
  k3s server --cluster-reset --cluster-reset-restore-path=<snapshot-path> \
  --node-ip=192.168.56.10 --advertise-address=192.168.56.10 --token="$TOKEN"'
```

恢复后验收：

```text
/readyz                  = ok
server 节点              = Ready（源 agent-1 的 Ready 状态为快照带回来的陈旧状态，会变）
CoreDNS deploy           = 1/1 Available
db peer URL              = https://192.168.56.10:2380（唯一）
cm/baseline              = T0 值（会变）
cm/after-snapshot        = NotFound
写入探针 cm/write-probe  = 创建/删除成功（Kyverno webhook 未拦写，故未执行条件逃生）
```

- 恢复用 token 是灾前从源捕获的副本（哈希一致，不入库）；恢复后目标 `server/token` 文件哈希与源副本不同（会变），但 `cluster-reset` 带显式 `--token` 后 systemd 启动正常，进一步印证 runbook 不应依赖该文件。
- 用时：从负例 reset 到 `/readyz=ok` 约 2–4 分钟（会变，不含准备与清理）；整轮变体演练含准备/清理约 15–25 分钟（会变），不作生产 RTO 基准。
- 全程未用 `-p` / `allow_peer_url_mismatch`；目标 VM 已销毁、`<TEMP>` 已删除、源两节点 Ready、源侧 `peerurl-drill` namespace 已删除（删除前 `after-snapshot` 仍为 T1 值，证明源未被 restore）。

## 后续交叉链接（2026-11-30）

- S1 快照层不一致的 preflight fail-fast 与隔离单节点对齐实证：`docs/k3s-peer-url-s1-drill-evidence.md`。
- 多 server / quorum 的负例与 STOP 边界：`docs/k3s-peer-url-multi-server-boundary-evidence.md`。
