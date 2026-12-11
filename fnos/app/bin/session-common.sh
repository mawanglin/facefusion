#!/bin/bash
# Sourced by session.sh. Runs inside the sandbox.

# GATEWAY_PREFIX and FNOS_VARIANT (cuda | rocm), written by build-fpk.sh
. /opt/fnos/backend.env

PORT="${FACEFUSION_PORT:-7860}"
GATEWAY_ACCESS="${FACEFUSION_GATEWAY_ACCESS:-admin}"
DIRECT="${FACEFUSION_DIRECT:-true}"
HTPASSWD="${HOME}/.htpasswd"
GATEWAY_SOCKET=/run/fnos-target/gateway.sock
CHILD_PIDS=()

log() { echo "$(date '+%F %T') [session] $*"; }

die() {
    log "ERROR: $*"
    kill -TERM "${CHILD_PIDS[@]}" 2>/dev/null || true
    exit 1
}

pick_free_port() {
    python3 -c '
import socket, sys
for port in (int(sys.argv[1]) if len(sys.argv) > 1 else 0, 0):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(("127.0.0.1", port))
    except OSError:
        continue
    print(s.getsockname()[1])
    break' "$@"
}

# nginx serves two listeners in front of Gradio:
#  1. fnOS gateway unix socket (${GATEWAY_PREFIX}/ -> stripped to /)
#  2. optional direct TCP port with Basic Auth (/ redirects to ${GATEWAY_PREFIX}/,
#     which proxies identically to Gradio configured with GRADIO_ROOT_PATH=${GATEWAY_PREFIX})
start_nginx() {
    local dir=/tmp/nginx allow direct=""
    mkdir -p "${dir}"

    case "${GATEWAY_ACCESS}" in
        all) allow='map $http_x_trim_userid $gateway_allowed { default 1; "" 0; }' ;;
        *)   allow='map $http_x_trim_isadmin $gateway_allowed { default 0; "true" 1; }' ;;
    esac

    if [ "${DIRECT}" = "true" ] && [ ! -s "${HTPASSWD}" ]; then
        log "WARNING: no access password set; direct port ${PORT} disabled (gateway only)"
    elif [ "${DIRECT}" = "true" ]; then
        direct="server {
        listen ${PORT};
        auth_basic \"FaceFusion\";
        auth_basic_user_file ${HTPASSWD};
        location = / {
            root /var/empty;
            try_files /__never__ @redir_root;
        }
        location = ${GATEWAY_PREFIX} {
            root /var/empty;
            try_files /__never__ @redir_root;
        }
        location @redir_root {
            return 302 ${GATEWAY_PREFIX}/;
        }
        location ${GATEWAY_PREFIX}/ {
            proxy_pass http://backend/;
            include ${dir}/proxy.conf;
        }
        location / {
            proxy_pass http://backend;
            include ${dir}/proxy.conf;
        }
    }"
        log "direct access on http port ${PORT}"
    fi

    cat > "${dir}/proxy.conf" <<NGINX
proxy_http_version 1.1;
proxy_set_header Upgrade \$http_upgrade;
proxy_set_header Connection \$connection_upgrade;
proxy_set_header Host \$http_host;
proxy_set_header X-Forwarded-Host \$http_host;
proxy_set_header X-Forwarded-Proto \$scheme;
proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
proxy_set_header Authorization "";
proxy_read_timeout 1d;
proxy_send_timeout 1d;
proxy_buffering off;
proxy_request_buffering off;
NGINX

    cat > "${dir}/nginx.conf" <<NGINX
daemon off;
worker_processes 1;
pid ${dir}/nginx.pid;
error_log stderr warn;
events { worker_connections 512; }
http {
    access_log off;
    client_body_temp_path ${dir}/body;
    proxy_temp_path ${dir}/proxy;
    fastcgi_temp_path ${dir}/fastcgi;
    uwsgi_temp_path ${dir}/uwsgi;
    scgi_temp_path ${dir}/scgi;
    client_max_body_size 0;
    absolute_redirect off;
    map \$http_upgrade \$connection_upgrade { default upgrade; "" close; }
    ${allow}
    upstream backend { server ${NGINX_UPSTREAM}; }

    server {
        listen unix:${GATEWAY_SOCKET};
        if (\$gateway_allowed = 0) {
            return 403 "This fnOS account may not use this app (see the app's settings).\n";
        }
        location = ${GATEWAY_PREFIX} { return 302 ${GATEWAY_PREFIX}/; }
        location ${GATEWAY_PREFIX}/ {
            proxy_pass http://backend/;
            include ${dir}/proxy.conf;
        }
        location / {
            proxy_pass http://backend;
            include ${dir}/proxy.conf;
        }
    }

    ${direct}
}
NGINX

    rm -f "${GATEWAY_SOCKET}"
    log "starting nginx (gateway ${GATEWAY_PREFIX}, access: ${GATEWAY_ACCESS})"
    nginx -c "${dir}/nginx.conf" -e stderr &
    CHILD_PIDS+=($!)
    local _
    for _ in $(seq 1 25); do
        [ -S "${GATEWAY_SOCKET}" ] && return 0
        sleep 0.2
    done
    die "nginx did not create ${GATEWAY_SOCKET}"
}
