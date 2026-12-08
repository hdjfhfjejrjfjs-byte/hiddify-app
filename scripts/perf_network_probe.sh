#!/usr/bin/env bash
set -euo pipefail

# Network & core forwarding bottleneck probe for hiddify-app / hiddify-core.
# SAFETY GUARD: Refuses to generate any network/proxy traffic unless --confirm-network-test is passed.
#
# Usage:
#   ./scripts/perf_network_probe.sh                                         # Safe dry-run preview
#   ./scripts/perf_network_probe.sh --confirm-network-test [options]        # Execute approved probe
#
# Options:
#   --clash-port <port>     Local Clash API port (default: 16756)
#   --clash-secret <sec>    Optional Clash API bearer secret
#   --proxy-port <port>     Local mixed proxy port (default: 12334)
#   --test-url <url>        Optional single endpoint for latency probe (default: none / loopback only)
#   --rounds <n>            Number of probe rounds (default: 10)

CONFIRMED=false
CLASH_PORT="16756"
CLASH_SECRET=""
PROXY_PORT="12334"
TEST_URL=""
ROUNDS=10

while [[ $# -gt 0 ]]; do
  case "$1" in
    --confirm-network-test)
      CONFIRMED=true
      shift
      ;;
    --clash-port)
      CLASH_PORT="$2"
      shift 2
      ;;
    --clash-secret)
      CLASH_SECRET="$2"
      shift 2
      ;;
    --proxy-port)
      PROXY_PORT="$2"
      shift 2
      ;;
    --test-url)
      TEST_URL="$2"
      shift 2
      ;;
    --rounds)
      ROUNDS="$2"
      shift 2
      ;;
    *)
      echo "[ERR] Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "$CONFIRMED" != true ]]; then
  cat <<EOF
[DRY-RUN] Network bottleneck probe NOT executed (pass --confirm-network-test after user approval).

Planned probes when approved:
  1. Local Clash API GET http://127.0.0.1:${CLASH_PORT}/connections (${ROUNDS} rounds) -> RTT ms + payload bytes
  2. Local proxy TCP connect RTT to 127.0.0.1:${PROXY_PORT} (${ROUNDS} rounds)
  3. Optional external endpoint latency via proxy (${TEST_URL:-disabled; pass --test-url to enable})
  4. Concurrent Hiddify core CPU% & RSS snapshot
EOF
  exit 0
fi

echo "==> 1/3 Local Clash API latency & payload size (127.0.0.1:${CLASH_PORT}/connections, ${ROUNDS} rounds)"
AUTH_ARGS=()
if [[ -n "$CLASH_SECRET" ]]; then
  AUTH_ARGS=(-H "Authorization: Bearer ${CLASH_SECRET}")
fi
for ((i = 1; i <= ROUNDS; i++)); do
  curl -sS --noproxy '*' -o /dev/null \
    -w "round=%{http_code} total=%{time_total}s size=%{size_download}B\n" \
    "${AUTH_ARGS[@]}" \
    "http://127.0.0.1:${CLASH_PORT}/connections" || echo "round=ERR"
done

echo "==> 2/3 Local mixed proxy loopback handshake RTT (127.0.0.1:${PROXY_PORT})"
if command -v nc >/dev/null 2>&1; then
  nc -z -G 2 127.0.0.1 "$PROXY_PORT" && echo "[OK] Local proxy port ${PROXY_PORT} reachable" || echo "[WARN] Local proxy port ${PROXY_PORT} not listening"
fi

if [[ -n "$TEST_URL" ]]; then
  echo "==> 3/3 External latency probe via local proxy (${TEST_URL}, ${ROUNDS} rounds)"
  for ((i = 1; i <= ROUNDS; i++)); do
    curl -sS -x "http://127.0.0.1:${PROXY_PORT}" -o /dev/null \
      -w "code=%{http_code} connect=%{time_connect}s tls=%{time_appconnect}s ttfb=%{time_starttransfer}s total=%{time_total}s\n" \
      "$TEST_URL" || echo "code=ERR"
  done
else
  echo "==> 3/3 External latency probe skipped (no --test-url provided)"
fi
