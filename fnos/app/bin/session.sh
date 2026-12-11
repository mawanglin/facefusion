#!/bin/bash
# Inside the sandbox: detect/select ONNX Runtime acceleration backend, start
# nginx (fnOS gateway + optional direct port), and supervise FaceFusion.

. /opt/fnos/session-common.sh

export HOME=/home/ff
export TMPDIR=/share/temp
mkdir -p "${TMPDIR}" /share/models /share/examples /share/jobs /share/output /share/config /home/ff/.caches

if [ ! -f /share/config/facefusion.ini ] && [ -f /opt/facefusion/facefusion.ini ]; then
    cp /opt/facefusion/facefusion.ini /share/config/facefusion.ini
fi

# Collect library directories inside a given overlay path
collect_ep_libdirs() {
    local base="$1" dirs=() d
    [ -d "${base}" ] || return 0
    while IFS= read -r d; do
        [ -d "${d}" ] && dirs+=("${d}")
    done < <(find "${base}" -maxdepth 4 -type d \( -name 'lib' -o -name 'libs' -o -name 'lib64' \) 2>/dev/null | sort)
    local IFS=':'
    echo "${dirs[*]}"
}

detect_amd_gfx_targets() {
    local prop ver targets=()
    for prop in /sys/class/kfd/kfd/topology/nodes/*/properties; do
        [ -r "${prop}" ] || continue
        ver="$(awk '$1=="gfx_target_version" && $2!="0" {print $2}' "${prop}" 2>/dev/null || true)"
        [ -n "${ver}" ] && targets+=("${ver}")
    done
    echo "${targets[*]}"
}

has_intel_gpu() {
    local v
    for v in /sys/class/drm/renderD*/device/vendor; do
        [ -r "${v}" ] || continue
        if grep -qi '0x8086' "${v}" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

probe_ort_provider() {
    local want="$1"
    env GLIBC_TUNABLES="glibc.rtld.optional_static_tls=65536" \
        ${PY_LD_PRELOAD:+LD_PRELOAD="${PY_LD_PRELOAD}"} \
        python3 - "$want" <<'PY' 2>/dev/null
import sys
want = sys.argv[1]
import onnxruntime as ort
provs = ort.get_available_providers()
sys.exit(0 if want in provs else 1)
PY
}

setup_backend_env() {
    local mode="$1"
    local base_path="/opt/ff-venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    unset PYTHONPATH LD_LIBRARY_PATH ROCM_PATH HSA_OVERRIDE_GFX_VERSION PY_LD_PRELOAD CPLUS_INCLUDE_PATH
    export PATH="${base_path}"
    ACTIVE_PROVIDER="cpu"
    ACTIVE_BACKEND="${mode}"
    PY_LD_PRELOAD=""

    case "${mode}" in
        cuda)
            local ep="/opt/ep/cuda"
            [ -d "${ep}" ] || return 1
            local libs=""
            [ -d /run/host-nvidia/lib ] && libs="/run/host-nvidia/lib"
            local ep_libs
            ep_libs="$(collect_ep_libdirs "${ep}")"
            [ -n "${ep_libs}" ] && libs="${libs:+${libs}:}${ep_libs}"
            export PYTHONPATH="${ep}"
            [ -n "${libs}" ] && export LD_LIBRARY_PATH="${libs}"
            [ -d /run/host-nvidia/bin ] && export PATH="/run/host-nvidia/bin:${PATH}"
            ACTIVE_PROVIDER="cuda"
            ;;
        rocm-gfx906)
            local ep="/opt/ep/rocm-gfx906"
            [ -d "${ep}" ] && [ -d /opt/rocm-gfx906/lib ] || return 1
            export ROCM_PATH="/opt/rocm-gfx906"
            export PYTHONPATH="${ep}"
            export LD_LIBRARY_PATH="/opt/rocm-gfx906/lib:/opt/rocm-gfx906/lib/llvm/lib"
            export PATH="/opt/rocm-gfx906/bin:${PATH}"
            export MIOPEN_USER_DB_PATH="${HOME}/.caches/miopen-gfx906"
            export MIOPEN_CUSTOM_CACHE_DIR="${HOME}/.caches/miopen-gfx906"
            export CPLUS_INCLUDE_PATH="/usr/include/c++/13:/usr/include/x86_64-linux-gnu/c++/13:/usr/include"
            mkdir -p "${MIOPEN_USER_DB_PATH}"
            PY_LD_PRELOAD="/usr/lib/x86_64-linux-gnu/libstdc++.so.6:/usr/lib/x86_64-linux-gnu/libgomp.so.1:/opt/rocm-gfx906/lib/libamdhip64.so"
            ACTIVE_PROVIDER="rocm"
            ;;
        rocm-std)
            local ep="/opt/ep/rocm-std"
            [ -d "${ep}" ] && [ -d /opt/rocm-std/lib ] || return 1
            export ROCM_PATH="/opt/rocm-std"
            export PYTHONPATH="${ep}"
            export LD_LIBRARY_PATH="/opt/rocm-std/lib"
            export PATH="/opt/rocm-std/bin:${PATH}"
            export MIOPEN_USER_DB_PATH="${HOME}/.caches/miopen-std"
            export MIOPEN_CUSTOM_CACHE_DIR="${HOME}/.caches/miopen-std"
            export CPLUS_INCLUDE_PATH="/usr/include/c++/13:/usr/include/x86_64-linux-gnu/c++/13:/usr/include"
            mkdir -p "${MIOPEN_USER_DB_PATH}"
            PY_LD_PRELOAD="/usr/lib/x86_64-linux-gnu/libstdc++.so.6:/usr/lib/x86_64-linux-gnu/libgomp.so.1:/opt/rocm-std/lib/libamdhip64.so"
            ACTIVE_PROVIDER="rocm"
            ;;
        openvino)
            local ep="/opt/ep/openvino"
            [ -d "${ep}" ] || return 1
            local ep_libs
            ep_libs="$(collect_ep_libdirs "${ep}")"
            export PYTHONPATH="${ep}"
            [ -n "${ep_libs}" ] && export LD_LIBRARY_PATH="${ep_libs}"
            export OCL_ICD_VENDORS="/etc/OpenCL/vendors"
            ACTIVE_PROVIDER="openvino"
            ;;
        cpu)
            # Reuse lightweight OpenVINO overlay (or whichever exists) for CPUExecutionProvider.
            local ep="/opt/ep/openvino"
            [ -d "${ep}" ] || ep="/opt/ep/cuda"
            [ -d "${ep}" ] || ep="/opt/ep/rocm-std"
            [ -d "${ep}" ] || ep="/opt/ep/rocm-gfx906"
            [ -d "${ep}" ] || return 1
            export PYTHONPATH="${ep}"
            ACTIVE_PROVIDER="cpu"
            ;;
        *)
            return 1
            ;;
    esac
    return 0
}

select_backend() {
    local want="${FACEFUSION_ACCEL:-auto}"
    log "variant=${FNOS_VARIANT:-unknown}, requested acceleration=${want}"

    if [ "${want}" != "auto" ]; then
        if setup_backend_env "${want}"; then
            log "using explicitly selected backend: ${want} (provider=${ACTIVE_PROVIDER})"
            return 0
        fi
        log "WARNING: requested backend '${want}' is unavailable in this variant; falling back to auto"
    fi

    if [ "${FNOS_VARIANT:-}" = "cuda" ]; then
        if [ -e /dev/nvidia0 ] && [ -e /run/host-nvidia/lib/libcuda.so.1 ]; then
            if setup_backend_env cuda && probe_ort_provider CUDAExecutionProvider; then
                log "auto-selected backend: cuda (NVIDIA GPU detected)"
                return 0
            fi
            log "NVIDIA device found but CUDAExecutionProvider probe failed; trying Intel OpenVINO"
        fi
    elif [ "${FNOS_VARIANT:-}" = "rocm" ]; then
        if [ -e /dev/kfd ]; then
            local gfxs
            gfxs="$(detect_amd_gfx_targets)"
            log "detected AMD KFD gfx_target_version(s): ${gfxs:-none}"
            if [[ " ${gfxs} " == *" 90006 "* ]]; then
                if setup_backend_env rocm-gfx906 && probe_ort_provider ROCMExecutionProvider; then
                    log "auto-selected backend: rocm-gfx906 (AMD gfx906 detected)"
                    return 0
                fi
                log "gfx906 detected but rocm-gfx906 probe failed"
            elif [ -n "${gfxs}" ]; then
                if setup_backend_env rocm-std && probe_ort_provider ROCMExecutionProvider; then
                    log "auto-selected backend: rocm-std (AMD GPU detected: ${gfxs})"
                    return 0
                fi
                log "AMD GPU (${gfxs}) detected but rocm-std probe failed"
            fi
        fi
    fi

    if has_intel_gpu; then
        if setup_backend_env openvino && probe_ort_provider OpenVINOExecutionProvider; then
            log "auto-selected backend: openvino (Intel GPU detected)"
            return 0
        fi
        log "Intel GPU detected but OpenVINOExecutionProvider probe failed; falling back to CPU"
    fi

    setup_backend_env cpu || die "no ONNX Runtime overlay found in /opt/ep"
    log "auto-selected backend: cpu"
}

cleanup() {
    log "shutting down"
    [ -n "${SLEEP_PID:-}" ] && kill "${SLEEP_PID}" 2>/dev/null || true
    if [ -n "${FF_PID:-}" ]; then
        kill -TERM "${FF_PID}" 2>/dev/null || true
        wait "${FF_PID}" 2>/dev/null || true
    fi
    kill -TERM "${CHILD_PIDS[@]}" 2>/dev/null || true
    wait
    exit "${EXIT_CODE:-0}"
}
trap 'EXIT_CODE=0; cleanup' TERM INT

select_backend

BACKEND_PORT="$(pick_free_port "${FNOS_BACKEND_PORT_PREF:-17860}")"
NGINX_UPSTREAM="127.0.0.1:${BACKEND_PORT}"
start_nginx

export GRADIO_SERVER_NAME="127.0.0.1"
export GRADIO_SERVER_PORT="${BACKEND_PORT}"
export GRADIO_ROOT_PATH="${GATEWAY_PREFIX}"
export GRADIO_ALLOWED_PATHS="/share,/mnt,/home/ff,/tmp"
export GRADIO_TEMP_DIR="/share/temp/gradio"
export GRADIO_ANALYTICS_ENABLED="0"
export FACEFUSION_RELATIVE_FILE_URLS="1"

MAX_RESTARTS="${FACEFUSION_MAX_RESTARTS:-5}"
RESTART_WINDOW="${FACEFUSION_RESTART_WINDOW:-600}"
RESTART_STEP="${FACEFUSION_RESTART_STEP:-3}"

describe_exit() {
    local code="$1"
    if [ "${code}" -gt 128 ]; then
        echo "${code}, killed by signal $((code - 128)) ($(kill -l $((code - 128)) 2>/dev/null))$([ "${code}" = 137 ] && echo ', often out of memory')"
    else
        echo "${code}"
    fi
}

read -r -a EXTRA_ARGS <<< "${FACEFUSION_ARGS:-}"
has_ep_arg=0
for a in "${EXTRA_ARGS[@]}"; do
    [ "${a}" = "--execution-providers" ] && has_ep_arg=1
done

BASE_ARGS=(
    run
    --config-path /share/config/facefusion.ini
    --jobs-path /share/jobs
    --temp-path /share/temp
)
if [ "${has_ep_arg}" = 0 ]; then
    if [ "${ACTIVE_PROVIDER}" = "cpu" ]; then
        BASE_ARGS+=(--execution-providers cpu)
    else
        BASE_ARGS+=(--execution-providers "${ACTIVE_PROVIDER}" cpu)
    fi
fi

cd /opt/facefusion || die "/opt/facefusion is missing from the rootfs"
exit_times=()
while :; do
    log "starting FaceFusion on 127.0.0.1:${BACKEND_PORT} (backend=${ACTIVE_BACKEND}, provider=${ACTIVE_PROVIDER}, lang=${FACEFUSION_LANGUAGE:-zh_CN}, extra=${FACEFUSION_ARGS:-none})"
    env GLIBC_TUNABLES="glibc.rtld.optional_static_tls=65536" \
        ${PY_LD_PRELOAD:+LD_PRELOAD="${PY_LD_PRELOAD}"} \
        python3 facefusion.py "${BASE_ARGS[@]}" "${EXTRA_ARGS[@]}" &
    FF_PID=$!
    wait "${FF_PID}"
    EXIT_CODE=$?
    FF_PID=""

    now="$(date +%s)"
    recent=()
    for t in "${exit_times[@]}"; do
        [ $((now - t)) -lt "${RESTART_WINDOW}" ] && recent+=("${t}")
    done
    exit_times=("${recent[@]}" "${now}")
    if [ "${#exit_times[@]}" -gt "${MAX_RESTARTS}" ]; then
        log "FaceFusion exited (last: $(describe_exit "${EXIT_CODE}")) ${#exit_times[@]} times within ${RESTART_WINDOW} s: giving up, stopping the app"
        [ "${EXIT_CODE}" = 0 ] && EXIT_CODE=1
        cleanup
    fi
    delay=$((RESTART_STEP * ${#exit_times[@]}))
    log "FaceFusion exited ($(describe_exit "${EXIT_CODE}")); restarting in ${delay} s (${#exit_times[@]} of ${MAX_RESTARTS} allowed within ${RESTART_WINDOW} s)"
    sleep "${delay}" &
    SLEEP_PID=$!
    wait "${SLEEP_PID}"
    SLEEP_PID=""
done
