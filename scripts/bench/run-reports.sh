#!/usr/bin/env bash
# Builds and serves the app as run.sh does, and saves every report's Excel file and PDF as a person gets them.
# Then checks the look of every Excel file, cell by cell (reports_look.py).
# Usage: bash scripts/bench/run-reports.sh [report,report]     Files: /tmp/hn-bench/reports
set -euo pipefail
cd "$(dirname "$0")/../.."
PORT="${BENCH_PORT:-4179}"; DIST="${BENCH_DIST:-/tmp/hn-bench-dist}"
VITE_SUPABASE_URL=http://127.0.0.1:54399 VITE_SUPABASE_KEY=bench npx vite build --outDir "$DIST" --emptyOutDir >/dev/null 2>&1
npx vite preview --outDir "$DIST" --port "$PORT" --strictPort >"$DIST.preview.log" 2>&1 &
PREVIEW=$!
trap 'kill $PREVIEW 2>/dev/null || true; pkill -f "vite preview --outDir $DIST --port $PORT" 2>/dev/null || true' EXIT
for i in $(seq 1 40); do curl -s -o /dev/null http://127.0.0.1:$PORT/ && break; sleep 0.25; done
if [ -n "${1:-}" ]; then python3 scripts/bench/reports_out.py http://127.0.0.1:$PORT "$1"; else python3 scripts/bench/reports_out.py http://127.0.0.1:$PORT; fi
# the look of the Excel files, cell by cell (type, sizes, how cells sit, row heights, the page)
python3 scripts/bench/reports_look.py /tmp/hn-bench/reports
