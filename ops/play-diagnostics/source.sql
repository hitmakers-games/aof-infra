-- Run once on the selected game world (PostgreSQL 11+). No access to raw checkout IDs.
BEGIN;
SET LOCAL lock_timeout='1500ms';
SET LOCAL statement_timeout='5s';
CREATE SCHEMA IF NOT EXISTS play_report;
REVOKE ALL ON SCHEMA play_report FROM PUBLIC;
CREATE OR REPLACE VIEW play_report.recent WITH (security_barrier=true) AS
SELECT CASE left(c.profile_id,12) WHEN '79857ab61d95' THEN 'EN' WHEN 'cf6d6a5df387' THEN 'RU' END AS world,
       encode(sha256(sha256(convert_to('aof-play-diagnostic-v1:'||c.profile_id,'UTF8'))),'hex') AS fingerprint,
       c.created_at AS placed, p.player_id AS player,
       CASE WHEN p.player_name ~ '[@<>[:cntrl:]]' THEN '…' ELSE left(coalesce(p.player_name,''),48) END AS nickname,
       left(p.offer_id,48) AS pack, p.payment_status AS state
FROM (
    -- Existing unique index on payment_id, even in worlds with no created_at index.
    SELECT profile_id, created_at, payment_id FROM public.play_checkout
    ORDER BY payment_id DESC LIMIT 5000
) c
-- Keep the bounded checkout list on the outer side even on PostgreSQL 11.
CROSS JOIN LATERAL (
    SELECT player_id, player_name, offer_id, payment_status, operator
    FROM public.payment WHERE id=c.payment_id LIMIT 1
) p
WHERE c.created_at >= now()-interval '7 days' AND p.operator='playmarket' AND p.player_id <> 87019
  AND c.profile_id ~ '^(79857ab61d95|cf6d6a5df387)_[a-f0-9]{32}$';
REVOKE ALL ON play_report.recent FROM PUBLIC;
GRANT USAGE ON SCHEMA play_report TO aof_mobile_report;
GRANT SELECT ON play_report.recent TO aof_mobile_report;
COMMIT;
