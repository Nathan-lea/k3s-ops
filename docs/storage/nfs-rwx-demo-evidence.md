# NFS / RWX 轻量实测（第 54 章配套）

> 日期：2026-11-29  
> 集群：k3s-demo，`v1.30.14+k3s2`，server-1 + agent-1（2c/4GB 各）  
> 范围：隔离 namespace `nfs-rwx-demo`，集群内简易 NFS Server + `nfs-subdir-external-provisioner`，验证后清理；不装 Longhorn/Rook-Ceph，不动 `production/`  
> 结论：**RWX 跨节点读写已验证**——server-1 与 agent-1 上的两个 Pod 写各自文件后，都成功读到对方文件

## 1. 前置条件与踩坑（都是实测撞出来的）

| 项 | 现象 | 处理 |
|---|---|---|
| nfsd 内核模块 | 默认未加载，但 `nfsd.ko` 在 VM 里存在 | privileged Pod 可自动加载，无需手动 `modprobe` |
| `mount.nfs` helper | kubelet 报 `bad option; ... you might need a /sbin/mount.\u003ctype\u003e helper program` | **两个节点**都要装 `nfs-common`（`sudo apt-get install -y nfs-common`） |
| NFS Server 地址 | 用 Service DNS `nfs-server.nfs-rwx-demo.svc.cluster.local` 挂载报 `Resource temporarily unavailable`；节点上 `getent hosts` 解析不到 | 改用 Service **ClusterIP**（见下文 `<NFS_SVC_CLUSTERIP>`）；节点 DNS 不解析 cluster domain |
| Provisioner 镜像 | `registry.k8s.io/sig-storage/...` 直连 Google 超时，VM `registries.yaml` 只镜像了 `docker.io`/`quay.io` | 用已缓存的 `k8s.m.daocloud.io/sig-storage/nfs-subdir-external-provisioner:v4.0.2` |
| Provisioner 参数 | `--provisioner=...` 报 `flag provided but not defined` | v4.x 用环境变量：`PROVISIONER_NAME` / `NFS_SERVER` / `NFS_PATH`，不要传 flag |
| Leader election | 容器 Running 但日志反复报 `endpoints ... is forbidden`，PV 一直不创建 | 补 namespaced `Role`/`RoleBinding` 给 SA 授 endpoints 的 get/create/update |
| 旧 Pod 卡死 | 改完清单后旧 Pod 卡在 `ContainerCreating` 且 RS 不退出 | `kubectl delete rs -l app=nfs-provisioner`，让 Deployment 重建 |

> 这些不是 k3s 缺陷，而是“集群内自管 NFS”这套组合的集成细节；生产用外部 NAS + 官方 chart 时大部分不会出现。

## 2. 部署清单（关键部分）

完整清单结构如下；`<NFS_SVC_CLUSTERIP>` 需替换为：

```bash
kubectl -n nfs-rwx-demo get svc nfs-server -o jsonpath='{.spec.clusterIP}'
```

### 2.1 NFS Server（privileged，钉 agent-1，NFSv4）

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: nfs-rwx-demo
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nfs-server
  namespace: nfs-rwx-demo
spec:
  replicas: 1
  selector:
    matchLabels: {app: nfs-server}
  template:
    metadata:
      labels: {app: nfs-server}
    spec:
      nodeSelector:
        kubernetes.io/hostname: k3s-demo-agent-1
      containers:
        - name: nfs-server
          image: docker.io/itsthenetwork/nfs-server-alpine:12
          securityContext: {privileged: true}
          env:
            - {name: SHARED_DIRECTORY, value: /exports}
          ports:
            - {containerPort: 2049, name: nfs}
          readinessProbe:
            tcpSocket: {port: 2049}
            initialDelaySeconds: 5
            periodSeconds: 5
          volumeMounts:
            - {name: export, mountPath: /exports}
      volumes:
        - name: export
          hostPath:
            path: /srv/nfs-rwx-demo
            type: DirectoryOrCreate
---
apiVersion: v1
kind: Service
metadata:
  name: nfs-server
  namespace: nfs-rwx-demo
spec:
  selector: {app: nfs-server}
  ports:
    - {name: nfs, port: 2049, targetPort: nfs}
```

镜像内 `/etc/exports` 模板渲染后为：

```text
/exports *(rw,fsid=0,async,no_subtree_check,no_auth_nlm,insecure,no_root_squash)
```

服务端只开 NFSv4（`--no-nfs-version 2 --no-nfs-version 3`），所以 PV 的 `path` 用 `/`。

### 2.2 Provisioner + StorageClass

```yaml
# ServiceAccount: nfs-provisioner（namespace nfs-rwx-demo）
# ClusterRole: persistentvolumes get/list/watch/create/delete/update,
#             persistentvolumeclaims get/list/watch/update,
#             storageclasses get/list/watch, events create/update/patch
# ClusterRoleBinding -> SA
# Role: endpoints get/list/watch/create/update/patch, PVC get/list/watch/update
# RoleBinding -> SA
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nfs-provisioner
  namespace: nfs-rwx-demo
spec:
  replicas: 1
  selector:
    matchLabels: {app: nfs-provisioner}
  template:
    metadata:
      labels: {app: nfs-provisioner}
    spec:
      serviceAccountName: nfs-provisioner
      nodeSelector:
        kubernetes.io/hostname: k3s-demo-agent-1
      containers:
        - name: nfs-provisioner
          image: k8s.m.daocloud.io/sig-storage/nfs-subdir-external-provisioner:v4.0.2
          env:
            - name: PROVISIONER_NAME
              value: k8s-sigs.io/nfs-subdir-external-provisioner-demo
            - name: NFS_SERVER
              value: <NFS_SVC_CLUSTERIP>
            - name: NFS_PATH
              value: /
          volumeMounts:
            - {name: nfs-root, mountPath: /persistentvolumes}
      volumes:
        - name: nfs-root
          nfs:
            server: <NFS_SVC_CLUSTERIP>
            path: /
---
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: nfs-demo
provisioner: k8s-sigs.io/nfs-subdir-external-provisioner-demo
parameters:
  onDelete: delete
  archiveOnDelete: "false"
reclaimPolicy: Delete
volumeBindingMode: Immediate
allowVolumeExpansion: false
```

> StorageClass 故意**不设为默认**，避免影响依赖 `local-path` 的既有章节。

### 2.3 PVC + 双节点写入 Pod

PVC 请求 `ReadWriteMany` / 1Gi / `storageClassName: nfs-demo`。两个 busybox Pod 分别用 `nodeSelector` 钉在 server-1 与 agent-1，启动后各自写 `/data/from-<node>.txt`，再轮询等对方文件出现并打印 `READ_FROM_OTHER_NODE`。

## 3. 执行与真实结果

```bash
kubectl apply -f <2.1 清单>
kubectl -n nfs-rwx-demo rollout status deploy/nfs-server --timeout=300s
NFS_IP=$(kubectl -n nfs-rwx-demo get svc nfs-server -o jsonpath='{.spec.clusterIP}')
# 把 <NFS_SVC_CLUSTERIP> 替换为 $NFS_IP 后 apply <2.2 清单>
kubectl -n nfs-rwx-demo rollout status deploy/nfs-provisioner --timeout=180s
kubectl apply -f <2.3 清单>
```

实测输出（IP / PV 名会变，以占位符标注）：

```text
$ kubectl -n nfs-rwx-demo get pvc
NAME          STATUS   VOLUME                                     CAPACITY  ACCESS MODES  STORAGECLASS
nfs-rwx-pvc   Bound    pvc-<动态UUID>                             1Gi       RWX           nfs-demo

$ kubectl -n nfs-rwx-demo get pods -o wide
NAME                               READY  STATUS   NODE
nfs-provisioner-5d97f49854-gbbcs   1/1    Running  k3s-demo-agent-1
nfs-server-6f95fbf754-gqgnz       1/1    Running  k3s-demo-agent-1
writer-agent1                     1/1    Running  k3s-demo-agent-1
writer-server1                    1/1    Running  k3s-demo-server-1

$ kubectl -n nfs-rwx-demo logs writer-server1
WROTE hello from writer-server1
READ_FROM_OTHER_NODE hello from writer-agent1
-rw-r--r--    1 root     root            25 ... from-agent1.txt
-rw-r--r--    1 root     root            26 ... from-server1.txt

$ kubectl -n nfs-rwx-demo logs writer-agent1
WROTE hello from writer-agent1
READ_FROM_OTHER_NODE hello from writer-server1
```

Provisioner 日志确认动态供给成功：

```text
successfully acquired lease nfs-rwx-demo/k8s-sigs.io-nfs-subdir-external-provisioner-demo
provision "nfs-rwx-demo/nfs-rwx-pvc" class "nfs-demo": succeeded
persistentvolume "pvc-<动态UUID>" saved
```

**判定**：两个 Pod 不在同一节点却看到同一份文件内容 → `ReadWriteMany` 真实可用，不只是 PVC 状态字段显示 RWX。

## 4. 资源与生产边界

- 实测组件：NFS Server + Provisioner 两个 Deployment，各 1 副本，都钉 agent-1；空闲占用很小，但 privileged + 内核 nfsd 使它不是“无副作用”组件。
- 本方案是 **single-point NFS**：NFS Server Pod 重启会丢数据（用 hostPath 时目录还在，但 export 短暂不可用），Provisioner 单副本也无 HA。
- 生产建议：用外部 NAS/商业存储 + 官方 `nfs-subdir-external-provisioner` chart，或 Longhorn/Ceph；评估 NFS 锁语义、性能、权限（root squash）、网络 ACL。当前 2 节点教学集群不适合常驻。
- `local-path` 继续作为默认 StorageClass；本次 `nfs-demo` 是非默认的选择项。

## 5. 清理

```bash
kubectl delete namespace nfs-rwx-demo
kubectl delete clusterrole nfs-rwx-demo-provisioner
kubectl delete clusterrolebinding nfs-rwx-demo-provisioner
kubectl delete storageclass nfs-demo
# agent-1 上的导出目录（可选，确认无数据后）
vagrant ssh k3s-demo-agent-1 -c 'sudo rm -rf /srv/nfs-rwx-demo'
# 若装了 nfs-common 且不再需要，可卸载（可逆）
```

### 清理踩坑（实测）
直接 `kubectl delete namespace` 会卡在 `Terminating`：NFS Server Pod 与 writer Pod 同在一个 namespace，Server 先被删，writer 的 **hard NFS mount** 再也卸载不掉，PVC/PV/Namespace 的 finalizer 连锁卡住（本次卡了 100 分钟）。处理顺序：

```bash
# 1) 两个节点上手动 lazy umount 残留挂载
sudo umount -l /var/lib/kubelet/pods/<uid>/volumes/kubernetes.io~nfs/<pv-name>
# 2) 强制删 Pod
kubectl -n nfs-rwx-demo delete pod --all --grace-period=0 --force
# 3) 若 ns 仍 Terminating，移除 ns finalizer（仅限这个 demo namespace）
kubectl patch ns nfs-rwx-demo -p '{"spec":{"finalizers":[]}}' --type=merge
# 4) 清 PV finalizer 并删除，再删 SC/RBAC
kubectl patch pv <pv-name> -p '{"metadata":{"finalizers":[]}}' --type=merge
kubectl delete pv <pv-name>
kubectl delete storageclass nfs-demo
kubectl delete clusterrole nfs-rwx-demo-provisioner
kubectl delete clusterrolebinding nfs-rwx-demo-provisioner
```

已验证：`kubectl get ns nfs-rwx-demo` 返回 NotFound；`get sc` 只剩 `local-path (default)`；无 nfs 相关 PV/Pod；agent-1 导出目录已删除。这说明**集群内自管 NFS 的清理成本高于部署成本**，生产应优先外部 NAS + 官方 chart。

## 6. 不做什么

- 不改 `local-path` 默认 StorageClass，不装 Longhorn/Rook-Ceph。
- 不修改集群控制面参数，不动 `production/`。
- 不把集群内 privileged NFS Server 当作生产方案。
