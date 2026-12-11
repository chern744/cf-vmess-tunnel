#!/usr/bin/env bash
#
# setup.sh - downloads the two binaries this project needs (Linux / macOS).
#   * Xray-core   -> ./xray/xray         (VMess server)
#   * cloudflared -> ./cloudflared       (Cloudflare quick tunnel)
#
# Binaries are not committed to git; run this once after cloning.
#
# Usage:
#   ./setup.sh                 # download binaries + generate xray-config.json
#   ./setup.sh --config-only   # only (re)generate xray-config.json
#   PORT=10000 SOCKS_PORT=10808 HTTP_PORT=10809 ./setup.sh
#
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

XRAY_BIN=${XRAY_BIN:-$ROOT/xray/xray}
CF_BIN=${CF_BIN:-$ROOT/cloudflared}
CONF=${CONF:-$ROOT/xray-config.json}
TPL=${TPL:-$ROOT/xray-config.template.json}

PORT=${PORT:-10000}
SOCKS_PORT=${SOCKS_PORT:-10808}
HTTP_PORT=${HTTP_PORT:-10809}

CONFIG_ONLY=0
for arg in "$@"; do
    case "$arg" in
        --config-only) CONFIG_ONLY=1 ;;
        -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '\033[32m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
die()  { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- config ----
gen_uuid() {
    if [ -r /proc/sys/kernel/random/uuid ]; then
        cat /proc/sys/kernel/random/uuid
    elif need uuidgen; then
        uuidgen | tr 'A-Z' 'a-z'
    else
        # 16 random bytes -> 8-4-4-4-12 hex
        od -An -N16 -tx1 /dev/urandom | tr -d ' \n' |
            sed -E 's/(.{8})(.{4})(.{4})(.{4})(.{12})/\1-\2-\3-\4-\5/'
    fi
}

gen_ws_path() {
    printf '/%s\n' "$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
}

write_config() {
    [ -f "$TPL" ] || die "Template not found: $TPL"
    local uuid ws
    uuid=$(gen_uuid)
    ws=$(gen_ws_path)
    # Escape the WS path for sed, then fill in the placeholders.
    sed -e "s|__UUID__|$uuid|g" \
        -e "s|__WS_PATH__|$ws|g" \
        -e "0,/\"port\": 10000/s|\"port\": 10000|\"port\": $PORT|" \
        -e "0,/\"port\": 10808/s|\"port\": 10808|\"port\": $SOCKS_PORT|" \
        -e "0,/\"port\": 10809/s|\"port\": 10809|\"port\": $HTTP_PORT|" \
        "$TPL" > "$CONF"
    ok "Generated xray-config.json"
    say "  UUID    : $uuid"
    say "  WS path : $ws"
    say "  Ports   : vmess/ws $PORT (localhost only), socks $SOCKS_PORT, http $HTTP_PORT"
}

if [ "$CONFIG_ONLY" -eq 1 ]; then
    write_config
    exit 0
fi

# ----------------------------------------------------------- prereqs ----
need curl || die 'curl is required. Install it (apt install curl / dnf install curl).'

OS=$(uname -s)
ARCH=$(uname -m)
case "$OS" in
    Linux|Darwin) ;;
    *) die "Unsupported OS: $OS (this script targets Linux and macOS; use setup.ps1 on Windows)" ;;
esac

# Xray asset names are per-OS/per-arch in the GitHub release.
if [ "$OS" = 'Linux' ]; then
    case "$ARCH" in
        x86_64|amd64)  XRAY_ASSET='Xray-linux-64.zip' ;;
        aarch64|arm64) XRAY_ASSET='Xray-linux-arm64-v8a.zip' ;;
        armv7l|armv7)  XRAY_ASSET='Xray-linux-arm32-v7a.zip' ;;
        *) die "Unsupported Linux arch: $ARCH" ;;
    esac
else
    case "$ARCH" in
        x86_64|amd64)  XRAY_ASSET='Xray-macos-64.zip' ;;
        arm64|aarch64) XRAY_ASSET='Xray-macos-arm64-v8a.zip' ;;
        *) die "Unsupported macOS arch: $ARCH" ;;
    esac
fi

# cloudflared ships plain binaries per-OS/per-arch.
if [ "$OS" = 'Linux' ]; then
    case "$ARCH" in
        x86_64|amd64)  CF_ASSET='cloudflared-linux-amd64' ;;
        aarch64|arm64) CF_ASSET='cloudflared-linux-arm64' ;;
        armv7l|armv7)  CF_ASSET='cloudflared-linux-arm' ;;
        *) die "Unsupported Linux arch: $ARCH" ;;
    esac
    CF_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/$CF_ASSET"
else
    case "$ARCH" in
        x86_64|amd64)  CF_ASSET='cloudflared-darwin-amd64.tgz' ;;
        arm64|aarch64) CF_ASSET='cloudflared-darwin-arm64.tgz' ;;
        *) die "Unsupported macOS arch: $ARCH" ;;
    esac
    CF_URL="https://github.com/cloudflare/cloudflared/releases/latest/download/$CF_ASSET"
fi

extract_zip() { # $1 = zip, $2 = dest dir
    if need unzip; then
        unzip -oq "$1" -d "$2"
    elif need python3; then
        python3 -m zipfile -e "$1" "$2"
    else
        die 'Need unzip or python3 to extract the Xray archive.'
    fi
}

# Resolve the newest release tag.
# Primary: follow the /releases/latest redirect (no API call, no rate limit).
# Fallback: parse the API JSON. NOTE: the API returns *minified, single-line* JSON, so a
# greedy 's/.*"([^"]+)".*/\1/' would grab some unrelated quoted string from the blob -
# always bound the match with grep -o first.
latest_xray_tag() {
    local loc tag
    loc=$(curl -fsSI 'https://github.com/XTLS/Xray-core/releases/latest' 2>/dev/null |
          tr -d '\r' | awk 'tolower($1) == "location:" { print $2 }' | tail -n1)
    tag=${loc##*/}
    case "$tag" in
        v[0-9]*) printf '%s\n' "$tag"; return 0 ;;
    esac

    tag=$(curl -fsSL -H 'User-Agent: setup-script' 2>/dev/null \
          'https://api.github.com/repos/XTLS/Xray-core/releases/latest' |
          grep -o '"tag_name": *"[^"]*"' | head -n1 |
          sed -E 's/^"tag_name": *"([^"]*)"$/\1/')
    case "$tag" in
        v[0-9]*) printf '%s\n' "$tag"; return 0 ;;
    esac
    return 1
}

# --------------------------------------------------------------- xray ----
if [ -x "$XRAY_BIN" ]; then
    say "Xray already present ($XRAY_BIN) - skipping."
else
    if [ -z "${XRAY_TAG:-}" ]; then
        XRAY_TAG=$(latest_xray_tag) || die 'Could not determine the latest Xray-core release (network/API?). Rerun with XRAY_TAG=v26.11.9 to skip detection.'
    fi

    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT
    XRAY_URL="https://github.com/XTLS/Xray-core/releases/download/$XRAY_TAG/$XRAY_ASSET"
    say "Downloading Xray-core $XRAY_TAG ($XRAY_ASSET)..."
    curl -fsSL -o "$TMP/xray.zip" "$XRAY_URL" ||
        die "Download failed (404 means the tag/asset name changed): $XRAY_URL"
    # Guard against an HTML error page being saved as .zip
    [ "$(head -c 2 "$TMP/xray.zip")" = 'PK' ] ||
        die "Downloaded file is not a zip (proxy/HTML error page?): $XRAY_URL"

    mkdir -p "$(dirname "$XRAY_BIN")"
    extract_zip "$TMP/xray.zip" "$(dirname "$XRAY_BIN")"
    chmod +x "$XRAY_BIN" 2>/dev/null || true
    [ -x "$XRAY_BIN" ] || die "Xray was extracted but $XRAY_BIN is not executable."
    ok "Xray-core $XRAY_TAG ready."
fi

# --------------------------------------------------------- cloudflared ----
if [ -x "$CF_BIN" ]; then
    say "cloudflared already present ($CF_BIN) - skipping."
else
    say "Downloading cloudflared ($CF_ASSET)..."
    if [ "$OS" = 'Darwin' ]; then
        TMPCF=$(mktemp -d)
        curl -fsSL -o "$TMPCF/cf.tgz" "$CF_URL"
        tar -xzf "$TMPCF/cf.tgz" -C "$TMPCF"
        mv "$TMPCF/cloudflared" "$CF_BIN"
        rm -rf "$TMPCF"
    else
        curl -fsSL -o "$CF_BIN" "$CF_URL"
    fi
    chmod +x "$CF_BIN"
    [ -x "$CF_BIN" ] || die "cloudflared download failed."
    ok 'cloudflared ready.'
fi

# ------------------------------------------------------------- config ----
if [ -f "$CONF" ]; then
    say 'xray-config.json already present - keeping existing credentials.'
else
    write_config
fi

say ''
ok 'Setup complete. Next: ./start.sh'
