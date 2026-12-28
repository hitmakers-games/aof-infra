#!/bin/sh
set -eu
cd "$(dirname "$0")"
: "${WORLD:?Set WORLD}"
case "$WORLD" in
  RU) zone=Europe/Moscow; since=1970-01-01 ;;
  EN) zone=GMT; since=${MSK_SINCE:-infinity} ;;
  *) exit 2 ;;
esac
export PGCONNECT_TIMEOUT=5
export PGOPTIONS='-c statement_timeout=15000 -c lock_timeout=1500'
game_psql() {
    PGOPTIONS="$PGOPTIONS -c default_transaction_read_only=on -c max_parallel_workers_per_gather=0 -c jit=off" \
      psql -Xq -v ON_ERROR_STOP=1 service=game "$@"
}
report_psql() {
    psql -Xq -v ON_ERROR_STOP=1 service=reporting "$@"
}
umask 077
file=$(mktemp)
trap 'rm -f -- "$file"' EXIT
collect_period() {
    from="$1"; to="$2"
    set --
    if [ "$WORLD" = RU ] || [ "$since" = infinity ]; then set -- -v legacy_days=1; fi
    game_psql -v world="$WORLD" -v zone="$zone" -v since="$since" -v days="$from" -v stop="$to" \
        "$@" -f export.sql > "$file"
    case "${TRANSPORT:-postgres}" in
      https) python3 -I upload.py "$from" "$to" "$oldest" < "$file" ;;
      postgres) report_psql -At -v days="$from" -v stop="$to" -v oldest="$oldest" -f import.sql < "$file" ;;
      *) exit 2 ;;
    esac
}

# The primary key starts with activity_day. Never invent zeroes before the first recorded day.
oldest=$(game_psql -At -c "
  SELECT least(120,(now() AT TIME ZONE 'Europe/Moscow')::date - activity_day)
  FROM play_platform_day WHERE confirmed ORDER BY activity_day LIMIT 1")
case "$oldest" in ''|*[!0-9]*) echo 'Missing activity history' >&2; exit 1 ;; esac
if [ "$oldest" -eq 0 ]; then collect_period 0 0 >/dev/null; exit 0; fi
# Commit the current figures first. Resume at the newest unfinished week.
age=$(collect_period 1 0)
case "$age" in -1) exit 0 ;; ''|*[!0-9]*) exit 1 ;; esac
test "$age" -ge 2 && test "$age" -le "$oldest" || exit 1
end_age=$((age + 6))
if [ "$end_age" -gt "$oldest" ]; then end_age=$oldest; fi
collect_period "$end_age" "$age" >/dev/null
