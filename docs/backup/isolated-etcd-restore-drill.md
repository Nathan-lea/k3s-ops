# 隔离 etcd 恢复演练证据（含 PV 边界）

> 本文记录一次**与教学集群完全隔离**的 etcd + PV 恢复演练。所有演练产物位于仓库外临时目录 `<TEMP>`，演练结束后已删除；仓库内只保留本文（脱敏）。
>
> 标注“会变”的值为**一次真实样例**，重跑必然不同，不代表固定配置。

## 1. 实测环境与隔离拓扑

| 项 | 值 |
|---|---|
| 源集群 | `k3s-demo-server-1` (192.168.56.10) + `k3s-demo-agent-1` (192.168.56.20)，v1.30.14+k3s2，嵌入式 etcd |
| 目标 VM | `k3s-dr-demo-server-1`，192.168.56.10，2c/4GB（演练中由 2GB 上调，见 §5），无 port forward |
| k3s 身份（目标） | node-name `k3s-demo-server-1`、IP 192.168.56.10、版本 v1.30.14+k3s2 —— 仅配置层模拟源身份；VM 名不同 |
| 临时目录 | 仓库外 `<TEMP>`，无 `.git`；快照、PV 副本、token、目标 kubeconfig、原始日志均只存在此处 |
| 源 VM 状态 | T0 采集时短启，采集后立即 `poweroff`；在目标销毁前**从未启动** |

**隔离不变量（真实输出）**

```text
源 VM:            k3s-demo-server-1  poweroff (virtualbox)
                  k3s-demo-agent-1   poweroff (virtualbox)
目标 VM 预检:     NO_TARGET_VM
<TEMP> 检查:      NO_GIT_METADATA
目标 hostname:    k3s-dr-demo-server-1
目标 k3s node:    k3s-demo-server-1   INTERNAL-IP 192.168.56.10
目标端口转发:     NO_PORT_FORWARD
```

## 2. 一次真实样例值（会变）

| 项 | 样例（会变） |
|---|---|
| T0 旧值（ConfigMap + PV 文件） | `T0-old-2026-11-29T21:11:05+08:00` |
| T1 新值（ConfigMap + PV 文件） | `T1-new-2026-11-29T21:14:32+08:00` |
| 快照名 | `dr-drill-t0-k3s-demo-server-1-1795958030` |
| PV 对象名 | `pvc-12ba1c6c-ed4c-4d86-84b1-1ed52a210844` |
| PV 目录 | `/var/lib/rancher/k3s/storage/pvc-<uid>_dr-drill_dr-data`（uid 会变） |
| RTO 起点 epoch / 实测耗时 | `1795958748` / `1014` 秒（均会变） |

## 3. 演练步骤与脱敏输出

### 3.1 T0 采集与 T1 变更（源集群，短启）

- 源集群启动至两节点 Ready，版本 `v1.30.14+k3s2`，与 `vagrant/nodes.yml` 一致。
- 创建演练命名空间 `dr-drill`：`ConfigMap/dr-marker`、`PVC/dr-data`（local-path, 1Gi）、`Deployment/dr-writer`（钉在 server-1），PV 内写标记文件 `important.txt`。
- T0 采集：

```bash
KUBECONFIG=<REPO>/kubeconfig kubectl -n dr-drill get cm dr-marker -o jsonpath='{.data.phase}{"\n"}'
kubectl -n dr-drill exec deploy/dr-writer -- sh -c "echo '$T0' > /data/important.txt; sync"
sudo k3s etcd-snapshot save --name dr-drill-t0
sudo k3s etcd-snapshot save ...   # 输出: Snapshot <SNAP> saved.  （名称会变）
sudo tar -C "$PV_PATH" -cf - .    # <TEMP>/pv-t0.tar，内含 ./important.txt
sudo cat /var/lib/rancher/k3s/server/token        # <TEMP>/server.token（不入库）
sudo cat /var/lib/rancher/k3s/server/node-token   # <TEMP>/node-token（不入库）
```

- T1 变更：patch ConfigMap 并改写 PV 文件，验证两处均为 T1 新值；再采集 `pv-t1.tar`，随后立即 `vagrant halt` 两台源 VM。
- 快照与 `pv-t0.tar` 记录 sha256（值会变），副本与源逐字节一致。

### 3.2 目标 provision 与身份/token/PV 预置

- 在 `<TEMP>` 内使用最小文件集（根 `Vagrantfile`、`vagrant/`、`ansible/`）启动目标；拓扑副本删除 `addons:` 块，避免任何 Rancher/Ingress 安装到目标。
- `config.yaml.j2` 副本中 `node-name` 硬编码为 `k3s-demo-server-1`（仅副本，不入库）。
- 对齐 token：把源侧两个 token 文件写入目标（哈希一致，明文不入库），`config.yaml` 增加一行 `token:`，`server/token` 权限 0600。`server/node-token` 是指向 `server/token` 的符号链接（链接 mode 777 属正常）。
- 将 `pv-t1.tar` 解压到目标 PV 目录，**先放 T1 数据再 restore**，否则无法实证“etcd 恢复不动 PV 文件”。

### 3.3 preflight（任一不符即 STOP）

```text
$ sha256sum <TEMP>/<SNAP>                       # 与源/目标副本一致（会变）
$ grep -aoE 'https://[0-9.]+:2380' <TEMP>/<SNAP> | sort -u
https://192.168.56.10:2380
$ k3s --version（目标）
k3s version v1.30.14+k3s2 (071b1ead)
```

> 注意：preflight 在**本地快照副本**上做（`grep -aoE`），而非通过 `vagrant ssh ... sudo sh -c "strings ..."`。后者因 Vagrant 参数拼接导致 `strings` 读空 stdin，会给出假的 STOP 信号。

### 3.4 恢复（权威命令）

```bash
sudo systemctl stop k3s
sudo mv /var/lib/rancher/k3s/server/db/etcd \
        /var/lib/rancher/k3s/server/db/etcd.bak.dr-drill-<epoch>
sudo k3s server --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/<SNAP> \
  --node-ip=192.168.56.10 --advertise-address=192.168.56.10
sudo systemctl start k3s
```

真实输出尾部：

```text
level=info msg="Cluster reset: backing up certificates directory to /var/lib/rancher/k3s/server/tls-1795958764"
level=info msg="Managed etcd cluster membership has been reset, restart without --cluster-reset flag now. Backup and delete ${datadir}/server/db on each peer etcd server and rejoin the nodes"
```

> 恢复命令是 `k3s server --cluster-reset --cluster-reset-restore-path=...`，**不是** `k3s etcd-snapshot restore`。

### 3.5 目标侧 Kyverno webhook 逃生（只在目标执行）

```text
$ KUBECONFIG=<TEMP>/kubeconfig.target kubectl delete \
    validatingwebhookconfiguration,mutatingwebhookconfiguration \
    -l webhook.kyverno.io/managed-by=kyverno
... 7 validating + 3 mutating 全部 deleted
$ kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
    -l webhook.kyverno.io/managed-by=kyverno
No resources found
```

源集群**未**执行该命令；源侧 webhook 保持原状。

### 3.6 验收

```text
$ kubectl -n dr-drill get cm dr-marker -o jsonpath='{.data.phase}{"\n"}'
T0-old-2026-11-29T21:11:05+08:00        # 回到 T0（会变），T1 消失
$ kubectl -n dr-drill get pvc dr-data
dr-data   Bound   <PV>   1Gi   RWO   local-path
$ sudo cat <PV 目录>/important.txt
T1-new-2026-11-29T21:14:32+08:00        # restore 后仍是 T1（会变）

$ sudo tar -C "$PV_PATH" -xf - < <TEMP>/pv-t0.tar
$ kubectl -n dr-drill delete pod -l app=dr-writer
$ kubectl -n dr-drill exec deploy/dr-writer -- cat /data/important.txt
T0-old-2026-11-29T21:11:05+08:00        # 显式恢复 PV 后回到 T0（会变）
```

集群可用性真实样例：

```text
$ kubectl get nodes -o wide
k3s-demo-agent-1    NotReady   ...   192.168.56.20   # 源 agent VM 停机，预期
k3s-demo-server-1   Ready      ...   192.168.56.10   # 目标 server
$ kubectl -n kube-system get deploy coredns
NAME      READY   UP-TO-DATE   AVAILABLE
coredns   1/1     1            1
$ kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration \
    -l webhook.kyverno.io/managed-by=kyverno
No resources found
```

## 4. 结论

- **etcd 快照不携带 PV 数据**：restore 后 etcd 对象回到 T0，但本地 PV 目录里的文件仍是 T1；只有显式拷回 PV 副本，业务 Pod 才读到 T0 旧值。
- **恢复有硬前提**：目标 k3s node-name/IP/版本/peer URL 必须与快照一致；token 必须在 etcd 重建前对齐（先改 token 再重启旧 etcd 会触发 `bootstrap data already found and encrypted with different token`）。
- **webhook 会拦写入**：目标恢复出 Kyverno 后先删 webhook，否则后续对象变更可能被 `failurePolicy=Fail` 拦住；该操作仅对隔离目标执行。

## 5. 排障记录（已解决，计入 RTO）

目标 VM 初次以 2GB 内存启动。恢复完整教学集群 etcd（含 Rancher/Kyverno 等控制器）后可用内存降至约 430Mi，k3s 反复 `code=exited, status=1`，API 返回 `503 starting`，600s 内 readyz 未就绪。处置：仅在 `<TEMP>` 拓扑副本把内存改为 4096 并执行 `vagrant reload --no-provision`（**不重跑 provision，不触碰已恢复 etcd**；宿主机当时有 7.6Gi 空闲）。之后约 20s readyz → `ok`，k3s `active`。

因此 `RTO_SECONDS=1014`（会变）**包含该排障时间，不是生产 RTO 基准**。

## 6. 验收标准（AC0–AC12）

| AC | 结果 | 说明 |
|---|---|---|
| AC0 | PASS | 目标身份/版本/peer URL 与快照一致 |
| AC1 | PASS | T0 快照与 PV 副本非零且有 sha256 |
| AC2 | PASS | T1 变更在 ConfigMap 与 PV 文件均生效 |
| AC3 | PASS | 目标 ConfigMap 回 T0，PVC/PV 存在 |
| AC4 | PASS | restore 后 PV 文件仍为 T1 |
| AC5 | PASS | 拷回 T0 副本后 Pod 读到 T0 |
| AC6 | PASS | server-1 Ready、CoreDNS 1/1、演练 Pod 可读、webhook 清空；agent-1 NotReady 属预期（源 agent VM 停机，目标为单 server） |
| AC7 | PASS | RTO 1014 秒（会变，含排障） |
| AC8 | PASS | `TARGET_GONE`、`TEMP_GONE`；源两节点 Ready；仓库仅新增本文 |
| AC9 | PASS | 本文入库、第 48 章 §6 加交叉链接、`privacy-check.sh` 通过（检查 285 个文件，未发现隐私泄漏风险） |
| AC10 | PASS | 临时目录在仓库外且无 `.git`、目标 VM 名唯一、源 VM poweroff、仓库文件无改动、目标无 port forward |
| AC11 | PASS | 演练中逐行核对新增对象全部归属 `dr-drill`；清理前源 ConfigMap 仍为 T1（从未被 restore）；`DR_NS_GONE`。基线文件随 `<TEMP>` 删除，结论依据当时核对记录 |
| AC12 | PASS | 先 `vagrant destroy -f` 目标、再 `rm -rf <TEMP>`、最后启动源；`TARGET_GONE` + 源 Ready |

清理顺序：`vagrant destroy -f k3s-dr-demo-server-1` → `TEMP_GONE` → `IP_FREE` → `vagrant up` 源集群 → 删除 `dr-drill`。

> 清理时遇到一次源侧 Kyverno webhook 拦写：`failed calling webhook "validate.kyverno.svc-fail": no endpoints available`。未对源侧降级或删除 webhook，只等待 Kyverno endpoints 就绪后重试删除成功；源控制面未被修改。

> 证据边界：AC8/AC11/AC12 的原始命令输出与 sha256/hash 值仅存在于演练终端与仓库外 `<TEMP>`，按隔离要求随临时目录一并删除、不入库；此处记录的是当时逐项核验的结论，§3 的命令与真实样例输出可复核演练路径。

## 7. 未覆盖范围

- 多 server / etcd quorum 恢复
- Rancher / Ingress 全量重建（目标拓扑刻意省略 `addons:`）
- 外部对象存储、多节点 etcd 成员变更
- 生产级 RTO 基准（本次包含排障，且为单节点）
