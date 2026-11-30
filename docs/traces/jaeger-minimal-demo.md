# Traces 轻量评估与最小 demo（Jaeger all-in-one + OTLP HTTP）

> 日期：2026-11-29  
> 集群：k3s-demo，`v1.30.14+k3s2`，server-1 + agent-1（2c/4GB 各）  
> 范围：隔离 namespace `traces-demo`，内存存储，验证后清理；不部署 Grafana/Loki/Tempo，不改现有工作负载  
> 定位：补 backlog 中“可观测性缺 Traces”的最小可复现证据，不是生产部署方案

> 说明：backlog 里写的“40 Traces”编号有误——第 40 章是 StatefulSet；Traces 实际属于 47（Metrics/Alerting）与 49（Logs）的可观测性延伸，本文件作为独立评估记录。

## 1. 为什么选 Jaeger all-in-one 做最小 demo

| 方案 | 最小形态 | 存储 | 适合本次目标 |
|---|---|---|---|
| Jaeger all-in-one | 单容器，内置 collector + query + UI | 内存（重启即丢） | **是**：一条 OTLP span 即可证明链路通 |
| Grafana Tempo | 单二进制 + object storage | 依赖 MinIO/S3 | 否：要先解决对象存储，超出轻量范围 |
| OTel Collector + 后端 | Collector Gateway + 后端 | 取决于后端 | 否：组件多，教学集群资源紧张 |

集群余量检查（demo 前）：server-1 CPU 56% / 内存 77%，agent-1 CPU 5% / 内存 29%。因此 Jaeger 用 `nodeSelector` 钉在 **agent-1**，避免把 77% 内存占用的 server 推高。

## 2. 部署清单（内联，按文档创建即可）

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: traces-demo
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: jaeger
  namespace: traces-demo
spec:
  replicas: 1
  selector:
    matchLabels: {app: jaeger}
  template:
    metadata:
      labels: {app: jaeger}
    spec:
      nodeSelector:
        kubernetes.io/hostname: k3s-demo-agent-1
      containers:
        - name: jaeger
          image: docker.io/jaegertracing/all-in-one:1.62.0
          env:
            - name: COLLECTOR_OTLP_ENABLED
              value: "true"
          ports:
            - {containerPort: 4318, name: otlp-http}
            - {containerPort: 16686, name: query}
          resources:
            requests: {cpu: 100m, memory: 128Mi}
            limits: {cpu: 500m, memory: 512Mi}
          readinessProbe:
            httpGet: {path: /, port: query}
            initialDelaySeconds: 5
            periodSeconds: 5
---
apiVersion: v1
kind: Service
metadata:
  name: jaeger
  namespace: traces-demo
spec:
  selector: {app: jaeger}
  ports:
    - {name: otlp-http, port: 4318, targetPort: otlp-http}
    - {name: query, port: 16686, targetPort: query}
```

发 span 的 Job 关键点：**时间戳必须运行时生成**（写死历史时间会落在 Jaeger 默认 1 小时查询窗口外，API 查不到）。Job 在 Jaeger ready 之后才 apply：

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: emit-trace
  namespace: traces-demo
spec:
  backoffLimit: 2
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: curl
          image: docker.io/curlimages/curl:8.11.1
          command: ["sh", "-c"]
          args:
            - |
              set -e
              now=$(( $(date +%s) * 1000000000 ))
              end=$(( now + 50000000 ))
              cat > /tmp/span.json <<JSON
              {"resourceSpans":[{"resource":{"attributes":[
                {"key":"service.name","value":{"stringValue":"k3s-trace-demo"}}]},
                "scopeSpans":[{"spans":[{
                  "traceId":"5B8EFFF798038103D269B633813FC60C",
                  "spanId":"EEE19B7EC3C1B174",
                  "name":"otlp-http-demo-span","kind":2,
                  "startTimeUnixNano":"$now","endTimeUnixNano":"$end",
                  "status":{"code":1}}]}]}]}
              JSON
              curl -sS -X POST -H 'Content-Type: application/json' \
                --data @/tmp/span.json http://jaeger:4318/v1/traces
              echo OTLP_ACCEPTED
```

## 3. 执行与结果

```bash
kubectl apply -f <上面的部署清单>
kubectl -n traces-demo rollout status deploy/jaeger --timeout=240s
kubectl apply -f <上面的 Job 清单>
kubectl -n traces-demo wait --for=condition=complete job/emit-trace --timeout=120s
kubectl -n traces-demo logs job/emit-trace
# {"partialSuccess":{}}OTLP_ACCEPTED

kubectl -n traces-demo run query-trace --image=docker.io/curlimages/curl:8.11.1 \
  --restart=Never --rm -i --command -- \
  sh -c "curl -sS 'http://jaeger:16686/api/traces?service=k3s-trace-demo&lookback=1h'"
```

- Jaeger Pod：`1/1 Running`，落在 `k3s-demo-agent-1`。
- OTLP 写入返回 `{"partialSuccess":{}}`，无错误。
- API 查询结果：**1 个 trace / 1 个 span**，`operationName=otlp-http-demo-span`，脱敏响应见 `docs/traces/jaeger-query-response.json`（时间戳为纪元微秒，会被隐私脚本误判为手机号，故以占位符入库；用上面命令可复现原始输出）。
- 资源实测（空闲态）：`kubectl -n traces-demo top pod` → Jaeger **1m CPU / 8Mi 内存**，远低于 `100m/128Mi` request；`500m/512Mi` limit 对教学足够。

### 踩坑

1. 写死的历史 `startTimeUnixNano` 会让 span 落在查询窗口外：`{"data":[]}`，看起来像“没收到”，实际是查不到。改用 `date +%s` 生成当前时间戳。
2. Job 与 Deployment 一起 apply 会先跑失败（Jaeger 未 ready，`curl: (7) Failed to connect to jaeger port 4318`），耗尽 `backoffLimit`。先等 rollout 完成再建 Job。
3. `COLLECTOR_OTLP_ENABLED=true` 必须显式设置，否则 4318 不接收 OTLP。
4. `kubectl run --rm -i` 的 stdout 末尾会混入 `pod "query-trace" deleted`，解析 JSON 前要截掉。

## 4. 生产化评估（没做，但结论明确）

| 维度 | 本次 demo | 生产建议 |
|---|---|---|
| 存储 | Jaeger 内存，Pod 重启即丢 | Tempo + S3/MinIO，或 Jaeger 后端接 ES/Cassandra；设置 retention |
| HA | 单副本 | 多副本 + Collector Gateway，跨可用区；注意采样率与成本 |
| 采集 | 手工 curl 发一条 span | OTel SDK / Collector sidecar/daemonset 自动注入，统一 resource 属性 |
| 关联 | **未关联**：只有一条独立 span，未与日志/指标共用 `trace_id` | Grafana 里用 exemplar 把 Prometheus 指标与 Tempo trace 串起来（接 47 章）；当前 47/49 只做 metrics+logs 联动，不声称已打通三者 |
| 成本 | 可忽略 | 按 span/天 与保留天数估算对象存储与查询成本，先限定 namespace 再铺开 |

落地顺序建议：先在**单个业务 namespace** 以低采样率试运行 → 打通 metrics/logs/traces 关联 → 再评估对象存储与 HA。当前 2 节点教学集群（server 内存已 77%）不适合常驻部署 tracing 后端，demo 后清理是正确选择。

## 5. 清理

```bash
kubectl delete namespace traces-demo
```

已验证：`kubectl get ns traces-demo` 返回 NotFound；没有遗留 Pod/Service/Job。

## 6. 不做什么

- 不部署 Tempo、OTel Collector、Grafana 或对象存储。
- demo 当时未修改 47/49 章和集群监控配置；2026-11-30 只在 47 §8.1、49 §7.3 与 `00-README.md` 加指向本证据的交叉链接并明确“未打通三者关联”，仍未改集群配置。
- 不把 Jaeger all-in-one 当作生产方案或常驻组件。
