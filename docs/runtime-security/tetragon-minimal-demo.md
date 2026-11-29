# 运行时安全轻量评估与最小 demo（Tetragon eBPF）

> 日期：2026-11-29  
> 集群：k3s-demo，`v1.30.14+k3s2`，server-1 + agent-1（2c/4GB 各）  
> 范围：隔离 namespace `runtime-security-demo`，Tetragon DaemonSet 钉在 agent-1，不启用 K8s API/TracingPolicy CRD，验证后清理  
> 定位：补第 53 章 §4.6 “运行时检测未安装”的缺口。只验证“内核前置条件 + 一条真实进程事件”，不产出生产规则集，不做常驻部署

## 1. 选型与前置条件

| 方案 | 内核依赖 | 本次可行性 |
|---|---|---|
| Tetragon（CO-RE） | BTF + bpf syscall，无需匹配内核头文件 | **选它**：VM 内核自带 BTF，镜像内已带多版本 bpf object |
| Falco（kernel module） | 需编译/匹配 `$(uname -r)` 内核模块 | 否：校内核头文件/编译模块超出轻量范围 |
| Falco（eBPF probe） | 需 BTF 或生成 probe | 可行但组件更多（falco + falcosidekick），本次不展开 |

前置条件实测（agent-1）：

```text
$ ls -l /sys/kernel/btf/vmlinux
-r--r--r-- 1 root root 5277380 Nov 29 10:16 /sys/kernel/btf/vmlinux
$ uname -r
5.15.0-160-generic
$ grep -E "CONFIG_DEBUG_INFO_BTF|CONFIG_BPF_SYSCALL" /boot/config-$(uname -r)
CONFIG_BPF_SYSCALL=y
CONFIG_DEBUG_INFO_BTF=y
CONFIG_DEBUG_INFO_BTF_MODULES=y
```

部署前余量：server-1 CPU 65% / 内存 75%，agent-1 CPU 5% / 内存 24%（`kubectl top node`）。因此钉 agent-1。

## 2. 部署清单（内联）

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: runtime-security-demo
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: tetragon
  namespace: runtime-security-demo
---
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: tetragon
  namespace: runtime-security-demo
spec:
  selector:
    matchLabels: {app: tetragon}
  template:
    metadata:
      labels: {app: tetragon}
    spec:
      nodeSelector:
        kubernetes.io/hostname: k3s-demo-agent-1
      hostPID: true
      serviceAccountName: tetragon
      containers:
        - name: tetragon
          image: quay.io/cilium/tetragon:v1.5.0
          imagePullPolicy: IfNotPresent
          args:
            - --enable-tracing-policy-crd=false
            - --export-filename=/dev/stdout
          securityContext:
            privileged: true
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {cpu: 500m, memory: 512Mi}
          volumeMounts:
            - {name: bpf-maps, mountPath: /sys/fs/bpf}
            - {name: proc, mountPath: /proc}
            - {name: sys, mountPath: /sys}
            - {name: lib-modules, mountPath: /lib/modules, readOnly: true}
      volumes:
        - {name: bpf-maps, hostPath: {path: /sys/fs/bpf, type: DirectoryOrCreate}}
        - {name: proc, hostPath: {path: /proc, type: Directory}}
        - {name: sys, hostPath: {path: /sys, type: Directory}}
        - {name: lib-modules, hostPath: {path: /lib/modules, type: Directory}}
```

关键点：`--enable-tracing-policy-crd=false` 避免创建 CRD 和 RBAC；默认只输出 `process_exec` / `process_exit`，不做策略拦截，因此**不会影响集群写入路径**（与 Kyverno 的 `failurePolicy=Fail` 不同）。

## 3. 触发与证据

触发 Pod（`busybox:1.36`，钉 agent-1）执行 `echo TRIGGER_BEGIN; id; echo TRIGGER_DONE; sleep 300`。Tetragon ready 后再 apply。

```bash
kubectl apply -f <上面的部署清单>
kubectl -n runtime-security-demo rollout status ds/tetragon --timeout=240s
kubectl apply -f <触发 Pod 清单>
kubectl -n runtime-security-demo logs ds/tetragon --tail=400 | grep '"binary":"/bin/id"'
```

- DaemonSet：`1/1 Running`，Pod 落在 `k3s-demo-agent-1`；启动日志含 `Perf ring buffer ...`、`Listening for events...`，BPF 加载成功。
- 捕获到 `/bin/sh -c "echo TRIGGER_BEGIN\nid\n..."` 及其子进程 `/bin/id` 的 `process_exec` / `process_exit`；同时能看到宿主机 `k3s`/`iptables`、nginx Pod 的 exec 事件，说明观测覆盖了节点与容器进程。
- 脱敏样本：`docs/runtime-security/tetragon-process-exec-sample.json`。未脱敏原始行仅存于 gitignore 的 `logs/runtime-security-demo/trigger-process-exec.raw.jsonl`。
- 资源实测（空闲态）：`kubectl -n runtime-security-demo top pod` → Tetragon **1m CPU / 57Mi 内存**；agent-1 **112m CPU(5%) / 956Mi(24%)**。对 2c/4GB 节点可接受。
- 时间戳、Pod 名（`tetragon-fsstc`）、PID、exec_id、容器 ID 每次运行**会变**，文档中只保留一条真实样例。

### 踩坑

1. 集群内 `quay.io/cilium/tetragon:v1.5.0` 拉取长时间停在 `Pulling`（>2 分钟），Pod 一直 `ContainerCreating`。按项目既有做法处理：宿主机 `docker pull` → `docker save ... | vagrant ssh k3s-demo-agent-1 -c 'sudo k3s ctr images import -'` → 删除 Pod 重新调度从本地 cache 拉取。
2. 镜像内 `/var/lib/tetragon` 自带多内核版本 bpf object（CO-RE 回退用），**不要**用 hostPath 覆盖它；只挂 `/sys/fs/bpf`、`/proc`、`/sys`、`/lib/modules`。
3. 必须 `privileged: true` + `hostPID: true` 才能加载 BPF 并关联节点进程，安全风险高，只能隔离 namespace 短时间跑。
4. 默认导出是“发生了什么”，不是“告警”。要检测敏感文件访问/逃逸，还需另写 `TracingPolicy`（LSM/kprobe），本次未做。

## 4. 生产化评估（未做，但结论明确）

| 维度 | 本次 demo | 生产建议 |
|---|---|---|
| 驱动 | CO-RE + 节点 BTF，无需内核头文件 | 优先 CO-RE；老内核无 BTF 再评估 Falco kernel module |
| 策略 | 无 TracingPolicy，只输出默认 exec/exit | 用 `TracingPolicy`/`TracingPolicyNamespaced` 版本化纳管，先 Audit 后 Enforce |
| 采集 | stdout，`kubectl logs` 看 | tetragon gRPC/JSON export → Fluent Bit/Vector → Loki/ES；按 namespace 分流 |
| 告警 | 无 | Prometheus exporter 指标 + 规则；与 47 章 Alertmanager、36 章 Runbook 串起来 |
| 覆盖 | 进程 exec/exit | exec、文件访问（LSM）、网络、capability、容器逃逸特征 |
| HA | 单 Pod，仅 agent-1 | 每节点 DaemonSet；注意 `nodeSelector` 别把覆盖缩到单节点 |
| 成本 | 1m CPU / 57Mi（空闲） | 按每节点常驻 ~100Mi 起，事件量上来后需聚合/采样与 retention |
| 权限 | privileged + hostPID | 单独 SA/PSD 白名单，审计谁能在该 namespace 调度特权 Pod |

**当前集群结论**：可在隔离 namespace 完成一次真实事件验证并清理，不适合常驻。server-1 内存已 75%，常驻 agent 也会随事件量增长；优先在资源更充足的环境做规则集与导出链路PoC。

## 5. 清理

```bash
kubectl delete -f <触发 Pod 清单>
kubectl delete -f <上面的部署清单>
# 或等价：kubectl delete namespace runtime-security-demo
```

已验证：`kubectl get ns runtime-security-demo` 返回 NotFound，无遗留 Pod/ServiceAccount/DaemonSet。镜像缓存 `quay.io/cilium/tetragon:v1.5.0` 留在 agent-1 containerd（可 `sudo k3s ctr images rm quay.io/cilium/tetragon:v1.5.0` 删除，属可逆本地产物）。

## 6. 不做什么

- 不写 TracingPolicy / LSM / kprobe 规则，不做 Enforce 拦截。
- 不部署 Falco、Falcosidekick、Grafana/Loki 导出链路，不改 47/49 章配置。
- 不把这次 demo 当作“运行时安全已上线”：它只证明内核能力可用，规则与告警仍是缺口。
