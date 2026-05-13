#!/bin/bash
# HAMi DRA Driver 实验 - 环境检查脚本

set -e

echo "============================================"
echo "  HAMi DRA Driver 实验环境检查"
echo "============================================"
echo ""

# 颜色
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

check() {
    if [ $? -eq 0 ]; then
        echo -e "  [${GREEN}OK${NC}] $1"
    else
        echo -e "  [${RED}MISSING${NC}] $1"
    fi
}

# 1. GPU & Driver
echo "--- 1. GPU / NVIDIA Driver ---"
DRIVER_VER=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null || true)
GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null || true)
if [ -n "$DRIVER_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] NVIDIA Driver: $DRIVER_VER"
    echo -e "  [${GREEN}OK${NC}] GPU: $GPU_NAME"
else
    echo -e "  [${RED}MISSING${NC}] NVIDIA Driver 未安装或 nvidia-smi 不可用"
fi

# 2. Docker
echo ""
echo "--- 2. Docker ---"
DOCKER_VER=$(docker --version 2>/dev/null || true)
if [ -n "$DOCKER_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] $DOCKER_VER"
else
    echo -e "  [${RED}MISSING${NC}] Docker 未安装"
fi

# 3. NVIDIA Container Runtime
echo ""
echo "--- 3. NVIDIA Container Runtime ---"
# 检查 docker 是否有 nvidia runtime
if docker info 2>/dev/null | grep -q "nvidia"; then
    echo -e "  [${GREEN}OK${NC}] NVIDIA Runtime 已配置为 Docker 运行时"
else
    echo -e "  [${RED}MISSING${NC}] NVIDIA Runtime 未配置（请执行: sudo nvidia-ctk runtime configure --runtime=docker --set-as-default）"
fi

# 检查 accept-nvidia-visible-devices-as-volume-mounts 配置
if [ -f /etc/nvidia-container-runtime/config.toml ]; then
    if grep -q "accept-nvidia-visible-devices-as-volume-mounts\s*=\s*true" /etc/nvidia-container-runtime/config.toml 2>/dev/null; then
        echo -e "  [${GREEN}OK${NC}] accept-nvidia-visible-devices-as-volume-mounts = true"
    else
        echo -e "  [${YELLOW}WARN${NC}] accept-nvidia-visible-devices-as-volume-mounts 未设为 true（请执行: sudo nvidia-ctk config --in-place --set accept-nvidia-visible-devices-as-volume-mounts=true）"
    fi
else
    echo -e "  [${YELLOW}WARN${NC}] 未找到 /etc/nvidia-container-runtime/config.toml（NVIDIA Container Toolkit 可能未安装）"
fi

# 测试 GPU 容器
echo ""
echo "--- 4. GPU 容器测试 ---"
if docker run --rm --gpus all ubuntu:22.04 nvidia-smi -L 2>/dev/null | grep -q "GPU"; then
    echo -e "  [${GREEN}OK${NC}] GPU 容器可正常运行"
else
    echo -e "  [${RED}MISSING${NC}] GPU 容器测试失败（请检查 NVIDIA Container Toolkit 配置）"
fi

# 5. kind
echo ""
echo "--- 5. kind ---"
KIND_VER=$(kind version 2>/dev/null || true)
if [ -n "$KIND_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] $KIND_VER"
else
    echo -e "  [${RED}MISSING${NC}] kind 未安装"
fi

# 6. kubectl
echo ""
echo "--- 6. kubectl ---"
KUBECTL_VER=$(kubectl version --client 2>/dev/null | head -1 || true)
if [ -n "$KUBECTL_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] $KUBECTL_VER"
else
    echo -e "  [${RED}MISSING${NC}] kubectl 未安装"
fi

# 7. Go
echo ""
echo "--- 7. Go ---"
GO_VER=$(go version 2>/dev/null || true)
if [ -n "$GO_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] $GO_VER"
else
    echo -e "  [${RED}MISSING${NC}] Go 未安装（编译 DRA Driver 需要）"
fi

# 8. make
echo ""
echo "--- 8. make ---"
MAKE_VER=$(make --version 2>/dev/null | head -1 || true)
if [ -n "$MAKE_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] $MAKE_VER"
else
    echo -e "  [${RED}MISSING${NC}] make 未安装"
fi

# 9. git
echo ""
echo "--- 9. git ---"
GIT_VER=$(git --version 2>/dev/null || true)
if [ -n "$GIT_VER" ]; then
    echo -e "  [${GREEN}OK${NC}] $GIT_VER"
else
    echo -e "  [${RED}MISSING${NC}] git 未安装"
fi

echo ""
echo "============================================"
echo "  检查完成，请根据 MISSING 提示安装缺失依赖"
echo "============================================"
