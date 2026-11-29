# kube-bench 宿主机原生运行评估（k3s-cis-1.7）

> 日期：2026-11-29  
> 集群：k3s-demo，`v1.30.14+k3s2`，server-1 + agent-1  
> 目的：验证“在节点本机运行 kube-bench 原生二进制”能否消除容器内 `journalctl` 缺库导致的误报，并评估全量 CIS 的可行性  
> 产物：`docs/kube-bench/k3s-cis-1.7-native-server-2026-11-29.json`（220KB 全量报告）

## 1. 为什么容器内扫描会误报

容器内执行的是 hostPath 挂载的宿主机 `journalctl`，但容器是 Alpine/musl 环境，缺 Ubuntu 的 `libsystemd-shared-249.so`：

```text
libsystemd-shared-249.so: No such file or directory
Error relocating ... journalctl: symbol not found
```

审计命令失败即记 FAIL。k3s 的 apiserver/scheduler/controller-manager 又嵌入 `k3s server` 进程，没有独立静态 Pod 日志可绕过该路径。人工复核已确认 22 个 FAIL 全是误报（见 `k3s-cis-1.7-section1-manual-review.md`）。

## 2. 方法（不依赖外网下载二进制）

镜像 `aquasec/kube-bench:v0.10.6` 已在宿主机本地，直接从中抽出静态二进制与配置，传到 server-1 本机运行：

```bash
cid=$(docker create aquasec/kube-bench:v0.10.6)
docker cp "$cid:/usr/local/bin/kube-bench" ./kube-bench
docker cp "$cid:/opt/kube-bench/cfg" ./cfg
docker rm "$cid"
tar czf - kube-bench cfg | \
  vagrant ssh k3s-demo-server-1 -c 'mkdir -p /tmp/kb-native && tar xzf - -C /tmp/kb-native'
```

- 二进制为 **statically linked ELF x86-64**（80MB），在 Ubuntu 22.04 的 VM 上无需额外依赖。
- **必须显式指定 targets**：不指定时 kube-bench 按“有没有独立 `kube-apiserver` 进程”判定节点类型，k3s 上没有，于是降级为 worker，只跑 Section 4/5。全量命令：

```bash
sudo /tmp/kb-native/kube-bench run \
  --config-dir /tmp/kb-native/cfg \
  --benchmark k3s-cis-1.7 \
  --targets master,etcd,controlplane,node,policies \
  --json --outputfile /tmp/kb-native/report-full.json
```

结果：`RC=0`，无 stderr，报告 220608 字节。

## 3. 结果对比

| 版本 | PASS | FAIL | WARN | INFO | 覆盖 Section |
|---|---:|---:|---:|---:|---|
| 容器内基线（2026-11-27） | 41 | **22** | 53 | 15 | 1/2/3/4/5 |
| **VM 本机原生（2026-11-29）** | **62** | **1** | 53 | 15 | 1/2/3/4/5 |

### 3.1 原 22 个 FAIL：全部转为 PASS

`1.2.1, 1.2.4, 1.2.5, 1.2.6, 1.2.7, 1.2.8, 1.2.10, 1.2.15, 1.2.16, 1.2.17, 1.2.24, 1.2.26, 1.2.27, 1.2.28, 1.2.31, 1.3.2, 1.3.3, 1.3.4, 1.3.5, 1.4.1, 1.4.2, 4.2.9`

与 `scripts/cis-k3s-audit.sh` 的核对结论一致（脚本现已覆盖 23 项：原 22 项 + 1.3.7）。这直接证明：问题在扫描器执行环境，不在集群配置，**不需要改任何 k3s 参数**。

### 3.2 新出现的 1 个 FAIL：1.3.7（仍是工具适配问题）

| 项 | 内容 |
|---|---|
| 检查 | `1.3.7 Ensure that the --bind-address argument is set to 127.0.0.1` |
| 原生报告原因 | `failed to run: "/bin/ps -ef | grep $controllermanagerbin | grep -v grep"` → `grep: PATTERNS ...` 用法错误，`exit status 1` |
| 根因 | k3s-cis-1.7 配置里 controller-manager 的二进制变量未展开，审计命令退化成空 grep；不是配置不合规 |
| 人工核验 | server-1 journald 的 `Running kube-controller-manager` 参数含 `--bind-address=127.0.0.1`（见 `k3s-cis-1.7-section1-raw-args.txt`） |
| 判定 | **误报**，无需修改集群 |

> 说明：该项在容器基线中未进 FAIL 列表，属于原生运行后才暴露的另一个 k3s 配置适配缺口。现已加入 `scripts/cis-k3s-audit.sh` 的核对表（第 23 项），并用负例注入验证了它能被识别。

## 4. WARN 与结论

- WARN 仍为 53 项，与容器基线完全一致；其分拣结论见 `k3s-cis-1.7-section5-triage.md`，不因运行方式改变。
- INFO 15 项也未变。

**结论**：宿主机原生运行 + 显式 targets 能拿到真正可用的全量 k3s CIS 结果，消除 22 项误报；但 k3s-cis-1.7 配置仍有残留适配缺陷（1.3.7 的空变量），所以不能把 kube-bench 输出当作“无需人工核对”的最终结论。推荐组合：

1. `scripts/cis-k3s-audit.sh` 做快速、确定的关键项核对（含负例验证，退出码可接 CI）。
2. 需要全量时按本文方法跑原生 kube-bench，对 FAIL/WARN 逐项看 `reason` 并人工核验。
3. 不要把容器化扫描结果直接当合规结论。

## 5. 清理

```bash
vagrant ssh k3s-demo-server-1 -c 'sudo rm -rf /tmp/kb-native'
```

VM 上的临时二进制与报告已删除；宿主机 `logs/kube-bench-native/` 为 gitignored 中间产物，报告已入库到 `docs/kube-bench/`。

## 6. 不做什么

- 不修改集群控制面参数，不安装/升级任何组件。
- 不重跑 Section 5 WARN 分拣（结论不变）。
- 不把 1.3.7 当成真实缺陷去“修复”配置。
