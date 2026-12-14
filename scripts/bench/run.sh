#!/usr/bin/env bash
# Builds the app against a made-up database address, serves it, and scans every live screen in four sizes.
# Usage: bash scripts/bench/run.sh [screen,screen]     Pictures: /tmp/hn-bench
# Two copies of the repo can run at once: BENCH_PORT (4179), BENCH_DIST (/tmp/hn-bench-dist), BENCH_OUT (/tmp/hn-bench).
set -euo pipefail
cd "$(dirname "$0")/../.."
PORT="${BENCH_PORT:-4179}"; DIST="${BENCH_DIST:-/tmp/hn-bench-dist}"
VITE_SUPABASE_URL=http://127.0.0.1:54399 VITE_SUPABASE_KEY=bench npx vite build --outDir "$DIST" --emptyOutDir >/dev/null 2>&1
npx vite preview --outDir "$DIST" --port "$PORT" --strictPort >"$DIST.preview.log" 2>&1 &
PREVIEW=$!
trap 'kill $PREVIEW 2>/dev/null || true; pkill -f "vite preview --outDir $DIST --port $PORT" 2>/dev/null || true' EXIT
for i in $(seq 1 40); do curl -s -o /dev/null http://127.0.0.1:$PORT/ && break; sleep 0.25; done
if [ -n "${1:-}" ]; then python3 scripts/bench/scan.py http://127.0.0.1:$PORT "$1"; else python3 scripts/bench/scan.py http://127.0.0.1:$PORT; fi
