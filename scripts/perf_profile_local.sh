#!/usr/bin/env bash
set -euo pipefail

# Local offline benchmark & macOS process profiler for hiddify-app.
# Produces ZERO external network traffic.
#
# Usage:
#   ./scripts/perf_profile_local.sh bench               # Run Modules A+B+C offline Dart/Flutter benchmarks
#   ./scripts/perf_profile_local.sh sample [seconds]    # Sample running Hiddify process CPU/RSS (default 15s)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" || ! -x "$FLUTTER_BIN" ]]; then
  for candidate in "$HOME/fvm/default/bin/flutter" "$HOME/fvm/versions"/*/bin/flutter; do
    if [[ -x "$candidate" ]]; then
      FLUTTER_BIN="$candidate"
      break
    fi
  done
fi

MODE="${1:-help}"

run_offline_benches() {
  if [[ -z "$FLUTTER_BIN" || ! -x "$FLUTTER_BIN" ]]; then
    echo "[ERR] flutter binary not found. Set FLUTTER_BIN=/path/to/flutter." >&2
    exit 1
  fi
  echo "==> Running offline performance benchmarks (Modules A + B + C, zero network traffic)"
  (
    cd "$ROOT_DIR/standalone_tests/dart"
    env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u all_proxy \
      NO_PROXY="127.0.0.1,localhost" \
      "$FLUTTER_BIN" test --no-pub -r expanded \
      test/perf/live_connections_pipeline_bench_test.dart \
      test/perf/world_map_render_bench_test.dart \
      test/perf/blocklist_and_rules_bench_test.dart
  )
}

sample_local_process() {
  local duration="${1:-15}"
  local pids
  pids="$(pgrep -x Hiddify || pgrep -f 'Hiddify\.app/Contents/MacOS/Hiddify' || true)"
  if [[ -z "$pids" ]]; then
    echo "[INFO] No running Hiddify macOS process found."
    exit 0
  fi

  echo "==> Sampling Hiddify process(es) [${pids//$'\n'/, }] for ${duration}s (read-only, zero network load)"
  printf "%-10s %-8s %-8s %-10s %-8s\n" "TIME" "PID" "CPU%" "RSS_MB" "THREADS"
  for ((i = 1; i <= duration; i++)); do
    local now
    now="$(date '+%H:%M:%S')"
    while read -r pid; do
      [[ -z "$pid" ]] && continue
      local line cpu rss_kb rss_mb threads
      line="$(ps -p "$pid" -o %cpu=,rss= 2>/dev/null || true)"
      [[ -z "$line" ]] && continue
      cpu="$(awk '{print $1}' <<<"$line")"
      rss_kb="$(awk '{print $2}' <<<"$line")"
      rss_mb="$(awk -v kb="$rss_kb" 'BEGIN { printf "%.1f", kb / 1024.0 }')"
      threads="$(ps -M -p "$pid" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"
      printf "%-10s %-8s %-8s %-10s %-8s\n" "$now" "$pid" "$cpu" "$rss_mb" "$threads"
    done <<<"$pids"
    sleep 1
  done
}

case "$MODE" in
  bench)
    run_offline_benches
    ;;
  sample)
    sample_local_process "${2:-15}"
    ;;
  *)
    cat <<'EOF'
Usage:
  ./scripts/perf_profile_local.sh bench              Run offline Modules A+B+C benchmarks (zero network)
  ./scripts/perf_profile_local.sh sample [seconds]   Sample running Hiddify CPU/RSS/threads (default 15s)
EOF
    ;;
esac
