# Kyverno fail-closed 逃生演练证据（单 server 隔离目标）

> 日期：2026-11-30
> 集群：独立目标 VM `k3s-kyverno-demo-server-1`（单 server，k3s `v1.30.14+k3s2`），Kubernetes 节点名 `k3s-demo-server-1`
> 组件：Kyverno chart `3.9.1` / app `v1.19.1`，控制器用 `global.nodeSelector` 钉在该节点
> 范围：只改目标 VM；源教学集群 VM 演练期间关机，恢复后核对未改动
> 定位：验证 AGENTS.md 记录的“控制器不可用 → 写入被拦 → 两步逃生 → 自愈”是否真实成立；不是生产 HA 方案

## 1. 结论摘要

1. **文档里的步骤①（`scale deploy --all --replicas=0`）会产生“优雅退出”**：Kyverno 在进程退出时**自行删除**所有受管 webhook 配置（v1.9+ 已知行为）。因此单靠缩容到 0 **不会**造成 fail-closed，写入仍成功；步骤②随即成为空操作。AGENTS.md 描述的“写入被拦”实际对应**非优雅**失效（Pod 被强杀 / 节点不可用）而 webhook 残留的情形。
2. 用**非优雅**方式复现后，写入确实被 `validate.kyverno.svc-fail` 拦截，报错 `no endpoints available for service "kyverno-svc"`。
3. 按标签删除 webhook 配置后，写入立即恢复；控制器恢复到 1 副本后，webhook 自愈回归（数量会变，本轮回到 10），写入持续正常。
4. 源集群全程未被缩容、未被删除 webhook、未被改策略；恢复后 2 节点 Ready、4 个 Kyverno 控制器 `1/1`、`kyverno-svc` endpoints 非空、webhook 7 validating + 3 mutating（数量会变）。

> 下图所有时间戳、秒数、轮询次数、webhook 数量均为**一次真实样例，会变**。

## 2. 隔离不变量（AC0）

| 不变量 | 实测 |
|---|---|
| `<TEMP>` 在仓库外、无 `.git` | `NO_GIT_METADATA` |
| 源两台 VM 演练期间关机 | `poweroff / poweroff` |
| 目标 VM 名唯一、独占 `192.168.56.10` | 目标创建前无同名 VM；源已关机 |
| 禁止对源执行 `--cluster-reset` / 删 webhook / 缩容控制器 | 全程未执行；源 `webhook` 数量演练前后均 10（会变） |
| 禁止 `-p` / `allow_peer_url_mismatch=true` 修复捷径 | 未使用 |

## 3. 关键发现：为什么“缩容到 0”没复现 fail-closed

基线（控制器 `1/1`、webhook 10）下，临时 namespace `kyverno-escape-drill` 内 ConfigMap 创建/删除成功。

随后执行文档步骤① `kubectl -n kyverno scale deploy --all --replicas=0`，等 `kyverno-svc` endpoints 为空后再次创建 ConfigMap：**仍然成功**。复查发现 webhook 配置数量从 10 变成 0，即 Kyverno 在优雅退出时已自行清理 webhook。参考 Kyverno 社区记录：[issue #6554](https://github.com/kyverno/kyverno/issues/6554)、[issue #2962](https://github.com/kyverno/kyverno/issues/2962)。

第二个前提问题：目标未安装任何策略时，`kyverno-resource-validating/mutating-webhook-cfg` 虽存在但 **webhooks 列表为空**，ConfigMap 写入根本不经过 Kyverno。为忠实复现源集群（源有 5 条 ClusterPolicy），目标增加了一条**仅用于演练**的最小 ClusterPolicy：Audit 模式、只匹配 `kyverno-escape-drill` 内的 ConfigMap。安装后 resource webhook 出现规则 `configmaps: CONNECT/CREATE/DELETE/UPDATE`，`failurePolicy: Fail`；带 label 的基线写入仍成功。演练结束后该策略和 namespace 随目标 VM 销毁，未进入源集群。

## 4. 一次真实样例（非优雅失效 → 逃生 → 自愈）

### 4.1 非优雅失效（复现 fail-closed）

在控制器 `1/1`、webhook 10、策略已注册 ConfigMap 规则的状态下：

```bash
kubectl -n kyverno delete pod -l app.kubernetes.io/component=admission-controller --grace-period=0 --force
kubectl -n kyverno scale deploy --all --replicas=0
```

> 强杀 Pod 后立刻缩容到 0，避免重建的 Pod 再次“优雅清理”webhook。这是复现真实故障形态，不是手工制造失败。

状态与负例探针：

```text
=== NEGATIVE-ABRUPT 2026-11-30T03:18:55Z (会变: 时间戳) ===
STATE webhooks=10 endpoints=[] (会变)
error: failed to create configmap: Internal error occurred: failed calling webhook "validate.kyverno.svc-fail": failed to call webhook: Post "https://kyverno-svc.kyverno.svc:443/validate/fail?timeout=10s": no endpoints available for service "kyverno-svc"
PROBE_RC=1 (nonzero = write blocked = expected)
RESULT=PASS_FAIL_CLOSED
```

→ **AC3 达成**：控制器不可用且 webhook 残留时，写入被拦（不是放行）。

### 4.2 两步逃生（目标专用）

此时控制器已是 0 副本（步骤①的效果已具备），执行步骤②：

```bash
kubectl delete validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l webhook.kyverno.io/managed-by=kyverno
```

```text
=== ESCAPE STEP2 2026-11-30T03:19:23Z (会变: 时间戳) ===
--- before: webhook count ---
10                      (会变)
--- after: webhook count ---
No resources found
0
--- write probe after escape ---
configmap/probe-escaped created
configmap "probe-escaped" deleted from kyverno-escape-drill namespace
=== ESCAPE_OK ===
```

→ **AC4 达成**：删除 webhook 后写入恢复。

> ⚠️ 该命令只对目标执行。源集群的 webhook 数量演练前后均为 10（会变），未被删除。

### 4.3 自愈（控制器恢复 + webhook 重建）

```bash
kubectl -n kyverno scale deploy --all --replicas=1
```

```text
=== HEAL 2026-11-30T03:19:31Z (会变: 时间戳) ===
DEPLOY_READY after 6 polls (会变)
kyverno-admission-controller    1/1
kyverno-background-controller   1/1
kyverno-cleanup-controller      1/1
kyverno-reports-controller      1/1

=== HEAL_FINAL 2026-11-30T03:20:36Z (会变: 时间戳) ===
WEBHOOK_COUNT=10 (会变)
failurePolicy: Fail rules: [(['configmaps'], ['CONNECT', 'CREATE', 'DELETE', 'UPDATE'])]
--- write probe after full heal ---
configmap/probe-healed-final created
configmap "probe-healed-final" deleted from kyverno-escape-drill namespace
=== HEAL_FINAL_OK ===
```

> `resource-validating` webhook 比其他 webhook 晚约 10–20 秒重建（会变）；期间 webhook 数量曾短暂为 2 / 8，最终回到 10。自愈后再次写入成功 → **AC5 达成**。

## 5. 验收用例（AC）

| AC | 判定 | 结果 |
|---|---|---|
| AC0 | `<TEMP>` 无 `.git`；目标名唯一；源关机；仓库无多余改动 | ✅ |
| AC1 | `/readyz=ok`；4 个 deploy `1/1`；webhook 7V+3M | ✅（数量会变） |
| AC2 | 基线 ConfigMap 可创建/删除 | ✅ |
| AC3 | 非优雅失效时写入被拦 | ✅（优雅缩容未复现，已如实记录） |
| AC4 | 按标签删 webhook 后写入恢复 | ✅ |
| AC5 | 控制器恢复后 webhook 自愈、写入持续 OK | ✅ |
| AC6 | 源未被改动；恢复后节点 Ready、控制器 `1/1`、endpoints 非空 | ✅ |
| AC7 | 目标销毁、`<TEMP>` 删除、IP 空闲、源恢复 | ✅ |
| AC8 | 证据仓库内路径、脱敏、动态值标“会变”、结论不夸大 | ✅ |
| AC9 | `bash scripts/privacy-check.sh` 与 `bash tests/run-all.sh` 通过 | 见提交前门禁 |

## 6. 边界与不做

- 只覆盖**单 server** 目标 + **非优雅**控制器失效；未验证多副本 HA、agent 节点宕机、生产规则集或真实 `1.30 → 1.31` 升级。
- 未把“优雅缩容”误写成 fail-closed；恰恰相反，实测证明它会自清 webhook。
- 未把这条最小 Audit 策略当作生产规则；它随目标 VM 销毁，不在源集群。
- 未执行任何 `-p` / `allow_peer_url_mismatch` 类捷径；未对源做破坏性操作。
- 不宣称“源集群曾处于 fail-closed”——源只是被关机又恢复，webhook 数量与控制器副本数始终未变。

## 7. 清理与源集群状态

- 固定顺序：销毁目标 VM → 删 `<TEMP>` → 确认无同名 VM / IP 冲突 → `vagrant up` 源两节点 → 等 Ready / endpoints。
- 源恢复实测：2 节点 Ready；4 个 Kyverno 控制器 `1/1`；`kyverno-svc` endpoints 非空；webhook 7 validating + 3 mutating（会变）；源上不存在 `kyverno-escape-drill` namespace。

## 8. 交叉链接

- 逃生步骤来源与单点风险说明：`AGENTS.md`「Kyverno」段。
- 排障 Runbook：[36 章](k8s-tutorial/36-Kubernetes故障排查实战Runbook.md)。
- Kyverno 章节：[43 章](k8s-tutorial/43-Kyverno策略引擎.md)。
- 同类隔离演练范式：[peer URL 失配恢复演练证据](k3s-peer-url-mismatch-recovery-drill-evidence.md)。
