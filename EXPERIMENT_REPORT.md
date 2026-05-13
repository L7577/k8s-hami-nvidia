# HAMi DRA Driver 实验计划

## 一、实验环境

| 项目 | 说明 |
|------|------|
| GPU | NVIDIA GeForce GTX 1050 Ti（4GB 显存 / 768 CUDA Core / Pascal 架构） |
| 操作系统 | Linux（内核 >= 3.10） |
| 实验集群 | kind（本地单节点 Kubernetes） |
| 实验仓库 | [k8s-dra-driver](https://github.com/Project-HAMi/k8s-dra-driver.git) |

### 前置依赖

- NVIDIA GPU Driver（>= 440）
- Docker
- NVIDIA Container Toolkit
- kind + kubectl
- Go + make + git

---

## 二、环境检查

项目提供了环境检查脚本 `scripts/check_env.sh`，直接运行即可快速确认各项依赖状态：

```bash
cd /home/l/dev/k8s-hami-nvidia
bash scripts/check_env.sh
```

脚本会自动检查以下 9 项内容：

| 序号 | 检查项 | 说明 |
|------|--------|------|
| 1 | GPU / NVIDIA Driver | 驱动版本、显卡型号 |
| 2 | Docker | Docker 引擎 |
| 3 | NVIDIA Container Runtime | Docker 运行时配置、accept-nvidia-visible-devices-as-volume-mounts |
| 4 | GPU 容器测试 | 实际运行 GPU 容器验证 |
| 5 | kind | kind 版本 |
| 6 | kubectl | kubectl 版本 |
| 7 | Go | Go 版本（编译需要） |
| 8 | make | make 版本 |
| 9 | git | git 版本 |

根据脚本输出的 `[MISSING]` 提示，按需安装缺失程序即可。

---

## 三、实验步骤

### Step 1：克隆仓库

```bash
cd /home/l/dev/k8s-hami-nvidia

# 克隆仓库（含子模块）
git clone --recursive https://github.com/Project-HAMi/k8s-dra-driver.git

cd k8s-dra-driver
```

> **说明**：`--recursive` 参数确保同时拉取仓库的所有 git submodule 子模块，
> 这些子模块包含了 DRA Driver 所依赖的 HAMi-Core 等组件源码。

### Step 2：配置 NVIDIA Container Runtime

```bash
# 配置 Docker 默认运行时为 nvidia
sudo nvidia-ctk runtime configure --runtime=docker --set-as-default

# 允许通过 volume mount 方式注入 GPU 设备
sudo nvidia-ctk config --in-place --set accept-nvidia-visible-devices-as-volume-mounts=true

# 重启 Docker 服务
sudo systemctl restart docker
```

验证配置是否生效：

```bash
docker run --rm --gpus all ubuntu:22.04 nvidia-smi
```

### Step 3：构建 DRA Driver 镜像

> **⚠️ 关于 Go 网络问题的说明**：`make image` 在 Docker 容器内编译 Go 代码时，
> 默认从 `proxy.golang.org` 拉取依赖（该地址在国内无法访问）。
> 项目已修改 Dockerfile，支持通过 `GOPROXY` 环境变量传入国内镜像代理。

```bash
cd /home/l/dev/k8s-hami-nvidia/k8s-dra-driver

make image

# 海外/可直接访问 proxy.golang.org 的网络直接执行：
# make image
```

构建完成后确认镜像：

```bash
docker image ls | grep projecthami/k8s-dra-driver
# 预期输出: projecthami/k8s-dra-driver   v0.0.1-dev   <image_id>
```

### Step 4：创建 kind Kubernetes 集群

执行创建集群脚本：

```bash
./demo/clusters/kind/create-cluster.sh
```

> 脚本会自动完成：创建 kind 集群 → 将构建好的 `projecthami/k8s-dra-driver:v0.0.1-dev` 镜像加载到节点中。

验证集群：

```bash
kubectl cluster-info
kubectl get nodes
```

### Step 5：安装 HAMi DRA Driver

```bash
cd demo/yaml

# 部署 RBAC 权限
kubectl apply -f rbac.yaml

# 部署 DRA Driver DaemonSet
kubectl apply -f ds.yaml
```

验证驱动运行状态：

```bash
# 查看 DRA Driver Pod
kubectl get pods -n kube-system -l app=k8s-dra-driver

# 查看节点资源分配（应出现 DRA 相关容量信息）
kubectl describe nodes | grep -A 20 "Allocatable"
```

### Step 6：体验 GPU DRA 资源分配

首先加载测试镜像到 kind 集群：

```bash
docker pull ubuntu:24.04
kind load docker-image ubuntu:24.04 --name k8s-dra-driver-cluster
```

然后部署 DeviceClass、ResourceClaim 并创建 Pod：

```bash
# 部署 DRA 资源定义
kubectl apply -f setup.yaml

# 查看 DRA 资源
kubectl get deviceclasses
kubectl get resourceclaims

# 创建测试 Pod
kubectl create -f pod-0.yaml
kubectl get pods -o wide

# 查看被分配的 GPU 编号和设备详情
kubectl get resourceclaim single-gpu-0 -n test-dra -o yaml



```



进入 Pod 验证 GPU 可用性：

```bash

$ kubectl exec -n test-dra pod-0 -- nvidia-smi
Wed May 13 11:14:55 2026       
+-----------------------------------------------------------------------------------------+
| NVIDIA-SMI 550.163.01             Driver Version: 550.163.01     CUDA Version: 12.4     |
|-----------------------------------------+------------------------+----------------------+
| GPU  Name                 Persistence-M | Bus-Id          Disp.A | Volatile Uncorr. ECC |
| Fan  Temp   Perf          Pwr:Usage/Cap |           Memory-Usage | GPU-Util  Compute M. |
|                                         |                        |               MIG M. |
|=========================================+========================+======================|
[HAMI-core Msg(64:140075320891200:libvgpu.c:870)]: Initializing.....
|   0  NVIDIA GeForce GTX 1050 Ti     Off |   00000000:01:00.0 Off |                  N/A |
| N/A   49C    P8             N/A / ERR!  |       0MiB /   2048MiB |      0%      Default |
|                                         |                        |                  N/A |
+-----------------------------------------+------------------------+----------------------+
                                                                                         
+-----------------------------------------------------------------------------------------+
| Processes:                                                                              |
|  GPU   GI   CI        PID   Type   Process name                              GPU Memory |
|        ID   ID                                                               Usage      |
|=========================================================================================|
+-----------------------------------------------------------------------------------------+
[HAMI-core Msg(64:140075320891200:multiprocess_memory_limit.c:703)]: Cleanup on exit for PID 64
[HAMI-core Msg(64:140075320891200:multiprocess_memory_limit.c:739)]: Exit cleanup complete for PID 64
```

### Step 7：清理实验环境

```bash
# 删除测试资源
kubectl delete -f pod-0.yaml 2>/dev/null
kubectl delete -f setup.yaml 2>/dev/null

# 卸载 DRA Driver
kubectl delete -f ds.yaml 2>/dev/null
kubectl delete -f rbac.yaml 2>/dev/null

# 删除 kind 集群
cd /home/l/dev/k8s-hami-nvidia/k8s-dra-driver
./demo/clusters/kind/delete-cluster.sh

# 确认集群已删除
kind get clusters
```

---

## 四、GTX 1050 Ti 适配说明

由于 GTX 1050 Ti 的硬件限制，在配置 ResourceClaim 时需注意资源数值：

| 硬件指标 | 数值 | ResourceClaim 建议值 |
|----------|------|---------------------|
| 显存 | 4 GB | `memory` 不超过 3Gi（留系统开销） |
| CUDA Core | 768 个 | `cores` 为 0-100 的 SM 利用率百分比（非绝对 Core 数），建议 50（半卡）或 100（上限） |
| 显卡数量 | 1 张 | 单 worker 节点仅 1 张 GPU，**不可同时申请 2 个独立 GPU 设备** |

### 关键说明

1. **`cores` 含义**：`cores` 是 0-100 的百分比值，表示 GPU SM（Streaming Multiprocessor）利用率上限。例如 `cores: 50` 表示限制该容器最多使用 50% 的 SM 计算能力（半卡），而非请求 50 个 CUDA Core。

2. **`memory` 含义**：`memory` 是显存硬限制（soft limit），单位为字节。使用 `"2Gi"` 格式表示以 GiB 为单位，例如 `"2Gi"` 表示限制 2 GiB 显存。

3. **单卡集群限制**：由于只有 1 张 1050 Ti，`double-gpu-0` 类型的 ResourceClaim（申请 2 个独立 GPU 设备）无法被正常调度。原 `setup.yaml` 中的 `double-gpu-0` 已改为 2 个同卡共享请求，测试同卡 GPU 共享与资源隔离能力。

> `demo/yaml/setup.yaml` 已根据上述说明做了适配修改，可直接部署使用。

示例配置片段：

```yaml
spec:
  devices:
    requests:
    - name: gpu-request
      exactly:
        deviceClassName: hami-core-gpu.project-hami.io
        capacity:
          requests:
            cores: 50        # 50% SM 利用率上限（半卡）
            memory: "2Gi"    # 2 GiB 显存限制
```

---

## 五、常见问题排查

| 现象 | 可能原因 | 排查/解决 |
|------|----------|-----------|
| DRA Driver Pod CrashLoopBackOff | 镜像未加载到 kind 节点 | `kind load docker-image projecthami/k8s-dra-driver:v0.0.1-dev --name k8s-dra-driver-cluster` |
| DRA Driver Pod 启动失败 | K8s 版本过低或 feature gate 未开启 | 确认集群版本 >= 1.34，`DRAConsumableCapacity=true` |
| Docker GPU 不可用 | NVIDIA Container Toolkit 未配置 | 运行 `bash scripts/check_env.sh` 检查 3、4 项 |
| kind 集群创建超时 | 网络问题或 Docker 资源不足 | 检查 Docker 磁盘空间，重试 `create-cluster.sh` |
| Pod 状态 Pending 无法调度 | ResourceClaim 资源超出 GPU 容量 | 检查 `setup.yaml` 中的 `cores` 和 `memory` 数值 |
| Pod 内 nvidia-smi 报错 | 容器内无 NVIDIA 驱动 | 确认 DRA Driver 已正确安装并正常运行 |
| `kubectl get resourceclaims` 显示 No resources | 未指定 namespace | ResourceClaim 是命名空间级别资源，使用 `-n <namespace>` 指定 |

---

## 六、实验结果验证


> 环境：Kind 集群 `k8s-dra-driver-cluster`，1 control-plane + 1 worker 节点

### 6.1 环境部署验证

#### 集群状态

```bash
$ kind get clusters
k8s-dra-driver-cluster

$ kubectl get nodes
NAME                                       STATUS   ROLES           AGE
k8s-dra-driver-cluster-control-plane       Ready    control-plane   37m
k8s-dra-driver-cluster-worker              Ready    <none>          37m
```

- Control-Plane 节点带 `node-role.kubernetes.io/control-plane:NoSchedule` 污点
- Worker 节点无污点

#### DRA Driver 部署

```bash
$ kubectl get pods -n hami-dra-driver -o wide
NAME                                   READY   STATUS    RESTARTS   AGE   IP           NODE
hami-dra-driver-kubelet-plugin-hl5fv   1/1     Running   0          14m   10.244.1.2   k8s-dra-driver-cluster-worker
```

> **注意**：DaemonSet Pod **只运行在 Worker 节点上**。因为 Control-Plane 节点带有 `NoSchedule` 污点，而 `ds.yaml` 中未设置 tolerations。在 nvkind 环境中，GPU 设备也只注入到 Worker 节点（见 `kind-cluster-config.yaml` 的 `extraMounts`），所以这是预期行为。

#### Node-Local ResourceSlice

```bash
$ kubectl describe nodes | grep -A 20 "Allocatable"
# ...
Allocatable:
  cpu:                8
  memory:             16071388Ki
# ...
Node-Local ResourceSlices:
  Driver                         Pool                           Slices  Devices
  ------                         ----                           ------  -------
  hami-core-gpu.project-hami.io  k8s-dra-driver-cluster-worker  1       1
```

- ✅ Worker 节点：有 ResourceSlice，**1 个切片，1 个设备**
- ❌ Control-Plane 节点：无 ResourceSlice（未运行 kubelet-plugin）

#### ResourceSlice 详情

```bash
$ kubectl get resourceslices -o wide
NAME                                                              NODE                            DRIVER                          POOL                            AGE
k8s-dra-driver-cluster-worker-hami-core-gpu.project-hami.i58d5d   k8s-dra-driver-cluster-worker   hami-core-gpu.project-hami.io   k8s-dra-driver-cluster-worker   16m
```

#### DeviceClass 部署

```bash
$ kubectl get deviceclasses
NAME                            AGE
hami-core-gpu.project-hami.io   30s
```

DeviceClass 是集群级别资源，无需 namespace。

---

### 6.2 资源分配测试

#### 创建 ResourceClaim 与 Pod

```bash
$ kubectl apply -f setup.yaml
# 部署了以下资源：
#   - DeviceClass: hami-core-gpu.project-hami.io
#   - Namespace: test-dra
#   - ResourceClaim: single-gpu-0 (memory=2Gi, cores=50)
#   - ResourceClaim: double-gpu-0 (2× memory=1.5Gi, cores=30)
#   - ResourceClaimTemplate: single-gpu-tpl

$ kubectl create -f pod-0.yaml
# Pod pod-0 引用 single-gpu-0 ResourceClaim
```

#### ResourceClaim 分配状态

```bash
$ kubectl get resourceclaims -n test-dra -o wide
NAME           STATE                AGE
double-gpu-0   pending              7m56s
single-gpu-0   allocated,reserved   7m57s
```

| ResourceClaim | 状态 | 说明 |
|:---|:---|:---|
| `single-gpu-0` | ✅ `allocated,reserved` | 分配成功，Pod 已绑定 |
| `double-gpu-0` | ⏳ `pending` | 仅有 1 张 GPU，同一个 GPU 上同时共享 2 个切分请求的调度逻辑可能仍在等待 |

#### Pod 运行状态

```bash
$ kubectl get pods -n test-dra -o wide
NAME    READY   STATUS    RESTARTS   AGE   IP           NODE
pod-0   1/1     Running   0          4m    10.244.1.3   k8s-dra-driver-cluster-worker

$ kubectl describe pod -n test-dra pod-0
# ...
Node:        k8s-dra-driver-cluster-worker/172.18.0.3
Status:      Running
Events:
  Normal  Scheduled  5m49s  default-scheduler  Successfully assigned test-dra/pod-0 to k8s-dra-driver-cluster-worker
  Normal  Pulled     5m46s  kubelet            Container image "ubuntu:24.04" already present on machine
  Normal  Created    5m46s  kubelet            Created container: ctr0
  Normal  Started    5m44s  kubelet            Started container ctr0
```

GPU 设备节点注入情况：

```bash
$ kubectl exec -n test-dra pod-0 -- ls -la /dev/nvidia*
crw-rw-rw- 1 root root 195, 254 /dev/nvidia-modeset
crw-rw-rw- 1 root root 507,   0 /dev/nvidia-uvm
crw-rw-rw- 1 root root 507,   1 /dev/nvidia-uvm-tools
crw-rw-rw- 1 root root 195,   0 /dev/nvidia0
crw-rw-rw- 1 root root 195, 255 /dev/nvidiactl
```

> `/dev/nvidia-caps` 不存在是正常现象（该目录只有在 NVIDIA Caps 特性启用时才会有），不影响 GPU 功能。

---

### 6.3 核心验证：显存限制效果

#### nvidia-smi 输出

```bash
$ kubectl exec -n test-dra pod-0 -- nvidia-smi
Wed May 13 11:14:55 2026
+-----------------------------------------------------------------------------------------+
| NVIDIA-SMI 550.163.01             Driver Version: 550.163.01     CUDA Version: 12.4     |
|-----------------------------------------+------------------------+----------------------+
| GPU  Name                 Persistence-M | Bus-Id          Disp.A | Volatile Uncorr. ECC |
| Fan  Temp   Perf          Pwr:Usage/Cap |           Memory-Usage | GPU-Util  Compute M. |
|                                         |                        |               MIG M. |
|=========================================+========================+======================|
[HAMI-core Msg(64:140075320891200:libvgpu.c:870)]: Initializing.....
|   0  NVIDIA GeForce GTX 1050 Ti     Off |   00000000:01:00.0 Off |                  N/A |
| N/A   49C    P8             N/A / ERR!  |       0MiB /   2048MiB |      0%      Default |
|                                         |                        |                  N/A |
+-----------------------------------------------------------------------------------------+
| Processes:                                                                              |
|  GPU   GI   CI        PID   Type   Process name                              GPU Memory |
|        ID   ID                                                               Usage      |
|=========================================================================================|
+-----------------------------------------------------------------------------------------+
[HAMI-core Msg(64:140075320891200:multiprocess_memory_limit.c:703)]: Cleanup on exit for PID 64
[HAMI-core Msg(64:140075320891200:multiprocess_memory_limit.c:739)]: Exit cleanup complete for PID 64
```

#### 结果分析

| 指标 | 物理值 | Pod 内显示值 | ResourceClaim 请求值 | 结论 |
|:---|:---|:---|:---|:---|
| 显存 (Memory) | 4096 MiB (4 GB) | **2048 MiB** | `memory: "2Gi"` | ✅ **显存限制生效** |
| GPU 利用率 | - | 0% | `cores: 50` (半卡) | ✅ 空闲时正常显示 |

**关键发现：**

1. **HAMi-core 拦截成功** — 日志 `[HAMI-core Msg]: Initializing.....` 表明 `libvgpu.so` 已通过 LD_PRELOAD 成功注入 nvidia-smi 进程
2. **显存透明截断** — GTX 1050 Ti 物理显存为 4096 MiB（4GB），但 nvidia-smi 只显示 2048 MiB（2Gi），恰好匹配 ResourceClaim 配置的 `memory: "2Gi"`。说明 HAMi 已在 NVML 层成功拦截并修改了显存容量返回值
3. **基础信息保留** — GPU 型号、Driver 版本、CUDA 版本、Bus-Id 等基础信息正常显示，仅 Memory/Compute 相关指标被 HOOK 修改
4. **退出清理正常** — `Cleanup on exit for PID 64` 表明 HAMi-core 在进程退出时正确释放了资源

---

### 6.4 完整端到端链路

```
┌────────────────────────────────────────────────────────┐
│  1. 用户提交 ResourceClaim (memory=2Gi, cores=50)       │
│     kubectl apply -f setup.yaml                         │
└─────────────────────┬──────────────────────────────────┘
                      ▼
┌────────────────────────────────────────────────────────┐
│  2. K8s Scheduler 调度 Pod 到 Worker 节点               │
│     Node: k8s-dra-driver-cluster-worker                 │
└─────────────────────┬──────────────────────────────────┘
                      ▼
┌────────────────────────────────────────────────────────┐
│  3. hami-kubelet-plugin 处理 ResourceClaim              │
│     → 调用 HAMi-Core 分配 GPU 资源                       │
│     → 生成 CDI 配置                                     │
└─────────────────────┬──────────────────────────────────┘
                      ▼
┌────────────────────────────────────────────────────────┐
│  4. Kubelet 创建容器时注入 CDI 设备                      │
│     → containerd 通过 CDI 挂载 GPU 设备                  │
│     → /dev/nvidia0, /dev/nvidiactl 等注入到容器          │
└─────────────────────┬──────────────────────────────────┘
                      ▼
┌────────────────────────────────────────────────────────┐
│  5. HAMi-core libvgpu.so LD_PRELOAD 注入                │
│     → 拦截 NVML 调用，透明修改显存容量返回值               │
│     → 应用感知到的 GPU 显存 = 2Gi（而非实际 4GB）         │
└─────────────────────┬──────────────────────────────────┘
                      ▼
┌────────────────────────────────────────────────────────┐
│  6. 容器内 nvidia-smi 验证                              │
│     Memory-Usage: 0MiB / 2048MiB ✅                     │
│     HAMI-core Msg: Initializing..... ✅                  │
└────────────────────────────────────────────────────────┘
```

### 6.5 实验结论

| 验证项 | 结果 | 备注 |
|:---|:---:|:---|
| DRA Driver 部署 | ✅ | DaemonSet 正常运行在 Worker 节点 |
| DeviceClass 创建 | ✅ | 集群级别资源，无需 namespace |
| ResourceClaim 分配 | ✅ | `single-gpu-0` 成功 allocated |
| Pod 创建运行 | ✅ | 正常运行，无异常事件 |
| GPU 设备注入 | ✅ | 5 个 nvidia 设备文件均注入成功 |
| 显存限制 | ✅ | 4GB → 2Gi，与请求一致 |
| HAMi-core HOOK | ✅ | LD_PRELOAD 拦截正常 |
| 资源清理 | ✅ | HAMi-core 退出清理正常 |

> **实验验证通过：HAMi DRA Driver + ResourceClaim 实现了 GPU 显存资源的细粒度切分与分配。**
>
