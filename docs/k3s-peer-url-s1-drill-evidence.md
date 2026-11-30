# Peer URL S1（快照层不一致）隔离演练证据

> 日期：2026-11-30
> 依据：`docs/superpowers/specs/2026-11-30-peer-url-runbook-credibility-design.md`、计划 `docs/superpowers/plans/2026-11-30-peer-url-runbook-credibility.md`
> 结论摘要：S1 在 `.10` 恢复目标上确实触发 preflight fail-fast，且快照 db 与节点数据目录均未被改动。随后在**另一台全新隔离目标**上，用与快照 peer URL 对齐的显式引导参数和灾前 token 副本，从同一快照恢复成功：`/readyz=ok`、marker 回到快照时点、快照后标记消失、db peer URL 唯一；重启后 `/readyz` / `baseline` / peer URL 仍稳定（快照后标记未在重启后重复核对）。因此**隔离单节点 lab 证明身份/IP 可安全对齐**；该结论只适用于单节点隔离 lab，不外推到多 server/quorum 或真实升级窗口。源 VM 全程关机，源侧未改。

## 1. 环境与隔离不变量

- `<TEMP>`：仓库外演练目录（无 `.git`），只复制 `Vagrantfile`、`vagrant/`、`ansible/`；快照、token、kubeconfig、db 现场与原始日志只在 `<TEMP>` / 目标 VM，演练后删除。
- 快照源：`k3s-peerurl-src-server-1`（`192.168.56.11`，4GB，无 addons）；模板副本把 k3s node-name 固定为 `k3s-demo-server-1`，使快照内成员身份与源拓扑一致。
- 不一致目标：`k3s-peerurl-s1-server-1`（`192.168.56.10`），node-name 同样固定；只跑只读 preflight，不执行恢复。
- 对齐目标：`k3s-peerurl-align-server-1`（`192.168.56.11`），node-name 固定为 `k3s-demo-server-1`，用显式 `--node-ip` / `--advertise-address` 与灾前 token 副本。
- 源 VM：`k3s-demo-server-1` / `k3s-demo-agent-1` 在 T0 前一起关机，演练全程 `poweroff`，恢复源留到多 server 演练收尾。
- token 只存在于 `<TEMP>/source.token` 与目标上的一次性 token 文件（权限 0600），用完删除；未写入任何入库文档。
- 全程未使用 `-p` / `allow_peer_url_mismatch=true`；未对快照 db 做任何写操作。

## 2. 一次真实样例（会变）

- 快照名：`s1-drill-t0-k3s-demo-server-1-<epoch>`（会变）。
- 快照 sha256：`f1bd65d75d45d588930fb396738f33e44663d803edd1dacb9b902a2a88fbc117`（会变）。
- 快照内 peer URL（唯一）：`https://192.168.56.11:2380`。
- `cm/baseline=T0-old`、`cm/after-snapshot=T1-new`（会变）；`cm/post-snapshot=T2-new` 在恢复前临时创建，用于验证快照后状态被丢弃。
- 日志时间戳、恢复耗时、成员 ID 均为一次真实样例（会变）。

## 3. preflight fail-fast（`.10` 目标）

用从 `ansible/playbooks/k3s-restore.yml` 截取到「Preflight - fail on snapshot peer URL mismatch」为止的只读 playbook，传入 `restore_node_ip=192.168.56.10`，**未**带任何 allow 开关：

```text
TASK [Preflight - fail on snapshot peer URL mismatch]
fatal: Snapshot etcd peer URL mismatch risk: snapshot has
  ['https://192.168.56.11:2380'], but restore node expects
  https://192.168.56.10:2380 (restore_node_ip/node_ip).
PLAY RECAP: ok=8 changed=0 unreachable=0 failed=1 skipped=2
```

实测不变量：

```text
目标快照 sha256 = f1bd65d75d45d588930fb396738f33e44663d803edd1dacb9b902a2a88fbc117
<TEMP>/snap sha256 = f1bd65d75d45d588930fb396738f33e44663d803edd1dacb9b902a2a88fbc117
db 目录 = /var/lib/rancher/k3s/server/db/etcd        (无 .bak 改名)
k3s service = active                                (未执行 cluster-reset)
```

结论：runbook S1 的「STOP 自动化、不改快照 db」在隔离环境成立；没有通过改快照或绕过守卫制造成功。

## 4. 隔离 lab 的身份/IP 对齐（`.11` 全新目标）

先用 `restore_node_ip=192.168.56.11` 跑同一只读 preflight，`rc=0 / All assertions passed`。随后执行权威恢复命令（形状如下，token 从一次性路径读取，不入库）：

```bash
sudo systemctl stop k3s
k3s server --cluster-reset \
  --cluster-reset-restore-path=<目标快照> \
  --node-ip=192.168.56.11 --advertise-address=192.168.56.11 \
  --token="$TOKEN"
sudo systemctl start k3s
```

验收逐项结果：

| 检查 | 实测 |
|---|---|
| `kubectl get --raw=/readyz` | `ok` |
| `cm/baseline` | `T0-old`（回到快照时点） |
| `cm/after-snapshot` | `T1-new`（在快照内，故应存在） |
| `cm/post-snapshot` | NotFound（快照后创建的标记被丢弃） |
| db 内 peer URL | 唯一 `https://192.168.56.11:2380` |
| `systemctl restart k3s` 后 | `/readyz=ok`，`cm/baseline=T0-old`，peer URL 仍唯一（`cm/post-snapshot` 的 NotFound 在恢复时已核对，重启后未重复核对） |

计划原文的「`after-snapshot` NotFound」与采集顺序矛盾（该 marker 在快照前创建）；为验证“快照后标记消失”，在目标补建 `cm/post-snapshot` 后从**同一快照**重做一次恢复，确认它被丢弃。这一点已计入 Task 2 的 Ruling。

结论：隔离单节点 lab 中，显式身份/IP 对齐 + 灾前 token 副本可从同一快照恢复成功，且状态与成员信息自洽；可按设计 §8.3 供 runbook 条件分支决策使用。

## 5. 边界

- 单节点、embedded etcd、k3s `v1.30.14+k3s2`；集群为隔离新建，非源派生。
- 不覆盖多 server / etcd quorum、成员变更、真实 `1.30 → 1.31` 升级窗口。
- 不对快照 db 做任何修改；`-p` / `allow_peer_url_mismatch=true` 始终禁止。
- 演练耗时含排障与重复恢复，不是生产 RTO 基准（会变）。

## 6. 源侧与清理

- 源 VM 演练期间均为 `poweroff`，未执行 `--cluster-reset`、未移动 `server/db`、未删除 webhook、未缩容 Kyverno。
- 清理顺序：对齐目标 VM → `<TEMP>` → 确认 IP 空闲；源 VM 恢复与源侧零影响核对留到多 server 演练 Task 3 统一执行。
