#!/bin/sh
set -eu
cd "$(dirname "$0")"
name="mobile-legacy-$$"
trap 'docker stop "$name" >/dev/null' EXIT
docker run --rm -d --name "$name" --network none -v "$PWD:/opt/mobile:ro" \
    -e POSTGRES_PASSWORD=temporary postgres:11-alpine >/dev/null
for attempt in $(seq 1 30); do
    if docker exec "$name" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then break; fi
    sleep 1
done
docker exec "$name" psql -U postgres -Xq -v ON_ERROR_STOP=1 -f /opt/mobile/fixture.sql
docker exec "$name" psql -U postgres -Xq -v ON_ERROR_STOP=1 -c 'DROP TABLE play_platform_msk'
for run in 1 2; do
    docker exec "$name" psql -U postgres -Xq -v ON_ERROR_STOP=1 -f /opt/mobile/source-access.sql
done
for world in RU EN; do
    case "$world" in RU) zone=Europe/Moscow; since=1970-01-01 ;; EN) zone=GMT; since=infinity ;; esac
    rows=$(docker exec "$name" psql -U aof_mobile_report -d postgres -XqAt -v ON_ERROR_STOP=1 \
        -v legacy_days=1 -v world="$world" -v zone="$zone" -v since="$since" -v days=1 -v stop=0 -f /opt/mobile/export.sql)
    printf '%s\n' "$rows" | python3 -B -c '
from upload import payload
import sys
result = payload(sys.stdin,sys.argv[1],1,0,45)
assert len(result["batch"])==8
today=next(row for row in result["batch"][-4:] if row["app"]=="ALL")
assert today["dau"]=="2" and today["gross"]==("300" if sys.argv[1]=="RU" else "400")
assert today["aligned"]==("t" if sys.argv[1]=="RU" else "f")
assert all("player_id" not in row for row in result["batch"])
' "$world"
done
