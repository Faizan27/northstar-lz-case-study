#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
PIDFILE=.demo/moto.pid

stop() {
  [ -f "$PIDFILE" ] && kill "$(cat "$PIDFILE")" 2>/dev/null || true
  rm -f "$PIDFILE"
}

case "${1:-}" in
  up)
    stop
    mkdir -p .demo
    MOTO_IAM_LOAD_MANAGED_POLICIES=true nohup "${MOTO_BIN:-.venv/bin/moto_server}" -p 5555 > .demo/moto.log 2>&1 &
    echo $! > "$PIDFILE"
    until curl -sf localhost:5555/moto-api/data.json >/dev/null; do
      kill -0 "$(cat "$PIDFILE")" 2>/dev/null || { tail -5 .demo/moto.log; exit 1; }
      sleep 1
    done ;;
  down) stop ;;
  reset) curl -sf -X POST localhost:5555/moto-api/reset >/dev/null ;;
esac
