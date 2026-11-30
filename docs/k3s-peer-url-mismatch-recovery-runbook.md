# Peer URL mismatch 人工恢复 Runbook（单 server embedded etcd）

> 状态：S1/S2 判定与禁止项有隔离证据；**S2 恢复路径已在变体演练中实证**（2026-11-30 中和目标 config.yaml 复现 NAT peer URL + token 不一致，显式参数恢复 `/readyz=ok`；第一轮裸 reset 未复现并按设计 §6 STOP）；**S1 快照层不一致已实证**：`.10` 目标 preflight fail-fast、快照与 db 未变，另一台隔离单节点 lab 用显式身份/IP 对齐 + 灾前 token 副本从同一快照恢复成功并重启稳定；**多 server 负例已实证**：快照 2 成员、单节点恢复后塌缩为 1，server-2 开机后 NotReady 且 cluster ID mismatch。证据见 `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`、`docs/k3s-peer-url-s1-drill-evidence.md`、`docs/k3s-peer-url-multi-server-boundary-evidence.md`。
>
> 日期：2026-11-30
>
> 适用：本仓库单 server / embedded etcd 拓扑；多 server / HA 不适用（见「边界」）。

## 适用范围与证据来源

本 runbook 只处理「受控 etcd snapshot restore」过程中出现的成员 peer URL 不一致。权威恢复命令始终是：

```bash
sudo k3s server --cluster-reset --cluster-reset-restore-path=<snapshot-path>
```

**不是** `k3s etcd-snapshot restore`；不能用 `k3s-ops.sh restore -p`（`allow_peer_url_mismatch=true`）绕过 fail-fast 当作修复。

依据：`docs/k3s-upgrade-r2-rollback-boundary-evidence.md`（R2 失败样本）、`docs/k3s-cross-minor-1.30-1.31-rehearsal-evidence.md`（显式引导参数后恢复 PASS）、`docs/k3s-cross-minor-1.30-1.31-runbook.md` §7 C、以及隔离演练证据（`docs/k3s-peer-url-mismatch-recovery-drill-evidence.md` S2、`docs/k3s-peer-url-s1-drill-evidence.md` S1、`docs/k3s-peer-url-multi-server-boundary-evidence.md` 多 server 边界）。

## S1 / S2 判定

| 编号 | 现象 | 判定位置 | 处置 |
|---|---|---|---|
| S1 快照层不一致 | 快照 db 内的成员 peer URL 与恢复目标 `restore_node_ip` 不符（典型：`https://10.0.2.15:2380` vs `https://192.168.56.10:2380`） | `k3s-restore.yml` preflight fail-fast；或本地 `grep -aoE 'https://[0-9.]+:2380' <snapshot> \| sort -u` 出现非期望 IP | **STOP 自动化**。不改快照 db；仅当满足下面「S1 条件分支」的全部前提时，才可在**隔离单节点 lab**继续；否则走应用层备份重建。多 server / quorum 一律 STOP。 |
| S2 引导参数漂移 | 快照内容正确、preflight 通过，但 `cluster-reset` 未携带节点引导参数；启动后日志 `this server is a not a member of the etcd cluster. Found [...] = https://<NAT-IP>:2380, expect: [...] = https://<node-ip>:2380`，`/readyz` 非 `ok` | 目标 `journalctl -u k3s` / `/readyz` | 按下面「S2 恢复步骤」处理。 |

### S1 条件分支（仅限隔离单节点 lab）

2026-11-30 隔离演练（`docs/k3s-peer-url-s1-drill-evidence.md`）证明：快照内成员身份（node-name / peer URL）与目标显式引导参数对齐时，可从同一快照恢复成功。要进入此分支必须**同时**满足：

- 目标是**可销毁的单节点隔离 lab**（embedded etcd），不是源集群、不是多 server / etcd quorum、不是真实升级窗口；
- 快照 db 内 peer URL 唯一值与目标 `restore_node_ip` 可显式对齐；快照保持只读，禁止修改其中成员身份或地址；
- 使用灾前捕获的源 token 副本（一次性路径，用完删除，不入库）；
- 先用对齐后的 `restore_node_ip` 跑 `k3s-restore.yml` 的只读 preflight，必须 `rc=0`；**不得**通过 `-p` / `allow_peer_url_mismatch=true` 让不匹配的目标通过；
- 恢复命令与 S2 相同（权威 `cluster-reset` + `--node-ip` / `--advertise-address` + `--token`），不加其他绕过开关。

验收除下面「验收」通用项外，还要求：快照前标记回到 T0、**快照后创建的标记消失**、db 内 peer URL 唯一且对齐、`systemctl restart k3s` 后 `/readyz` 与标记/peer URL 仍稳定。若任一失败 → 维持 STOP，不改快照 db、不反复硬跑。注意「验收」里的 `after-snapshot` 指**快照后创建**的标记；若某标记在快照前创建，它应随快照恢复而存在，不应按 NotFound 判定（见 S1 证据 §4）。

多 server / quorum 不走此分支：负例证据（`docs/k3s-peer-url-multi-server-boundary-evidence.md`）显示 `/readyz=ok` 也可能掩盖 etcd 成员从 2 塌缩为 1，遇事 STOP 并走应用层备份重建。

注意本项目的参数来源：`/etc/systemd/system/k3s.service` 只有 `--config /etc/rancher/k3s/config.yaml`，没有 `--node-ip` 等 CLI 参数；`config.yaml.j2` 也不配置 `flannel-iface`（首节点没有 `token:`）。因此 `ansible/playbooks/k3s-restore.yml` 中从 service 文件 awk 提取参数的逻辑在本项目是空转；**不要照抄 service 文件**。引导参数必须读 `config.yaml`。

token 来源必须是**灾前从源 `/var/lib/rancher/k3s/server/token` 捕获并妥善保存的副本**（内容不入库，恢复前放到目标的一次性路径，用完删除）。本项目的 `config.yaml.j2` 只在非首节点写 `token:`，首节点的 `config.yaml` **没有** `token:` 行；不能用 `grep '^token:' config.yaml` 取 token（会得到空值）。演练发现：目标 fresh etcd 重建后 `/var/lib/rancher/k3s/server/token` 可能被 k3s 改写为另一个值，把它当唯一凭据会让恢复因 token 不一致失败。演练中曾为验证对齐在目标 `config.yaml` 手工追加 `token:`，那是演练特有的改动，不是生产拓扑前提。

负例复现注意：隔离演练中 k3s 即使未传 `--config` 仍会读取默认 `/etc/rancher/k3s/config.yaml`（node-name / node-ip 均来自该文件）。因此“裸 `cluster-reset` 必然产生 NAT peer URL”不是通用前提；若裸命令后 `/readyz=ok`，按 STOP 规则记录，不要强行制造失败。

## S2 恢复步骤

1. **读参数**：在目标上读出 `node-ip`、`advertise-address`（来自 `/etc/rancher/k3s/config.yaml`）；token 取灾前捕获的源 token 副本（本步骤前放到目标的一次性路径 `<source-token-copy>`，用完删除，不写入任何入库文档）。若目标 `config.yaml` 恰有 `token:` 行，只能与源副本交叉校验，不能替代它；首节点默认没有该行。不要把可能被 k3s 改写的 `/var/lib/rancher/k3s/server/token` 当作唯一凭据。没有配置 `flannel-iface` 就不要臆造该参数。
2. **保留现场**：`sudo systemctl stop k3s`；把当前 `/var/lib/rancher/k3s/server/db/etcd` 改名为唯一的 `etcd.bak.peerurl-failed-<epoch>`，记录 journal 中的 `Found ... expect ...` 片段；不要在未备份 db 的情况下重试。
3. **从同一快照重做恢复**：用原快照执行权威命令，显式带上第 1 步的参数：

   ```bash
   sudo sh -c 'TOKEN=$(cat <source-token-copy>); \
     k3s server --cluster-reset --cluster-reset-restore-path=<snapshot-path> \
     --node-ip=<node-ip> --advertise-address=<node-ip> --token="$TOKEN"'
   ```

   `--node-ip` / `--advertise-address` 取第 1 步读到的真实值；`<source-token-copy>` 是第 1 步的灾前源 token 副本（首节点 `config.yaml` 没有 `token:`，不要从它取值）；不得加绕过守卫的开关。
4. **启动并重拉 kubeconfig**：`sudo systemctl start k3s`；`cluster-reset` 会替换 CA，旧的 kubeconfig 会报 `x509: certificate signed by unknown authority`，必须从目标重新拉取 `/etc/rancher/k3s/k3s.yaml` 并把 `127.0.0.1` 换成节点 IP，再用新 kubeconfig 等 `/readyz` → `ok`。
5. **条件清理目标 webhook**：快照可能把 Kyverno `failurePolicy=Fail` webhook 带进目标。若读对象报 `failed calling webhook ...` / `no endpoints available`，**仅在目标**按标签删除：

   ```bash
   kubectl delete validatingwebhookconfiguration,mutatingwebhookconfiguration \
     -l webhook.kyverno.io/managed-by=kyverno
   ```

   未拦写则不删；源集群绝不执行该命令。记录是否实际执行及删除数量。
6. **验收**：按下面「验收」逐项核对；任一失败 STOP，不反复硬跑。

## 验收

```bash
kubectl get --raw=/readyz                         # ok
kubectl get nodes -o wide                         # server Ready
kubectl -n kube-system get deploy coredns         # Available
sudo sh -c "grep -aoE 'https://[0-9.]+:2380' \
  /var/lib/rancher/k3s/server/db/etcd/member/snap/db | sort -u"   # 仅期望 IP
kubectl -n <ns> get cm <baseline>                # 回到快照时点值
kubectl -n <ns> get cm <after-snapshot>          # <after-snapshot> 指快照后创建的标记：应 NotFound；快照前创建的应仍存在（见 S1 证据 §4）
```

同时确认未使用 `-p` 绕过守卫，且 db 备份目录仍在。若 etcd peer URL 输出包含 NAT 网段 IP（如 `10.0.2.15:2380`），视为 S2 未恢复。

## STOP 与禁止项

- S1 先 STOP 自动化；不修改快照 db、不静默继续。只有满足「S1 条件分支」全部前提的隔离单节点 lab 才可在证据下继续；多 server / quorum 一律 STOP。
- 未备份当前 db 不重试；失败 db 现场必须保留。
- `-p` / `allow_peer_url_mismatch=true` 不是修复手段，禁止在本场景使用。
- 恢复后 `/readyz`、节点 Ready、peer URL、marker 任一不符即 STOP，不反复硬跑。
- 不对源集群执行 `--cluster-reset`、移动 `server/db`、删除 webhook 或缩容 Kyverno 控制器；源侧拦写只等待 endpoints 就绪。
- 不把本 runbook 的单 server 成功（含 S1 隔离单节点条件分支）外推到多 server/quorum 或真实升级窗口。

## 边界

- etcd restore **不回滚 PV 数据**；PV 边界实证见 `docs/backup/isolated-etcd-restore-drill.md`。
- 2026-11-30 第一轮裸 `cluster-reset` 未复现 S2（`/readyz=ok`），按设计 §6 STOP；随后变体演练临时中和目标 config.yaml，复现 NAT peer URL + token 不一致，并按上面「S2 恢复步骤」恢复成功（`/readyz=ok`、peer URL 归位、marker 回到 T0）。因此**单 server 的 S2 路径已实证**；详见 `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md` §4 与 §8。
- 2026-11-30 已补 S1 与多 server 的隔离演练与边界证据：S1 在 `.10` 触发 preflight fail-fast、快照/db 未改；隔离单节点 lab 在显式身份/IP 对齐下恢复成功并重启稳定（`docs/k3s-peer-url-s1-drill-evidence.md`）。多 server 负例显示成员静默塌缩与 server-2 无法 rejoin（`docs/k3s-peer-url-multi-server-boundary-evidence.md`）。两者均已演练，但结论仅限隔离 lab。
- 多 server / etcd quorum、成员变更、quorum 修复均未研究；遇到这些情况 STOP 并走应用层备份重建。真实 `1.30 → 1.31` 升级窗口另行安排，升级整体仍为 NO-GO。
- 演练耗时含排障，不是生产 RTO 基准。
- 回到上层决策：`docs/k3s-cross-minor-1.30-1.31-runbook.md` §7 C / §8。
