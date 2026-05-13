# k8s-hami-nvidia

> HAMi DRA Driver 本地实验项目 — 基于 Kubernetes DRA（Dynamic Resource Allocation）机制，实现 NVIDIA GPU 资源的细粒度切分与隔离。

## 项目结构

```
k8s-hami-nvidia/
├── README.md                    # 本文件 — 项目说明
├── EXPERIMENT_REPORT.md         # 实验报告 — 完整实验过程与结果分析
├── Dockerfile                   # 上游 Dockerfile（修改版，添加了 GOPROXY 等国内环境适配）
├── setup.yaml                   # 上游 setup.yaml（修改版，适配 GTX 1050 Ti 显存/核心配置）
├── .gitignore                   # Git 忽略规则
├── scripts/                     # 辅助脚本
│   └── check_env.sh             # 环境检查脚本
```

> **说明**：`Dockerfile` 和 `setup.yaml` 从上游 submodule 中复制到根目录管理，包含针对国内网络环境和 GTX 1050 Ti 硬件的适配修改。

## 实验概述

通过 Kubernetes DRA（Dynamic Resource Allocation）机制，使用 HAMi 的 `k8s-dra-driver` 实现：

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

### 快速开始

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

## 适配修改说明

本仓库在上游基础上做了以下适配：

| 文件 | 修改内容 | 原因 |
|:---|:---|---:|
| `Dockerfile` | 添加 `GOPROXY` 环境变量支持，默认使用 `goproxy.cn` | 国内网络无法访问 `proxy.golang.org` |
| `setup.yaml` | 显存限制改为 2Gi，cores 改为 50 | GTX 1050 Ti 仅 4GB 显存，单卡环境 |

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

## 相关链接

- [Project HAMi / k8s-dra-driver](https://github.com/Project-HAMi/k8s-dra-driver) — 上游仓库
- [Kubernetes DRA (Dynamic Resource Allocation)](https://kubernetes.io/docs/concepts/scheduling-eviction/dynamic-resource-allocation/)
- [CDI (Container Device Interface)](https://tags.cncf.io/container-device-interface)

## License

实验代码遵循上游项目的 [Apache 2.0 许可](https://github.com/Project-HAMi/k8s-dra-driver/blob/main/LICENSE)。
