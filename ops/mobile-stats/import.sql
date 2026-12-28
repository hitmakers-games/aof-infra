BEGIN;
CREATE TEMP TABLE incoming_csv (LIKE mobile.daily INCLUDING CONSTRAINTS) ON COMMIT DROP;
\copy incoming_csv FROM PSTDIN WITH (FORMAT csv)
SELECT mobile_api.aof_mobile_ingest_v1(jsonb_agg(to_jsonb(c)), :days, :stop, :oldest) FROM incoming_csv c;
COMMIT;
