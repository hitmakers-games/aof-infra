#!/bin/sh
set -eu
cd "$(dirname "$0")"
: "${WORLD:?Set WORLD}"
case "$WORLD" in
  RU) zone=Europe/Moscow; since=1970-01-01 ;;
  EN) zone=GMT; since=${MSK_SINCE:?Set MSK_SINCE to the first complete Moscow day} ;;
  *) exit 2 ;;
esac
export PGCONNECT_TIMEOUT=5
export PGOPTIONS='-c statement_timeout=60000 -c lock_timeout=1500'
# The long sweep repairs late payments and newly matured cohorts after midnight or an outage.
days=$(psql -XAtq -v ON_ERROR_STOP=1 service=reporting -c "
  SELECT CASE WHEN count(*)=0 THEN 120
              WHEN max(day) < (now() AT TIME ZONE 'Europe/Moscow')::date THEN 120
              ELSE 1 END FROM mobile.daily WHERE world='$WORLD'")
case "$days" in 1|120) ;; *) exit 1 ;; esac
umask 077
file=$(mktemp)
trap 'rm -f -- "$file"' EXIT
PGOPTIONS="$PGOPTIONS -c default_transaction_read_only=on" psql -Xq -v ON_ERROR_STOP=1 service=game \
  -v world="$WORLD" -v zone="$zone" -v since="$since" -v days="$days" -f export.sql > "$file"
psql -Xq -v ON_ERROR_STOP=1 service=reporting -f import.sql < "$file"
