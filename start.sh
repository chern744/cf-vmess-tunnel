#!/usr/bin/env bash
#
# start.sh - starts the Cloudflare-quick-tunnel VMess proxy and prints a vmess:// code.
#
# Usage:
#   ./start.sh              # start (or reuse) everything, print the code
#   ./start.sh --restart    # stop old processes and get a NEW public hostname
#   ./start.sh --link-only  # just reprint the vmess link for the running tunnel
#
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

CONF=${CONF:-$ROOT/xray-config.json}
XRAY_BIN=${XRAY_BIN:-$ROOT/xray/xray}
CF_BIN=${CF_BIN:-$ROOT/cloudflared}
RUN_DIR=${RUN_DIR:-$ROOT/run}
LOG_XRAY=${LOG_XRAY:-$ROOT/logs-xray.log}
LOG_CF=${LOG_CF:-$ROOT/logs-cloudflared.log}
LINK_FILE=${LINK_FILE:-$ROOT/vmess-link.txt}
CF_LOG_MAX_BYTES=${CF_LOG_MAX_BYTES:-2000000}

RESTART=0
LINK_ONLY=0
for arg in "$@"; do
    case "$arg" in
        --restart)   RESTART=1 ;;
        --link-only) LINK_ONLY=1 ;;
        -h|--help)   sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
die()  { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

mkdir -p "$RUN_DIR"

pid_alive() { # $1 = pid file
    [ -f "$1" ] || return 1
    local pid; pid=$(cat "$1" 2>/dev/null || true)
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2>/dev/null
}

# Launch $2... as $1's log file, fully detached from this shell/terminal.
start_bg() { # $1 = log file, $2 = pid file, $3... = command
    local log=$1 pidfile=$2; shift 2
    if command -v setsid >/dev/null 2>&1; then
        setsid "$@" </dev/null >"$log" 2>&1 &
    else
        nohup "$@" </dev/null >"$log" 2>&1 &
    fi
    echo $! > "$pidfile"
    disown 2>/dev/null || true
}

conf_value() { # $1 = awk program
    awk "$1" "$CONF"
}

vmess_port() {
    conf_value '/"tag": "vmess-ws-tunnel"/{f=1} f && /"port"/{gsub(/[^0-9]/,"");print;exit}'
}

tunnel_host() {
    [ -f "$LOG_CF" ] || return 1
    # cloudflared prints "|  https://<name>.trycloudflare.com  |" -- strip the scheme.
    grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG_CF" 2>/dev/null |
        tail -n1 | sed -E 's|^https://||'
}

uuid_value() {
    conf_value '/"id": *"/{gsub(/.*"id": *"|".*/,"");print;exit}'
}

ws_path_value() {
    conf_value '/"path": *"/{gsub(/.*"path": *"|".*/,"");print;exit}'
}

b64() { # portable base64 without wrapping
    if base64 --help 2>&1 | grep -q -- '-w'; then
        base64 -w0
    else
        base64 | tr -d '\n'
    fi
}

build_link() { # $1 = host
    local host=$1
    [ -n "$host" ] || die 'No trycloudflare hostname available.'
    local uuid path json tag
    uuid=$(uuid_value); path=$(ws_path_value)
    [ -n "$uuid" ] || die "Could not read the UUID from $CONF"
    tag=${host%%.*}
    json=$(printf '{"v":"2","ps":"CF-Tunnel-%s","add":"%s","port":"443","id":"%s","aid":"0","scy":"auto","net":"ws","type":"none","host":"%s","path":"%s","tls":"tls","sni":"%s","alpn":"","fp":"chrome"}' \
        "$tag" "$host" "$uuid" "$host" "$path" "$host")
    printf 'vmess://%s\n' "$(printf '%s' "$json" | b64)"
}

print_result() { # $1 = host, $2 = link
    printf '%s\n' "$2" > "$LINK_FILE"
    say ''
    ok '=========== VMess connection code ==========='
    printf '\033[36m%s\033[0m\n' "$2"
    ok '============================================'
    say ''
    say "Host : $1"
    say "UUID : $(uuid_value)"
    say "Path : $(ws_path_value)"
    say "Saved to $LINK_FILE"
    say ''
    say 'Import it in v2rayNG/NekoBox (clipboard import) and connect.'
    say "Verify with: ./test-tunnel.sh"
}

# ------------------------------------------------------------ link only ----
if [ "$LINK_ONLY" -eq 1 ]; then
    host=$(tunnel_host || true)
    [ -n "${host:-}" ] || die 'No trycloudflare hostname found yet. Run ./start.sh first.'
    link=$(build_link "$host")
    ok "$link"
    printf '%s\n' "$link" > "$LINK_FILE"
    exit 0
fi

# ------------------------------------------------------------ prereqs ----
if [ ! -f "$CONF" ]; then
    warn 'xray-config.json missing - generating one...'
    "$ROOT/setup.sh" --config-only
fi
[ -x "$XRAY_BIN" ] || die "Missing $XRAY_BIN - run ./setup.sh first."
[ -x "$CF_BIN" ]   || die "Missing $CF_BIN - run ./setup.sh first."

# Trim the tunnel log so a stale hostname from a previous session is never reused.
if [ -f "$LOG_CF" ] && [ "$(wc -c < "$LOG_CF" | tr -d ' ')" -gt "$CF_LOG_MAX_BYTES" ]; then
    : > "$LOG_CF"
fi

# ------------------------------------------------------------- restart ----
if [ "$RESTART" -eq 1 ]; then
    say 'Stopping old xray/cloudflared processes...'
    "$ROOT/stop.sh" --quiet || true
    : > "$LOG_CF"
fi

# ---------------------------------------------------------------- xray ----
PORT=$(vmess_port)
[ -n "${PORT:-}" ] || die "Could not read the VMess port from $CONF"

if pid_alive "$RUN_DIR/xray.pid"; then
    say "Xray already running (pid $(cat "$RUN_DIR/xray.pid"))."
else
    say 'Starting Xray...'
    start_bg "$LOG_XRAY" "$RUN_DIR/xray.pid" "$XRAY_BIN" run -c "$CONF"
    sleep 2
    pid_alive "$RUN_DIR/xray.pid" || die "Xray failed to start. Check $LOG_XRAY"
fi

# ----------------------------------------------------------- cloudflared ----
STARTED_CF=0
if pid_alive "$RUN_DIR/cloudflared.pid"; then
    say "cloudflared already running (pid $(cat "$RUN_DIR/cloudflared.pid"))."
else
    say 'Starting cloudflared quick tunnel...'
    : > "$LOG_CF"
    start_bg "$LOG_CF" "$RUN_DIR/cloudflared.pid" \
        "$CF_BIN" tunnel --url "http://127.0.0.1:$PORT" --no-autoupdate
    STARTED_CF=1
fi

# -------------------------------------------------- wait for the hostname ----
say 'Waiting for tunnel hostname...'
HOST=''
for _ in $(seq 1 60); do
    HOST=$(tunnel_host || true)
    [ -n "${HOST:-}" ] && break
    pid_alive "$RUN_DIR/cloudflared.pid" || break
    sleep 2
done
if [ -z "${HOST:-}" ]; then
    if [ "$STARTED_CF" -eq 1 ]; then
        die "Timed out waiting for the trycloudflare hostname. Check $LOG_CF"
    fi
    die "No hostname in $LOG_CF - try: ./start.sh --restart"
fi

print_result "$HOST" "$(build_link "$HOST")"
