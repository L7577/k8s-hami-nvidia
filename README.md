# k8s-hami-nvidia

> HAMi DRA Driver 本地实验项目 — 基于 Kubernetes DRA（Dynamic Resource Allocation）机制，实现 NVIDIA GPU 资源的细粒度切分与隔离。

## 目录

- [项目结构](#项目结构)
- [DRA 核心概念](#dra-核心概念)
- [实验概述](#实验概述)
- [DRA 用户角色与本实验映射](#dra-用户角色与本实验映射)
- [DRA vs Device Plugin 对比](#dra-vs-device-plugin-对比)
- [快速开始](#快速开始)
- [适配修改说明](#适配修改说明)
- [注意事项](#注意事项)
- [相关链接](#相关链接)

---

## 项目结构

```
k8s-hami-nvidia/
├── README.md                    # 本文件 — 项目说明
├── EXPERIMENT_REPORT.md         # 实验报告 — 完整实验过程与结果分析
├── MULTI_GPU_RESEARCH.md        # 多卡 GPU 虚拟化方案调研报告
├── Dockerfile                   # 上游 Dockerfile（修改版，添加了 GOPROXY 等国内环境适配）
├── setup.yaml                   # 上游 setup.yaml（修改版，适配 GTX 1050 Ti 显存/核心配置）
├── .gitignore                   # Git 忽略规则
├── scripts/                     # 辅助脚本
│   └── check_env.sh             # 环境检查脚本
```

> **说明**：`Dockerfile` 和 `setup.yaml` 从上游 submodule 中复制到根目录管理，包含针对国内网络环境和 GTX 1050 Ti 硬件的适配修改。

---

## DRA 核心概念

Kubernetes DRA（Dynamic Resource Allocation）是一个**稳定功能**（K8s v1.35+, 默认开启），用于在 Pod 间请求和共享类似硬件加速器这类**附接设备**。DRA 的核心是 **`resource.k8s.io/v1`** API 组中的四个 API 对象：

### 四大核心 API 对象

| API 对象 | 作用 | 类比 |
|:---------|:-----|:-----|
| **DeviceClass** | 定义设备类别及 CEL 选择器，描述哪些设备可被 Claim | 类似 StorageClass |
| **ResourceClaim** | 描述工作负载对特定资源/设备的访问请求 | 类似 PVC（PersistentVolumeClaim） |
| **ResourceClaimTemplate** | 为工作负载的每个 Pod 自动创建 ResourceClaim 的模板 | 类似 PodTemplate |
| **ResourceSlice** | 由设备驱动创建，描述节点上的一个或多个设备资源 | 类似 PV（PersistentVolume） |

```
  ┌────────────┐       ┌──────────────┐       ┌──────────────┐
  │ DeviceClass│       │ ResourceClaim│       │ ResourceSlice│
  │ (分类)     │◄──────│ (请求)       │──────►│ (资源快照)   │
  └────────────┘       └──────┬───────┘       └──────┬───────┘
                              │                      │
                              ▼                      ▼
                         ┌──────────┐         ┌──────────┐
                         │   Pod    │         │  Node    │
                         └──────────┘         └──────────┘
```

### 核心工作流程

```
1️⃣ 驱动创建 ResourceSlice ─── 向 K8s 报告设备信息
        │
2️⃣ 用户创建 ResourceClaim ─── 通过 DeviceClass 请求特定设备
        │
3️⃣ Scheduler 查找匹配的 ResourceSlice ─── 判断哪些节点可分配
        │
4️⃣ 分配设备 → 更新 ResourceClaim ─── first-fit 策略
        │
5️⃣ 调度 Pod 到目标节点 ─── kubelet + 驱动配置设备
```

> 详细工作流请参阅 [EXPERIMENT_REPORT.md](./EXPERIMENT_REPORT.md) 的第七章节「深入 DRA 机制分析」。

---

## 实验概述

通过 Kubernetes DRA 机制，使用 HAMi 的 `k8s-dra-driver` 实现：

- ✅ **GPU 显存限制** — 将物理 4GB 显存透明截断为 2Gi，应用无感
- ✅ **SM 利用率上限** — 限制 GPU 计算资源使用比例
- ✅ **CDI 设备注入** — 通过 containerd CDI 机制自动注入 GPU 设备到容器
- ✅ **LD_PRELOAD HOOK** — HAMi-core `libvgpu.so` 拦截 NVML 调用，透明修改资源视图

### 实验环境

| 项目 | 规格 |
|------|------|
| GPU | NVIDIA GeForce GTX 1050 Ti（4GB / 768 CUDA Core） |
| 集群 | kind（1 control-plane + 1 worker） |
| K8s 版本 | v1.34.0 |
| DRA Driver | HAMi k8s-dra-driver v0.1.0 |

---

## DRA 用户角色与本实验映射

Kubernetes DRA 定义了三种用户角色，下表展示它们在本实验中的对应关系：

| DRA 角色 | 职责 | 本实验中的对应 |
|:---------|:-----|:---------------|
| **Device Owner**（设备拥有者） | 开发 DRA 兼容驱动，创建 ResourceSlice，可选创建 DeviceClass | **HAMi 社区** — 开发了 `k8s-dra-driver`，实现了 ResourceSlice 的创建和管理 |
| **Cluster Admin**（集群管理员） | 配置集群、安装驱动、可选创建 DeviceClass | **实验者** — 部署 kind 集群、安装 hami-dra-driver DaemonSet、配置 NVIDIA Container Toolkit |
| **Workload Operator**（工作负载运营者） | 创建 ResourceClaim / ResourceClaimTemplate，部署使用 DRA 资源的 Pod | **实验者** — 编写 `setup.yaml`（含 DeviceClass + ResourceClaim）、创建 `pod-0.yaml` |

> 在本实验中，"实验者"同时充当了 Cluster Admin 和 Workload Operator 两个角色。

---

## DRA vs Device Plugin 对比

DRA 相比传统 Device Plugin 方案具有显著优势：

| 对比维度 | Device Plugin (传统方案) | DRA (本实验方案) |
|:---------|:------------------------|:-----------------|
| **设备请求方式** | `resources.limits.nvidia.com/gpu: 1`（整数数量） | `ResourceClaim` + CEL 表达式（属性级精确过滤） |
| **设备共享能力** | ❌ 无法共享 | ✅ 多容器/Pod 引用同一 ResourceClaim |
| **设备分类** | 系统预定义（`nvidia.com/gpu`） | ✅ DeviceClass 灵活定义（成本优化型 / 高性能型） |
| **调度灵活性** | 仅按计数器分配 | ✅ 按设备属性、容量、约束条件多维度匹配 |
| **可观测性** | 基础计数 | ✅ ResourceSlice 提供完整设备拓扑和状态 |

---

## 快速开始

**如需复现实验，请使用根目录下的 `setup.yaml` 和 `Dockerfile` 替换 submodule 中的对应文件后再执行构建。**

```bash
# 1. 环境检查
bash scripts/check_env.sh

# 2. 构建并创建集群
cd k8s-dra-driver

# 使用根目录的 Dockerfile 替换上游默认文件
cp ../Dockerfile deploy/container/Dockerfile

make image
./demo/clusters/kind/create-cluster.sh

# 3. 部署 DRA Driver
kubectl apply -f demo/yaml/rbac.yaml
kubectl apply -f demo/yaml/ds.yaml

# 4. 分配 GPU 资源并运行 Pod
# 使用根目录的 setup.yaml（GTX 1050 Ti 适配版）
kubectl apply -f ../setup.yaml
kubectl create -f demo/yaml/pod-0.yaml

# 5. 验证显存限制
kubectl exec -n test-dra pod-0 -- nvidia-smi
```

> 详细实验步骤与结果分析请参阅 [EXPERIMENT_REPORT.md](./EXPERIMENT_REPORT.md)

---

## 适配修改说明

本仓库在上游基础上做了以下适配：

| 文件 | 修改内容 | 原因 |
|:---|:---|---:|
| `Dockerfile` | 添加 `GOPROXY` 环境变量支持，默认使用 `goproxy.cn` | 国内网络无法访问 `proxy.golang.org` |
| `setup.yaml` | 显存限制改为 2Gi，cores 改为 50 | GTX 1050 Ti 仅 4GB 显存，单卡环境 |

---

## 注意事项

### 子模块管理

`k8s-dra-driver/` 目录是一个 **git submodule**（指向上游 [k8s-dra-driver](https://github.com/Project-HAMi/k8s-dra-driver) 仓库），其内部还嵌套了 `lib/hami-core/` 子模块。克隆后需初始化：

```bash
git clone --recursive <your-repo-url>
# 或已克隆后：
git submodule update --init --recursive
```

### 资源限制

- 本实验仅使用 **1 张 GTX 1050 Ti**，ResourceClaim 的 `memory` 建议不超过 3Gi
- `double-gpu-0` 类型的多设备请求需确保集群有足够 GPU 设备
- DRA 的**抢占（preemption）**目前不支持 DRA 资源 — 一个正占用 GPU 的 Pod 不会被更高优先级的 Pod 抢占

---

## 相关链接

- [Project HAMi / k8s-dra-driver](https://github.com/Project-HAMi/k8s-dra-driver) — 上游仓库
- [Kubernetes DRA (Dynamic Resource Allocation)](https://kubernetes.io/docs/concepts/scheduling-eviction/dynamic-resource-allocation/) — 官方文档
- [CDI (Container Device Interface)](https://tags.cncf.io/container-device-interface)
- [NVIDIA GPU Operator](https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/)
- [多卡 GPU 虚拟化方案调研](./MULTI_GPU_RESEARCH.md) — 本项目的多卡方案分析

## License

实验代码遵循上游项目的 [Apache 2.0 许可](https://github.com/Project-HAMi/k8s-dra-driver/blob/main/LICENSE)。
