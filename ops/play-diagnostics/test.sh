#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# No host mounts, no real players or keys. Remove only containers started here.
src= db=
cleanup() {
  if [ -n "$src" ]; then docker stop -t 2 "$src" >/dev/null; fi
  if [ -n "$db" ]; then docker stop -t 2 "$db" >/dev/null; fi
}
trap cleanup EXIT
start_test_pg() {
  docker run --rm --network none -d -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=mobile_stats "postgres:$1-alpine"
}
src=$(start_test_pg 11)
db=$(start_test_pg 16)
for instance in "$src" "$db"; do
  for i in {1..40}; do
    if docker exec "$instance" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then break; fi
    sleep 1
  done
done
game() { docker exec -i "$src" psql -U postgres -XqAt -v ON_ERROR_STOP=1; }
stats() { docker exec -i "$db" psql -U postgres -d mobile_stats -XqAt -v ON_ERROR_STOP=1; }
game <<'SQL'
CREATE ROLE aof_mobile_report;
CREATE TABLE payment(id bigint PRIMARY KEY,player_id bigint,player_name text,offer_id text,payment_status text,operator text);
CREATE TABLE play_checkout(payment_id bigint UNIQUE,created_at timestamptz,profile_id text);
INSERT INTO payment VALUES (1,7,'New player','gems_9','STARTED','playmarket'),(2,8,'x@y','gems_9','STARTED','playmarket'),
                           (3,87019,'Test','gems_1','STARTED','playmarket'),(4,9,'Other','gems_9','STARTED','xsolla');
INSERT INTO play_checkout SELECT id,now(),CASE WHEN id=1 THEN '79857ab61d95_e2b71aa40aa4466cbf1478f984eb23bb'
                                              ELSE '79857ab61d95_'||md5(id::text) END FROM payment;
SQL
game < source.sql
test "$(game <<<"SET ROLE aof_mobile_report; SELECT count(*) FROM play_report.recent WHERE nickname IN ('New player','…')")" = 2
if game <<<"SET ROLE aof_mobile_report; SELECT profile_id FROM play_checkout" 2>/dev/null; then exit 1; fi
batch=$(game <<<"SET ROLE aof_mobile_report; SELECT jsonb_agg(r) FROM play_report.recent r")
stats <<'SQL'
CREATE ROLE mobile_en; CREATE ROLE mobile_ru; CREATE ROLE mobile_reader;
CREATE SCHEMA mobile; CREATE SCHEMA mobile_api;
CREATE VIEW mobile.report AS SELECT 1;
GRANT USAGE ON SCHEMA mobile_api TO mobile_en,mobile_ru;
GRANT USAGE ON SCHEMA mobile TO mobile_reader;
SQL
stats < schema.sql
stats < schema.sql
test "$(stats <<<"SET ROLE mobile_en; SELECT mobile_api.aof_play_import_v1('$batch')")" = 2
# An identical refresh and a changed status must each count both input rows.
test "$(stats <<<"SET ROLE mobile_en; SELECT mobile_api.aof_play_import_v1('$batch')")" = 2
test "$(stats <<<"SET ROLE mobile_en; SELECT mobile_api.aof_play_import_v1(replace('$batch','STARTED','GEMS_TAKEN')::jsonb)")" = 2
test "$(stats <<<"SELECT count(*) FROM mobile.play_diagnostics WHERE outcome='CREDITED'")" = 2
test "$(stats <<<"SET ROLE mobile_en; SELECT mobile_api.aof_play_import_v1('$batch')")" = 2
if stats <<<"SET ROLE mobile_ru; SELECT mobile_api.aof_play_import_v1('$batch')" 2>/dev/null; then exit 1; fi
stats < verify.sql
python3 -B test-dashboard.py | (echo "SET ROLE mobile_reader;"; cat) | stats >/dev/null
echo 'PostgreSQL 11 → PostgreSQL 16, restricted access, attempt outcomes and panel SQL OK'
