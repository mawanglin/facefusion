#!/bin/bash
# Host side: run FaceFusion inside a bubblewrap sandbox whose root is the
# bundled Ubuntu 24.04 rootfs (Python 3.12 + FaceFusion + CUDA/ROCm + OpenVINO).
# Needs only unprivileged user namespaces: no root, no Docker.

set -eu

APPDEST="${TRIM_APPDEST:?}"
PKGVAR="${TRIM_PKGVAR:?}"
ROOTFS="${PKGVAR}/rootfs/$(cat "${APPDEST}/rootfs.id")"
if [ ! -f "${ROOTFS}/.complete" ]; then
    echo "rootfs not unpacked: ${ROOTFS}" >&2
    exit 1
fi
LIBDIR="${ROOTFS}/usr/lib/x86_64-linux-gnu"

# shellcheck source=/dev/null
[ -f "${APPDEST}/bin/backend.env" ] && . "${APPDEST}/bin/backend.env"
# shellcheck source=/dev/null
[ -f "${PKGVAR}/settings.env" ] && . "${PKGVAR}/settings.env"
PORT="${FACEFUSION_PORT:-${FNOS_DEFAULT_PORT:-7860}}"

HOME_DIR="${PKGVAR}/home"
mkdir -p "${HOME_DIR}/.caches" "${HOME_DIR}/tmp"

SHARE="${TRIM_DATA_SHARE_PATHS:-}"
SHARE="${SHARE%%:*}"
[ -n "${SHARE}" ] && [ -d "${SHARE}" ] || SHARE="${PKGVAR}/share"
mkdir -p "${SHARE}/models" "${SHARE}/examples" "${SHARE}/jobs" "${SHARE}/output" "${SHARE}/temp" "${SHARE}/config"

# Authorized directories from fnOS app settings -> /mnt/<name>
auth_args=()
auth_notes=()
auth_names=()
auth_reals=()
IFS=':' read -r -a auth_paths <<< "${TRIM_DATA_ACCESSIBLE_PATHS:-}"
for auth_path in "${auth_paths[@]}"; do
    [ -n "${auth_path}" ] || continue
    if ! auth_real="$(realpath -e -- "${auth_path}" 2>/dev/null)" || [ ! -d "${auth_real}" ]; then
        auth_notes+=("authorized directory skipped (not found): ${auth_path}")
        continue
    fi
    case "${auth_real}" in
        / | /bin | /bin/* | /boot | /boot/* | /dev | /dev/* | /etc | /etc/* | /lib | /lib/* | /lib32 | /lib32/* \
        | /lib64 | /lib64/* | /proc | /proc/* | /root | /root/* | /run | /run/* | /sbin | /sbin/* | /sys | /sys/* \
        | /usr | /usr/* | /var/apps | /var/apps/*)
            auth_notes+=("authorized directory skipped (system directory): ${auth_real}")
            continue ;;
    esac
    if [ ! -r "${auth_real}" ] || [ ! -x "${auth_real}" ]; then
        auth_notes+=("authorized directory skipped (the app user cannot open it): ${auth_real}")
        continue
    fi
    auth_reals+=("${auth_real}")
    auth_name="$(basename -- "${auth_real}")"
    auth_target="${auth_name}"
    auth_n=1
    while :; do
        auth_taken=0
        for auth_prev in "${auth_names[@]}"; do
            [ "${auth_prev}" = "${auth_target}" ] && auth_taken=1
        done
        [ "${auth_taken}" = 0 ] && break
        auth_n=$((auth_n + 1))
        auth_target="${auth_name}-${auth_n}"
    done
    auth_names+=("${auth_target}")
    auth_args+=(--bind "${auth_real}" "/mnt/${auth_target}")
    auth_notes+=("authorized directory ${auth_real} -> /mnt/${auth_target}")
done

# Models directory: own app share by default, or an authorized user folder so
# CUDA and ROCm variants can share one model library (matching Strata's design).
MODELS_DIR="${SHARE}/models"
models_note="models: in app share (${MODELS_DIR})"
if [ "${FACEFUSION_MODELS:-own}" = "shared" ]; then
    picked=""
    for p in "${auth_reals[@]}"; do
        p="${p%/}"
        case "${p}" in
            */@appshare/"${FNOS_OTHER_SHARE:-//}") cand="${p}/models" ;;
            */@appshare/"${FNOS_OTHER_SHARE:-//}"/models) cand="${p}" ;;
            */FaceFusion | */facefusion) cand="${p}" ;;
            *) cand="${p}/FaceFusion" ;;
        esac
        mkdir -p "${cand}" 2>/dev/null || true
        if [ -d "${cand}" ] && [ -w "${cand}" ] && [ -x "${cand}" ]; then
            picked="${cand}"
            break
        fi
    done
    if [ -n "${picked}" ]; then
        MODELS_DIR="${picked}"
        models_note="models: in authorized folder (shared with other variant when authorized there too): ${MODELS_DIR}"
    else
        models_note="models: authorized folder requested, but none writable (add one in Settings -> Authorized Directories, then restart); falling back to ${MODELS_DIR}"
    fi
fi

# NVIDIA host driver passthrough (only driver user-space libs & device nodes;
# CUDA toolkit & cuDNN live inside the bundled rootfs).
nv_args=()
nv_bound=()
if [ -e /dev/nvidiactl ] || [ -e /dev/nvidia0 ]; then
    for dev in /dev/nvidia* /dev/nvidia-caps; do
        [ -e "${dev}" ] && nv_args+=(--dev-bind-try "${dev}" "${dev}")
    done
    nv_smi="$(command -v nvidia-smi 2>/dev/null || true)"
    if [ -n "${nv_smi}" ] && [ -x "${nv_smi}" ]; then
        nv_smi_real="$(realpath -e -- "${nv_smi}" 2>/dev/null || echo "${nv_smi}")"
        nv_args+=(--ro-bind-try "${nv_smi_real}" /run/host-nvidia/bin/nvidia-smi)
    fi
    for libdir in /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu /usr/local/nvidia/lib64; do
        [ -d "${libdir}" ] || continue
        for f in "${libdir}"/libcuda.so* "${libdir}"/libnvidia-*.so* "${libdir}"/libnvcuvid.so*; do
            [ -e "${f}" ] || continue
            base="$(basename -- "${f}")"
            seen=0
            for prev in "${nv_bound[@]}"; do
                [ "${prev}" = "${base}" ] && seen=1 && break
            done
            [ "${seen}" = 1 ] && continue
            real_f="$(realpath -e -- "${f}" 2>/dev/null || true)"
            [ -n "${real_f}" ] && [ -f "${real_f}" ] || continue
            nv_bound+=("${base}")
            nv_args+=(--ro-bind-try "${real_f}" "/run/host-nvidia/lib/${base}")
        done
    done
fi

uid="$(id -u)"; gid="$(id -g)"
printf 'root:x:0:0:root:/root:/bin/sh\nff:x:%s:%s:FaceFusion:/home/ff:/bin/bash\n' "$uid" "$gid" > "${PKGVAR}/passwd"
printf 'root:x:0:\nff:x:%s:\n' "$gid" > "${PKGVAR}/group"

LOADER="$(ls "${LIBDIR}"/ld-linux-*.so.* | head -n 1)"
unset LD_PRELOAD LD_LIBRARY_PATH

if [ -n "${FNOS_FACEFUSION_TEST_HOSTPROC:-}" ]; then
    proc_args=(--bind /proc /proc)
else
    proc_args=(--unshare-pid --proc /proc)
fi

args=(
    --unshare-user --unshare-ipc --unshare-uts
    --new-session
    --hostname fnos-facefusion
    --ro-bind "${ROOTFS}" /
    --dev /dev
    --tmpfs /dev/shm
    "${proc_args[@]}"
    --tmpfs /tmp
    --tmpfs /run
    --tmpfs /var/tmp
    --bind "${HOME_DIR}" /home/ff
    --bind "${SHARE}" /share
    --bind "${MODELS_DIR}" /opt/facefusion/.assets/models
    --bind "${SHARE}/examples" /opt/facefusion/.assets/examples
    --bind "${SHARE}/jobs" /opt/facefusion/.jobs
    --bind "${HOME_DIR}/.caches" /opt/facefusion/.caches
    --tmpfs /mnt
    "${auth_args[@]}"
    --ro-bind "${PKGVAR}/passwd" /etc/passwd
    --ro-bind "${PKGVAR}/group" /etc/group
    --ro-bind "${APPDEST}/bin" /opt/fnos
    --bind "${APPDEST}" /run/fnos-target
    --ro-bind-try /etc/resolv.conf /etc/resolv.conf
    --ro-bind-try /etc/hosts /etc/hosts
    --ro-bind-try /etc/localtime /etc/localtime
    --ro-bind-try /etc/timezone /etc/timezone
    --dev-bind-try /dev/kfd /dev/kfd
    --dev-bind-try /dev/dri /dev/dri
    "${nv_args[@]}"
    --ro-bind /sys /sys
    --clearenv
    --setenv HOME /home/ff
    --setenv USER ff
    --setenv PATH /opt/ff-venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    --setenv LANG C.UTF-8
    --setenv FACEFUSION_PORT "${PORT}"
    --setenv FACEFUSION_USER "${FACEFUSION_USER:-admin}"
    --setenv FACEFUSION_GATEWAY_ACCESS "${FACEFUSION_GATEWAY_ACCESS:-admin}"
    --setenv FACEFUSION_DIRECT "${FACEFUSION_DIRECT:-true}"
    --setenv FACEFUSION_ACCEL "${FACEFUSION_ACCEL:-auto}"
    --setenv FACEFUSION_LANGUAGE "${FACEFUSION_LANGUAGE:-zh_CN}"
    --setenv FACEFUSION_ARGS "${FACEFUSION_ARGS:-}"
    --chdir /opt/facefusion
)

if [ "${1:-}" != "exec" ]; then
    for auth_note in "${auth_notes[@]}"; do
        echo "$(date '+%F %T') [launch] ${auth_note}" >&2
    done
    echo "$(date '+%F %T') [launch] ${models_note}" >&2
    if [ "${#nv_bound[@]}" -gt 0 ]; then
        echo "$(date '+%F %T') [launch] NVIDIA host driver libraries bound: ${#nv_bound[@]}" >&2
    fi
fi

if [ "${1:-}" = "exec" ]; then
    shift
    exec "${LOADER}" --library-path "${LIBDIR}" "${ROOTFS}/usr/bin/bwrap" "${args[@]}" "$@"
fi

exec "${LOADER}" --library-path "${LIBDIR}" "${ROOTFS}/usr/bin/bwrap" "${args[@]}" \
    /bin/bash /opt/fnos/session.sh
