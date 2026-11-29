# k3s CIS 自动化复核脚本

> 脚本：`scripts/cis-k3s-audit.sh`  
> 目的：把 `k3s-cis-1.7-section1-manual-review.md` 的人工复核固化为可复跑检查，绕开 kube-bench 容器内 hostPath `journalctl` 缺共享库导致的误报。  
> 范围：**只复核 23 项已识别的 k3s 审计适配问题**（原 22 项容器误报 + 原生运行暴露的 1.3.7），不是完整 CIS benchmark，也不修改集群配置。

## 1. 为什么需要它

kube-bench 的 k3s CIS 审计命令形如：

```text
journalctl -m -u k3s | grep "Running kube-apiserver" | tail -n1 | grep <flag>
```

在扫描容器里 `journalctl` 缺 `libsystemd-shared-249.so`，命令失败即记 FAIL，于是 22 项被误报为高危缺陷。k3s 的 apiserver / scheduler / controller-manager 又是嵌入 `k3s server` 进程的，没有 kubeadm 那种独立静态 Pod 日志可取。

本脚本改为**在 VM 本机（或经 `vagrant ssh`）直接读 `journalctl -u k3s`**，取实际启动参数逐项核对，复现人工复核结论。

## 2. 用法

```bash
# 实时从 server-1 取参（默认节点 server-1；短名/完整主机名均可）
bash scripts/cis-k3s-audit.sh server-1

# 保存报告与原始参数到仓库内可追溯路径
bash scripts/cis-k3s-audit.sh server-1 -o docs/kube-bench/cis-k3s-audit-2026-11-29.md

# 在 k3s server 节点本机以 root 运行（不经 Vagrant）
sudo bash scripts/cis-k3s-audit.sh --local

# 离线/CI 回归：复核已捕获的 journald 文本，不依赖 VM
bash scripts/cis-k3s-audit.sh --input docs/kube-bench/cis-k3s-audit-2026-11-29.args.txt
```

- `-o <file>`：Markdown 报告写到 `<file>`，原始 journald 文本另存为 `<file 去扩展名>.args.txt`（不写 `/tmp`）。
- 节点名复用 `lib/nodes.sh` 的 `resolve_host`：短名与完整主机名都接受，不存在的节点直接报错退出。
- 日志复用 `lib/logging.sh`，写入 `logs/k3s-ops.log`。

## 3. 实现要点

- 取 `journalctl -u k3s` 中最后 50 行 `Running kube-apiserver|kube-controller-manager|kube-scheduler|kubelet`，按组件各取**最新一条**启动日志。
- 把 `msg="Running ... --flag=value ..."` 拆成 `--flag=value` token 列表，逐项按语义核对：

| 判定类型 | 含义 | 例子 |
|---|---|---|
| `exact` | token 必须完全相等 | `--anonymous-auth=false` |
| `present` | flag 必须存在且非空 | `--client-ca-file=` |
| `both` | 两个 flag 都要存在 | kubelet serving cert + key |
| `includes` / `not_includes` | 逗号分隔值包含 / 不包含某成员 | `authorization-mode` 含 RBAC、不含 AlwaysAllow |
| `excludes` | 不允许的插件成员 | `NodeRestriction` 里无 AlwaysAdmit |
| `nonzero` | 端口存在且不为 0 | `--secure-port=6444` |
| `ciphers` | 6 项 ECDHE+GCM/ChaCha20 齐全且无 RSA/CBC/3DES/NULL/MD5 | `tls-cipher-suites` |

- 结果分 PASS / FAIL / SKIP；某组件参数在目标节点不存在时记 SKIP（例如在 agent 节点上跑 server 组件检查），不会误算作 FAIL。
- 退出码：`0` 无 FAIL、`1` 有 FAIL、`2` 取参失败或用法错误，便于 CI 门禁。

## 4. 验证记录（2026-11-29）

| 场景 | 命令 | 结果 |
|---|---|---|
| 实时取参 | `bash scripts/cis-k3s-audit.sh server-1 -o docs/kube-bench/cis-k3s-audit-2026-11-29.md` | PASS=23 / FAIL=0，退出 0 |
| 离线复核 | `bash scripts/cis-k3s-audit.sh --input docs/kube-bench/cis-k3s-audit-2026-11-29.args.txt` | PASS=23 / FAIL=0，与实时一致 |
| 完整主机名 | `bash scripts/cis-k3s-audit.sh k3s-demo-server-1` | PASS=23 / FAIL=0 |
| 无效节点 | `bash scripts/cis-k3s-audit.sh nope-9` | 报 `not found in nodes.yml`，退出 1 |
| **负例注入** | 把捕获参数改成 `anonymous-auth=true`、`secure-port=0`、弱 cipher suite、controller-manager `bind-address=0.0.0.0` 后 `--input` 复核 | **FAIL=4**，退出 1 |

负例说明脚本不是“永远 PASS”：四项被注入的缺陷分别命中 1.2.1、1.2.16、1.2.31、1.3.7。

产物：

- 报告：`docs/kube-bench/cis-k3s-audit-2026-11-29.md`
- 原始参数：`docs/kube-bench/cis-k3s-audit-2026-11-29.args.txt`

## 5. 局限与后续

- 只覆盖 23 项已识别的 k3s 审计适配问题；完整 CIS / k3s CIS self-assessment 仍需另行执行（见 `k3s-cis-native-evaluation.md`）。
- 读取 `journalctl` 的最后 50 行，若组件在更早的时间窗口重启过，需扩大窗口或直接查最新启动日志。
- `--input` 的文本必须来自**节点本机** `journalctl`，不要用 kube-bench 容器里那条失败命令的输出，否则会把误报固化成“证据”。
- 若后续要做全量自动化，优先评估在宿主机运行 kube-bench 原生二进制（避开容器缺库），本脚本可作为其中 k3s 特化检查项的补充。
