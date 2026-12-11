# FaceFusion 原生飞牛 fnOS 安装包（FPK）

在飞牛 fnOS（x86_64）上**原生运行**的 FaceFusion 3.9.2，**无需 Docker、无需宿主机额外安装 Python/CUDA/ROCm/FFmpeg**，全部运行依赖内置于自包含 Ubuntu 24.04 rootfs 中，通过 `bubblewrap` 非特权用户命名空间沙箱运行（参考 `fnos.fpk.comfyui-gfx906` 架构）。

维护：Cob。

## 两个发行版本

| 版本包名 | 应用 ID | 内置加速后端 | 宿主机要求 |
|---|---|---|---|
| `facefusion-cuda_3.9.2-cob.1_amd64.fpk` | `facefusion-cuda` | **NVIDIA CUDA 12**（`onnxruntime-gpu 1.24.4` + CUDA 12 / cuDNN 9）+ **Intel 核显**（`onnxruntime-openvino 1.24.1` + OpenCL/Level-Zero）+ **CPU** | 有 N 卡时只需飞牛已装 NVIDIA 驱动；无 N 卡自动切 Intel 核显或 CPU |
| `facefusion-rocm_3.9.2-cob.1_amd64.fpk` | `facefusion-rocm` | **AMD gfx906 专用 ROCm**（自编译含 `gfx906` 内核的 `onnxruntime-rocm 1.22.2` + `mixa3607` ROCm 7.x）+ **主流 AMD ROCm 7.0**（官方 `onnxruntime-rocm 1.22.2.post3`，覆盖 gfx908/90a/942/950/1030/1100/1101/1200/1201）+ **Intel 核显 OpenVINO** + **CPU** | 无需宿主机 ROCm；自动读取 `/sys/class/kfd` 的 `gfx_target_version` 区分 `gfx906`（`90006`）与其他主流 A 卡 |

- 安装向导与应用设置中均可选择推理后端：**自动检测（默认）**，或手动强制指定独显 / Intel 核显 / CPU；更换显卡无需重装 FPK。
- 首次启动会自动将默认模型下载至共享文件夹，后续重启或升级应用均保留不丢失。

## 访问方式

1. **飞牛桌面图标（推荐）**：经飞牛统一网关（`/app/facefusion-cuda/` 或 `/app/facefusion-rocm/`）免密进入，支持 FN Connect 外网访问；默认仅管理员可用，可在应用设置里开放给所有飞牛用户。
2. **直连端口（可选，默认 `7860`）**：`http://NAS-IP:端口`，内置 nginx Basic Auth 密码保护（SHA-512 哈希存储，不落明文）；可在应用设置中随时关闭或改密。

## 数据目录与持久化

- **共享文件夹 `FaceFusion`**（卸载应用不会删除）：
  - `models/`：ONNX 模型文件（首次按需自动从 GitHub / `hf-mirror.com` 下载）
  - `jobs/`：批处理与任务队列数据
  - `output/`：输出文件
  - `temp/`：临时帧与中间文件
  - `config/facefusion.ini`：FaceFusion 配置文件
- **授权目录**：在飞牛应用中心的「设置 → 授权目录」中添加其他存储空间目录并重启后，自动挂载到沙箱内 `/mnt/<目录名>`。
- **应用数据目录**（卸载时可选保留或删除）：运行日志（自动 10 MB 轮转）、GPU 内核缓存（`.caches/`）、直连密码（`.htpasswd`）及解压后的只读运行环境。

## 本地构建

全程使用普通用户 + `/usr/bin/bwrap` 与 `fnpack` 构建，无需 Docker daemon：

```bash
# 1. 构建 CUDA + Intel 核显 + CPU 版
./build-fpk.sh cuda

# 2. 编译含 gfx906 内核的 onnxruntime-rocm 1.22.2 wheel（仅首次需要，缓存于 fnos-cache/wheels/gfx906/）
./fnos/tools/build-ort-gfx906.sh

# 3. 构建 ROCm（gfx906 + 主流 ROCm 7.0）+ Intel 核显 + CPU 版
REUSE_BASE=1 ./build-fpk.sh rocm
```

产物输出在 `dist-fnos/`（每个变体自动仅保留最新 2 个版本）。常用环境变量：`COB_REV=1`（小版本号）、`REUSE_BASE=1`（复用公共基础 rootfs）、`REUSE_ROOTFS=1`（仅改 `fnos/` 脚本时快速重打包）。
