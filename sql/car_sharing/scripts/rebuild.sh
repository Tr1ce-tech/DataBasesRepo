#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PGHOST="${PGHOST:-127.0.0.1}" PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-admin}" PGDATABASE="${PGDATABASE:-car_sharing}"
if [[ "${1:-}" != --yes ]]; then
  echo "Будет удалена схема carsharing со всеми данными в $PGDATABASE на $PGHOST:$PGPORT."
  echo "Для пересоздания выполните bash scripts/rebuild.sh --yes"
  exit 2
fi
psql -X -v ON_ERROR_STOP=1 -f sql/00_reset.sql -f sql/01_schema.sql -f sql/02_seed.sql
python3 scripts/generate_data.py --dsn '' --users 3000 --cars 300 \
  --bookings 10000 --seed 42 --base-date 2026-11-15
psql -X -v ON_ERROR_STOP=1 -f sql/03_checks.sql
