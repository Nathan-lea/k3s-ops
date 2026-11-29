# kube-bench k3s-cis-1.7 Section 1 FAIL 人工复核

> 日期：2026-11-29  
> 集群：k3s-demo，`v1.30.14+k3s2`，embedded etcd，server-1 + agent-1  
> 报告：`docs/kube-bench/k3s-cis-1.7-server-2026-11-27.json`（22 FAIL：Section 1 共 21，Worker 4.2.9 共 1）  
> 原始参数证据：`docs/kube-bench/k3s-cis-1.7-section1-raw-args.txt`（从 server-1 本机 `journalctl -u k3s` 抽取的 4 条 `Running kube-*` 日志）

## 结论

**22 个 FAIL 全部为扫描器误报，不是集群配置缺陷。** 手工从 VM 本机 journald 取到的实际组件启动参数满足对应 CIS 检查项；无需修改任何集群配置。

## 误报根因

- kube-bench 容器内的审计命令是 `journalctl -m -u k3s | grep "Running kube-apiserver" | tail -n1 | grep <flag>`。
- 容器通过 hostPath 挂载了宿主机 `journalctl`，但缺少对应共享库（报告中为 `libsystemd-shared-249.so: No such file or directory`，另见 `Error relocating ... journalctl: symbol not found`），因此审计命令直接失败，被记为 FAIL。
- 本报告中有 4 项（1.2.24/1.2.26/1.4.1 等）`reason` 为空、`audit` 有值但 expected 未解析，属于同一类规则适配问题。
- 在 VM 本机直接运行 `sudo journalctl -u k3s --no-pager | grep "Running kube-apiserver"` 可正常得到完整参数行，说明**日志本身存在，只是扫描器取不到**。

> k3s 的 apiserver / scheduler / controller-manager 作为 embedded 组件运行在 `k3s server` 进程内，不像标准 kubeadm 集群那样有独立静态 Pod 日志；任何依赖“进入容器执行宿主机 journalctl”的扫描路径都要先验证该命令在扫描容器内可执行。

## 逐项复核

| Check | CIS 期望 | 实际启动参数（server-1 journald） | 人工判定 |
|---|---|---|---|
| 1.2.1 | anonymous-auth=false | `--anonymous-auth=false` | PASS（扫描器误报） |
| 1.2.4 | kubelet client cert/key | `--kubelet-client-certificate=/var/lib/rancher/k3s/server/tls/client-kube-apiserver.crt; --kubelet-client-key=/var/lib/rancher/k3s/server/tls/client-kube-apiserver.key` | PASS（扫描器误报） |
| 1.2.5 | kubelet-certificate-authority | `--kubelet-certificate-authority=/var/lib/rancher/k3s/server/tls/server-ca.crt` | PASS（扫描器误报） |
| 1.2.6 | authorization-mode != AlwaysAllow | `--authorization-mode=Node,RBAC` | PASS（扫描器误报） |
| 1.2.7 | authorization-mode includes Node | `--authorization-mode=Node,RBAC` | PASS（扫描器误报） |
| 1.2.8 | authorization-mode includes RBAC | `--authorization-mode=Node,RBAC` | PASS（扫描器误报） |
| 1.2.10 | AlwaysAdmit not enabled | `--enable-admission-plugins=NodeRestriction` | PASS（扫描器误报） |
| 1.2.15 | NodeRestriction enabled | `--enable-admission-plugins=NodeRestriction` | PASS（扫描器误报） |
| 1.2.16 | secure-port != 0 | `--secure-port=6444` | PASS（扫描器误报） |
| 1.2.17 | profiling=false | `--profiling=false` | PASS（扫描器误报） |
| 1.2.24 | service-account-key-file | `--service-account-key-file=/var/lib/rancher/k3s/server/tls/service.key` | PASS（扫描器误报） |
| 1.2.26 | tls cert/key | `--tls-cert-file=/var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt; --tls-private-key-file=/var/lib/rancher/k3s/server/tls/serving-kube-apiserver.key` | PASS（扫描器误报） |
| 1.2.27 | client-ca-file | `--client-ca-file=/var/lib/rancher/k3s/server/tls/client-ca.crt` | PASS（扫描器误报） |
| 1.2.28 | etcd-cafile | `--etcd-cafile=/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt` | PASS（扫描器误报） |
| 1.2.31 | strong tls-cipher-suites | `--tls-cipher-suites=TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305,TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305` | PASS（扫描器误报） |
| 1.3.2 | profiling=false | `--profiling=false` | PASS（扫描器误报） |
| 1.3.3 | use-service-account-credentials=true | `--use-service-account-credentials=true` | PASS（扫描器误报） |
| 1.3.4 | service-account-private-key-file | `--service-account-private-key-file=/var/lib/rancher/k3s/server/tls/service.current.key` | PASS（扫描器误报） |
| 1.3.5 | root-ca-file | `--root-ca-file=/var/lib/rancher/k3s/server/tls/server-ca.crt` | PASS（扫描器误报） |
| 1.4.1 | profiling=false | `--profiling=false` | PASS（扫描器误报） |
| 1.4.2 | bind-address=127.0.0.1 | `--bind-address=127.0.0.1` | PASS（扫描器误报） |
| 4.2.9 | kubelet tls cert/key | `--tls-cert-file=/var/lib/rancher/k3s/agent/serving-kubelet.crt; --tls-private-key-file=/var/lib/rancher/k3s/agent/serving-kubelet.key` | PASS（扫描器误报） |

### 说明

- **1.2.16**：实际 `--secure-port=6444`（apiserver 内部端口），外部由 k3s 代理在 6443 暴露；并非 `0`。
- **1.2.31**：`tls-cipher-suites` 仅列出 ECDHE + GCM/ChaCha20 套件，无 CBC/3DES/静态 RSA 密钥交换。
- **1.4.2**：scheduler `--bind-address=127.0.0.1`，与 controller-manager / cloud-controller-manager 一致。
- **4.2.9**：kubelet 的 `--tls-cert-file` / `--tls-private-key-file` 由 k3s 自动生成并管理，日志中可见。

## 后续动作

1. 不改动集群控制面参数；本次复核结论写回 53 章判读。
2. 后续若需自动化基线：优先评估在**宿主机**运行 kube-bench 原生二进制（避开 hostPath `journalctl` 缺库问题），或按 k3s 官方 CIS self-assessment 逐项人工核对。
3. 报告 JSON 因早期脱敏吞掉转义引号导致不可解析，已在本轮修复（`json.loads` 验证通过）。

## 复核命令

```bash
vagrant ssh k3s-demo-server-1 -c "sudo journalctl -u k3s --no-pager | grep -E 'Running (kube-apiserver|kube-controller-manager|kube-scheduler|kubelet)' | tail -4"
```
