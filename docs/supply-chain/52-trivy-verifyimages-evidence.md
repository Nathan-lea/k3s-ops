# 52 供应链轻量实操证据：Trivy 扫描 + Kyverno verifyImages（Audit）

> 日期：2026-11-29  
> 集群：k3s-demo，`v1.30.14+k3s2`，1 server + 1 agent，embedded etcd  
> 范围：隔离 namespace `supplychain-demo`，仅 Audit，不修改任何既有工作负载或控制面配置  
> 清理：策略与 namespace 在取证后删除（见文末）

## 1. Trivy 漏洞扫描

被扫镜像：`aquasec/kube-bench:v0.10.6`（仓库已在宿主机本地，避免额外拉取）。

```bash
docker save aquasec/kube-bench:v0.10.6 -o ./kb-image.tar
docker run --rm \
  -v "$PWD/kb-image.tar:/image.tar:ro" \
  -v "$PWD/.trivy-cache:/cache" \
  aquasec/trivy:0.58.1 \
  image --cache-dir /cache \
  --db-repository ghcr.io/aquasecurity/trivy-db:2 \
  --input /image.tar --format json
```

> 上面的 `kb-image.tar` / `.trivy-cache` 是临时目录，取证后删除，不入库。

- 脱敏摘要（严重级别计数 + CRITICAL/HIGH 逐项，约 25KB）：`docs/supply-chain/trivy-kube-bench-v0.10.6-summary.json`
  - 原始 JSON 含 Trivy VEX 数据源路径与 SSH key 类型标识（被隐私检查判为敏感串），故只入库 curated 字段；可用上面命令复现完整报告。
- **坑**：Trivy 默认 DB 源 `mirror.gcr.io` 在本环境超时（`connect: connection timed out`）；显式指定 `--db-repository ghcr.io/aquasecurity/trivy-db:2` 后成功，DB 约 138MB。

### 结果摘要

| 严重级别 | 数量 |
|---|---:|
| CRITICAL | 7 |
| HIGH | 115 |
| MEDIUM | 177 |
| LOW | 59 |
| UNKNOWN | 3 |

命中目标：Alpine 3.21.3 基础层、`usr/local/bin/kube-bench`、`usr/local/bin/kubectl`（Go binary）。

代表性 CRITICAL：

| CVE | 组件 | 安装版本 | 修复版本 |
|---|---|---|---|
| CVE-2026-31789 | openssl / libssl3 / libcrypto3 | 3.3.3-r0 | 3.3.7-r0 |
| CVE-2025-68121 | Go stdlib（kube-bench / kubectl） | v1.24.2 | 1.24.13 / 1.25.7 / 1.26.0-rc.3 |
| CVE-2026-33815/33816 | github.com/jackc/pgx/v5 | v5.5.5 | 5.9.0 |

> 判读：这是**教学工具镜像**的历史构建，不是本项目业务镜像；扫描目的是建立“扫描→发现→准入策略”的闭环证据。生产应固定镜像 digest、定期重扫并跟踪修复版本。

## 2. Kyverno verifyImages 验签（Audit 模式）

策略文件：`examples/supply-chain/verify-images-audit-policy.yaml`

关键约束：

| 字段 | 取值 | 原因 |
|---|---|---|
| `spec.validationFailureAction` | `Audit` | 演示不阻断业务；违规只产生警告与 PolicyReport |
| `rules[].match` | 仅 `supplychain-demo` namespace 的 Pod | 缩小爆炸半径，不影响系统/业务命名空间 |
| `mutateDigest` / `verifyDigest` | `false` | Kyverno 校验器要求 Audit 模式下 `mutateDigest=false`；否则策略被拒绝创建 |
| `attestors[].entries[].keys.publicKeys` | Kyverno 官方测试公钥 | 对应 `ghcr.io/kyverno/test-verify-image` 签名 |
| `attestors[].entries[].keys.rekor.ignoreTlog` | `true` | 教学环境避免依赖 Rekor 外网链路；生产不建议忽略 |

> ⚠️ 现有 Kyverno webhook 的 `failurePolicy=Fail`（见 AGENTS.md / 43 章）。本次只是向**已存在**的 Kyverno 增加一条 Audit 规则，未新增控制面组件，也未改变 webhook 失败策略。

### 执行与结果

```bash
kubectl apply -f examples/supply-chain/namespace.yaml
kubectl apply -f examples/supply-chain/verify-images-audit-policy.yaml
kubectl apply -f examples/supply-chain/demo-pods.yaml
```

- 签名镜像 Pod（`ghcr.io/kyverno/test-verify-image:signed`）创建成功，PolicyReport **PASS=1**。
- 未签名镜像 Pod（`ghcr.io/kyverno/test-verify-image:unsigned`）创建时打印 Kyverno 警告：
  `no matching signatures: invalid signature when validating ASN.1 encoded signature` / `unverified image`，PolicyReport **FAIL=1**。
- 两个 Pod 最终都处于 `Running`：**Audit 模式只记录、不拦截**，符合预期。
- PolicyReport 原始输出：`docs/supply-chain/verifyimages-policyreports.yaml`。

### 为什么这是有效证据

- 不是“策略创建成功”而已：签名与未签名两类镜像**实际通过 apiserver**并被 Kyverno 判定，结果一 PASS 一 FAIL。
- 如果改为 `Enforce`，未签名镜像会被 admission webhook 拒绝；本次刻意不开启，避免拦死教学集群。
- 生产落地顺序：先 Audit 观察 → 修正例外/镜像发布流程 → 再对新命名空间 Enforce。

## 3. 清理

```bash
kubectl delete -f examples/supply-chain/demo-pods.yaml --ignore-not-found
kubectl delete -f examples/supply-chain/verify-images-audit-policy.yaml --ignore-not-found
kubectl delete -f examples/supply-chain/namespace.yaml --ignore-not-found
```

验证：`kubectl get clusterpolicy verify-image-supplychain-demo` 与 `kubectl get ns supplychain-demo` 均 NotFound。

## 4. 不做什么

- 不建 Harbor、不引入 cosign 客户端二进制、不生成签名密钥对。
- 不把策略切到 Enforce，不修改既有 Kyverno 策略或 webhook 配置。
- 不把扫描结果解读为“本项目业务镜像有 7 个 CRITICAL”——被扫的是工具镜像。
