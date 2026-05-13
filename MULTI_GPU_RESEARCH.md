# Kubernetes GPU 虚拟化多卡方案调研报告

> 基于本项目对 HAMi DRA Driver 在 NVIDIA GTX 1050 Ti 上的实验结果，进一步探讨**多显卡（multi-GPU）场景下的开源 GPU 虚拟化方案**。

---

## 目录

- [一、当前实验回顾](#一当前实验回顾)
- [二、开源 GPU 虚拟化方案全景](#二开源-gpu-虚拟化方案全景)
- [三、方案详细分析](#三方案详细分析)
  - [1. HAMi (Project-HAMi)](#1-hami-project-hami)
  - [2. NVIDIA MIG (Multi-Instance GPU)](#2-nvidia-mig-multi-instance-gpu)
  - [3. NVIDIA Time-Slicing / GPU Sharing](#3-nvidia-time-slicing--gpu-sharing)
  - [4. Volcano + GPU Sharing](#4-volcano--gpu-sharing)
  - [5. gpushare / gpu-admission](#5-gpushare--gpu-admission)
  - [6. HAMi v1 (非 DRA 版本)](#6-hami-v1-非-dra-版本)
- [四、多卡场景对比](#四多卡场景对比)
- [五、推荐架构](#五推荐架构)
- [六、实验验证建议](#六实验验证建议)
- [七、总结](#七总结)

---

## 一、当前实验回顾

本项目使用 **HAMi k8s-dra-driver** 在 **1× GTX 1050 Ti (4GB)** 上成功验证了：

| 验证能力 | 结果 |
|:---------|:----:|
| GPU 显存限制（4GB → 2Gi） | ✅ |
| SM 利用率上限控制（cores: 50 → 半卡） | ✅ |
| CDI 设备注入 | ✅ |
| LD_PRELOAD HOOK 透明拦截 | ✅ |
| double-gpu-0 同卡切分请求 | ⏳ Pending（单卡环境下无法验证多卡能力） |

> **关键短板**：受限于单物理卡环境，**多卡分配**（多个独立物理 GPU 的分配与隔离）和**跨卡共享**能力未充分验证。

---

## 二、开源 GPU 虚拟化方案全景

以下是目前业界主流的 **开源** Kubernetes GPU 虚拟化方案，按架构分类：

```
┌─────────────────────────────────────────────────────────────┐
│               Kubernetes GPU 虚拟化方案                      │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│  1️⃣  HAMi 系列  — LD_PRELOAD HOOK + DRA/Extended Resource  │
│     ├─ HAMi v1 (Extended Resources)                         │
│     └─ HAMi DRA (本实验使用的方案)                            │
│                                                             │
│  2️⃣  NVIDIA 官方系列 — Device Plugin + GPU Operator         │
│     ├─ MIG (A100/A30/H100 硬件分区)                          │
│     ├─ Time-Slicing (时间片共享)                              │
│     └─ MPS (CUDA MPS 共享)                                   │
│                                                             │
│  3️⃣  Volcano  — 批调度 + GPU 共享扩展                        │
│                                                             │
│  4️⃣  gpushare / gpu-admission  — Webhook 方案               │
│                                                             │
│  5️⃣  KubeVirt + GPU Passthrough  — 虚拟机级透传              │
│                                                             │
└─────────────────────────────────────────────────────────────┘
```

---

## 三、方案详细分析

### 1. HAMi (Project-HAMi)

**项目地址**：https://github.com/Project-HAMi/HAMi

#### 架构演进

HAMi 经历了两代架构：

| 特性 | HAMi v1 (Extended Resources) | HAMi DRA (本项目使用) |
|:----|:-----------------------------|:---------------------|
| 资源模型 | `nvidia.com/gpu-mem` / `nvidia.com/gpu-core` | Kubernetes DRA (DeviceClass / ResourceClaim) |
| K8s 版本要求 | ≥ 1.16 | ≥ 1.34（需 DRA feature gate） |
| 调度方式 | Mutating Webhook + Scheduler Extender | DRA 原生调度 |
| 多卡支持 | ✅ 支持 | ✅ 支持 |
| 成熟度 | 生产可用 | 较新，仍在演进 |
| 上游活跃度 | ⭐ 高（Star ~1.5k） | ⭐ 中等（较新项目） |

#### 多卡能力详解

**HAMi 是当前对多卡支持最完善的开源方案之一**，具体能力包括：

1. **单容器绑定多卡**：一个 Pod 可以请求多张 GPU（如 `nvidia.com/gpu: 2`），HAMi 会自动分配多个物理设备
2. **同卡切分**：多 Pod 共享同一张物理卡（显存/算力隔离）
3. **不同卡独立分配**：不同 Pod 分配到不同的物理 GPU
4. **Device 级别隔离**：每个 GPU 设备独立分配 CDI 设备

**配置示例（HAMi v1）：**

```yaml
# Pod 请求 2 张 GPU，每张限制 2Gi 显存、50% 算力
apiVersion: v1
kind: Pod
metadata:
  annotations:
    hami.io/gpu-memory: "4096"        # 总显存 4Gi（每张卡 2Gi）
    hami.io/gpu-core: "100"           # 总算力（每张卡 50%）
spec:
  containers:
  - name: gpu-ctr
    resources:
      limits:
        nvidia.com/gpu: 2             # 请求 2 张 GPU
```

**多卡分配流程：**

```
用户提交 Pod (nvidia.com/gpu: 2)
        │
        ▼
Mutating Webhook 注入 HAMi 调度规则
        │
        ▼
Scheduler Extender 检查 HAMi 集群视图
  ├─ GPU-0: 可用显存 4Gi, 算力 100%
  ├─ GPU-1: 可用显存 4Gi, 算力 100%
  └─ GPU-2: 可用显存 2Gi, 算力 50% (部分被占用)
        │
        ▼
调度器分配最佳 GPU 组合（GPU-0 + GPU-1）
        │
        ▼
kubelet 启动容器 → LD_PRELOAD libvgpu.so
        │
        ▼
容器内 nvidia-smi → 仅能看到分配给自己的 GPU 信息
```

#### 适用场景

- ✅ **混部场景**：多个推理任务共享 GPU，最大化利用率
- ✅ **多卡训练**：单 Pod 使用多张 GPU 做分布式训练
- ✅ **异构集群**：集群中包含多种 GPU 型号，HAMi 可以统一管理
- ❌ **需要硬隔离的场景**（MIG 更适合）

---

### 2. NVIDIA MIG (Multi-Instance GPU)

**官方文档**：https://docs.nvidia.com/datacenter/tesla/mig/

#### 概述

MIG 是 NVIDIA **硬件级别**的 GPU 分区技术，仅支持 **Ampere 架构及之后**的特定 GPU 型号：

| GPU 型号 | MIG 支持 | 最大分区数 |
|:---------|:--------:|:----------:|
| A100 (80GB) | ✅ | 7 × 1g.10gb + 1 × 1g.10gb |
| A100 (40GB) | ✅ | 7 × 1g.5gb + 1 × 1g.5gb |
| A30 | ✅ | 4 × 1g.6gb |
| H100 | ✅ | 7 × 1g.21gb |
| H200 | ✅ | 更灵活配置 |
| **GTX 1050 Ti** | ❌ | **不支**持 MIG |
| RTX 3090/4090 | ❌ | **不支**持 MIG |
| RTX A6000 | ❌ | 不支持 MIG |

#### 多卡场景能力

- **真正的硬件隔离**：每个 MIG 实例拥有独立的显存、缓存、算力
- **故障隔离**：一个 MIG 实例崩溃不影响其他实例
- **每卡多实例**：一张 A100 可被分为最多 7 个独立 GPU

**通过 NVIDIA GPU Operator 管理多卡 MIG：**

```yaml
# GPU Operator 的 ClusterPolicy 配置 MIG
apiVersion: nvidia.com/v1
kind: ClusterPolicy
spec:
  migManager:
    enabled: true
  devicePlugin:
    enabled: true
    migStrategy: single  # single | mixed
```

**K8s 中请求 MIG 设备：**

```yaml
apiVersion: v1
kind: Pod
spec:
  containers:
  - name: gpu-ctr
    resources:
      limits:
        nvidia.com/gpu: 1
        nvidia.com/mig-profile: "1g.10gb"  # 请求 1 个 10GB MIG 实例
```

#### 适用场景

- ✅ **多租户安全隔离**：需要 GPU 级硬件隔离的场景
- ✅ **SLA 保障**：每个租户获得保证的显存和算力
- ✅ **A100/H100 集群**：充分发挥高端 GPU 的多分区能力
- ❌ **消费级显卡**：GTX/RTX 系列不支

---

### 3. NVIDIA Time-Slicing / GPU Sharing

**官方文档**：https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/gpu-sharing.html

#### 概述

NVIDIA GPU Operator 内置的 **时间片共享** 功能。与 HAMi 不同，它不做显存限制，而是通过时间片轮转共享 GPU 计算资源。

#### 多卡能力

```
┌──────────────────────────────────────┐
│  Node with 2× A100                   │
│                                      │
│  GPU-0 (80GB)       GPU-1 (80GB)     │
│  ┌────┬────┬────┐   ┌────┬────┬────┐│
│  │P-A │P-B │P-C │   │P-D │P-E │P-F ││
│  │    │    │    │   │    │    │    ││
│  └────┴────┴────┘   └────┴────┴────┘│
│  Time-Slicing: 1:1:1  Time-Slicing: 1:1:1
│  (no memory isolation)               │
└──────────────────────────────────────┘
```

**关键差异：**

| 特性 | HAMi | NVIDIA Time-Slicing |
|:----|:----:|:-------------------:|
| 显存限制 | ✅ 硬限制 | ❌ 无限制（可 OOM） |
| 算力隔离 | ✅ SM 利用率上限 | ✅ 时间片轮转 |
| 多卡支持 | ✅ | ✅（通过 GPU Operator） |
| GPU 型号要求 | 所有 NVIDIA GPU | 所有 NVIDIA GPU |

#### 适用场景

- ✅ **快速共享**：无需额外组件，GPU Operator 内置
- ✅ **开发测试环境**：简单的 GPU 共享需求
- ❌ **显存需要隔离的场景**（无显存限制能力）

---

### 4. Volcano + GPU Sharing

**项目地址**：https://github.com/volcano-sh/volcano

#### 概述

Volcano 是 CNCF 孵化的 **批调度系统**，内置 GPU 共享调度能力。它不通过 LD_PRELOAD 做资源隔离，而是通过调度层面的 binpack 算法优化 GPU 利用率。

#### 多卡场景能力

Volcano 的 GPU 共享主要通过以下机制实现：

1. **Queue 级别资源配额**：支持多租户 GPU 配额管理
2. **binpack/gpu-share 调度**：智能将 Pod 分配到已有负载的 GPU 上
3. **NUMA 亲和性调度**：多卡场景下优化 PCIe/NVLink 拓扑

**配置示例：**

```yaml
apiVersion: scheduling.volcano.sh/v1beta1
kind: PodGroup
metadata:
  name: multi-gpu-job
spec:
  minMember: 1
  minResources:
    nvidia.com/gpu: "2"  # 需要 2 张 GPU
  queue: default
---
apiVersion: v1
kind: Pod
metadata:
  name: gpu-pod
  annotations:
    scheduling.k8s.io/group-name: multi-gpu-job
    volcano.sh/gpu-memory: "2048"    # 显存限制
    volcano.sh/gpu-core: "50"        # 算力限制
spec:
  schedulerName: volcano
  containers:
  - name: gpu-ctr
    resources:
      limits:
        nvidia.com/gpu: "2"          # 请求 2 张 GPU
```

#### 适用场景

- ✅ **AI 训练/推理批任务**：Volcano 的强项
- ✅ **多租户 GPU 配额管理**：Queue 级别资源控制
- ✅ **多卡训练任务拓扑优化**：NUMA/NVLink 感知调度
- ❌ **需要细粒度显存隔离**（依赖扩展方案，不如 HAMi 成熟）

---

### 5. gpushare / gpu-admission

**项目地址**：
- https://github.com/kubernetes-sigs/gpu-admission
- https://github.com/kc580/gpushare-scheduler-extender

#### 概述

早期社区方案，通过 **Kubernetes Admission Webhook + Scheduler Extender** 实现 GPU 共享。目前已相对停滞，被 HAMi 等方案取代。

#### 与 HAMi 对比

| 对比项 | gpushare | HAMi |
|:------|:--------:|:----:|
| 活跃维护 | ❌ 停滞 | ✅ 活跃 |
| K8s 兼容性 | 旧版本 | ✅ 新版本 |
| 多卡支持 | 有限 | ✅ 完善 |
| 社区生态 | 小 | ✅ 较活跃 |

> **结论**：gpushare/gpu-admission 是历史方案，生产环境建议使用 HAMi 或 Volcano

---

### 6. HAMi v1 (非 DRA 版本)

**项目地址**：https://github.com/Project-HAMi/HAMi

鉴于本项目使用的是 HAMi DRA 版本，这里补充说明 **HAMi v1（Extended Resource 版本）** 的多卡能力，它更为成熟。

#### 多卡配置示例

**场景：集群有 4 张 NVIDIA A100 (80GB)，需要支持：**
- 任务 A：2 张卡，每张 40GB 显存
- 任务 B：1 张卡，20GB 显存
- 任务 C：1 张卡，全卡 80GB

**部署 HAMi v1：**

```bash
helm repo add hami https://project-hami.github.io/HAMi/
helm install hami hami/hami --set scheduler.kubeScheduler.image=registry.k8s.io/kube-scheduler:v1.28.0
```

**查看集群 GPU 状态：**

```bash
$ kubectl get node <node-name> -o json | jq '.status.allocatable'
{
  "cpu": "32",
  "memory": "256Gi",
  "nvidia.com/gpu": "4",        # 4 张物理 GPU
  "hami.io/gpu-memory": "320000", # 总显存
  # ...
}

$ kg get node <node-name> -o json | jq '.metadata.annotations'
{
  "hami.io/gpu-pod-counts": "{\"GPU-0\": 2, \"GPU-1\": 1, \"GPU-2\": 0, \"GPU-3\": 0}",
  "hami.io/gpu-pod-memory": "{\"GPU-0\": 81920, \"GPU-1\": 20480, \"GPU-2\": 0, \"GPU-3\": 0}"
}
```

**任务配置：**

```yaml
# 任务 A：2 张卡，每张 40GB
apiVersion: apps/v1
kind: Deployment
metadata:
  annotations:
    hami.io/gpu-memory: "81920"     # 总显存 80GB（每卡 40GB）
    hami.io/gpu-core: "200"         # 总算力 200%（每卡 100%）
spec:
  template:
    spec:
      containers:
      - resources:
          limits:
            nvidia.com/gpu: "2"
---
# 任务 C：1 张卡，全卡 80GB（不限制显存）
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    spec:
      containers:
      - resources:
          limits:
            nvidia.com/gpu: "1"     # 不指定显存限制，使用全卡
```

#### 多卡调度策略

HAMi 支持多种多卡调度策略：

| 策略 | 说明 | 适用场景 |
|:----|:-----|:---------|
| **binpack** | 优先填满已有 GPU | 节省空闲 GPU 给大任务 |
| **spread** | 均匀分散到各个 GPU | 负载均衡 |
| **best-fit** | 找到资源匹配度最高的 GPU | 避免资源碎片 |
| **拓扑优先** | NVLink 互联优先分配 | 多卡训练任务 |

---

## 四、多卡场景对比

| 特性 | HAMi (DRA/v1) | NVIDIA MIG | NVIDIA Time-Slicing | Volcano | gpushare |
|:----|:-------------:|:-----------:|:-------------------:|:-------:|:--------:|
| **多卡支持** | ✅ 完善 | ✅ 支持 | ✅ 支持 | ✅ 支持 | ⚠️ 有限 |
| **单容器多卡** | ✅ | ✅ 每容器多 MIG | ✅ | ✅ | ❌ |
| **显存隔离** | ✅ 软限制(LD_PRELOAD) | ✅ **硬隔离** | ❌ 无 | ⚠️ 部分 | ✅ |
| **算力隔离** | ✅ SM上限 | ✅ **硬隔离** | ✅ 时间片 | ⚠️ 有限 | ⚠️ |
| **硬件要求** | 所有 NVIDIA GPU | A100/H100/H200/A30 等 | 所有 NVIDIA GPU | 所有 NVIDIA GPU | 所有 NVIDIA GPU |
| **K8s 版本** | ≥ 1.16 / ≥ 1.34(DRA) | 任何版本 | 任何版本 | 任何版本 | 旧版本 |
| **调度能力** | binpack/spread | MIG 分区调度 | 简单共享 | 批调度+binpack | 简单扩展 |
| **社区活跃度** | ✅ 高 | ⭐ NVIDIA 官方 | ⭐ NVIDIA 官方 | 🏆 CNCF 孵化 | ❌ 停滞 |
| **生产成熟度** | ⚠️ DRA 版较新，v1 成熟 | ✅ 成熟 | ✅ 成熟 | ✅ 成熟 | ❌ |
| **消费级显卡** | ✅ 支持 | ❌ 不支 | ✅ 支持 | ✅ 支持 | ✅ 支持 |
| **部署复杂度** | 中 | 高（需 GPU Operator） | 中（GPU Operator） | 中 | 低 |

---

## 五、推荐架构

### 场景分类推荐

#### 🏆 场景 A：消费级显卡多卡集群（GTX/RTX 系列）

> **推荐方案：HAMi v1**

```
┌──────────────────────────────────────────────┐
│  集群节点 × N，每个节点 2-4 张 RTX 3090       │
│                                              │
│  ┌──────────────────┐  ┌──────────────────┐  │
│  │  Node-1          │  │  Node-2          │  │
│  │  ├─ GPU-0 → PodA │  │  ├─ GPU-0 → PodC │  │
│  │  ├─ GPU-1 → PodB │  │  ├─ GPU-1 → PodD │  │
│  │  └─ GPU 共享 ✅  │  │  └─ GPU 共享 ✅ │  │
│  └──────────────────┘  └──────────────────┘  │
│                                              │
│  资源管理：HAMi Scheduler                     │
│  隔离机制：LD_PRELOAD libvgpu.so             │
│  显存限制：硬件级别软限制                      │
└──────────────────────────────────────────────┘
```

**原因**：
- 消费级显卡不支持 MIG
- HAMi 对消费级显卡支持最好
- 社区活跃，持续维护
- 支持 binpack/spread 等多卡调度策略

#### 🏆 场景 B：企业级数据中心（A100/H100 集群）

> **推荐方案：NVIDIA MIG + GPU Operator + HAMi 互补**

```
┌──────────────────────────────────────────────┐
│  集群节点 × N，每个节点 8× A100 (80GB)        │
│                                              │
│  ┌── MIG 硬分区 ────────────────┐             │
│  │  GPU-0: 3×1g.10gb + 1×2g.20gb│            │
│  │  GPU-1: 2×1g.10gb + 1×4g.40gb│            │
│  │  ... (每卡灵活切分)          │             │
│  └──────────────────────────────┘             │
│                                              │
│  关键任务：MIG 硬隔离 → SLA 保障              │
│  普通任务：HAMi 软共享 → 提高利用率            │
│  统一管理：GPU Operator                       │
└──────────────────────────────────────────────┘
```

**原因**：
- MIG 提供硬件级别隔离，适合多租户
- GPU Operator 简化部署
- HAMi 可在非 MIG 部分提供额外共享能力

#### 🏆 场景 C：AI 训练平台

> **推荐方案：Volcano + HAMi**

```
┌──────────────────────────────────────────────┐
│  AI 训练平台                                  │
│                                              │
│  Volcano Scheduler                            │
│  ├─ 队列管理（多团队配额）                     │
│  ├─ 拓扑感知（NVLink 优先）                    │
│  └─ Gang Scheduling（All-or-Nothing）          │
│                                              │
│  ┌─────────────────────────────────────┐      │
│  │ HAMi GPU 资源管理                    │      │
│  │ ├─ 显存/算力隔离                      │      │
│  │ ├─ 多卡分配                          │      │
│  │ └─ binpack/spread 调度               │      │
│  └─────────────────────────────────────┘      │
└──────────────────────────────────────────────┘
```

**配置示例：**

```yaml
apiVersion: scheduling.volcano.sh/v1beta1
kind: Queue
metadata:
  name: gpu-queue
spec:
  weight: 1
  capability:
    nvidia.com/gpu: "16"  # 队列可用 16 张 GPU
---
apiVersion: v1
kind: Pod
metadata:
  annotations:
    hami.io/gpu-memory: "32768"     # 总显存 32GB（多卡总和）
    hami.io/gpu-core: "200"         # 总算力 200%
    scheduling.k8s.io/group-name: "distributed-job"
spec:
  schedulerName: volcano
  containers:
  - name: worker
    resources:
      limits:
        nvidia.com/gpu: "4"         # 4 张 GPU
```

---

## 六、实验验证建议

如果希望在本项目基础上进一步验证 **多卡 GPU 虚拟化**，建议以下实验方案：

### 实验环境

| 方案 | 硬件需求 | 预估成本 |
|:----|:---------|:---------|
| **最低成本方案** | 2+ 张 GTX 1050 Ti / RTX 3060 | ~¥2000-5000 |
| **软件模拟方案** | 单卡 + 模拟多 Driver 节点 | 无需额外硬件 |
| **云环境方案** | 云 GPU 实例（如 p3.2xlarge=1×V100） | 按时计费 |

### 推荐实验步骤

```mermaid
graph TD
    A[准备多 GPU 节点] --> B1[方案一: HAMi v1 多卡]
    A --> B2[方案二: HAMi DRA 多卡]
    A --> B3[方案三: GPU Operator Time-Slicing]
    
    B1 --> C1[配置 2 张 GPU<br/>同时分配验证]
    B2 --> C2[配置 DRA ResourceClaim<br/>double-gpu 验证]
    B3 --> C3[配置 TimeSlice 策略<br/>多容器共享验证]
    
    C1 --> D[结果对比分析]
    C2 --> D
    C3 --> D
    
    D --> E1[显存隔离效果]
    D --> E2[算力隔离效果]
    D --> E3[调度公平性]
    D --> E4[性能开销]
```

### 关键验证点

1. **多卡同时分配**：多个 Pod 同时分配到不同物理 GPU
2. **单容器多卡绑定**：一个 Pod 使用 2+ 张 GPU
3. **跨卡故障隔离**：一张 GPU 故障不影响其他卡
4. **资源回收**：Pod 退出后显存/算力完全释放
5. **调度策略效果**：binpack vs spread 的实际效果

---

## 八、DRA 原生多卡机制与未来展望

本章基于 Kubernetes 官方 DRA 文档的最新特性，分析 DRA 在未来多卡 GPU 虚拟化场景中的原生能力。

### 8.1 DRA 对多卡的原生支持

Kubernetes DRA 从架构设计层面即为多设备场景而生：

| DRA 特性 | 多卡支持方式 | 实验涉及 |
|:---------|:-------------|:---------|
| **ResourceSlice 的多设备列表** | 同一个 ResourceSlice 可描述节点上的所有 GPU 设备 | ✅ Worker 节点 1 个设备 |
| **ResourceClaim 的多请求** | 一个 Claim 可包含多个 `requests` 子请求 | ✅ `double-gpu-0` |
| **adminAccess** (v1.36 Stable) | 运维人员可创建跨所有设备的访问请求 | ❌ 未实验 |
| **Consumable Capacity** (v1.36 Beta) | 设备容量可被多个 Claim 按需消耗 | ⚠️ HAMi 实现依赖 |
| **Partitionable Devices** (v1.36 Beta) | 跨物理设备的逻辑设备分区 | ❌ 未实验 |

### 8.2 Partitionable Devices（DRA v1.36 Beta）

这是 DRA 原生支持多卡切分的关键机制——**Shared Counters**。

**工作原理：**

```
┌──────────────────────────────────────────────────┐
│  节点有 4 张 GPU（跨多物理设备的分区能力）          │
│                                                    │
│  物理设备:                                         │
│  ┌──────┐ ┌──────┐ ┌──────┐ ┌──────┐             │
│  │GPU-0 │ │GPU-1 │ │GPU-2 │ │GPU-3 │             │
│  │4GB   │ │4GB   │ │4GB   │ │4GB   │             │
│  └──┬───┘ └──┬───┘ └──┬───┘ └──┬───┘             │
│     │        │        │        │                   │
│     └──Shared Counters: gpu-memory (16GB total)───┘
│                                                    │
│  ResourceClaim 可请求任意组合的容量:                  │
│  ├─ Pod-A: 需要 6GB → 从 GPU-0 取 4GB + GPU-1 取 2GB│
│  └─ Pod-B: 需要 4GB → 从 GPU-1 剩余 2GB + GPU-2 取 2GB│
└──────────────────────────────────────────────────┘
```

**Shared Counters 的配置方式（官方示例）：**

```yaml
kind: ResourceSlice
spec:
  devices:
  - name: gpu-0
    attributes:
      vendor: nvidia
    capacity:
      gpu-memory:
        value: "4Gi"
    # Shared Counter 通过 deviceID 关联
  - name: gpu-1
    attributes:
      vendor: nvidia
    capacity:
      gpu-memory:
        value: "4Gi"
---
# 定义一个 Shared Counter：允许跨物理设备共享容量
kind: DeviceClass
spec:
  config:
  - opaque:
      driver: hami-core-gpu.project-hami.io
      parameters:
        raw: |
          {"sharedCounters": [{"name": "gpu-memory"}]}
```

**优势对比：**

| 维度 | 当前 HAMi 实现 | DRA Partitionable Devices |
|:-----|:---------------|:--------------------------|
| 隔离机制 | LD_PRELOAD 软拦截 | DRA 原生 capacity 约束 |
| 跨设备切分 | 需驱动层支持 | DRA 原生 Shared Counters |
| 标准化 | HAMi 自定义 | K8s 标准 API |
| 版本 | 现有 | v1.36+ Beta |
| 驱动改造成本 | 低（HOOK 方式） | 需 DRA 驱动重写 |

### 8.3 DRA 对多卡调度的增强

DRA 提供三种级别的调度增强，直接服务于多卡场景：

| 级别 | DRA 特性 | 对应多卡场景 |
|:----|:---------|:-------------|
| **设备级** | DeviceClass CEL selectors + capacity 过滤 | 按显存/算力需求筛选合适的 GPU |
| **节点级** | ResourceSlice nodeName 约束 | 确保 GPU 在可访问节点上 |
| **集群级** | Scheduler 跨节点全局 view | 跨节点多卡分配（binpack/spread） |

**多卡调度流程（DRA 原生）：**

```
1️⃣ 提交 ResourceClaim (requests: ×2 GPU)
        │
        ▼
2️⃣ Scheduler 扫描所有节点的 ResourceSlice
  ├─ Node-1: GPU-0 (4Gi free), GPU-1 (2Gi free)
  ├─ Node-2: GPU-0 (4Gi free), GPU-1 (4Gi free)
  └─ Node-3: GPU-0 (1Gi free)
        │
        ▼
3️⃣ CEL 表达式过滤 + capacity 匹配
  → 候选: Node-2 (GPU-0 + GPU-1) 4Gi × 2
        │
        ▼
4️⃣ First-fit 分配 → ResourceClaim 记录分配详情
        │
        ▼
5️⃣ Pod 调度到 Node-2 → kubelet + 驱动配置设备
```

### 8.4 DRA 原生 vs HAMi 自定义多卡方案对比

| 对比维度 | HAMi DRA 当前实现 | DRA 原生方案 (未来演进) |
|:---------|:-----------------|:----------------------|
| **资源模型** | HAMi 自定义 capacity（memory/cores） | DRA 标准化 capacity 模型 |
| **调度策略** | Scheduler Extender 扩展 | DRA Scheduler 原生调度 |
| **共享能力** | 通过 Consumable Capacity + 驱动配合 | 原生 Partitionable Devices |
| **可观测性** | 无内置指标 | Device Health Monitoring + PodResourcesLister |
| **抢占机制** | ❌ 不支持 | ❌ DRA 也不支持（未来可能） |
| **跨节点逻辑设备** | ❌ 未实现 | ⚠️ Partitionable Devices Beta |
| **成熟度** | 生产可用（v1 稳定） | 实验性（v1.36 Beta） |

### 8.5 HAMi DRA 驱动演进路线图

结合 DRA 官方特性演进，对本项目的 `k8s-dra-driver` 驱动的推测演进路径：

```mermaid
graph LR
    A[当前: v0.1.0<br/>基础 DRA 支持] --> B[近期: Consumable Capacity<br/>允许多 Claim 共享单卡]
    B --> C[中期: Shared Counters<br/>跨设备容量池化]
    C --> D[远期: Partitionable Devices<br/>跨物理设备逻辑分区]
    D --> E[最终: DRA 原生 GPU 虚拟化<br/>替代 LD_PRELOAD]
    
    style A fill:#f9f,stroke:#333,color:black
    style E fill:#9f9,stroke:#333,color:black
```

> **注**：以上演进路线基于 DRA 官方特性推测，实际进度取决于 HAMi 社区和 K8s DRA 上游的推进速度。

### 8.6 多卡场景的最佳实践建议

基于 DRA 原生机制和现有开源方案，针对不同场景的建设建议：

#### 短期方案（现在可用）

```
┌──────────────────────────────────────────┐
│  场景：2-4× 消费级 GTX/RTX 显卡           │
│                                          │
│  推荐：HAMi v1 (Extended Resources)       │
│  ├─ 成熟稳定，生产可用                      │
│  ├─ 完善的多卡分配和隔离                    │
│  └─ 社区活跃，问题响应快                    │
│                                          │
│  部署方式：Helm                           │
│  helm repo add hami https://...          │
│  helm install hami hami/hami             │
└──────────────────────────────────────────┘
```

#### 中期方案（适合探索）

```
┌──────────────────────────────────────────┐
│  场景：尝试 DRA 新特性                      │
│                                          │
│  推荐：HAMi DRA (本项目)                   │
│  ├─ 体验 DRA 原生机制                      │
│  ├─ 需 K8s ≥ 1.34 + DRA 开启              │
│  ├─ 多卡能力待完善                         │
│  └─ 适合技术探索和贡献                      │
└──────────────────────────────────────────┘
```

#### 长期方案（理想目标）

```
┌──────────────────────────────────────────┐
│  场景：大规模 A100/H100 集群               │
│                                          │
│  推荐：NVIDIA MIG + DRA 混合              │
│  ├─ MIG 提供硬隔离保障 SLA                 │
│  ├─ DRA 提供灵活调度                       │
│  ├─ GPU Operator 统一管理                  │
│  └─ 发挥两种技术各自的优势                  │
└──────────────────────────────────────────┘
```

---

## 九、总结

### 核心结论

| 排名 | 方案 | 评分 | 一句话总结 |
|:---:|:----|:----:|:----------|
| 🥇 | **HAMi v1** | ⭐⭐⭐⭐⭐ | 消费级多卡最优选，成熟稳定，社区活跃 |
| 🥇 | **NVIDIA MIG** | ⭐⭐⭐⭐⭐ | 企业级硬隔离最优选，但限高端 GPU |
| 🥈 | **HAMi DRA** | ⭐⭐⭐⭐ | 未来方向，DRA 原生，等待生态成熟 |
| 🥈 | **Volcano + HAMi** | ⭐⭐⭐⭐ | AI 训练平台首选，批调度 + GPU 共享 |
| 🥉 | **GPU Operator Time-Slicing** | ⭐⭐⭐ | 简单部署，但无显存隔离 |

### 对本项目的启发

1. **当前方案（HAMi DRA）** 的多卡能力已在上游实现（DS 中的 `double-gpu-0` ResourceClaim），但受限于单卡物理环境无法演示
2. **建议后续实验** 使用至少 2 张 NVIDIA GPU（可以是 GTX 1050 Ti SLI 或 RTX 3060 等消费级显卡）
3. **HAMi DRA 对比 HAMi v1**：DRA 方案更符合 K8s 原生治理方向，但成熟度略低；短期建议以 HAMi v1 做生产部署
4. **长期展望**：随着 DRA v1.36+ Partitionable Devices 等特性成熟，DRA 将提供原生 GPU 切分能力，逐步替代 LD_PRELOAD 软拦截方案

---

## 参考链接

- [Project-HAMi / HAMi](https://github.com/Project-HAMi/HAMi) — 社区核心项目
- [Project-HAMi / k8s-dra-driver](https://github.com/Project-HAMi/k8s-dra-driver) — DRA 版本驱动
- [NVIDIA GPU Operator](https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/) — NVIDIA 官方 GPU 管理
- [NVIDIA MIG 用户指南](https://docs.nvidia.com/datacenter/tesla/mig/) — MIG 硬件分区文档
- [Volcano](https://volcano.sh/) — CNCF 批调度系统
- [NVIDIA Time-Slicing](https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/gpu-sharing.html) — 时间片共享
- [Kubernetes DRA](https://kubernetes.io/docs/concepts/scheduling-eviction/dynamic-resource-allocation/) — 动态资源分配
