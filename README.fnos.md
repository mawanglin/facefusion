# FaceFusion 原生飞牛 fnOS 安装包（FPK）

在飞牛 fnOS（x86_64）上**原生运行**的 FaceFusion 3.9.2，**无需 Docker、无需宿主机额外安装 Python/CUDA/ROCm/FFmpeg**，全部运行依赖内置于自包含 Ubuntu 24.04 rootfs 中，通过 `bubblewrap` 非特权用户命名空间沙箱运行（架构参考 `fnos.fpk.comfyui-gfx906` 与 `fnos.fpk.strata`）。

维护：Cob。

## 两个发行版本（支持同机共存）

| 版本包名 | 应用 ID | 默认端口 | 应用共享文件夹 | 内置加速后端 | 宿主机要求 |
|---|---|---|---|---|---|
| `facefusion-cuda_3.9.2-cob.4_amd64.fpk` | `facefusion-cuda` | `7860` | `FaceFusion-CUDA` | **NVIDIA CUDA 12**（`onnxruntime-gpu 1.24.4` + CUDA 12 / cuDNN 9）+ **Intel 核显**（`onnxruntime-openvino 1.24.1` + OpenCL/Level-Zero）+ **CPU** | 有 N 卡时只需飞牛已装 NVIDIA 驱动；无 N 卡自动切 Intel 核显或 CPU |
| `facefusion-rocm_3.9.2-cob.4_amd64.fpk` | `facefusion-rocm` | `7861` | `FaceFusion-ROCm` | **AMD gfx906 专用 ROCm**（自编译含 `gfx906` 内核的 `onnxruntime-rocm 1.22.2` + `mixa3607` ROCm 7.x）+ **主流 AMD ROCm 7.0**（官方 `onnxruntime-rocm 1.22.2.post3`，覆盖 gfx908/90a/942/950/1030/1100/1101/1200/1201）+ **Intel 核显 OpenVINO** + **CPU** | 无需宿主机 ROCm；自动读取 `/sys/class/kfd` 的 `gfx_target_version` 区分 `gfx906`（`90006`）与其他主流 A 卡 |

- **深度中英双语界面（默认简体中文）**：完整汉化核心界面标签、11 个处理器参数项、运行日志及枚举下拉/多选项（模型名与内部参数值保持原样，完全兼容原版配置与任务文件）；可在安装向导或应用设置中一键切换「简体中文 / English」（对应环境变量 `FACEFUSION_LANGUAGE=zh_CN|en`）。
- 安装向导与应用设置中均可选择推理后端：**自动检测（默认）**，或手动强制指定独显 / Intel 核显 / CPU；更换显卡无需重装 FPK。
- 首次启动会自动下载约 1.3 GB 的默认基础模型，期间访问页面会显示中文等待提示并每 5 秒自动刷新，模型就绪后自动进入界面。

## 模型目录：支持授权目录，CUDA 与 ROCm 共用

模型默认保存在本应用的共享文件夹（`FaceFusion-CUDA/models` 或 `FaceFusion-ROCm/models`，卸载应用不删除），也可以放在**你自己的共享文件夹**里实现双版本共用（与 Strata 用法一致）：

1. 在飞牛应用中心本应用的「**设置 → 授权目录**」中添加你自己的目录（例如 `/vol1/1000/Model`）。
2. 在应用设置里的「**模型目录 → 模型存放位置**」选择「**授权目录里的文件夹**」并保存重启。
3. 模型会自动存入其下的 **`FaceFusion` 子文件夹**（如 `/vol1/1000/Model/FaceFusion`）；若直接授权名为 `FaceFusion` 的文件夹则直接使用，不会套娃。
4. **`facefusion-cuda` 与 `facefusion-rocm` 授权同一个文件夹后，共用同一套模型库**，一边下过的模型另一边直接复用、无需重复下载。
5. 未添加可用授权目录时自动安全回退到本应用共享文件夹，并在日志中说明。

## 访问方式与设置保护

1. **飞牛桌面图标（推荐）**：经飞牛统一网关（`/app/facefusion-cuda/` 或 `/app/facefusion-rocm/`）免密进入，支持 FN Connect 外网访问；默认仅管理员可用，可在应用设置里开放给所有飞牛用户。
2. **直连端口（可选）**：`http://NAS-IP:端口`，内置 nginx Basic Auth 密码保护（SHA-512 哈希存储，不落明文）；可在应用设置中随时关闭或改密。
3. **设置保护**：应用设置页各项默认「保持不变 / 留空不改」；飞牛网页「更新安装」重放首次向导时，自动保留当前已有设置与密码不被覆盖。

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

产物输出在 `dist-fnos/`（每个变体自动仅保留最新 2 个版本）。常用环境变量：`COB_REV=4`（小版本号）、`REUSE_BASE=1`（复用公共基础 rootfs）、`REUSE_ROOTFS=1`（仅改 `fnos/` 脚本时快速重打包）。
