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
    game_psql -v world="$WORLD" -v zone="$zone" -v since="$since" -v days="$1" -v stop="$2" \
        -f export.sql > "$file"
    report_psql -v days="$1" -v stop="$2" -f import.sql < "$file"
}

# The primary key starts with activity_day. Never invent zeroes before the first recorded day.
oldest=$(game_psql -At -c "
  SELECT least(120,(now() AT TIME ZONE 'Europe/Moscow')::date - activity_day)
  FROM play_platform_day WHERE confirmed ORDER BY activity_day LIMIT 1")
case "$oldest" in ''|*[!0-9]*) echo 'Missing activity history' >&2; exit 1 ;; esac
if [ "$oldest" -eq 0 ]; then collect_period 0 0; exit 0; fi
# Commit the current figures first. An interrupted historical refresh can resume on the next tick.
collect_period 1 0

# Repair at most one older week per invocation, newest first. Resume based on committed days,
# not a separate cursor. Once the last 120 days are fresh, this only reads the reporting DB.
age=$(report_psql -At -c "
  WITH snapshot AS (SELECT (now() AT TIME ZONE 'Europe/Moscow')::date AS today)
  SELECT min(age) FROM snapshot, generate_series(2,$oldest) AS ages(age)
   WHERE (SELECT count(*) FROM mobile.daily d
           WHERE d.world='$WORLD' AND d.day=today-age
             AND d.captured >= (today::timestamp AT TIME ZONE 'Europe/Moscow')) < 4")
case "$age" in '') exit 0 ;; *[!0-9]*) exit 1 ;; esac
end_age=$((age + 6))
if [ "$end_age" -gt "$oldest" ]; then end_age=$oldest; fi
collect_period "$end_age" "$age"
