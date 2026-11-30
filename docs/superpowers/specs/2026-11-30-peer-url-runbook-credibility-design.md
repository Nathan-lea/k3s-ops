# Peer URL 恢复 runbook 可信度补齐设计

> 日期：2026-11-30
> 状态：待批准；执行方法沿用已确认的 `native`（当前会话直接执行，仓库外 `<TEMP>` + 可销毁目标 VM）

## 1. 意图与为什么

`docs/k3s-peer-url-mismatch-recovery-runbook.md` 目前只有单 server S2 路径有隔离实证：S1（快照层 peer URL 不一致）与多 server / etcd quorum 都只是**声明**“STOP / 不适用”，没有证据。声明本身无法阻止后续操作者在真实故障时即兴改快照硬上。目标是把这两处声明升级为**有实证的边界**，从而提升 runbook 可信度；不安排真实 `1.30 → 1.31` 升级窗口。

## 2. 目标

1. P0：清掉最终评审留下的 4 个小尾巴（文档措辞、临时文件信号清理、测试路径覆盖、日志脱敏增强），一个小提交。
2. S1：在隔离目标 VM 上验证快照 db 内成员 peer URL 与恢复目标 IP 不符时，现行“STOP、不改快照 db”是否为安全正确处置；若隔离 lab 能证明身份/IP 可安全对齐，再决定是否在 runbook 增加条件分支，否则维持 STOP。
3. 多 server：在隔离拓扑上验证“多 server / etcd quorum 不适用本 runbook、遇事 STOP”这一边界确实成立，产出负例证据，不新增多 server 恢复流程。
4. 证据落仓库、脱敏、非确定性值标“会变”，并更新 runbook / 证据文档 / backlog（本地）。

## 3. 非目标 / 反目标

- 不执行真实升级窗口，不改源集群任何控制面、快照、webhook 或拓扑。
- 不扩展 runbook 到多 server 恢复流程；不研究成员变更/quorum 修复方案。
- 不使用 `-p` / `allow_peer_url_mismatch=true` 作为修复捷径。
- 不把隔离目标上的结论外推到生产 HA 或真实升级。
- 不 push，除非用户显式要求。

## 4. 约束

- 源 VM 演练期间关机释放 IP/内存，结束后恢复并核对未改动。
- `<TEMP>` 在仓库外、无 `.git`；kubeconfig、快照、原始日志只在 `<TEMP>` / 目标 VM，演练后删除。
- 证据中的私有 IP 必须在 `scripts/privacy-check.sh` 白名单内（可用 `192.168.56.10/.11/.20`）；不写绝对主机路径。
- 门禁：`bash scripts/privacy-check.sh`、`bash tests/run-all.sh`、`git diff --check`。
- P0 代码改动走 TDD：先写失败测试，再看 RED，再 GREEN。
- `docs/tutorial-review-backlog.md` 仅本地更新，`.git/info/exclude` 保持排除。

## 5. 已决定的做法（构建者按此执行）

- **P0 顺序**：① 36 章措辞条件化 → ② `get-kubeconfig.sh` 加 `trap` 清理 0600 临时文件（成功后解除）→ ③ 测试补 `failed_when` 的 rc=0 与 `not found` 容忍路径 → ④ 日志脱敏扩展到 console 回显与 `token:` / `Bearer` / JSON 形式。四项合成一个 conventional commit，不 push。
- **S1 方法**：在隔离单 server 目标上构造“快照 db 成员 peer URL ≠ restore_node_ip”的状态（优先用可写进白名单的内部 IP 差异，避免 NAT 复杂度），先验证 preflight fail-fast 与“未改快照 db”；再在隔离环境尝试可证明安全的身份/IP 对齐，证不出来就维持 STOP 并把结论写进证据。
- **多 server 方法**：隔离拓扑 2 server（必要时加 1 agent），构造快照成员信息与恢复目标不一致，验证单节点恢复无法满足 quorum / 成员一致性，从而支持“STOP、走应用层备份重建”的边界结论。这是**负例验证**，不是恢复流程开发。
- **清理顺序固定**：目标 VM → `<TEMP>` → IP 检查 → 源 VM 恢复 → Ready / endpoints / webhook 核对。
- **STOP 条件**：快照构造失败、preflight 未按预期失败、多 server 未出现预期不一致、或源集群有任何意外改动 → STOP 并记录，不手工制造“成功”。

## 6. 留给构建者的决策

- 隔离拓扑的具体 IP / 节点名分配，以及是否需要第三方 agent 节点，由构建者在 plan 中确定并保证不撞源集群。
- S1 快照的具体构造命令、preflight 输出摘录形式、证据文件路径由 plan 给出。
- 日志脱敏正则的具体写法由 plan/TDD 给出，必须不破坏现有正常日志输出。

## 7. 产出

- P0 一个本地提交（不 push）。
- S1 + 多 server 设计/计划/隔离演练证据（仓库内路径），runbook 与 AGENTS.md / backlog 的交叉链接与边界更新。
- 最终门禁全绿、源集群恢复原状。

## 8. Builder check 后的决定（执行者的 call，非用户明确指示）

新上下文构建者提出 4 个问题，按“只补可信度、源集群不动、全自包含隔离演练”定为以下做法；每项都会写进 plan 的验收条件：

1. **多 server 快照来源**：全新隔离 2-server 集群（`cluster-init` + join，不装 addons），在双成员就绪时采自己的 snapshot；不复用源集群快照、不做离线合成。证据标明“隔离新建集群，非源派生”，避免把结论外推到生产 HA。
2. **“预期不一致”的可观测定义**：恢复后 `etcdctl member list` 与快照的 2 成员不一致（只剩 1 投票成员），或 server-2 无法直接 rejoin；即使 `/readyz=ok` 但成员静默塌缩为 1，也算预期不一致并记录。若恢复后 2 成员都健康且能 rejoin，则触发 STOP（边界未被证实），不伪造成功。
3. **S1 对齐实验边界**：只在**新的**一次性目标 VM 上用显式 bootstrap 参数（`--node-ip` / `--advertise-address` 与快照 peer URL 对齐）重跑；不改快照 db、不改源集群。验收至少 `/readyz=ok` + 关键 marker/资源存在 + 重启后稳定；达不到就维持 STOP，不加 runbook 条件分支。
4. **源派生制品**：两组演练完全自包含，不需要源 T0 快照 / token / Kyverno endpoint 等待；源 VM 关机只为释放 IP 与内存，恢复后仍按既有零影响清单核对（节点 Ready、endpoints、webhook、无演练 namespace）。
