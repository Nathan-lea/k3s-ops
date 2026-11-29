# Namespace Security Baseline 示例

面向**新业务 namespace** 的最小安全基线模板，源自 kube-bench `k3s-cis-1.7` Section 5 WARN 分拣（`docs/kube-bench/k3s-cis-1.7-section5-triage.md`）和 53 章清单。

## 包含内容

| 文件 | 作用 | 对应检查/章节 |
|---|---|---|
| `namespace.yaml` | PSA labels：enforce baseline，audit/warn restricted | 5.2.1-5.2.13, 39,53 |
| `serviceaccount-default.yaml` | default SA 关闭 token 自动挂载 | 5.1.5/5.1.6, 50,53 |
| `networkpolicy-default-deny.yaml` | 默认拒绝 Ingress/Egress | 5.3.2, 35,53 |
| `networkpolicy-allow-dns.yaml` | 放行 kube-system DNS（53/UDP,TCP） | 35 |
| `limitrange.yaml` | 默认 requests/limits，避免无配额 Pod | 33,34,53 |
| `resourcequota.yaml` | namespace 级资源上限 | 34,53 |
| `workload-example.yaml` | 符合 restricted 审计方向的示例 Deployment | 33,39,53 |
| `kustomization.yaml` | 一次性 apply/cleanup 入口 | - |

## 使用方式

> 这是教学起点模板，不要直接套用 `kube-system` 等系统 namespace。真实业务需按实际流量放行 Ingress/Egress。

```bash
export KUBECONFIG=./kubeconfig

# 应用
kubectl apply -k examples/security-baseline/

# 验证
kubectl get ns security-baseline-demo --show-labels
kubectl -n security-baseline-demo get sa default -o yaml | grep automountServiceAccountToken
kubectl -n security-baseline-demo get networkpolicy
kubectl -n security-baseline-demo get limitrange,resourcequota
kubectl -n security-baseline-demo get pods
```

## PSA 验证（预期拒绝）

```bash
# 应被 baseline 拒绝（privileged）
kubectl -n security-baseline-demo run bad-priv --image=busybox:1.36 --restart=Never --overrides='{"spec":{"containers":[{"name":"bad-priv","image":"busybox:1.36","command":["sleep","3600"],"securityContext":{"privileged":true}}]}}'
```

## 清理

```bash
kubectl delete -k examples/security-baseline/
# 或
kubectl delete ns security-baseline-demo --ignore-not-found
```

## 扩展建议

- 业务 Ingress：增加允许 ingress-nginx/网关命名空间到应用端口的 NetworkPolicy。
- 业务 Egress：仅放行数据库、API、镜像仓库等明确目标；保留 DNS。
- 强化到 restricted enforce：先修复 workload securityContext，再调高 `enforce`。
- Kyverno：用 Audit 模式补充 PSA 未覆盖项，稳定后再 Enforce（43 章）。
