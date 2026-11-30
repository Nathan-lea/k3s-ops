# Peer URL runbook 多 server 边界负例证据

> 日期：2026-11-30
> 依据：`docs/superpowers/specs/2026-11-30-peer-url-runbook-credibility-design.md`、计划 `docs/superpowers/plans/2026-11-30-peer-url-runbook-credibility.md`
> 结论摘要：在**隔离新建、双成员**的 k3s 集群上，从双成员快照在单节点做权威恢复后，`/readyz=ok` 但 etcd 成员从 2 静默塌缩为 1；被关机的 server-2 重新开机后保持 `NotReady`，日志持续报 `cluster ID mismatch`，无法 rejoin。这与设计 §8.3 的“预期不一致”一致：runbook 的单节点 S1 流程**不适用于多 server / etcd quorum**，遇到此类情况应 STOP 并走应用层备份重建。源 VM 全程关机、源侧未改。

## 1. 环境与隔离不变量

- `<TEMP_HA>`：仓库外演练目录（无 `.git`），只复制 `Vagrantfile`、`vagrant/`、`ansible/`；快照、token、kubeconfig、日志只在 `<TEMP_HA>` / 目标 VM，演练后删除。
- 集群 `k3s-peerurl-ha`：**隔离新建，非源派生**。`server-1` = `192.168.56.10`（4GB）、`server-2` = `192.168.56.11`（2GB），k3s `v1.30.14+k3s2`，embedded etcd，无 addons。
- 源 VM `k3s-demo-server-1` / `k3s-demo-agent-1` 演练期间 `poweroff`；S1 演练目标已销毁；`.10` / `.11` 无其他占用。
- 快照在双成员都 `started` 时采集；随后 `vagrant halt k3s-peerurl-ha-server-2` 模拟成员缺失，再在 `server-1` 上恢复。
- 恢复使用权威命令形状（token 从一次性文件读取，不入库），**未**带 `-p` / `allow_peer_url_mismatch=true`，未改快照 db。

## 2. 一次真实样例（会变）

- etcd 成员 ID、集群 ID、快照名、epoch、sha256、时间戳、节点 AGE 均为一次真实样例（会变）。
- 快照内 peer URL（唯一值数量 2）：`https://192.168.56.10:2380`、`https://192.168.56.11:2380`（会变）。
- marker：`cm/baseline=T0-HA`、`cm/after-snapshot=T1-HA`（会变）。

## 3. 双重观测

### 3.1 快照时（双成员正常）

节点状态：

```text
k3s-peerurl-ha-server-1   Ready   control-plane,etcd,master   192.168.56.10
k3s-peerurl-ha-server-2   Ready   control-plane,etcd,master   192.168.56.11
```

`etcdctl member list`（`etcd-client` apt 包，k3s v1.30 起不再内置 etcdctl）显示 **2 个 started 成员**，peer 地址分别对应 `.10` / `.11`。

### 3.2 单节点恢复后（server-2 仍关机）

```text
kubectl get --raw=/readyz                 -> ok
kubectl get nodes -o wide                 -> server-1 Ready；server-2 仍显示 Ready（快照内陈旧对象）
etcdctl member list                       -> 1 个 started 成员（仅 server-1，.10）
```

这里已经出现设计定义的“**`/readyz=ok` 但成员静默塌缩**”：API 看似健康，但 etcd 投票成员不再是快照中的 2 个。仅凭 `/readyz` 会误判为成功。

### 3.3 server-2 开机 rejoin 后

```text
kubectl get nodes -o wide   -> server-1 Ready；server-2 NotReady（等待 20s 后仍 NotReady）
etcdctl member list          -> 仍只有 1 个 started 成员（server-1）
server-2 k3s service         -> activating（未稳定）
server-2 journalctl -u k3s   -> "request sent was ignored by remote peer due to cluster ID mismatch"
                                local-member-cluster-id / remote-peer-cluster-id 不一致（会变）
```

结论：恢复后的单成员 etcd 与原 server-2 不再是同一集群，server-2 无法 rejoin；两类观测（成员数 + rejoin）都指向预期不一致，**未**出现“2 成员都健康且能 rejoin”的 STOP 反例。

## 4. 边界与处置

- 本证据只支持：runbook 的单节点 S1 流程**不适用多 server / etcd quorum**；遇到多 server 场景应 STOP，按应用层备份重建路径处理，而不是复用单节点恢复。
- 未研究、未验证：etcd 成员变更 / quorum 修复 / 手工重新加入的恢复路径；不提供此类操作建议。
- 不外推到生产 HA 拓扑，也不外推到真实 `1.30 → 1.31` 升级窗口；升级整体仍为 NO-GO，窗口另行安排。
- 录制耗时、AGE、日志行数均不是 RTO 基准（会变）。

## 5. 执行偏离（均为隔离环境适配，未改演练逻辑）

- 计划写 `k3s etcdctl member list`，但本环境 k3s `v1.30.14+k3s2` 的 CLI 无 `etcdctl` 子命令（`k3s --help` 只有 `etcd-snapshot`）；改用隔离 VM 内 `apt-get install -y etcd-client` 后的 `/usr/bin/etcdctl` + k3s TLS 三件套，与教程第 12 章一致。
- 隔离副本的 Vagrantfile provisioner 默认挂在最后一个节点，而 playbook 为 `serial: 1`，导致加入节点先执行并因子节点 token 未就绪失败；演练中临时把 provisioner 切到首个 server 完成初始化，再切回让 server-2 加入。源文件未改。
- `vagrant up k3s-peerurl-ha-server-2` 会触发其 Ansible provisioner，但它没有把 server-2 重新加入恢复后的单成员 etcd（仍 NotReady、cluster ID mismatch），因此 rejoin 失败不是人为制造。

## 6. 源侧与清理

- 源 VM 演练期间均为 `poweroff`，未执行 `--cluster-reset`、未移动 `server/db`、未删 webhook、未缩容 Kyverno。
- 清理顺序：目标 VM → `<TEMP>` / `<TEMP_HA>` → 确认 IP 空闲 → 源 VM 恢复 → 源侧零影响核对（见 Task 3 Step 5）。
