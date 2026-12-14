#!/usr/bin/env bash
# Builds the app against a made-up database address, serves it, and runs the offline flow (scripts/bench/offline_flow.py).
set -euo pipefail
cd "$(dirname "$0")/../.."
VITE_SUPABASE_URL=http://127.0.0.1:54399 VITE_SUPABASE_KEY=bench npx vite build --outDir /tmp/hn-bench-dist --emptyOutDir >/dev/null 2>&1
npx vite preview --outDir /tmp/hn-bench-dist --port 4179 --strictPort >/tmp/hn-bench-preview.log 2>&1 &
PREVIEW=$!
trap 'kill $PREVIEW 2>/dev/null || true' EXIT
for i in $(seq 1 40); do curl -s -o /dev/null http://127.0.0.1:4179/ && break; sleep 0.25; done
cd scripts/bench && python3 offline_flow.py http://127.0.0.1:4179
