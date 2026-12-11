#!/usr/bin/env bash
#
# stop.sh - stops the Xray server and the cloudflared tunnel.
#
# Usage:
#   ./stop.sh           # stop both
#   ./stop.sh --quiet   # no output (used by start.sh --restart)
#
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"

RUN_DIR=${RUN_DIR:-$ROOT/run}
QUIET=0
[ "${1:-}" = '--quiet' ] && QUIET=1
say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }

stop_pidfile() { # $1 = pid file, $2 = name
    local pidfile=$1 name=$2 pid
    [ -f "$pidfile" ] || return 0
    pid=$(cat "$pidfile" 2>/dev/null || true)
    if [ -n "${pid:-}" ] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.3
        done
        kill -9 "$pid" 2>/dev/null
        say "Stopped $name (pid $pid)."
    fi
    rm -f "$pidfile"
}

stop_pidfile "$RUN_DIR/cloudflared.pid" cloudflared
stop_pidfile "$RUN_DIR/xray.pid" xray

# Fallback: catch processes started outside these scripts.
for name in cloudflared xray; do
    if pgrep -f "$ROOT/.*$name" >/dev/null 2>&1; then
        pkill -f "$ROOT/.*$name" 2>/dev/null && say "Stopped stray $name process(es)."
    fi
done

say 'Done.'
