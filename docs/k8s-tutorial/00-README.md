# K8s 学习教程（基于 k3s-ops 实战环境）

> 目的：利用本项目真实的 k3s 集群、Rancher 界面与 kubectl 命令行，由浅入深、由简到繁地学习和掌握 Kubernetes。
> 所有章节的"实站对照"均来自本集群真实执行输出，可直接复现。

---

## 环境速览

> 以下为**本教程当前基线**（k3s v1.30.14+k3s2，2026-11-26 由 v1.30.2+k3s2 同 minor 升级，见 [57 集群升级实战](57-集群升级实战.md)）。历史章节中标注“实测输出”的地方保留当时版本/日期，不批量改写。

| 项目 | 值 |
|------|-----|
| 集群 | k3s-demo（k3s v1.30.14+k3s2，嵌入式 etcd） |
| 默认拓扑 profile（Linux/macOS，`vagrant/nodes.yml`） | k3s-demo-server-1（192.168.56.10，2c/4GB，控制面）<br>k3s-demo-agent-1（192.168.56.20，2c/4GB，工作节点） |
| Windows ops VM profile（`win/nodes.windows.yml`） | server-1（192.168.56.10，2c/4GB）<br>agent-1（192.168.56.20，2c/2GB，受宿主机内存约束）<br>ops（192.168.56.5，1c/1GB，运维 bastion，不加入集群） |
| Ingress | nginx-ingress（HTTP :30080 / HTTPS :30444） |
| Gateway API | NGINX Gateway Fabric（HTTP :30025，见第 37 章） |
| 管理 UI | Rancher（https://192.168.56.10:30443） |
| kubectl 用法 | `kubectl --kubeconfig ./kubeconfig <cmd>`（项目根目录） |

> **拓扑说明**：两个 profile 的节点名/IP 一致，但 agent-1 内存不同；Windows 路径额外有 ops VM。章节中的资源评估/实测值需结合你实际使用的 profile 判断。

**注意**：教程中命令统一使用 `kubectl --kubeconfig ./kubeconfig`，为简洁可先执行：

```bash
export KUBECONFIG=./kubeconfig
```

之后命令可直接写作 `kubectl get nodes`。

---

## 按宿主机平台准备环境

| 平台 | 入口 | 说明 |
|---|---|---|
| Linux x86_64 | `./k3s-ops.sh init && ./k3s-ops.sh up && ./k3s-ops.sh install` | 标准路径，Vagrant + Ansible 在宿主机执行 |
| macOS（Intel / Apple Silicon） | 同 Linux：`./k3s-ops.sh init/up/install` | 同拓扑；Apple Silicon 为 best-effort，需 VirtualBox >= 7.1 / Vagrant >= 2.4，容器镜像需 `linux/arm64`/multi-arch。详见 [`README.md`](../../README.md#环境要求) 与 [`docs/architecture.md`](../architecture.md#112-macos--apple-silicon-兼容性scheme-a) |
| Windows | `powershell -ExecutionPolicy Bypass -File .\win\up.ps1 -Install` | ops VM 路径：宿主机只管 Vagrant 生命周期，Ansible/kubectl 在 `k3s-demo-ops` 内执行。详见 [`win/README.md`](../../win/README.md) |

### Windows 快速开始

```powershell
# 1. 启动全部 VM + 引导工作机 + 安装集群 + 校正 kubeconfig（首次约 15-30 分钟）
powershell -ExecutionPolicy Bypass -File .\win\up.ps1 -Install

# 2. 验证
kubectl get nodes
```

之后进入工作机做实验：

```powershell
vagrant ssh k3s-demo-ops
cd ~/k3s-ops && ./k3s-ops.sh status
```

- 详细步骤、故障排查与常见失败模式见 **[`win/README.md`](../../win/README.md)**
- 分工：`up` / `down` / `destroy` 在 Windows 上执行，其余命令（`install` / `add-node` / `remove-node` / `upgrade` / `backup` / `restore` / `deploy-*` / `status` / `ssh` / `kubeconfig`）都在工作机里执行
- 拓扑与内存：server-1 2c/4GB + agent-1 2c/2GB + ops 1c/1GB（8GB 内存机器可跑）

> `add-node` 只用于**新起的空节点**：对已加入集群的节点重复执行会重启它的 k3s 服务，属预期行为。

> 可观测性补充证据：Traces 只做过 Jaeger all-in-one + OTLP HTTP 最小验证（隔离 namespace、验证后清理，非生产方案），见 `docs/traces/jaeger-minimal-demo.md`。47/49 章的联动步骤覆盖 metrics + logs；traces 尚未与之关联，不要据此外推“已打通三者”。

---

## 学习路径（推荐顺序）

> 章节可按主题跳读；首次学习建议按阶段顺序。具体前置见下方“章节依赖关系”。`09-45` 之后不再按单一“进阶”线性阅读，建议按专题选择。

| 分组 | 章节 | 目标 |
|---|---|---|
| 入门基础 | 01 基础概念、02 架构全景、03 工作负载、04 网络与通讯 | 建立 K8s/k3s 心智模型 |
| 核心能力 | 05 存储与配置、06 调度与扩缩容、07 安全与RBAC、08 监控与备份 | 掌握日常部署与基础运维 |
| 实战巩固 | 09 实战演练、10 进阶之路 | 综合演练并规划生产化方向 |
| 对象与 kubectl | 13 Label、14 输出定制、15 资源定义、16 命令集合、17 资源落位、18 Annotation | 理解资源模型与 CLI 排障能力 |
| 网络深入 | 11 iptables/Service、19 服务发现、21 四层七层、22 eBPF/Cilium、23 CNI、44 Service/LB | 理解流量路径与数据面 |
| 存储与有状态 | 20 存储卷挂载、40 StatefulSet、54 存储进阶与选型 | 理解卷、PVC、状态化工作负载与存储选型 |
| Pod 与运行治理 | 33 生命周期/探针/优雅终止、34 资源治理/QoS/HPA、38 PDB/节点维护、39 Pod 安全上下文 | 提升工作负载可靠性与安全性 |
| 入口与平台扩展 | 31 Ingress 与证书、37 Gateway API 入门、41 Gateway API 进阶、42 CRD/Operator | 掌握南北向流量与平台扩展 |
| GitOps 与交付 | 24 Helm、25 Kustomize/Helm 对比、26 Fleet/ArgoCD、27 仓库组织、28 Helm 实战、29 私有仓库、30 混用 | 建立声明式交付体系 |
| 安全与多租户 | 32 Rancher 多租户/RBAC、35 NetworkPolicy、39 Pod 安全、43 Kyverno、50 Secret 管理进阶、53 安全加固清单、55 审计日志与 Secrets 加密 | 建立访问控制、密钥治理与策略治理 |
| 运维与排障 | 12 etcd 深入、36 故障排查 Runbook、45 装前服务器参数、46 集群生命周期运维（标准流程+k3s-ops）、47 监控告警实战、48 备份恢复演练、49 日志采集实战、51 k3s 内置组件与自动部署机制、52 镜像仓库与离线交付、56 节点扩缩容实战、57 集群升级实战 | 提升安装、交付、备份、恢复、扩缩容、升级、排障、可观测能力 |

### 章节依赖关系

| 章节 | 前置依赖 | 核心收获 |
|------|---------|---------|
| 00 README | 无 | 环境准备、全局视角 |
| 01 基础概念 | 00 | 容器/K8s 是什么、名词解释 |
| 02 架构全景 | 01 | 控制面/工作节点、每组件的角色与通讯总图 |
| 03 工作负载 | 02 | 如何部署和管理应用（Pod/Deployment/...） |
| 04 网络与通讯 | 03 | Service/Ingress/DNS、集群内外流量路径 |
| 05 存储与配置 | 03 | ConfigMap/Secret/PV/PVC |
| 06 调度与扩缩容 | 03 | 调度器、污点/亲和、HPA |
| 07 安全与RBAC | 02 | 认证鉴权、ServiceAccount、权限控制 |
| 08 监控与备份 | 03 | 健康检查、etcd 备份、事件与日志 |
| 09 实战演练 | 01-08 | 综合实验巩固所有知识 |
| 10 进阶之路 | 09 | 生产化方向、CKA 备考、官方文档索引 |
| 11 iptables 与Service | 04 | kube-proxy 用 iptables 实现 Service 的原理与规则追踪 |
| 12 etcd 深入使用 | 08 | etcdctl 连接/读取/维护、快照与恢复完整流程 |
| 13 Label 与选择器 | 03/04/06 | Label 概念、系统自带标签与默认值、选择器实战 |
| 14 kubectl 输出定制 | 03 | -o 各格式、custom-columns 自定义列、资源字段结构 |
| 15 资源定义文件详解 | 03/13/14 | 五大顶层字段、全量资源纵览、关联性、修改方式 |
| 16 kubectl 命令集合 | 13/14/15 | 六大类命令、语法/选项/子命令、排障链路 |
| 17 资源落位详解 | 15、04/06/08 | 跨节点三层、归属vs引用、资源存亡规律、排障四问 |
| 18 Annotation 详解 | 13/15/17 | 概念与选型、六大来源、前缀识别、annotate 操作、实战场景 |
| 19 服务发现详解 | 04/11/13 | 四大件原理、DNS 命名体系、Endpoints-Slices、DNS vs 环境变量、四层排障 |
| 20 存储卷挂载详解 | 05/17/18 | 六类卷全览、生命周期三层级、PV/PVC/SC 原理、挂载细节、排障四层 |
| 21 四层与七层转发详解 | 04/11/19 | L4/L7 概念对比、Service 三形态、Ingress 路由、配合模式、分层排障 |
| 22 eBPF 与 Cilium 数据面 | 11/21 | eBPF 原理、kube-proxy 痛点、Cilium socket LB/策略/Hubble、三代数据面对比 |
| 23 CNI 插件体系 | 04/22 | CNI 规范/流程、flannel/Calico/Cilium 对比、本集群 flannel 全解剖、切换与排障 |
| 24 Helm 与 Chart | 03/15 | Chart/values/生命周期、服务转 Chart 三步、install→upgrade→rollback→uninstall 闭环 |
| 25 Kustomize 与 Helm 对比 | 03/15/24 | base+overlay 覆盖模型、四大魔法、kubectl -k 渲染/落地、Helm vs Kustomize 选型 |
| 26 GitOps：Fleet 与 ArgoCD | 15/24/25 | GitOps 四原则、Fleet/ArgoCD 架构、真实闭环（同步/漂移修复/回滚）、选型对比 |
| 27 GitOps 多服务与多环境仓库组织 | 24/25/26 | 两类仓库、三个决策问题、结构 A/B/C、目录 vs 分支、多服务两条路线实测、复用与反模式 |
| 28 GitOps 使用 Helm Chart 完整实战 | 24/25/26/27 | fleet.yaml/options、值合并顺序、共享 chart 多环境（显式 bundles）、chart 自包含与 valuesFiles 两个真实坑、对比选型 |
| 29 GitOps 私有仓库认证与安全 | 26/27/28 | Fleet 三种 Git 认证（HTTP/SSH/GitHub App）、clientSecretName、CA/TLS、私有 Helm 仓库认证、Policy 与安全最佳实践 |
| 30 混用 Kustomize 与 Helm | 25/27/28 | Fleet 按 path 判定工具、一个 GitRepo 混用 Kustomize/Helm/纯 YAML 三种模式实测、同一 path 混用的真实坑、fleet.yaml 显式指定、与 ArgoCD 对照及选型 |
| 31 Ingress 深入与证书管理 | 04/21 | IngressClass/Controller 职责、pathType 与转发行为、rewrite/CORS/限流/会话保持/金丝雀注解全实测（含 4 个真实坑）、cert-manager 私有 CA 证书全流程、HTTPS/308/续期、排障清单 |
| 32 Rancher 多租户与 RBAC | 01/07/10 | Rancher 多租户模型（Global/Cluster/Project）、Users/RoleTemplate/Projects/Bindings、Namespace 归属、实操新用户授权、集群级授权、排障清单 |
| 33 Pod 生命周期、探针与优雅终止 | 03 | Pod 生命周期、探针（liveness/readiness/startup）、preStop、terminationGracePeriodSeconds、滚动更新卡住排障 |
| 34 资源治理、QoS 与 HPA 实战 | 03/06 | requests/limits、QoS、LimitRange、ResourceQuota、HPA（CPU/Memory）、OOMKilled 排障 |
| 35 NetworkPolicy 网络隔离实战 | 04/07/32 | 网络隔离、Pod/Namespace Selector、Ingress/Egress、最小权限、流量验证（RBAC+网络双重边界） |
| 36 Kubernetes 故障排查实战 Runbook | 03/04/07/08 | 常见故障类型、kubectl describe/events/logs、结构化排查链路、可复现案例 |
| 37 Gateway API 入门与实战 | 04/21/31 | Gateway API 核心资源、与 Ingress 对比、HTTPRoute/ReferenceGrant、NGINX Gateway Fabric 简单实测 |
| 38 PodDisruptionBudget 与节点维护实战 | 06/10 | PDB、drain/cordon/uncordon、Eviction、节点维护与可用性保障 |
| 39 Pod 安全与安全上下文 | 03/07/32/33 | securityContext、Pod Security Admission（privileged/baseline/restricted）、seccomp/AppArmor、restricted 合规改造 |
| 40 StatefulSet 与有状态应用 | 03/05/20/38 | Headless Service、稳定网络标识与 DNS、volumeClaimTemplates、有序扩缩与 partition 灰度、PVC 回收坑 |
| 41 Gateway API 进阶实战 | 21/31/37 | HTTPRoute 进阶匹配、流量权重切分、Filters 改写、超时与 backendRefs 语义、GRPCRoute/TLSRoute 现状 |
| 42 CRD 与 Operator 实战 | 03/15/31/39 | CRD 结构与 schema/printer columns/status 子资源、声明式与调谐循环、Go + controller-runtime 自写控制器、镜像导入集群、删对象自动重建的自愈验证 |
| 43 Kyverno 策略引擎 | 24/35/39/42 | PSA 的边界与分层、Kyverno 架构（四控制器 + 20 CRD）、validate/mutate/generate 三类策略实测、PolicyReport 合规报告、Kyverno CLI 离线测试、failurePolicy 与逃生/卸载 |
| 44 Service 暴露与 LoadBalancer | 04/21/37 | Service 三形态对比、k3s ServiceLB 机制与默认状态、开与不开实测对比、本环境/公司测试/生产选型、MetalLB 与 VIP、本环境开启与回滚步骤 |
| 45 集群安装前服务器参数设置 | 00/10 | 硬性 vs 建议参数分组、swap/内核模块/sysctl/limits/NTP/防火墙端口逐项“四要素”（参数名·值·作用·设置位置）、k3s-common 角色对照、一键设置与体检脚本（幂等 / --check / 退出码巡检） |
| 46 集群生命周期运维 | 00/03/08/10/12/38/45 | 通用标准流程 vs `k3s-ops.sh` 封装：init/up/install/add/remove/upgrade/backup/restore/status/deploy/down/destroy 全生命周期命令矩阵、验收与风险 |
| 47 监控告警实战 | 08/10/34/36/46 | kube-prometheus-stack 部署思路、仓库 `addons/monitoring/values.yaml` 裁剪、Grafana/Prometheus/Alertmanager 实战与资源约束 |
| 48 备份恢复演练 | 05/08/12/38/46 | k3s 标准 etcd 快照（`k3s etcd-snapshot`）与 `k3s-ops.sh` 封装对照、PV 数据备份恢复实操、restore 检查清单与 Velero 选型 |
| 49 日志采集实战 | 08/10/34/36/47 | Loki + Promtail + Grafana 轻量部署、LogQL 排障、日志保留与资源裁剪、实测镜像拉取坑 |
| 50 Secret 管理进阶 | 05/07/27/29/43/46 | SOPS+age 安全入 Git、ESO 外部密钥同步、RBAC 明文可见边界、四方案选型 |
| 51 k3s 内置组件与自动部署机制 | 02/08/10/24/44/45/46 | manifests/AddOn、HelmChart/HelmChartConfig、disable 语义、k3s 与上游 K8s 差异 |
| 52 镜像仓库与离线交付 | 03/05/08/24/45/46/51 | registries.yaml、私有仓库认证/TLS、离线导入、Harbor/扫描/签名选型 |
| 53 集群安全加固清单 | 07/32/35/39/43/50/52 | 安全盘点命令、RBAC/Secret/PSA/NetworkPolicy/审计/运行时加固清单 |
| 54 存储进阶与选型 | 05/20/40/46/48/51/53 | local-path 边界、RWO/RWX/备份/扩容、NFS/Longhorn/Rook-Ceph 选型 |
| 55 审计日志与 Secrets 加密实操 | 07/12/36/46/50/53 | Audit Policy、API 审计日志、k3s secrets encryption 启用/验证/回滚 |

---

## 阅读约定

1. **命令**：`kubectl` 前缀的命令可直接复制执行；输出中 `...` 表示省略无关字段。
2. **输出**：所有"预期输出"均为本集群真实采集，环境不同会有差异（IP/时间/名称/证书/版本）。
3. **Rancher 对照**：每章给出在 Rancher UI 中查看同一对象的路径。
4. **练习**：章节末尾练习先独立完成，参考答案在文末。
5. **最小骨架**：章节信息 → 本章目标 → 核心概念 → 实站对照/实操 → 常见坑与排障 → 动手练习 → 清理。

   **章节类型例外（避免为了对齐模板而凑数）**：

   | 类型 | 适用章节举例 | 可调整项 | 不可省略 |
   |------|-------------|----------|----------|
   | 标准章 | 大多数操作/实战章 | 无 | 全部最小骨架 |
   | 路线图/索引章 | 10 进阶之路 | 可用 `## 自检清单`/`## 下一步行动` 替代练习；排障可写“常见误区” | 章节信息、目标、清理 |
   | 综合实战章 | 09 实战演练 | 本体即练习，可补 `## 延伸练习` | 章节信息、目标、清理 |
   | 清单/选型章 | 53 安全加固清单、54 存储进阶与选型 | 可用 `## 自查任务` 替代练习；排障可写 `## 常见误区与边界` | 章节信息、目标、清理（无资源则写明“本章无实验资源”） |

6. **证据与版本标注**：章节信息中的 `实测环境` 记录该章首次实测时的 k3s 版本；集群升级后只更新本次实操/证据涉及的章节与 `docs/**` 评估文档，不批量改写历史输出。证据落盘到仓库内可追溯路径（`docs/**` 或 `logs/**`），非确定性值（时间/IP/Pod 名/容器 ID/exec_id）统一标注“会变”；私钥、kubeconfig、本地绝对路径按 `scripts/privacy-check.sh` 的规则脱敏后再入库。
7. **索引章例外**：`00-README.md` 是导航索引，不套用 `章节信息` / `实测环境` 模板；01–58 章统一保留元信息表（适用平台、前置章节、预计耗时、破坏性操作、实测环境）。

---

## 如何配合使用

- **跟着命令敲一遍**：教程命令都是幂等的，可放心执行；`kubectl describe`/`get` 只读安全。
- **对照 Rancher**：浏览器打开 `https://192.168.56.10:30443`（admin/admin），在左侧菜单找对应资源。
- **破坏性操作有标注**：标 ⚠️ 的命令会删除/修改资源，练习类已隔离到独立 namespace。
- **建议独立 namespace**：练习建议新建 `kubectl create ns lab`，用 `-n lab` 隔离，避免污染现有资源。

---

## 章节导航

| 文件 | 标题 |
|------|------|
| [01 基础概念](01-基础概念.md) | 容器→K8s→k3s，集群是什么 |
| [02 架构全景](02-架构全景.md) | 全部组件、角色与通讯总图 |
| [03 工作负载](03-工作负载.md) | Pod/Deployment/StatefulSet/... 部署管理 |
| [04 网络与通讯](04-网络与通讯.md) | Service/Ingress/DNS、流量路径 |
| [05 存储与配置](05-存储与配置.md) | ConfigMap/Secret/PV/PVC |
| [06 调度与扩缩容](06-调度与扩缩容.md) | 调度器/污点/亲和/HPA |
| [07 安全与RBAC](07-安全与RBAC.md) | 认证/授权/ServiceAccount |
| [08 监控与备份](08-监控与备份.md) | 健康检查/etcd备份/事件日志 |
| [09 实战演练](09-实战演练.md) | 综合实验 |
| [10 进阶之路](10-进阶之路.md) | 生产化/CKA/资源索引 |
| [11 iptables 与Service](11-iptables与Service.md) | kube-proxy 的 iptables 转发实现 |
| [12 etcd 深入使用](12-etcd深入使用.md) | etcdctl 读取/维护/备份恢复 |
| [13 Label 与选择器](13-Label与选择器.md) | 标签概念/系统自带标签/选择器实战 |
| [14 kubectl 输出定制](14-kubectl输出定制.md) | -o 格式/custom-columns 自定义列 |
| [15 资源定义文件详解](15-资源定义文件详解.md) | 声明式 API、五段骨架、全量资源、关联性 |
| [16 kubectl 命令集合](16-kubectl命令集合.md) | 六大类命令、语法选项、排障链路 |
| [17 资源落位详解](17-资源落位详解.md) | 三世界模型、跨节点层次、依附关系、排障四问 |
| [18 Annotation 详解](18-Annotation详解.md) | label 对比、六大来源、前缀识别、annotate 全命令 |
| [19 服务发现详解](19-服务发现详解.md) | 四大件原理、DNS 命名体系、Endpoints 生命周期、四层排障 |
| [20 存储卷挂载详解](20-存储卷挂载详解.md) | 六类卷全览、生命周期、PV/PVC/SC 原理、挂载排障 |
| [21 四层与七层转发详解](21-四层与七层转发详解.md) | L4/L7 对比、Service/Ingress 实现、配合模式、排障 |
| [22 eBPF 与 Cilium 数据面详解](22-eBPF与Cilium数据面详解.md) | eBPF 原理、Cilium 数据面、三代对比、识别数据面 |
| [23 CNI 插件体系详解](23-CNI插件体系详解.md) | CNI 规范、三大插件对比、flannel 实站、切换排障 |
| [24 Helm 与 Chart 详解](24-Helm与Chart详解.md) | Chart 概念、服务转 Chart、生命周期闭环、release 状态 |
| [25 Kustomize 与 Helm 对比详解](25-Kustomize与Helm对比详解.md) | base+overlay、四大魔法、kubectl -k、选型与排障 |
| [26 GitOps：Fleet 与 ArgoCD 详解](26-GitOps-ArgoCD与Fleet详解.md) | GitOps 四原则、Fleet 实测闭环、漂移修复、对比选型 |
| [27 GitOps 多服务与多环境仓库组织](27-GitOps多服务与多环境仓库组织.md) | 两类仓库、三个决策、结构 A/B/C、多服务两路线实测、复用与反模式 |
| [28 GitOps 使用 Helm Chart 完整实战](28-GitOps与Helm完整实战.md) | fleet.yaml/options、值合并顺序、共享 chart 多环境、两个真实坑、对比选型 |
| [29 GitOps 私有仓库认证与安全](29-GitOps私有仓库认证与安全.md) | 三种 Git 认证、clientSecretName 实测、CA/TLS、私有 Helm 仓库、Policy 与安全 |
| [30 混用 Kustomize 与 Helm](30-混合使用Kustomize与Helm.md) | Fleet 按 path 判定、Kustomize/Helm/纯 YAML 三模式混合实测、同一 path 混用的坑、fleet.yaml 显式指定 |
| [31 Ingress 深入与证书管理](31-Ingress深入实战与证书管理.md) | IngressClass/Controller、注解家族全实测与真实坑、cert-manager 私有 CA 证书链路、HTTPS/续期、排障清单 |
| [32 Rancher 多租户与 RBAC](32-Rancher多租户与RBAC.md) | Rancher 多租户模型、CR 识别、项目/集群授权实操、Namespace 归属、排障清单 |
| [33 Pod 生命周期、探针与优雅终止](33-Pod生命周期、探针与优雅终止.md) | Pod 生命周期、liveness/readiness/startupProbe、preStop、terminationGracePeriodSeconds、滚动更新卡住排障 |
| [34 资源治理、QoS 与 HPA 实战](34-资源治理、QoS与HPA实战.md) | requests/limits、QoS、LimitRange、ResourceQuota、HPA 基础与 OOMKilled 排障 |
| [35 NetworkPolicy 网络隔离实战](35-NetworkPolicy网络隔离实战.md) | 默认全通到最小权限、PodSelector/NamespaceSelector、Ingress/Egress、流量实测（RBAC+网络边界闭环） |
| [36 Kubernetes 故障排查实战 Runbook](36-Kubernetes故障排查实战Runbook.md) | CrashLoopBackOff/ImagePull/ErrImagePull/OOMKilled/Pending/NodeNotReady/ReadinessFailed、结构化排障链路 |
| [37 Gateway API 入门与实战](37-GatewayAPI入门与实战.md) | Gateway/HTTPRoute/ReferenceGrant、与 Ingress 对比、NGINX Gateway Fabric 简单实测 |
| [38 PodDisruptionBudget 与节点维护实战](38-PodDisruptionBudget与节点维护实战.md) | PDB（minAvailable/maxUnavailable）、kubectl drain/cordon/uncordon、Eviction、可用性保障 |
| [39 Pod 安全与安全上下文](39-Pod安全与安全上下文.md) | securityContext 字段体系、PSA 三档与 enforce/warn/audit、seccomp/AppArmor、privileged 拦截与 restricted 合规改造 |
| [40 StatefulSet 与有状态应用](40-StatefulSet与有状态应用.md) | Headless Service/DNS、volumeClaimTemplates 独立 PVC、有序创建/缩容、重建复用同卷、partition 灰度与 PDB 联动 |
| [41 Gateway API 进阶实战](41-GatewayAPI进阶实战.md) | 权重金丝雀、header/query 匹配、URLRewrite 与头改写、timeouts、Ingress 迁移对照、GRPCRoute/TLSRoute 现状 |
| [42 CRD 与 Operator 实战](42-CRD与Operator实战.md) | CRD 拆解（schema/printer columns/status 子资源）、调谐循环与幂等、Go+controller-runtime 自写小控制器、镜像导入、删对象自愈 |
| [43 Kyverno 策略引擎](43-Kyverno策略引擎.md) | validate/mutate/generate 三类策略、Enforce 拦截与 Audit 报告、PolicyReport、Kyverno CLI 离线测试、PSA 分层、failurePolicy 逃生与卸载 |
| [44 Service 暴露与 LoadBalancer](44-Service暴露与LoadBalancer.md) | 三种暴露方式、k3s ServiceLB 机制与开关、开与不开对比、本环境/公司测试/生产选型、MetalLB 与真 VIP、本环境开启与回滚 |
| [45 集群安装前服务器参数设置](45-集群安装前服务器参数设置.md) | 装前 OS 参数（swap/内核模块/sysctl/limits/NTP/防火墙）、硬性 vs 建议、k3s-common 对照、一键设置与体检脚本 |
| [46 集群生命周期运维](46-集群生命周期运维.md) | 通用标准流程与 k3s-ops 实践：Day-0/1/2 生命周期、命令双轨对照、验收与风险边界 |
| [47 监控告警实战](47-监控告警实战.md) | kube-prometheus-stack、Prometheus/Grafana/Alertmanager、基于 `addons/monitoring/values.yaml` 的实验裁剪与告警实战 |
| [48 备份恢复演练](48-备份恢复演练.md) | k3s 标准 etcd 快照、PV 数据备份恢复实操、restore 前检查与后验收、Velero/异地备份选型 |
| [49 日志采集实战](49-日志采集实战.md) | Loki + Promtail + Grafana 轻量日志栈、LogQL 查错排障、保留期/资源裁剪、清理 |
| [50 Secret 管理进阶](50-Secret管理进阶.md) | SOPS/SealedSecrets/ESO/Vault 对比、SOPS+age 加密入 Git、ESO 外部密钥同步、RBAC 边界 |
| [51 k3s 内置组件与自动部署机制](51-k3s内置组件与自动部署机制.md) | manifests/AddOn 自动部署、HelmChart/HelmChartConfig、disable 生命周期、k3s 运维差异 |
| [52 镜像仓库与离线交付](52-镜像仓库与离线交付.md) | registries.yaml、私有仓库认证、离线导入、Harbor 与供应链安全选型 |
| [53 集群安全加固清单](53-集群安全加固清单.md) | 身份/Secret/Pod/网络/节点/审计/备份分层加固清单与实测盘点 |
| [54 存储进阶与选型](54-存储进阶与选型.md) | local-path 能力边界、NFS/Longhorn/Rook-Ceph 对比与生产存储决策 |
| [55 审计日志与Secrets加密实操](55-审计日志与Secrets加密实操.md) | 启用/验证/回滚 API 审计日志与 k3s secrets encryption |
| [56 节点扩缩容实战](56-节点扩缩容实战.md) | nodes.yml/Vagrant/Ansible/k3s-ops 视角的 add/remove node 双轨流程、检查清单、实测边界与清理 |
| [57 集群升级实战](57-集群升级实战.md) | 同 minor patch 升级标准流程、etcd 快照门禁、server->agent 顺序、Kyverno 风险、`k3s-ops.sh upgrade -v` 边界 |
