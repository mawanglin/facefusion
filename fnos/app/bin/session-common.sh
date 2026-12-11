#!/bin/bash
# Sourced by session.sh. Runs inside the sandbox.

# GATEWAY_PREFIX, FNOS_VARIANT, FNOS_DEFAULT_PORT, FNOS_BACKEND_PORT_PREF
. /opt/fnos/backend.env

PORT="${FACEFUSION_PORT:-${FNOS_DEFAULT_PORT:-7860}}"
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

write_starting_page() {
    local target="$1"
    cat > "${target}" <<'HTML'
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="5">
<title>FaceFusion 正在启动...</title>
<style>
  :root { color-scheme: light dark; }
  body {
    margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
    background: #f5f5f5; color: #222;
  }
  @media (prefers-color-scheme: dark) {
    body { background: #141414; color: #eaeaea; }
    .card { background: #1f1f1f; border-color: #2f2f2f; }
    .muted { color: #a3a3a3; }
  }
  .card {
    max-width: 460px; margin: 20px; padding: 28px 32px; border-radius: 12px;
    background: #fff; border: 1px solid #e5e5e5; text-align: center;
    box-shadow: 0 4px 24px rgba(0, 0, 0, 0.08);
  }
  .spinner {
    width: 36px; height: 36px; margin: 0 auto 18px;
    border: 3px solid rgba(239, 68, 68, 0.2); border-top-color: #ef4444;
    border-radius: 50%; animation: spin 0.9s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  h1 { font-size: 18px; margin: 0 0 10px; font-weight: 600; }
  p { font-size: 14px; line-height: 1.6; margin: 0 0 8px; }
  .muted { font-size: 12px; color: #666; }
</style>
</head>
<body>
  <div class="card">
    <div class="spinner"></div>
    <h1>FaceFusion 正在启动中</h1>
    <p>首次启动会自动下载默认基础模型（约 1.3 GB，通常需要 1–5 分钟），模型将持久保存在模型目录中，后续重启无需重新下载。</p>
    <p class="muted">页面每 5 秒自动刷新，服务就绪后将自动进入界面。</p>
  </div>
</body>
</html>
HTML
}

# nginx serves two listeners in front of Gradio:
#  1. fnOS gateway unix socket (${GATEWAY_PREFIX}/ -> stripped to /)
#  2. optional direct TCP port with Basic Auth (/ redirects to ${GATEWAY_PREFIX}/
#     only after auth_basic succeeds)
start_nginx() {
    local dir=/tmp/nginx allow direct=""
    mkdir -p "${dir}"
    write_starting_page "${dir}/__fnos_starting__.html"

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
        error_page 502 503 504 =503 /__fnos_starting__.html;
        location = /__fnos_starting__.html {
            internal;
            root ${dir};
            default_type \"text/html; charset=utf-8\";
            add_header Cache-Control \"no-store\";
        }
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
proxy_set_header X-Forwarded-Host \$proxy_x_forwarded_host;
proxy_set_header X-Forwarded-Proto \$proxy_x_forwarded_proto;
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
    map \$http_x_forwarded_proto \$proxy_x_forwarded_proto { default \$http_x_forwarded_proto; "" \$scheme; }
    map \$http_x_forwarded_host \$proxy_x_forwarded_host { default \$http_x_forwarded_host; "" \$http_host; }
    ${allow}
    upstream backend { server ${NGINX_UPSTREAM}; }

    server {
        listen unix:${GATEWAY_SOCKET};
        if (\$gateway_allowed = 0) {
            return 403 "This fnOS account may not use this app (see the app's settings).\n";
        }
        error_page 502 503 504 =503 /__fnos_starting__.html;
        location = /__fnos_starting__.html {
            internal;
            root ${dir};
            default_type "text/html; charset=utf-8";
            add_header Cache-Control "no-store";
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
