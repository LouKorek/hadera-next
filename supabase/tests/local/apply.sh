#!/bin/bash
# Builds the local test database from nothing: what Supabase provides (shim), then every migration in order, twice
# (each migration must be safe to run again). Use: bash supabase/tests/local/apply.sh
set -e
here="$(cd "$(dirname "$0")/../../.." && pwd)"
P="psql -h /tmp/pg -p 5544 -U postgres -q -X -v ON_ERROR_STOP=1"
$P -d postgres -c "drop database if exists t" -c "create database t"
$P -d t -f "$here/scripts/bench/shim.sql" >/dev/null
for round in 1 2; do for f in "$here"/supabase/migrations/*.sql; do $P -d t -f "$f" >/dev/null 2>&1 || { echo "FAILED (round $round): $f"; exit 1; }; done; done
echo "migrations applied twice: $(ls "$here"/supabase/migrations/*.sql | wc -l) files"
