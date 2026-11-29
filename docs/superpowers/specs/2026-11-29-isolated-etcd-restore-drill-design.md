# 隔离沙箱 etcd + PV 全量恢复演练设计

> 日期：2026-11-29  
> 状态：设计待评审（未执行）  
> 目标读者：将要把本设计变成可执行步骤的人  
> 修订：已按独立 builder-check 的 6 个问题补全（恢复命令、成员身份/peer URL、PV 落点、token、Kyverno）

## 1. 意图与为什么

第 48 章已经写了 `k3s etcd-snapshot save` 和 `--cluster-reset` 恢复的标准命令，但**没有在隔离环境做过“快照拿来真能恢复”的闭环演练**。第 53 章自己写着“备份没演练过等于没备份”。本次要补的就是这条证据链：

1. 证明从源集群导出的 etcd 快照能在**独立集群**上恢复，业务对象（ConfigMap/PVC/PV）回到快照时点。
2. 用实证划清边界：**etcd 快照不包含 PV 里的数据文件**，应用数据必须单独备份并单独恢复。
3. 把结论固化为可复现证据 + 第 48 章交叉链接，而不是一次性的手工实验。

## 2. 目标 / 非目标 / 反目标

**目标**

- 源集群磁盘保留、停机；目标集群是另一台真实 VM 上的独立 k3s（不是容器、不是同一集群加节点）。
- 在快照时点 T0 同时保存 etcd 快照与 PV 目录副本；T0 之后注入可辨识变更。
- 在目标上恢复 etcd → 验证对象回滚 → 观察 PV 文件仍是新值 → 恢复 PV 副本 → 验证数据回滚。
- 记录 RTO（从开始恢复到验收通过），输出脱敏证据文档。

**非目标**

- 不做多 server / etcd quorum / HA 语义（宿主机 RAM 不够，见 §3）。
- 不在目标集群重建 Rancher、nginx-ingress、Gateway API、Kyverno 控制器或监控栈。
- 不修改源集群的业务工作负载；只在隔离 namespace 建/删演练对象。
- 不把快照、token、kubeconfig、PV 副本入库。

**反目标（做了就算失败）**

- 在源集群上执行 restore，或覆盖源集群的 etcd 数据目录。
- 把含 Secret 材料的快照文件提交到 Git，或让 `scripts/privacy-check.sh` 失败。
- 演练后源集群起不来、或目标 VM 残留占资源。

## 3. 约束（已实测或已有仓库证据，不是猜测）

| 约束 | 事实 | 影响 |
|---|---|---|
| 宿主机内存 | 15Gi 总量；两台 4GB VM 运行时已用 13Gi、仅剩 2.1Gi | 不能同时跑 4 台 VM；目标只能单台 2GB，且源必须先停 |
| 磁盘 | `/` 剩 16G；现有两台 VM vmdk 共 41G（server 28G / agent 13G） | 目标 VM 精简安装；不 `destroy` 源集群；快照/PV 副本放仓库外临时目录 |
| Vagrant 拓扑 | `vagrant/Vagrantfile` 用 `cluster_name + node.name` 作 VM 名；VirtualBox VM 名全局唯一，状态在各自工作目录的 `.vagrant` | 目标必须用**不同的 Vagrant/VirtualBox 名**（`k3s-dr-demo-server-1`），否则会碰/劫持教学 VM；实验在**仓库外的独立临时目录**运行，`.vagrant` 与 `.git` 都不共享 |
| 成员身份 / peer URL | R2 证据：成员名形如 `k3s-r2-lab-server-1-3a1b1527`（node-name + 哈希），peer URL 为 `https://<ip>:2380`；与快照不一致会启动循环，preflight 默认 fail-fast | 目标必须在 **k3s 配置层**对齐源 node-name / IP / token / 版本，但 **VM 名保持不同**；这是身份模拟，不是共享状态 |
| 恢复命令权威 | 第 48/12 章与 `ansible/playbooks/k3s-restore.yml` 一致使用 `k3s server --cluster-reset --cluster-reset-restore-path=<path>`；`k3s etcd-snapshot restore` 不是本项目既定路径 | 本次恢复命令以 `--cluster-reset` 为准，复用 playbook 的 preflight 检查项 |
| k3s token | `/var/lib/rancher/k3s/server/token` 是 server token（Secret 加密/引导），`node-token` 是节点注册 token；第 12 章要求单机迁移“新机用同一 server-token” | 目标必须同时对齐这两个文件；只对齐 `node-token` 不足以解密 Secret |
| Kyverno | 源集群有 `failurePolicy=Fail` webhook，控制器钉在 agent-1；目标单节点没有这些控制器 | 恢复后的目标会被 webhook 卡住写入；必须在目标侧显式删除 webhook（见 §4 第 5 项），且**不得**复用源集群的逃生步骤 |
| 源集群状态 | 用户已停机（`vagrant status` 两台 poweroff） | T0 采集前需短暂启动源集群，采完再停 |

## 4. 已决定的方案（设计者的选择，非用户逐项确认的细节）

1. **目标拓扑：仓库外临时目录 + 不同 VM 名 + k3s 身份模拟**。新建与教学仓库无关的临时目录（记为 `<repo-external-temp>/k3s-dr-drill-YYYYMMDD/`，必须位于教学仓库根目录之外、**不含 `.git`**；具体宿主机路径由执行者按当时环境确定，不写入入库文档），只复制运行所需最小文件集：根 `Vagrantfile`、`vagrant/`（Vagrantfile + nodes.yml）、`ansible/`（playbooks/roles/group_vars/files）、`ansible.cfg`。在该目录内改 `vagrant/nodes.yml`：`cluster_name: k3s-dr-demo`、节点名 `server-1` → VM 名 `k3s-dr-demo-server-1`（与教学 VM 绝不重名），IP 用 `192.168.56.10`（源停机后空闲），内存 2048MB、无 port_forwards；并在此副本里把 k3s-server 角色的 `node-name` 固定为 `k3s-demo-server-1`，使 etcd 成员名与快照一致；token 与版本也对齐源。所有 Vagrant 状态、快照、PV 副本、token、目标 kubeconfig、日志都留在该临时目录。**不共享 `.git`、不共享 `.vagrant`、不修改教学仓库任何文件**。原“同 cluster_name 同 VM 名”和“git worktree”方案均已排除：前者撞 VM 名，后者仍共享 `.git`。
2. **token 对齐**：从源 `server-1` 取 `/var/lib/rancher/k3s/server/token` 和 `server/node-token`，写入目标对应路径，并把目标 `/etc/rancher/k3s/config.yaml` 的 `token:` 设为 server token 值，重启 k3s 后再 restore。token 只在仓库外临时目录中流转，不入库。
3. **T0 采集**：源集群建 namespace `dr-drill` + 1Gi `local-path` PVC + 写标记文件的小 Pod，**用 `nodeSelector` 钉在 `k3s-demo-server-1`**（与目标单节点同名，避免 nodeAffinity 失配）。T0 同时保存 etcd 快照与 PVC 对应的 hostPath 目录副本；标记值带时间戳（会变，同一次演练内可比）。记录 PV 的 `nodePath` 与 PVC UID。
4. **注入变更**：T0 后改 ConfigMap 为新值、覆盖 PV 标记文件为新内容，并验证“新值确实生效”。
5. **目标准备与恢复顺序**：
   - provision 目标 → token 对齐 → 把**已变更**的 PV 目录拷到目标 hostPath（用 T0 记录的 UID 路径预建目录）；
   - 停目标 k3s → 把快照放到目标同一路径 → 执行 `sudo k3s server --cluster-reset --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<快照名>` → 启 k3s；
   - **目标侧**删除 Kyverno webhook（`validatingwebhookconfiguration,mutatingwebhookconfiguration -l webhook.kyverno.io/managed-by=kyverno`），因为目标没有 Kyverno 控制器可自愈；
   - 验 ConfigMap 回滚；验 PV 文件此时仍是**新值**；再把 T0 的 PV 副本拷回目标路径、重建 Pod、验文件回到旧值。
   - 全程按 `k3s-restore.yml` 的思路先做 preflight：版本兼容、快照文件存在、peer URL 与 `restore_node_ip` 一致。
6. **PV 路径**：local-path 的 PV 对象随 etcd 回滚，`nodePath` 含 PVC UID；因身份/IP 一致，目标路径与源一致。执行时以 `kubectl get pv -o yaml` 的实际 `nodePath` 为准，不硬编码。
7. **证据落盘**：脱敏命令/输出写 `docs/backup/isolated-etcd-restore-drill.md`（入库）；原始快照、PV 副本、token、目标 kubeconfig、原始日志全部放仓库外临时目录，演练结束后随目录删除，不入库。非确定性值标注“会变”。
8. **收尾**：在临时目录内 `vagrant destroy k3s-dr-demo-server-1` → 删除整个临时目录 → 启回源集群两台 VM → 验证节点 Ready。

### 4.9 隔离不变量（不可妥协）

- **VM 层**：目标 VM 名必须为 `k3s-dr-demo-server-1`，与教学 VM `k3s-demo-server-1`/`k3s-demo-agent-1` 绝不重名；启动前后都核验 VirtualBox 无同名 VM。
- **状态层**：目标 Vagrant 状态、kubeconfig、nodes 文件、角色模板改动全部在**仓库外临时目录**（无 `.git`）；教学仓库的 `vagrant/nodes.yml`、`ansible/`、根目录 `kubeconfig` 一律不改、不读为操作目标。唯一写回教学仓库的是最终脱敏证据文档（入库）和第 48 章交叉链接。
- **运行时层**：源两台 VM 全程 poweroff；preflight 显式断言。T0 采集是唯一需要短暂启动源集群的窗口，采完立即 halt。
- **凭据层**：目标 kubeconfig 存仓库外临时目录内的 `kubeconfig.target`，所有 kubectl 显式 `KUBECONFIG=...`；禁止用主仓库 kubeconfig 操作目标，也禁止用目标 kubeconfig 操作源。
- **网络层**：目标不配 port_forwards；与源共享 host-only 网段，但 IP 与源相同且源停机，不存在并发冲突。若要求网段也完全分离，则需放弃 peer URL 兼容并先补齐人工恢复 runbook（本次不做，风险高）。
- **控制面层**：Kyverno 逃生/删除动作只在目标执行；源集群的 webhook、策略、工作负载全程不动。
- **数据层**：快照与 PV 都是**拷贝**，不挂载源 VM 磁盘、不共享 volume；源磁盘只读读取一次。
- **清理层**：顺序固定为「销毁目标 → 删临时目录 → 确认 VM 名/IP 释放 → 才启动源」；任何一步失败优先保证源可恢复。

## 5. 验收标准

| # | 验收项 | 判定 |
|---|---|---|
| AC0 | 目标 k3s 身份与源一致（node-name/IP/k3s 版本），VM hostname 保持不同，peer URL preflight 通过 | 目标 k3s node-name/IP/版本与源记录一致、VM hostname 为 `k3s-dr-demo-server-1`；preflight 未 fail-fast |
| AC1 | T0 快照与 PV 副本都已保存到仓库外临时目录并记录校验值 | 文件存在且大小非零 |
| AC2 | T0 后变更已生效 | ConfigMap 新值可读、PV 文件新内容可读 |
| AC3 | 目标 etcd restore 成功 | 目标上 ConfigMap 回到 T0 旧值、新值消失；PVC/PV 对象存在 |
| AC4 | PV 边界被实证 | restore 后磁盘上的 PV 文件**仍是 T0 后的新值** |
| AC5 | PV 数据恢复 | 拷回 T0 副本后，标记文件内容回到 T0 旧值 |
| AC6 | 目标集群可用 | 节点 Ready、CoreDNS Ready、演练 Pod 能读到旧标记；Kyverno webhook 已在目标侧清除 |
| AC7 | RTO 有记录 | 从开始 restore 到 AC6 的时间，标注“会变” |
| AC8 | 清理完成 | 目标 VM 已销毁且临时目录删除；源集群重启且节点 Ready；教学仓库 `git status` 仅含最终证据文档 |
| AC9 | 文档闭环 | 证据文档入库；第 48 章加交叉链接；`privacy-check.sh` 通过 |
| AC10 | 隔离前置断言 | 临时目录在仓库外且无 `.git`、目标 VM 名唯一、源两台 VM poweroff、教学仓库文件无改动、目标无 port forward |
| AC11 | 源集群零写入 | 除 T0 的 `dr-drill` namespace 外，源集群对象无变化；演练后该 namespace 已删除 |
| AC12 | 清理顺序 | 目标 VM 已销毁后才启动源；`vagrant status` 显示源 Ready、无 `k3s-dr-demo-*` 残留 |

## 6. 留给执行者决定的部分

- 具体命令顺序、脚本文件名、日志截取方式。
- 源集群建 `dr-drill` 对象时若被 Kyverno 拦截，采用何种放行方式（改 namespace 标签优先级最高；临时降级 webhook 需按第 43 章逃生步骤并恢复）。
- 仓库外临时目录的创建/删除路径与 Vagrant 状态清理的具体命令。
- 证据文档里哪些原始行需要进一步脱敏（按 `scripts/privacy-check.sh` 实测结果调整）。

## 7. 规模判断

这是一个**带书面设计的项目**，不是一次简单命令。设计批准后，下一步用 `writing-plans` 生成可执行计划，再按计划执行；执行本身包含集群级/不可逆操作，必须严格按 AC 逐项验收，不得跳过隔离边界。
