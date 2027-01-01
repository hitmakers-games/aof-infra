#!/bin/sh
# Use a fresh, disposable local PostgreSQL container with no service credentials.
set -eu
cd "$(dirname "$0")"
name="mobile-stats-test-$$"
trap 'docker stop "$name" >/dev/null' EXIT
docker run -d --rm --name "$name" --network none -v "$PWD:/opt/mobile:ro" \
    -e POSTGRES_PASSWORD=temporary postgres:13-alpine >/dev/null
for attempt in $(seq 1 30); do
    if docker exec "$name" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then break; fi
    sleep 1
done
docker exec "$name" psql -U postgres -v ON_ERROR_STOP=1 -f /opt/mobile/schema.sql \
    -f /opt/mobile/access.sql -f /opt/mobile/ingest.sql -f /opt/mobile/fixture.sql
for world in RU EN; do
    role=$(printf %s "$world" | tr A-Z a-z)
    printf '[game]\nuser=postgres\ndbname=postgres\n[reporting]\nuser=mobile_%s\ndbname=postgres\n' "$role" |
        docker exec -i "$name" sh -c 'cat >/tmp/services'
    docker exec -e WORLD="$world" -e MSK_SINCE=2020-01-01 -e PGSERVICEFILE=/tmp/services "$name" sh -ec '
        # This fixture contains 45 historical days. Only days 0..8 are available on the first run.
        sh /opt/mobile/collect.sh
        count=$(psql service=reporting -XAtq -c "SELECT count(*) FROM mobile.daily")
        test "$count" = 36
        for n in 2 3 4 5 6 7 8; do sh /opt/mobile/collect.sh; done'
done
docker exec "$name" psql -U postgres -v ON_ERROR_STOP=1 -f /opt/mobile/verify.sql

sql=$(python3 verify-dashboard.py)
printf '%s\n' "$sql" | docker exec -i "$name" psql -U mobile_reader -d postgres -v ON_ERROR_STOP=1 -q > /dev/null
