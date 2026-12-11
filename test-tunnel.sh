#!/usr/bin/env bash
#
# test-tunnel.sh - end-to-end self-test.
# Decodes vmess-link.txt, starts a throwaway Xray client on 127.0.0.1:10908,
# fetches https://api.ipify.org through the tunnel, then stops the client.
#
# Usage: ./test-tunnel.sh
#
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

XRAY_BIN=${XRAY_BIN:-$ROOT/xray/xray}
LINK_FILE=${LINK_FILE:-$ROOT/vmess-link.txt}
TEST_SOCKS_PORT=${TEST_SOCKS_PORT:-10908}
TEST_CONF=${TEST_CONF:-$ROOT/test-client.json}

ok()   { printf '\033[32m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
die()  { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1; }

d64() {
    if need base64; then
        base64 -d 2>/dev/null || base64 -D 2>/dev/null || base64 --decode
    else
        die 'base64 is required.'
    fi
}

field() { # $1 = json, $2 = key
    printf '%s' "$1" | sed -E "s/.*\"$2\":\"([^\"]*)\".*/\1/"
}

[ -x "$XRAY_BIN" ] || die "Missing $XRAY_BIN - run ./setup.sh first."
[ -f "$LINK_FILE" ] || die "$LINK_FILE not found - run ./start.sh first."
need curl || die 'curl is required.'

LINK=$(tr -d '\r\n' < "$LINK_FILE")
case "$LINK" in
    vmess://*) ;;
    *) die "$LINK_FILE does not contain a vmess:// link." ;;
esac

JSON=$(printf '%s' "${LINK#vmess://}" | d64)
ADD=$(field "$JSON" add)
PORT=$(field "$JSON" port)
UUID=$(field "$JSON" id)
AID=$(field "$JSON" aid)
SCY=$(field "$JSON" scy)
HOST=$(field "$JSON" host)
PATH_V=$(field "$JSON" path)
SNI=$(field "$JSON" sni)
FP=$(field "$JSON" fp)
[ -n "$ADD" ] && [ -n "$UUID" ] || die "Could not parse $LINK_FILE"

cat > "$TEST_CONF" <<EOF
{
  "log": { "loglevel": "warning", "access": "none" },
  "inbounds": [
    { "listen": "127.0.0.1", "port": $TEST_SOCKS_PORT, "protocol": "socks",
      "settings": { "auth": "noauth", "udp": false } }
  ],
  "outbounds": [
    { "protocol": "vmess",
      "settings": { "vnext": [ { "address": "$ADD", "port": $PORT,
        "users": [ { "id": "$UUID", "security": "$SCY", "alterId": ${AID:-0} } ] } ] },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": { "serverName": "$SNI", "fingerprint": "$FP" },
        "wsSettings": { "path": "$PATH_V", "host": "$HOST" }
      } }
  ]
}
EOF

"$XRAY_BIN" run -c "$TEST_CONF" > "$ROOT/logs-test.log" 2>&1 &
CLIENT_PID=$!
trap 'kill "$CLIENT_PID" 2>/dev/null || true' EXIT INT TERM

sleep 3
warn "Testing $ADD ..."
IP=''
for _ in 1 2 3; do
    IP=$(curl -s -m 25 --socks5-hostname "127.0.0.1:$TEST_SOCKS_PORT" https://api.ipify.org || true)
    [ -n "$IP" ] && break
    sleep 2
done

if [ -n "$IP" ]; then
    ok "SUCCESS - tunnel is working. Exit IP seen by the internet: $IP"
    printf '%s\n' '(This is this machine'\''s public IP, since it is the exit node.)'
    exit 0
else
    die "FAILED - no data came back. Check logs-cloudflared.log and logs-xray.log."
fi
