# Kyverno fail-closed 逃生演练设计（单 server 隔离环境）

> 日期：2026-11-30
> 状态：待执行；执行方法沿用用户已确认的 `native`（当前会话直接在仓库内执行）

## 1. 背景与目标

AGENTS.md 记录：Kyverno 4 个控制器全部钉在 `agent-1`，webhook `failurePolicy=Fail`。控制器不可用时，被匹配命名空间的**写入会被拦**（不是放行）。现有证据只描述逃生步骤，没有实证：

1. `kubectl -n kyverno scale deploy --all --replicas=0` 后写入是否真的被拦；
2. 按标签删除 webhookconfiguration 是否恢复写入；
3. 控制器恢复到 1 副本后 webhook 是否自愈重建，且写入持续可用。

本轮只回答这三点，不引入生产规则集、不改源集群控制面。

## 2. 范围与非目标

- **做**：独立目标 VM 上装 Kyverno 3.9.1 / v1.19.1，制造控制器缺失 + webhook 仍在的 fail-closed 状态，验证两步逃生与恢复自愈，落证据。
- **不做**：不改源集群任何 webhook、控制器副本数、策略、Rancher/Ingress；不部署生产规则集；不验证多副本 HA 或 NetworkPolicy；不做 1.31 升级。
- **不做**：不把 `-p` / `allow_peer_url_mismatch` 当作任何修复手段（与 peer URL 演练一致）。

## 3. 隔离拓扑

- 目标 VM：`k3s-kyverno-demo-server-1`，复用 `192.168.56.10`，4GB，无 port forward。源两台 VM 演练期间关机以释放 IP 与内存；演练结束后先恢复源，再删源侧临时对象（本轮不在源创建 namespace，故无删除步骤）。
- `<TEMP>`：仓库外临时目录（无 `.git`），只复制 `Vagrantfile`、`vagrant/`、`ansible/`；kubeconfig、快照、日志、原始输出只在 `<TEMP>` / 目标 VM，演练后删除。
- 目标 k3s 身份/版本与源一致；Kyverno 用 chart `3.9.1` / app `v1.19.1`，装时用 `global.nodeSelector` 钉在目标 hostname，避免调度到不存在的 `agent-1`。

## 4. 验收用例（AC）

| AC | 判定 |
|---|---|
| AC0 | `<TEMP>` 无 `.git`；目标 VM 名唯一；源两台 poweroff；仓库文件除证据外无改动 |
| AC1 | 目标 k3s `/readyz=ok`，Kyverno 4 个 deploy Ready，webhook 计数 7 validating + 3 mutating |
| AC2 | 基线：临时 namespace 内 ConfigMap 可创建/删除 |
| AC3 | 负例：控制器缩到 0 且 webhook 仍在时，写入被拦（日志含 `failed calling webhook` 或 `no endpoints available`） |
| AC4 | 逃生第 2 步：按标签删除 webhook 后写入恢复 |
| AC5 | 自愈：控制器恢复到 1 后 webhook 数量回到 10，写入持续 OK |
| AC6 | 源集群未被 restore、未被改 webhook/控制器；恢复后两节点 Ready、Kyverno endpoints 非空 |
| AC7 | 清理：目标 VM 销毁、`<TEMP>` 删除、IP 空闲、源恢复、`git status` 干净（backlog 本地 exclude 除外） |
| AC8 | 证据：仓库内路径、脱敏、非确定性值标“会变”、结论不夸大（只覆盖单 server fail-closed） |
| AC9 | 门禁：`bash scripts/privacy-check.sh` 与 `bash tests/run-all.sh` 通过 |

## 5. 执行顺序（顺序不可反）

1. 停源 → 建 `<TEMP>` → 改目标拓扑 → `vagrant up` 目标。
2. Helm 安装 Kyverno → 等 4 个 deploy Ready → 采 AC1/AC2 基线。
3. 缩容控制器到 0 → 等 endpoints 消失 → 写入探针必须被拦；否则 STOP 并记录未复现，不强行制造失败（沿用 peer URL 演练的设计 §6 原则）。
4. 按标签删 webhook → 写入探针必须成功。
5. 扩回 1 副本 → 等 webhook 回到 10 → 再次写入探针成功。
6. 销毁目标 → 删 `<TEMP>` → 确认 IP 空闲 → 启源 → 等源 Ready/Kyverno endpoints → 确认源 webhook 数量未被改。
7. 写证据 → 门禁 → 提交（不 push）。

## 6. 风险与 STOP 条件

- 镜像拉取失败：STOP，不做绕过镜像源的临时改动；记录为未复现/未完成。
- 缩容后写入未被拦：STOP，不通过手工删 webhook 制造“成功”；证据写明本环境未复现。
- 逃生后写入仍失败：STOP，不再对源做任何恢复动作；目标保持现场直到证据采集完成，然后按序清理。
- 源集群任何时刻都不得执行 `--cluster-reset`、移动 `server/db`、删除 webhook 或缩容控制器。

## 7. 产出

- `docs/k3s-kyverno-fail-closed-escape-evidence.md`（新增，证据与 AC 表）
- `AGENTS.md` / 第 43 章 / 36 章 runbook 视需要加交叉链接（只加链接，不改源集群描述）
- 本地 `docs/tutorial-review-backlog.md` 只记进度，不提交
