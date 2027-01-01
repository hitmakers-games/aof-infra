-- Apply once to a dedicated reporting database as its owner.
BEGIN;
CREATE SCHEMA IF NOT EXISTS mobile;
REVOKE ALL ON SCHEMA mobile FROM PUBLIC;

CREATE TABLE IF NOT EXISTS mobile.daily (
    world text NOT NULL CHECK (world IN ('RU','EN')), day date NOT NULL,
    app text NOT NULL CHECK (app IN ('ALL','ANDROID','IOS','RUSTORE')),
    captured timestamptz NOT NULL, aligned boolean NOT NULL,
    dau integer NOT NULL, newcomers integer NOT NULL, mau integer NOT NULL, month_new integer NOT NULL,
    gross numeric(18,2) NOT NULL, net numeric(18,2) NOT NULL, payers integer NOT NULL, active_payers integer NOT NULL,
    cohort integer NOT NULL, r1 integer, r2 integer, r7 integer, r30 integer, revenue30 numeric(18,2),
    PRIMARY KEY (world,day,app)
);
CREATE TABLE IF NOT EXISTS mobile.checkpoint (
    world text NOT NULL, day date NOT NULL, app text NOT NULL, slot integer NOT NULL,
    dau integer NOT NULL, newcomers integer NOT NULL, gross numeric(18,2) NOT NULL, payers integer NOT NULL,
    PRIMARY KEY(world,day,app,slot)
);

-- Use the same Moscow quarter-hour for capturing today's data and finding yesterday's sample.
CREATE OR REPLACE FUNCTION mobile.quarter_slot(ts timestamptz) RETURNS integer
LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT floor(extract(epoch FROM (ts AT TIME ZONE 'Europe/Moscow')::time) / 900)::integer
$$;

-- Ratios must be derived after pooling the two worlds. Omit combined rows when a world is absent.
CREATE OR REPLACE VIEW mobile.report AS
WITH rollup AS (
    SELECT coalesce(d.world,'ALL') AS world, d.day, d.app, min(d.captured) AS captured,
           bool_and(d.aligned) AS aligned, sum(d.dau) AS dau, sum(d.newcomers) AS newcomers,
           sum(d.mau) AS mau, sum(d.month_new) AS month_new, sum(d.gross) AS gross, sum(d.net) AS net,
           sum(d.payers) AS payers, sum(d.active_payers) AS active_payers, sum(d.cohort) AS cohort,
           CASE WHEN count(d.r1)=count(*) THEN sum(d.r1) END AS r1,
           CASE WHEN count(d.r2)=count(*) THEN sum(d.r2) END AS r2,
           CASE WHEN count(d.r7)=count(*) THEN sum(d.r7) END AS r7,
           CASE WHEN count(d.r30)=count(*) THEN sum(d.r30) END AS r30,
           CASE WHEN count(d.revenue30)=count(*) THEN sum(d.revenue30) END AS revenue30,
           CASE WHEN count(c.dau)=count(*) THEN sum(c.dau) END AS prev_dau,
           CASE WHEN count(c.newcomers)=count(*) THEN sum(c.newcomers) END AS prev_newcomers,
           CASE WHEN count(c.gross)=count(*) THEN sum(c.gross) END AS prev_gross,
           CASE WHEN count(c.payers)=count(*) THEN sum(c.payers) END AS prev_payers
      FROM mobile.daily d
      LEFT JOIN mobile.checkpoint c ON c.world=d.world AND c.app=d.app AND c.day=d.day-1
           AND c.slot=mobile.quarter_slot(d.captured)
           AND d.day=(d.captured AT TIME ZONE 'Europe/Moscow')::date
     GROUP BY GROUPING SETS ((d.day,d.app,d.world),(d.day,d.app))
    HAVING grouping(d.world)=0 OR count(*)=2
)
SELECT world, day, app, captured, aligned, dau, newcomers, mau, month_new, gross, net, payers,
       round(gross/nullif(dau,0),2) AS arpu, round(gross/nullif(payers,0),2) AS arppu,
       round(100.0*active_payers/nullif(dau,0),2) AS conversion,
       round(100.0*r1/nullif(cohort,0),2) AS r1, round(100.0*r2/nullif(cohort,0),2) AS r2,
       round(100.0*r7/nullif(cohort,0),2) AS r7, round(100.0*r30/nullif(cohort,0),2) AS r30,
       round(revenue30/nullif(cohort,0),2) AS ltv30, prev_dau, prev_newcomers, prev_gross, prev_payers,
       captured < now() - interval '32 minutes' AS stale
  FROM rollup;
COMMIT;
