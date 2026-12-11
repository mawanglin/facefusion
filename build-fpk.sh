#!/bin/bash
# Build native fnOS .fpk packages for FaceFusion (no Docker / no root needed).
#
# Usage:
#   ./build-fpk.sh cuda        # NVIDIA CUDA 12 + Intel OpenVINO + CPU
#   ./build-fpk.sh rocm        # AMD ROCm (gfx906 + mainstream ROCm 7.0) + Intel OpenVINO + CPU
#   ./build-fpk.sh all         # Build both variants
#
# Useful env vars:
#   COB_REV=1                  # Revision number -> 3.9.2-cob.1 (manifest version 3.9.201)
#   REUSE_BASE=1               # Reuse base-rootfs (skip apt + common pip)
#   REUSE_ROOTFS=1             # Reuse variant rootfs & rootfs.tgz (fast fnos/ iteration)
#   WORK_DIR=/tmp/facefusion-fnos-build
#   MIRROR=http://mirrors.ustc.edu.cn
#   PIP_INDEX_URL=https://mirrors.tuna.tsinghua.edu.cn/pypi/web/simple
#   ROCM_GFX906_SRC=/workspace/Personal/fnos.fpk.comfyui-gfx906/build/work/rootfs/opt/rocm
#   ORT_GFX906_WHEEL=fnos-cache/wheels/gfx906/onnxruntime_rocm-...whl

set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CACHE_DIR="${SRC_DIR}/fnos-cache"
DL_DIR="${CACHE_DIR}/dl"
WHEEL_DIR="${CACHE_DIR}/wheels"
WORK_DIR="${WORK_DIR:-/tmp/facefusion-fnos-build}"
DIST_DIR="${SRC_DIR}/dist-fnos"
BASE_ROOTFS="${WORK_DIR}/base-rootfs"
FAKECHOWN_SO="${WORK_DIR}/fakechown.so"

MIRROR="${MIRROR:-http://mirrors.ustc.edu.cn}"
PIP_INDEX_URL="${PIP_INDEX_URL:-https://pypi.org/simple}"
UBUNTU_BASE_FILE="ubuntu-base-24.04.5-base-amd64.tar.gz"
UBUNTU_BASE_URL="${MIRROR}/ubuntu-cdimage/ubuntu-base/releases/24.04/release/${UBUNTU_BASE_FILE}"
FNPACK="${FNPACK:-$(command -v fnpack || echo "${HOME}/.local/bin/fnpack")}"
BWRAP="${FNOS_BWRAP:-/usr/bin/bwrap}"
ROCM_GFX906_SRC="${ROCM_GFX906_SRC:-/workspace/Personal/fnos.fpk.comfyui-gfx906/build/work/rootfs/opt/rocm/core-10.1}"

COB_REV="${COB_REV:-1}"
FF_VERSION="$(python3 -c "import re; s=open('${SRC_DIR}/facefusion/metadata.py').read(); print(re.search(r\"'version':\s*'([^']+)'\", s).group(1))")"
IFS='.' read -r VER_MAJ VER_MIN VER_PAT <<< "${FF_VERSION}"
MANIFEST_VERSION="${VER_MAJ}.${VER_MIN}.$(printf '%d%02d' "${VER_PAT}" "${COB_REV}")"
PKG_TAG="${FF_VERSION}-cob.${COB_REV}"

log() { printf '\033[0;32m[build-fpk]\033[0m %s\n' "$*"; }
die() { printf '\033[0;31m[build-fpk]\033[0m %s\n' "$*" >&2; exit 1; }

[ -x "${FNPACK}" ] || die "fnpack not found at ${FNPACK}"
[ -x "${BWRAP}" ] || die "real bwrap not found at ${BWRAP}"
mkdir -p "${DL_DIR}" "${WHEEL_DIR}" "${WORK_DIR}" "${DIST_DIR}"

if [ ! -f "${FAKECHOWN_SO}" ]; then
    gcc -shared -fPIC -nostdlib -o "${FAKECHOWN_SO}" "${SRC_DIR}/fnos/tools/fakechown.c"
fi

# Run a command inside an unprivileged user-namespace sandbox rooted at $1.
run_sandbox() {
    local root="$1"
    shift
    mkdir -p "${root}/dev" "${root}/proc" "${root}/sys" "${root}/tmp" "${root}/etc"
    cp -L /etc/resolv.conf "${root}/etc/resolv.conf" 2>/dev/null || true
    env -u LD_PRELOAD -u LD_LIBRARY_PATH "${BWRAP}" \
        --unshare-user --uid 0 --gid 0 \
        --bind "${root}" / \
        --dev /dev \
        --bind /proc /proc \
        --ro-bind /sys /sys \
        --tmpfs /tmp \
        --ro-bind "${FAKECHOWN_SO}" /tmp/fakechown.so \
        --clearenv \
        --setenv HOME /root \
        --setenv TERM xterm \
        --setenv PATH /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        --setenv LANG C.UTF-8 \
        --setenv DEBIAN_FRONTEND noninteractive \
        --setenv LD_PRELOAD /tmp/fakechown.so \
        --setenv PIP_INDEX_URL "${PIP_INDEX_URL}" \
        --setenv PIP_TRUSTED_HOST "mirrors.tuna.tsinghua.edu.cn pypi.org files.pythonhosted.org" \
        "$@"
}

ensure_ubuntu_base() {
    local dest="${DL_DIR}/${UBUNTU_BASE_FILE}"
    if [ ! -s "${dest}" ]; then
        log "downloading ${UBUNTU_BASE_FILE}"
        curl -fSL -o "${dest}.part" "${UBUNTU_BASE_URL}"
        mv "${dest}.part" "${dest}"
    fi
}

build_base_rootfs() {
    if [ "${REUSE_BASE:-}" = "1" ] && [ -f "${BASE_ROOTFS}/.base_ready" ]; then
        log "reusing base rootfs at ${BASE_ROOTFS}"
        return 0
    fi
    ensure_ubuntu_base
    if [ ! -f "${BASE_ROOTFS}/.apt_ready" ]; then
        log "building shared Ubuntu 24.04 base rootfs (Python 3.12 + FaceFusion + Intel OpenVINO)"
        rm -rf "${BASE_ROOTFS}"
        mkdir -p "${BASE_ROOTFS}"
        tar -xzf "${DL_DIR}/${UBUNTU_BASE_FILE}" -C "${BASE_ROOTFS}" --no-same-owner

        cat > "${BASE_ROOTFS}/etc/apt/sources.list.d/ubuntu.sources" <<EOF
Types: deb
URIs: ${MIRROR}/ubuntu
Suites: noble noble-updates noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF

        run_sandbox "${BASE_ROOTFS}" /bin/bash -eux -c '
            APT="apt-get -o APT::Sandbox::User=root"
            $APT update
            $APT install -y --no-install-recommends \
                ca-certificates tzdata curl openssl nginx bubblewrap \
                ffmpeg \
                python3.12 python3.12-venv python3-pip \
                libgl1 libglib2.0-0 libgomp1 libnuma1 libelf1t64 libzstd1 \
                libdrm2 libdrm-amdgpu1 libdrm-intel1 libtbb12 \
                ocl-icd-libopencl1 intel-opencl-icd libze1 libze-intel-gpu1 \
                libstdc++6 libgcc-s1
            rm -rf /var/lib/apt/lists/*
            ln -sf /usr/bin/python3.12 /usr/local/bin/python3
            ln -sf /usr/bin/python3.12 /usr/local/bin/python

            python3.12 -m venv /opt/ff-venv
        '
        touch "${BASE_ROOTFS}/.apt_ready"
    else
        log "reusing apt-installed base rootfs at ${BASE_ROOTFS}"
    fi

    run_sandbox "${BASE_ROOTFS}" /bin/bash -eux -c '
        /opt/ff-venv/bin/pip install --no-cache-dir --upgrade pip setuptools wheel
    '

    log "copying FaceFusion ${FF_VERSION} source into base rootfs"
    mkdir -p "${BASE_ROOTFS}/opt/facefusion"
    cp -a \
        "${SRC_DIR}/facefusion" \
        "${SRC_DIR}/facefusion.py" \
        "${SRC_DIR}/facefusion.ini" \
        "${SRC_DIR}/facefusion.ico" \
        "${SRC_DIR}/requirements.txt" \
        "${SRC_DIR}/LICENSE.md" \
        "${BASE_ROOTFS}/opt/facefusion/"
    find "${BASE_ROOTFS}/opt/facefusion" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true

    run_sandbox "${BASE_ROOTFS}" /bin/bash -eux -c '
        grep -v "^onnxruntime" /opt/facefusion/requirements.txt > /tmp/req-common.txt
        /opt/ff-venv/bin/pip install --no-cache-dir -r /tmp/req-common.txt
        rm -f /tmp/req-common.txt

        # Install OpenVINO ONNX Runtime overlay (also serves CPU fallback)
        mkdir -p /opt/ep/openvino
        /opt/ff-venv/bin/pip install --no-cache-dir --no-deps --target /opt/ep/openvino \
            onnxruntime-openvino==1.24.1
        /opt/ff-venv/bin/pip install --no-cache-dir \
            flatbuffers protobuf sympy coloredlogs packaging ml-dtypes

        # Verify FaceFusion content_analyser integrity hash (must remain 068a6158)
        PYTHONPATH=/opt/ep/openvino /opt/ff-venv/bin/python -c "
import inspect, sys
sys.path.insert(0, \"/opt/facefusion\")
from facefusion import content_analyser, hash_helper
h = hash_helper.create_hash(inspect.getsource(content_analyser).encode())
assert h == \"068a6158\", f\"content_analyser hash mismatch: {h}\"
print(\"content_analyser hash OK:\", h)
"
    '

    touch "${BASE_ROOTFS}/.base_ready"
    log "base rootfs ready"
}

prepare_cuda_rootfs() {
    local rootfs="$1"
    log "assembling CUDA + Intel OpenVINO + CPU rootfs"
    rm -rf "${rootfs}"
    cp -a "${BASE_ROOTFS}" "${rootfs}"

    run_sandbox "${rootfs}" /bin/bash -eux -c '
        mkdir -p /opt/ep/cuda
        /opt/ff-venv/bin/pip install --no-cache-dir --no-deps --target /opt/ep/cuda \
            onnxruntime-gpu==1.24.4 \
            "nvidia-cuda-runtime-cu12~=12.0" \
            "nvidia-cuda-nvrtc-cu12~=12.0" \
            "nvidia-cublas-cu12~=12.0" \
            "nvidia-cufft-cu12~=11.0" \
            "nvidia-curand-cu12~=10.0" \
            "nvidia-cudnn-cu12~=9.0" \
            "nvidia-nvjitlink-cu12~=12.0"

        PYTHONPATH=/opt/ep/cuda /opt/ff-venv/bin/python -c "import onnxruntime as ort; print(\"CUDA ORT:\", ort.__version__, ort.get_available_providers())"
        PYTHONPATH=/opt/ep/openvino /opt/ff-venv/bin/python -c "import onnxruntime as ort; print(\"OpenVINO ORT:\", ort.__version__, ort.get_available_providers())"
    '
}

prepare_rocm_rootfs() {
    local rootfs="$1"
    local gfx906_whl="${ORT_GFX906_WHEEL:-}"
    if [ -z "${gfx906_whl}" ]; then
        gfx906_whl="$(ls "${WHEEL_DIR}/gfx906"/onnxruntime_rocm-*.whl 2>/dev/null | head -n 1 || true)"
    fi
    [ -n "${gfx906_whl}" ] && [ -f "${gfx906_whl}" ] || \
        die "gfx906 onnxruntime-rocm wheel not found! Run ./fnos/tools/build-ort-gfx906.sh first."
    [ -d "${ROCM_GFX906_SRC}/lib" ] || \
        die "gfx906 ROCm source not found at ${ROCM_GFX906_SRC}"

    local gfx906_whl_base
    gfx906_whl_base="$(basename "${gfx906_whl}")"

    if [ ! -f "${rootfs}/.rocm_libs_ready" ]; then
        log "assembling ROCm (gfx906 + mainstream ROCm 7.0) + Intel OpenVINO + CPU rootfs"
        rm -rf "${rootfs}"
        cp -a "${BASE_ROOTFS}" "${rootfs}"

        # 1. Copy trimmed mixa3607 gfx906 ROCm 7.x runtime into /opt/rocm-gfx906
        log "copying gfx906 ROCm runtime libraries from ${ROCM_GFX906_SRC}"
        mkdir -p "${rootfs}/opt/rocm-gfx906/lib" "${rootfs}/opt/rocm-gfx906/bin" "${rootfs}/opt/rocm-gfx906/share"
        cp -a "${ROCM_GFX906_SRC}/lib/." "${rootfs}/opt/rocm-gfx906/lib/"
        chmod -R u+rwX "${rootfs}/opt/rocm-gfx906"
        if [ -d "${rootfs}/opt/rocm-gfx906/lib/llvm/amdgcn" ]; then
            mv "${rootfs}/opt/rocm-gfx906/lib/llvm/amdgcn" "${rootfs}/opt/rocm-gfx906/amdgcn"
        fi
        # Preserve libLLVM/libclang-cpp runtime shared libs required by libamd_comgr.so
        mkdir -p "${rootfs}/opt/rocm-gfx906/lib/.llvm-rt"
        cp -a "${ROCM_GFX906_SRC}/lib/llvm/lib"/libLLVM*.so* "${ROCM_GFX906_SRC}/lib/llvm/lib"/libclang-cpp*.so* \
            "${rootfs}/opt/rocm-gfx906/lib/.llvm-rt/" 2>/dev/null || true
        (
            cd "${rootfs}/opt/rocm-gfx906/lib"
            find . -name '*.a' -delete
            rm -rf llvm cmake pkgconfig python3* hipfort*
            mkdir -p llvm/lib
            mv .llvm-rt/* llvm/lib/ 2>/dev/null || true
            rmdir .llvm-rt 2>/dev/null || true
        )
        if [ -d "${ROCM_GFX906_SRC}/.kpack" ]; then
            cp -a "${ROCM_GFX906_SRC}/.kpack" "${rootfs}/opt/rocm-gfx906/"
        fi
        if [ -d "${ROCM_GFX906_SRC}/.info" ]; then
            cp -a "${ROCM_GFX906_SRC}/.info" "${rootfs}/opt/rocm-gfx906/"
        fi
        if [ -d "${ROCM_GFX906_SRC}/share/miopen" ]; then
            cp -a "${ROCM_GFX906_SRC}/share/miopen" "${rootfs}/opt/rocm-gfx906/share/"
        fi
        for b in rocminfo rocm_agent_enumerator amd-smi; do
            [ -e "${ROCM_GFX906_SRC}/bin/${b}" ] && cp -a "${ROCM_GFX906_SRC}/bin/${b}" "${rootfs}/opt/rocm-gfx906/bin/" || true
        done
        chmod -R u+rwX "${rootfs}/opt/rocm-gfx906"

        # 2. Install mainstream AMD ROCm 7.0 runtime libraries into /opt/rocm-std
        log "installing mainstream AMD ROCm 7.0 runtime libraries"
        run_sandbox "${rootfs}" /bin/bash -eux -c '
            APT="apt-get -o APT::Sandbox::User=root"
            $APT update
            $APT install -y --no-install-recommends gnupg
            mkdir -p /etc/apt/keyrings
            curl -fsSL https://repo.radeon.com/rocm/rocm.gpg.key | gpg --dearmor -o /etc/apt/keyrings/rocm.gpg
            cat > /etc/apt/sources.list.d/rocm.list <<EOF
deb [arch=amd64 signed-by=/etc/apt/keyrings/rocm.gpg] https://repo.radeon.com/rocm/apt/7.0 noble main
EOF
            cat > /etc/apt/preferences.d/rocm-pin-600 <<EOF
Package: *
Pin: release o=repo.radeon.com
Pin-Priority: 600
EOF
            $APT update
            $APT install -y --no-install-recommends \
                libstdc++-13-dev libc6-dev \
                hip-runtime-amd7.0.0 \
                rocblas7.0.0 \
                hipblas7.0.0 \
                hipblaslt7.0.0 \
                miopen-hip7.0.0 \
                hipfft7.0.0 \
                rocm-smi-lib7.0.0 \
                roctracer7.0.0 \
                hsa-rocr7.0.0 \
                comgr7.0.0 \
                rocm-device-libs7.0.0 \
                rocminfo7.0.0
            rm -rf /var/lib/apt/lists/* /etc/apt/sources.list.d/rocm.list /etc/apt/preferences.d/rocm-pin-600
            mv /opt/rocm-7.0.0 /opt/rocm-std
            rm -f /opt/rocm
            find /opt/rocm-std -name "*.a" -delete
            rm -rf /opt/rocm-std/include /opt/rocm-std/share/doc /opt/rocm-std/share/man
        '
        touch "${rootfs}/.rocm_libs_ready"
    else
        log "reusing ROCm runtime libraries in ${rootfs}"
    fi

    log "installing gfx906 & mainstream ROCm ONNX Runtime overlays (${gfx906_whl_base})"
    mkdir -p "${rootfs}/var/tmp"
    cp "${gfx906_whl}" "${rootfs}/var/tmp/${gfx906_whl_base}"

    run_sandbox "${rootfs}" /bin/bash -eux -c "
        rm -f /etc/ld.so.conf.d/*rocm* /etc/ld.so.conf.d/*hsa* /etc/ld.so.conf.d/*hip* 2>/dev/null || true
        ldconfig

        rm -rf /opt/ep/rocm-gfx906 /opt/ep/rocm-std
        mkdir -p /opt/ep/rocm-gfx906 /opt/ep/rocm-std
        /opt/ff-venv/bin/pip install --no-cache-dir --no-deps --target /opt/ep/rocm-gfx906 '/var/tmp/${gfx906_whl_base}'
        rm -f '/var/tmp/${gfx906_whl_base}'

        /opt/ff-venv/bin/pip install --no-cache-dir --no-deps --target /opt/ep/rocm-std onnxruntime-rocm==1.22.2.post3

        # Compat symlink: official onnxruntime-rocm==1.22.2.post3 links librocm_smi64.so.1,
        # while ROCm 7.0 ships ABI-compatible librocm_smi64.so.7.
        if [ -f /opt/rocm-std/lib/librocm_smi64.so.7 ] && [ ! -e /opt/rocm-std/lib/librocm_smi64.so.1 ]; then
            ln -sf librocm_smi64.so.7 /opt/rocm-std/lib/librocm_smi64.so.1
        fi

        # Smoke test imports & strict ldd dynamic library resolution for all 3 overlays
        if LD_LIBRARY_PATH=/opt/rocm-gfx906/lib:/opt/rocm-gfx906/lib/llvm/lib \
            ldd /opt/ep/rocm-gfx906/onnxruntime/capi/libonnxruntime_providers_rocm.so | grep -q 'not found'; then
            LD_LIBRARY_PATH=/opt/rocm-gfx906/lib:/opt/rocm-gfx906/lib/llvm/lib \
                ldd /opt/ep/rocm-gfx906/onnxruntime/capi/libonnxruntime_providers_rocm.so | grep 'not found' >&2
            exit 1
        fi
        if LD_LIBRARY_PATH=/opt/rocm-std/lib \
            ldd /opt/ep/rocm-std/onnxruntime/capi/libonnxruntime_providers_rocm.so | grep -q 'not found'; then
            LD_LIBRARY_PATH=/opt/rocm-std/lib \
                ldd /opt/ep/rocm-std/onnxruntime/capi/libonnxruntime_providers_rocm.so | grep 'not found' >&2
            exit 1
        fi

        LD_LIBRARY_PATH=/opt/rocm-gfx906/lib:/opt/rocm-gfx906/lib/llvm/lib PYTHONPATH=/opt/ep/rocm-gfx906 /opt/ff-venv/bin/python -c \
            'import onnxruntime as ort; print(\"ROCm-gfx906 ORT:\", ort.__version__, ort.get_available_providers())'
        LD_LIBRARY_PATH=/opt/rocm-std/lib PYTHONPATH=/opt/ep/rocm-std /opt/ff-venv/bin/python -c \
            'import onnxruntime as ort; print(\"ROCm-std ORT:\", ort.__version__, ort.get_available_providers())'
        PYTHONPATH=/opt/ep/openvino /opt/ff-venv/bin/python -c \
            'import onnxruntime as ort; print(\"OpenVINO ORT:\", ort.__version__, ort.get_available_providers())'
    "
}

finalize_rootfs() {
    local rootfs="$1"
    log "slimming and preparing rootfs mount points"
    (
        cd "${rootfs}"
        find . -xdev -name '*.a' -type f -delete
        rm -rf root/.cache var/cache/* var/lib/apt/lists/* var/log/* tmp/* \
               usr/share/man usr/share/doc usr/share/info .apt_ready .base_ready .rocm_libs_ready .prepared
        find usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'zh_CN' ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true

        mkdir -p home/ff share mnt opt/fnos run/fnos-target \
                 run/host-nvidia/lib run/host-nvidia/bin \
                 opt/facefusion/.assets/models opt/facefusion/.assets/examples \
                 opt/facefusion/.jobs opt/facefusion/.caches \
                 dev proc sys tmp run var/tmp etc/fnos

        rm -rf dev && mkdir dev
        find . -xdev \( -type b -o -type c -o -type p -o -type s \) -delete
        find . -xdev -perm /6000 -type f -exec chmod ug-s {} +
    )
    python3 "${SRC_DIR}/fnos/tools/fix_links.py" "${rootfs}"
    touch "${rootfs}/.prepared"
}

sed_escape() { printf '%s' "$1" | sed -e 's/[&|\\]/\\&/g'; }

prune_old_fpks() {
    local appname="$1"
    local files=() f
    while IFS= read -r f; do
        [ -n "${f}" ] && files+=("${f}")
    done < <(ls -1t "${DIST_DIR}/${appname}_"*_amd64.fpk 2>/dev/null || true)
    if [ "${#files[@]}" -gt 2 ]; then
        for ((i = 2; i < ${#files[@]}; i++)); do
            log "pruning old package: $(basename "${files[$i]}")"
            rm -f "${files[$i]}"
        done
    fi
}

build_variant() {
    local variant="$1"
    local appname display_name share other_share default_port backend_port_pref desc
    case "${variant}" in
        cuda)
            appname="facefusion-cuda"
            display_name="FaceFusion (CUDA)"
            share="FaceFusion-CUDA"
            other_share="FaceFusion-ROCm"
            default_port="7860"
            backend_port_pref="17860"
            desc="原生运行的 FaceFusion ${FF_VERSION}（无需 Docker），内置中英双语界面（默认简体中文）、NVIDIA CUDA 12、Intel 核显 OpenVINO 与 CPU 全量推理运行环境，支持与 ROCm 版经授权目录共用模型库，运行于 bubblewrap 沙箱中。"
            ;;
        rocm)
            appname="facefusion-rocm"
            display_name="FaceFusion (ROCm)"
            share="FaceFusion-ROCm"
            other_share="FaceFusion-CUDA"
            default_port="7861"
            backend_port_pref="17861"
            desc="原生运行的 FaceFusion ${FF_VERSION}（无需 Docker），内置中英双语界面（默认简体中文），同时内置 AMD gfx906（MI50/MI60/Radeon VII）专用 ROCm、主流 AMD ROCm 7.0、Intel 核显 OpenVINO 与 CPU 全量推理运行环境，支持与 CUDA 版经授权目录共用模型库，运行于 bubblewrap 沙箱中。"
            ;;
        *)
            die "unknown variant: ${variant} (expected cuda | rocm | all)"
            ;;
    esac

    local vwork="${WORK_DIR}/${variant}"
    local rootfs="${vwork}/rootfs"
    local pkg="${vwork}/pkg"
    mkdir -p "${vwork}"

    local compressor="gzip -3"
    command -v pigz >/dev/null 2>&1 && compressor="pigz -4"

    if [ "${REUSE_ROOTFS:-}" = "1" ] && [ -f "${rootfs}/.prepared" ] && [ -f "${vwork}/rootfs.tgz" ] && [ -f "${vwork}/rootfs.id" ]; then
        log "reusing prepared ${variant} rootfs and archive"
    else
        build_base_rootfs
        if [ "${variant}" = "cuda" ]; then
            prepare_cuda_rootfs "${rootfs}"
        else
            prepare_rocm_rootfs "${rootfs}"
        fi
        finalize_rootfs "${rootfs}"

        log "archiving ${variant} rootfs (${compressor})"
        tar -C "${rootfs}" --numeric-owner --owner=0 --group=0 --mode=u+rwX \
            --exclude=./.prepared -cf - . | ${compressor} > "${vwork}/rootfs.tgz"
        echo "${appname}-amd64-$(date -u +%Y%m%d%H%M%S)" > "${vwork}/rootfs.id"
    fi

    log "assembling fnpack project for ${appname} (${PKG_TAG}, manifest ${MANIFEST_VERSION})"
    rm -rf "${pkg}"
    mkdir -p "${pkg}"
    cp -a "${SRC_DIR}/fnos/manifest" "${SRC_DIR}/fnos/cmd" "${SRC_DIR}/fnos/config" "${SRC_DIR}/fnos/app" "${pkg}/"
    mkdir -p "${pkg}/wizard" "${pkg}/app/ui/images"
    cp "${SRC_DIR}/fnos/wizard/install.${variant}" "${pkg}/wizard/install"
    cp "${SRC_DIR}/fnos/wizard/config.${variant}" "${pkg}/wizard/config"
    cp "${SRC_DIR}/fnos/wizard/uninstall" "${pkg}/wizard/uninstall"
    cp "${SRC_DIR}/fnos/icons/icon_64.png" "${pkg}/ICON.PNG"
    cp "${SRC_DIR}/fnos/icons/icon_256.png" "${pkg}/ICON_256.PNG"
    cp "${SRC_DIR}/fnos/icons/icon_64.png" "${pkg}/app/ui/images/icon_64.png"
    cp "${SRC_DIR}/fnos/icons/icon_256.png" "${pkg}/app/ui/images/icon_256.png"

    cat > "${pkg}/app/bin/backend.env" <<EOF
GATEWAY_PREFIX=/app/${appname}
FNOS_VARIANT=${variant}
FNOS_OTHER_SHARE=${other_share}
FNOS_DEFAULT_PORT=${default_port}
FNOS_BACKEND_PORT_PREF=${backend_port_pref}
EOF

    for f in manifest app/ui/config config/privilege config/resource wizard/install wizard/config wizard/uninstall; do
        sed -i \
            -e "s|@APPNAME@|$(sed_escape "${appname}")|g" \
            -e "s|@DISPLAY_NAME@|$(sed_escape "${display_name}")|g" \
            -e "s|@SHARE@|$(sed_escape "${share}")|g" \
            -e "s|@PORT@|$(sed_escape "${default_port}")|g" \
            -e "s|@GATEWAY_URL@|$(sed_escape "/app/${appname}/")|g" \
            -e "s|@DESC@|$(sed_escape "${desc}")|g" \
            -e "s|@VERSION@|$(sed_escape "${MANIFEST_VERSION}")|g" \
            "${pkg}/${f}"
    done

    if grep -rIq "@[A-Z_]*@" "${pkg}/manifest" "${pkg}/app/ui/config" "${pkg}/config" "${pkg}/wizard"; then
        die "unreplaced placeholder left in ${pkg}"
    fi

    ln -f "${vwork}/rootfs.tgz" "${pkg}/app/rootfs.tgz" 2>/dev/null || cp "${vwork}/rootfs.tgz" "${pkg}/app/rootfs.tgz"
    cp "${vwork}/rootfs.id" "${pkg}/app/rootfs.id"

    log "running fnpack build for ${appname}"
    (cd "${pkg}" && "${FNPACK}" build)
    local built_fpk
    built_fpk="$(ls "${pkg}"/*.fpk | head -n 1)"
    [ -n "${built_fpk}" ] || die "fnpack did not produce an .fpk"

    local out="${DIST_DIR}/${appname}_${PKG_TAG}_amd64.fpk"
    local fpk_root="${pkg}/.fpk-root"
    rm -rf "${fpk_root}" && mkdir -p "${fpk_root}"
    tar -xzf "${built_fpk}" -C "${fpk_root}"
    cat > "${fpk_root}/${appname}.sc" <<SC
[${appname}]
title="${display_name}"
desc="${display_name} direct port"
port_forward="no"
dst.ports="${default_port}/tcp"
SC
    (cd "${fpk_root}" && tar -cf - $(ls -A) | ${compressor} > "${out}")
    rm -rf "${fpk_root}" "${built_fpk}"

    prune_old_fpks "${appname}"
    log "DONE: ${out} ($(stat -c %s "${out}" | numfmt --to=iec))"
}

TARGET="${1:-all}"
case "${TARGET}" in
    cuda) build_variant cuda ;;
    rocm) build_variant rocm ;;
    all)
        build_variant cuda
        build_variant rocm
        ;;
    *)
        echo "Usage: $0 [cuda|rocm|all]" >&2
        exit 1
        ;;
esac
