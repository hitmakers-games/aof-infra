BEGIN;
SET LOCAL mobile.days = :'days';
SET LOCAL mobile.stop = :'stop';
CREATE TEMP TABLE incoming (LIKE mobile.daily INCLUDING CONSTRAINTS) ON COMMIT DROP;
\copy incoming FROM PSTDIN WITH (FORMAT csv)
DO $verify$
DECLARE
    today date := (now() AT TIME ZONE 'Europe/Moscow')::date;
    first_day date := today-current_setting('mobile.days')::integer;
    last_day date := today-current_setting('mobile.stop')::integer;
BEGIN
    IF last_day-first_day NOT BETWEEN 0 AND 6
        OR (SELECT count(*) FROM incoming) <> 4*(last_day-first_day+1)
        OR (SELECT count(DISTINCT world) FROM incoming) <> 1
        OR EXISTS (SELECT FROM incoming WHERE day NOT BETWEEN first_day AND last_day)
        OR EXISTS (SELECT FROM incoming GROUP BY world,day HAVING count(DISTINCT app)<>4) THEN
        RAISE EXCEPTION 'Missing or incomplete set of app aggregates';
    END IF;
END $verify$;
INSERT INTO mobile.daily AS d SELECT * FROM incoming
ON CONFLICT (world,day,app) DO UPDATE SET
    captured=excluded.captured, aligned=excluded.aligned, dau=excluded.dau, newcomers=excluded.newcomers,
    mau=excluded.mau, month_new=excluded.month_new, gross=excluded.gross, net=excluded.net,
    payers=excluded.payers, active_payers=excluded.active_payers, cohort=excluded.cohort,
    r1=excluded.r1, r2=excluded.r2, r7=excluded.r7, r30=excluded.r30, revenue30=excluded.revenue30
WHERE d.captured < excluded.captured;
INSERT INTO mobile.checkpoint
SELECT world,day,app,mobile.quarter_slot(captured),
       dau,newcomers,gross,payers
  FROM incoming WHERE day=(captured AT TIME ZONE 'Europe/Moscow')::date
ON CONFLICT DO NOTHING;
DELETE FROM mobile.checkpoint WHERE day < (now() AT TIME ZONE 'Europe/Moscow')::date-1;
COMMIT;
