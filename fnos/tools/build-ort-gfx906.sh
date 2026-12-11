#!/bin/bash
# Compile onnxruntime-rocm 1.22.2 (cp312, Ubuntu 24.04) with AMD gfx906 GPU
# kernels using mixa3607's gfx906 ROCm 7.x toolchain inside an unprivileged bwrap sandbox.
#
# Output wheel is cached to:
#   fnos-cache/wheels/gfx906/onnxruntime_rocm-1.22.2-cp312-cp312-linux_x86_64.whl

set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
CACHE_DIR="${SRC_DIR}/fnos-cache"
DL_DIR="${CACHE_DIR}/dl"
WHEEL_DIR="${CACHE_DIR}/wheels"
WORK_DIR="${WORK_DIR:-/tmp/facefusion-fnos-build}"
BUILD_ROOT="${WORK_DIR}/ort-gfx906-sandbox"
FAKECHOWN_SO="${WORK_DIR}/fakechown.so"

ORT_VER="${ORT_VER:-1.22.2}"
MIRROR="${MIRROR:-http://mirrors.ustc.edu.cn}"
PIP_INDEX_URL="${PIP_INDEX_URL:-https://pypi.org/simple}"
UBUNTU_BASE_FILE="ubuntu-base-24.04.5-base-amd64.tar.gz"
UBUNTU_BASE_URL="${MIRROR}/ubuntu-cdimage/ubuntu-base/releases/24.04/release/${UBUNTU_BASE_FILE}"
BWRAP="${FNOS_BWRAP:-/usr/bin/bwrap}"
ROCM_GFX906_SRC="${ROCM_GFX906_SRC:-/workspace/Personal/fnos.fpk.comfyui-gfx906/build/work/rootfs/opt/rocm/core-10.1}"
JOBS="${JOBS:-$(nproc)}"

log() { printf '\033[0;32m[ort-gfx906]\033[0m %s\n' "$*"; }
die() { printf '\033[0;31m[ort-gfx906]\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "${DL_DIR}" "${WHEEL_DIR}/gfx906" "${WORK_DIR}"

EXISTING="$(ls "${WHEEL_DIR}/gfx906"/onnxruntime_rocm-*.whl 2>/dev/null | head -n 1 || true)"
if [ -n "${EXISTING}" ] && [ "${FORCE_REBUILD:-0}" != "1" ]; then
    log "cached wheel already exists: ${EXISTING}"
    exit 0
fi

[ -x "${BWRAP}" ] || die "real bwrap not found at ${BWRAP}"
[ -d "${ROCM_GFX906_SRC}/bin" ] && [ -x "${ROCM_GFX906_SRC}/bin/hipcc" ] || \
    die "gfx906 ROCm toolchain not found at ${ROCM_GFX906_SRC}"

if [ ! -f "${FAKECHOWN_SO}" ]; then
    gcc -shared -fPIC -nostdlib -o "${FAKECHOWN_SO}" "${SRC_DIR}/fnos/tools/fakechown.c"
fi

if [ ! -s "${DL_DIR}/${UBUNTU_BASE_FILE}" ]; then
    log "downloading ${UBUNTU_BASE_FILE}"
    curl -fSL -o "${DL_DIR}/${UBUNTU_BASE_FILE}.part" "${UBUNTU_BASE_URL}"
    mv "${DL_DIR}/${UBUNTU_BASE_FILE}.part" "${DL_DIR}/${UBUNTU_BASE_FILE}"
fi

run_sandbox() {
    local root="$1"
    shift
    mkdir -p "${root}/dev" "${root}/proc" "${root}/sys" "${root}/tmp" "${root}/opt/rocm" "${root}/etc"
    cp -L /etc/resolv.conf "${root}/etc/resolv.conf" 2>/dev/null || true
    env -u LD_PRELOAD -u LD_LIBRARY_PATH "${BWRAP}" \
        --unshare-user --uid 0 --gid 0 \
        --bind "${root}" / \
        --dev /dev \
        --bind /proc /proc \
        --ro-bind /sys /sys \
        --tmpfs /tmp \
        --ro-bind "${ROCM_GFX906_SRC}" /opt/rocm \
        --tmpfs /opt/rocm/include/flatbuffers \
        --ro-bind "${FAKECHOWN_SO}" /tmp/fakechown.so \
        --clearenv \
        --setenv HOME /root \
        --setenv TERM xterm \
        --setenv PATH /opt/rocm/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        --setenv LD_LIBRARY_PATH /opt/rocm/lib \
        --setenv ROCM_PATH /opt/rocm \
        --setenv HIP_PATH /opt/rocm \
        --setenv LANG C.UTF-8 \
        --setenv DEBIAN_FRONTEND noninteractive \
        --setenv LD_PRELOAD /tmp/fakechown.so \
        --setenv PIP_INDEX_URL "${PIP_INDEX_URL}" \
        --setenv PIP_TRUSTED_HOST "mirrors.tuna.tsinghua.edu.cn pypi.org files.pythonhosted.org" \
        "$@"
}

if [ ! -f "${BUILD_ROOT}/.toolchain_ready" ]; then
    log "preparing Ubuntu 24.04 build sandbox"
    rm -rf "${BUILD_ROOT}"
    mkdir -p "${BUILD_ROOT}"
    tar -xzf "${DL_DIR}/${UBUNTU_BASE_FILE}" -C "${BUILD_ROOT}" --no-same-owner
    cat > "${BUILD_ROOT}/etc/apt/sources.list.d/ubuntu.sources" <<EOF
Types: deb
URIs: ${MIRROR}/ubuntu
Suites: noble noble-updates noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF

    run_sandbox "${BUILD_ROOT}" /bin/bash -eux -c '
        APT="apt-get -o APT::Sandbox::User=root"
        $APT update
        $APT install -y --no-install-recommends \
            ca-certificates curl git build-essential cmake ninja-build pkg-config \
            python3.12 python3.12-dev python3.12-venv python3-pip \
            libnuma-dev libelf-dev zlib1g-dev libzstd-dev libssl-dev \
            libdrm-dev libdrm-amdgpu1 patchelf ccache
        rm -rf /var/lib/apt/lists/*
        python3.12 -m venv /opt/build-venv
        /opt/build-venv/bin/pip install --no-cache-dir --upgrade pip setuptools wheel packaging numpy==2.5.4
    '
    touch "${BUILD_ROOT}/.toolchain_ready"
fi

if [ ! -d "${BUILD_ROOT}/src/onnxruntime/.git" ]; then
    log "cloning microsoft/onnxruntime v${ORT_VER}"
    mkdir -p "${BUILD_ROOT}/src"
    run_sandbox "${BUILD_ROOT}" /bin/bash -eux -c "
        git clone --depth 1 --branch v${ORT_VER} https://github.com/microsoft/onnxruntime.git /src/onnxruntime
    "
fi

log "patching ONNX Runtime for ROCm 7.x compatibility"
python3 "${SRC_DIR}/fnos/tools/patch-ort-rocm7.py" "${BUILD_ROOT}/src/onnxruntime"

log "building onnxruntime-rocm v${ORT_VER} for gfx906 (jobs=${JOBS})"
run_sandbox "${BUILD_ROOT}" /bin/bash -eux -c "
    unset LD_PRELOAD
    export PATH=/opt/build-venv/bin:/opt/rocm/bin:\$PATH
    export HIPCC_COMPILE_FLAGS_APPEND=\"-DNDEBUG -mprintf-kind=buffered\"
    cd /src/onnxruntime
    ./build.sh \
        --config Release \
        --build_dir /src/ort-build \
        --parallel ${JOBS} \
        --cmake_generator Ninja \
        --use_rocm \
        --rocm_home /opt/rocm \
        --rocm_version 7.0.0 \
        --compile_no_warning_as_error \
        --build_wheel \
        --skip_tests \
        --skip_submodule_sync \
        --allow_running_as_root \
        --cmake_extra_defines \
            CMAKE_HIP_ARCHITECTURES=gfx906 \
            \"CMAKE_HIP_FLAGS=-DNDEBUG -mprintf-kind=buffered\" \
            \"CMAKE_HIP_FLAGS_RELEASE=-O3 -DNDEBUG -mprintf-kind=buffered\" \
            FETCHCONTENT_TRY_FIND_PACKAGE_MODE=NEVER \
            onnxruntime_USE_COMPOSABLE_KERNEL=OFF \
            onnxruntime_BUILD_UNIT_TESTS=OFF
"

BUILT_WHL="$(ls "${BUILD_ROOT}"/src/ort-build/Release/dist/onnxruntime_rocm-*.whl | head -n 1)"
[ -n "${BUILT_WHL}" ] || die "build finished without producing a wheel"

OUT_WHL="${WHEEL_DIR}/gfx906/$(basename "${BUILT_WHL}")"
cp "${BUILT_WHL}" "${OUT_WHL}"

python3 - "${OUT_WHL}" <<'PY'
import sys, zipfile, re
whl = sys.argv[1]
with zipfile.ZipFile(whl) as z:
    so = [n for n in z.namelist() if 'providers_rocm.so' in n][0]
    data = z.read(so)
targets = sorted(set(t.decode() for t in re.findall(rb'amdgcn-amd-amdhsa--[a-z0-9:+-]+', data)))
print("Verified FATBIN targets in built wheel:", targets)
assert any("gfx906" in t for t in targets), f"gfx906 NOT found in fatbin! {targets}"
hc_count = data.count(b'hidden_hostcall_buffer')
ockl_count = data.count(b'__ockl_hostcall')
print(f"Hostcall check: hidden_hostcall_buffer={hc_count}, __ockl_hostcall={ockl_count}")
assert ockl_count == 0 and hc_count <= 30, f"Unexpected hostcall symbols in gfx906 wheel: {hc_count}/{ockl_count}"
PY

log "DONE: ${OUT_WHL} ($(stat -c %s "${OUT_WHL}" | numfmt --to=iec))"
