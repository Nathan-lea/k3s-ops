# Peer URL mismatch 人工恢复 Runbook 与隔离演练设计

> 日期：2026-11-30  
> 状态：设计待评审（未执行）  
> 目标读者：把本设计变成可执行计划的人  
> 前置证据：`docs/k3s-upgrade-r2-rollback-boundary-evidence.md`、`docs/k3s-cross-minor-1.30-1.31-rehearsal-evidence.md`、`docs/backup/isolated-etcd-restore-drill.md`

## 1. 意图与为什么

`docs/tutorial-review-backlog.md` 把 `1.30 -> 1.31` 升级标为 NO-GO，其中一个未完成项是 **peer URL mismatch 的人工恢复 runbook + 演练**。现有材料已经说明了问题与一次成功的手工处置，但还缺两样东西：

1. 一份可交付、可照着执行的 runbook，能区分两类 peer URL 不一致，并明确什么时候继续、什么时候停。
2. 一次**专门的隔离沙箱演练证据**，证明 runbook 在单 server embedded etcd 拓扑上真能走通，而不是只留一句“需人工恢复”。

本设计只补这两样。它不打开升级窗口，也不改教学集群的控制面。

## 2. 目标 / 非目标 / 反目标

**目标**

- 写一份 runbook，区分：
  - **S1 快照层不一致**：快照 db 里的成员 peer URL 与恢复目标 IP/身份不一致，`k3s-restore.yml` preflight 应 fail-fast；
  - **S2 恢复时引导参数漂移**：快照内容本身正确，但 `cluster-reset` 未携带节点的 `--node-ip/--advertise-address/--flannel-iface/--token`，k3s 按默认网卡选出错误 peer URL（R2 样本为 NAT `10.0.2.15:2380`），post-check 失败。
- 在仓库外隔离沙箱里**复现 S2**，按 runbook 恢复，验证节点 Ready、etcd peer URL 回到期望值、对象状态回到快照时点。
- 把 runbook 与演练证据交叉链接到现有升级 runbook / R2 证据 / 隔离恢复证据，并更新本地 backlog 条目。
- 全程保持教学集群不被 restore、不被降级、不被删除 webhook。

**非目标**

- 不做真实 `1.30 -> 1.31` 升级窗口，也不处理 ingress-nginx 1.31 的 NO-GO。
- 不做多 server / etcd quorum / HA 成员变更；不做真实多节点 restore。
- 不演练 S1 的“改 IP 后继续”路径（需要改变节点 IP，风险高于本轮收益）；runbook 只写清 STOP 与回退边界。
- 不重复 PV 数据恢复演练；PV 边界结论直接引用 `docs/backup/isolated-etcd-restore-drill.md`。
- 不在 Harbor、Tempo、Longhorn、Kyverno Enforce 等方向扩展。

**反目标（做了就算失败）**

- 在教学集群上执行 `--cluster-reset`、移动 `server/db`、删除 Kyverno webhook 或临时降级其策略。
- 用 `k3s-ops.sh restore -p`（`allow_peer_url_mismatch=true`）绕过 fail-fast 来“通过”演练。
- 把快照、token、kubeconfig、原始目标日志或宿主机绝对路径写入仓库。
- 演练后残留目标 VM / 临时目录，或把包含排障时间的耗时当生产 RTO 基准。

## 3. 约束（来自已有证据与当前环境，不是猜测）

| 约束 | 事实 | 影响 |
|---|---|---|
| 失败样本已存在 | R2 证据：缺引导参数时日志为 `Found [...]=https://10.0.2.15:2380, expect: [...]=https://192.168.60.10:2380`；跨 minor 彩排中带显式参数后恢复 PASS | S2 可复现、可验证；runbook 的核心恢复动作是把节点引导参数显式传给 `cluster-reset` |
| 快照身份 | 源 server 为 `k3s-demo-server-1` / `192.168.56.10` / `v1.30.14+k3s2`，快照 peer URL 期望 `https://192.168.56.10:2380` | 目标必须在 k3s 配置层对齐 node-name / IP / 版本 / 两个 token 文件；VM 名必须不同 |
| 恢复命令权威 | 第 12/48 章与 `ansible/playbooks/k3s-restore.yml` 一致使用 `k3s server --cluster-reset --cluster-reset-restore-path=<path>`；`k3s etcd-snapshot restore` 不是本项目路径 | runbook 与演练都只用 `--cluster-reset` |
| 现有守卫 | `k3s-restore.yml` 有 snapshot peer URL preflight、`/readyz` 后 etcd peer URL post-check、唯一备份目录；CLI 有 `-i` 与 `-p` | runbook 必须保留 fail-fast，禁止把 `-p` 当修复手段；post-check 是验收依据 |
| 宿主机内存 | 15Gi；两台 4GB 源 VM 运行时剩余不足 | 目标按上次演练的经验用 4GB，且源必须先停；不同时跑第三台大 VM |
| VirtualBox 命名 | VM 名全局唯一，状态在各自工作目录的 `.vagrant` | 目标 VM 用 `k3s-peerurl-demo-server-1`，仓库外临时目录独立 `.vagrant`，绝不碰教学 VM |
| Kyverno | 源有 `failurePolicy=Fail` webhook；目标最小拓扑 provision 时不装 addons，但上次隔离恢复实证：恢复同一份源快照会把 Kyverno webhook 对象带进目标，导致写入被拦 | 源侧短启若被拦写，只等待 endpoints 就绪，不对源降级/删 webhook；**目标侧需条件化逃生**：恢复后若 webhook 存在且拦写，按标签 `-l webhook.kyverno.io/managed-by=kyverno` 删除（仅目标），证据中记录是否实际执行 |
| 证据规范 | AGENTS.md 要求证据落仓库内可追溯路径、非确定值标“会变”、按隐私脚本脱敏 | 原始日志/快照/token/kubeconfig 只在仓库外 `<TEMP>`，演练后删除；入库文档只留脱敏样例 |

## 4. 已决定的方案（设计者的选择，非用户逐项确认的细节）

1. **交付物**
   - 新建 `docs/k3s-peer-url-mismatch-recovery-runbook.md`：决策树 + S2 恢复步骤 + STOP/禁止项 + 与现有 runbook 的边界。
   - 新建 `docs/k3s-peer-url-mismatch-recovery-drill-evidence.md`：隔离演练证据（脱敏、AC 表、会变标注）。
   - 在 `docs/k3s-cross-minor-1.30-1.31-runbook.md` 的 §7 C / §8 加交叉链接；在本地 `docs/tutorial-review-backlog.md` 第 34 行**仅把“peer URL mismatch 人工恢复 runbook+演练”子项标完成**，升级整体仍保持 NO-GO（其余 NO-GO 项原文不动）。该文件由 `.git/info/exclude` 排除，不属于提交范围；AC8 的“`git status` 干净”指无意外残留，已跟踪文件无未提交改动。

2. **Runbook 内容骨架**
   - **S1（快照层不一致）**：preflight 报快照 peer URL 与 `restore_node_ip` 不符 → 停止自动化；只有在隔离 lab 中确认身份/IP 可安全对齐时才重跑，否则走应用层备份重建。不提供“改快照 db”的自动修复。
   - **S2（引导参数漂移）**：`cluster-reset` 后 API/etcd 起不来，日志出现 `Found ... expect ...`；恢复步骤为：
     1. 从**目标实际配置来源**读取引导参数：`/etc/rancher/k3s/config.yaml` 的 `node-ip`/`advertise-address`，server token 从 `/var/lib/rancher/k3s/server/token` 读取（不入库）。本项目 `k3s.service` 只有 `--config /etc/rancher/k3s/config.yaml`，没有 `--node-ip` 等 CLI 参数；`config.yaml.j2` 也不配置 `flannel-iface` 或首节点的 `token`。因此 `k3s-restore.yml` 里从 service 文件 awk 提取参数的逻辑在本项目是**空转**，runbook 必须指向正确来源；本设计只记录该差距，不改代码。
     2. 停 k3s，保留失败后的 db 目录作为现场证据；
     3. 用原快照重新执行 `sudo k3s server --cluster-reset --cluster-reset-restore-path=<path>`，显式带上第 1 步得到的 `--node-ip`、`--advertise-address`、`--token`；没有配置 `flannel-iface` 时不臆造该参数；
     4. 启动 k3s，等 `/readyz`，校验 etcd member peer URL 等于期望 IP、marker 对象符合快照时点；
     5. 任一验收失败则 STOP，不反复硬跑。
   - **禁止项**：`-p` 不是修复手段；不在未备份 db 的情况下重试；不把 S2 的成功当成 S1 或 HA 场景也成立。

3. **演练拓扑与身份**：仓库外临时目录 `<TEMP>`（无 `.git`），独立 Vagrant 状态；目标 VM `k3s-peerurl-demo-server-1`，IP `192.168.56.10`，4GB，无 port_forwards，拓扑副本不含 `addons:`；k3s 配置层 node-name 固定为 `k3s-demo-server-1`，版本、server token 与 node-token 对齐源。**源两台 VM（`k3s-demo-server-1` + `k3s-demo-agent-1`）在 T0 窗口一起短启**：Kyverno 控制器钉在 agent-1，只起 server 会让 marker 创建被 `failurePolicy=Fail` 拦住；等 `kyverno-svc` endpoints 就绪后再创建，采完立即把两台都停机。

4. **演练流程**
   - T0：源集群新建短生命周期 namespace + `cm/baseline`，保存 etcd 快照并记录 sha256；随后创建 `cm/after-snapshot`，停源。
   - 目标 provision 后，在同一 namespace 建 `cm/after-snapshot`（用于证明 restore 会让它消失）。
   - **负例复现**：停目标 k3s、备份 db，执行**裸 `sudo k3s server --cluster-reset --cluster-reset-restore-path=<path>`**——不带 `--config`、不带 `--node-ip/--advertise-address/--token`。k3s CLI 不会自动读取 `/etc/rancher/k3s/config.yaml`（该文件由 systemd 的 `--config` 传入），所以 R2 的 NAT 网卡漂移可以在这里复现；**不需要**改写或中和目标 config.yaml。启动后确认出现 peer URL mismatch（S2），保留日志与 db 现场。若裸命令仍能正常 Ready，按 §6 的 STOP 规则记录并停止，不强行制造失败。
   - **按 runbook 恢复**：带显式引导参数从同一快照重做 `cluster-reset`，启动；**若恢复出的 Kyverno webhook 拦写**，只在目标执行条件化逃生（按标签删除 validating/mutating webhookconfiguration），源侧绝不做。
   - 验收：`/readyz` → `ok`、server 节点 Ready、etcd peer URL 为 `https://192.168.56.10:2380`、`cm/baseline` 存在、`cm/after-snapshot` 消失。

5. **证据与清理**：脱敏命令/输出写入证据文档，非确定值标“会变”；原始快照、db 现场、token、目标 kubeconfig、原始日志只留 `<TEMP>`。清理顺序固定：**销毁目标 → 删 `<TEMP>` → 确认 VM/IP 空闲 → 启动源集群 → 删除源侧短生命周期 namespace**。

6. **不修改教学集群控制面**：源侧 Kyverno webhook、策略、工作负载一律不动；若短启时被 webhook 拦写，只等待 endpoints 就绪后重试，不对源做逃生操作。

### 4.9 隔离不变量（不可妥协）

- **VM 层**：目标 VM 名与教学 VM 绝不重名；启动前后核验 VirtualBox 无 `k3s-peerurl-demo-*` 残留。
- **状态层**：所有 Vagrant 状态、拓扑副本、token、kubeconfig、快照、db 现场都在仓库外 `<TEMP>`；教学仓库的 `vagrant/`、`ansible/`、根 `kubeconfig` 不作为操作目标。
- **凭据层**：目标 kubeconfig 只在 `<TEMP>`，所有 kubectl 显式指定；禁止用主仓库 kubeconfig 操作目标。
- **控制面层**：Kyverno 逃生/删除只在目标做；恢复快照可能把 webhook 对象带进目标，所以这是**条件化步骤**（拦写才执行），不是默认无操作。
- **数据层**：快照与 db 都是拷贝，不挂载源磁盘、不共享 volume。
- **清理层**：顺序固定，任何一步失败优先保证源可恢复；不带着残留进入下一步。

## 5. 验收标准

| # | 验收项 | 判定 |
|---|---|---|
| AC0 | 隔离前置断言通过 | `<TEMP>` 在仓库外且无 `.git`；目标 VM 名唯一、无 port forward；源两台 VM poweroff；教学仓库文件未改 |
| AC1 | T0 证据齐全 | 源**两台** VM 一起短启、等 Kyverno endpoints 就绪后创建 `cm/baseline`，快照与 sha256 均记录在 `<TEMP>`；采完两台立即停机 |
| AC2 | 目标身份与 token 对齐 | node-name/IP/版本与快照一致，两个 token 文件哈希一致；目标 fresh 集群含 `cm/after-snapshot` |
| AC3 | S2 被成功复现 | 缺引导参数的 `cluster-reset` 后 API/etcd 不可用，日志出现 `Found ... expect ...` 类 mismatch；未对源做任何操作 |
| AC4 | Runbook 恢复有效 | 显式引导参数重做 `cluster-reset` 后 `/readyz` → `ok`、节点 Ready、etcd peer URL 等于期望 IP |
| AC5 | 对象状态回到快照时点 | `cm/baseline` 存在、`cm/after-snapshot` 消失 |
| AC6 | 未绕过守卫 | 演练与 runbook 均未使用 `-p`；runbook 明确禁止 `-p` 当修复手段并保留 fail-fast |
| AC7 | 文档闭环 | runbook + 演练证据入库；升级 runbook §7C/§8 加交叉链接；本地 backlog 第 34 行更新 |
| AC8 | 清理完成 | 目标 VM 销毁、`<TEMP>` 删除、无 `k3s-peerurl-*` 残留；源两节点 Ready；源侧临时 namespace 删除；`git status` 干净 |
| AC9 | 质量门禁 | `bash scripts/privacy-check.sh` 通过；`bash tests/run-all.sh` 全通过 |
| AC10 | 范围边界写明 | 证据文档明确 S1 未演练、多 server 未覆盖、无实际升级窗口、耗时不作为生产 RTO |
| AC11 | Kyverno 条件逃生范围正确 | 若目标恢复出 webhook 且拦写，仅在目标按标签删除；源集群 webhook 全程未改；证据记录是否实际执行 |

## 6. 留给执行者决定的部分

- `<TEMP>` 的具体宿主机路径、命令细节、日志截取范围与文件名。
- marker namespace 名称、ConfigMap 名称与截图/日志脱敏粒度（以 `privacy-check.sh` 实测为准）。
- 交叉链接插入的具体措辞与位置（以现有章节行文为准）。
- 负例复现时若失败现象与预期不同（例如仍启动成功），按 STOP 处理并记录，不强行改造成“成功复现”。

## 7. 规模判断

这是一个**带书面设计的项目**：交付两份文档与若干交叉链接，中间包含一次集群级、不可回滚的隔离演练。设计批准后，下一步用 `writing-plans` 生成可执行计划，再按计划逐步执行；不得跳过隔离不变量或 AC 验收。
