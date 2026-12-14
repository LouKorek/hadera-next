#!/bin/bash
# Run: bash scripts/tests/xlsx-check.sh /tmp/rep_paid_vs_due.json ...  then python3 scripts/tests/xlsx_check.py
set -e
cd "$(dirname "$0")/../.."
npx vite build --ssr scripts/tests/xlsx-check.ts --outDir node_modules/.tmp/xlsx-check --emptyOutDir >/dev/null
node node_modules/.tmp/xlsx-check/xlsx-check.js "$@"
