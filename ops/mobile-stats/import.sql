BEGIN;
CREATE TEMP TABLE incoming (LIKE mobile.daily INCLUDING CONSTRAINTS) ON COMMIT DROP;
\copy incoming FROM PSTDIN WITH (FORMAT csv)
DO $verify$
BEGIN
    IF NOT EXISTS (SELECT FROM incoming WHERE day=(now() AT TIME ZONE 'Europe/Moscow')::date)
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
SELECT world,day,app,floor(extract(epoch FROM (captured AT TIME ZONE 'Europe/Moscow')::time)/300),
       dau,newcomers,gross,payers
  FROM incoming WHERE day=(captured AT TIME ZONE 'Europe/Moscow')::date
ON CONFLICT DO NOTHING;
DELETE FROM mobile.checkpoint WHERE day < (now() AT TIME ZONE 'Europe/Moscow')::date-1;
COMMIT;
