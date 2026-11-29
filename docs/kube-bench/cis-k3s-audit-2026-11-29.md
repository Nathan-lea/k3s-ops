# k3s CIS 自动化复核报告（Section 1 + 4.2.9）

> 生成时间：2026-11-29 12:32:21 +0800  
> 取参来源：vagrant / k3s-demo-server-1  
> 原始参数：随报告保存为 `*.args.txt`  
> 说明：只复核 23 项已识别的 k3s 审计适配问题（原 22 项误报 + 原生运行的 1.3.7），不是完整 CIS benchmark；不修改集群配置。

| Check | 组件 | CIS 期望 | 实际参数 | 结果 |
|---|---|---|---|---|
| 1.2.1 | kube-apiserver | --anonymous-auth=false | --anonymous-auth=false | PASS |
| 1.2.4 | kube-apiserver | --kubelet-client-certificate,--kubelet-client-key 均存在 | --kubelet-client-certificate=/var/lib/rancher/k3s/server/tls/client-kube-apiserver.crt; --kubelet-client-key=/var/lib/rancher/k3s/server/tls/client-kube-apis... | PASS |
| 1.2.5 | kube-apiserver | --kubelet-certificate-authority 存在 | --kubelet-certificate-authority=/var/lib/rancher/k3s/server/tls/server-ca.crt | PASS |
| 1.2.6 | kube-apiserver | AlwaysAllow | --authorization-mode=Node,RBAC | PASS |
| 1.2.7 | kube-apiserver | Node | --authorization-mode=Node,RBAC | PASS |
| 1.2.8 | kube-apiserver | RBAC | --authorization-mode=Node,RBAC | PASS |
| 1.2.10 | kube-apiserver | AlwaysAdmit | --enable-admission-plugins=NodeRestriction | PASS |
| 1.2.15 | kube-apiserver | NodeRestriction | --enable-admission-plugins=NodeRestriction | PASS |
| 1.2.16 | kube-apiserver | --secure-port != 0 | --secure-port=6444 | PASS |
| 1.2.17 | kube-apiserver | --profiling=false | --profiling=false | PASS |
| 1.2.24 | kube-apiserver | --service-account-key-file 存在 | --service-account-key-file=/var/lib/rancher/k3s/server/tls/service.key | PASS |
| 1.2.26 | kube-apiserver | --tls-cert-file,--tls-private-key-file 均存在 | --tls-cert-file=/var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt; --tls-private-key-file=/var/lib/rancher/k3s/server/tls/serving-kube-apiserver.key | PASS |
| 1.2.27 | kube-apiserver | --client-ca-file 存在 | --client-ca-file=/var/lib/rancher/k3s/server/tls/client-ca.crt | PASS |
| 1.2.28 | kube-apiserver | --etcd-cafile 存在 | --etcd-cafile=/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt | PASS |
| 1.2.31 | kube-apiserver | ECDHE + GCM/ChaCha20 | tls-cipher-suites: 6 项 ECDHE+GCM/ChaCha20 齐全，无 TLS_RSA/CBC/3DES/NULL/MD5 | PASS |
| 1.3.2 | kube-controller-manager | --profiling=false | --profiling=false | PASS |
| 1.3.3 | kube-controller-manager | --use-service-account-credentials=true | --use-service-account-credentials=true | PASS |
| 1.3.4 | kube-controller-manager | --service-account-private-key-file 存在 | --service-account-private-key-file=/var/lib/rancher/k3s/server/tls/service.current.key | PASS |
| 1.3.5 | kube-controller-manager | --root-ca-file 存在 | --root-ca-file=/var/lib/rancher/k3s/server/tls/server-ca.crt | PASS |
| 1.3.7 | kube-controller-manager | --bind-address=127.0.0.1 | --bind-address=127.0.0.1 | PASS |
| 1.4.1 | kube-scheduler | --profiling=false | --profiling=false | PASS |
| 1.4.2 | kube-scheduler | --bind-address=127.0.0.1 | --bind-address=127.0.0.1 | PASS |
| 4.2.9 | kubelet | --tls-cert-file,--tls-private-key-file 均存在 | --tls-cert-file=/var/lib/rancher/k3s/agent/serving-kubelet.crt; --tls-private-key-file=/var/lib/rancher/k3s/agent/serving-kubelet.key | PASS |

## 汇总

- PASS: 23
- FAIL: 0
- SKIP: 0

结论：本次复核无 FAIL，kube-bench 容器内审计的失败为工具误报。
