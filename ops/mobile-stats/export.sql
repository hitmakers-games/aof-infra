-- Before the EN release, no game schema changes are necessary. The second branch
-- below is empty for RU and for EN with aligned_from=infinity.
\if :{?legacy_days}
\set msk_table play_platform_day
\else
\set msk_table play_platform_msk
\endif
-- Local game database, read-only. Only aggregate values leave the host.
-- All date upper bounds are exclusive. Capture the old local-day series only before cutover.
COPY (
WITH params AS (
    SELECT :'world'::text AS world, :'since'::date AS aligned_from,
           :'zone'::text AS game_zone, now() AS captured,
           (now() AT TIME ZONE 'Europe/Moscow')::date AS today
), bounds AS (
    SELECT *, today - :days AS first_day, today - :stop AS last_day
      FROM params WHERE :stop >= 0 AND :days <= 120 AND :days - :stop BETWEEN 0 AND 6
), period AS (
    SELECT *, date_trunc('month',first_day)::date AS month_start,
           CASE WHEN first_day+30<=today THEN least(last_day+29,today-1) ELSE last_day END AS order_end
      FROM bounds
), facts AS (
    -- Only native app activity is needed for MAU. No browser history in this set.
    SELECT activity_day AS day, player_id, platform, event
      FROM play_platform_day, period
     WHERE confirmed AND event IN ('PLAY','START') AND platform IN ('ANDROID','IOS','RUSTORE')
       AND activity_day BETWEEN month_start AND last_day
       AND (world='RU' OR activity_day < aligned_from)
    UNION ALL
    SELECT activity_day, player_id, platform, event
      FROM :"msk_table", period
     WHERE world='EN' AND platform IN ('ANDROID','IOS','RUSTORE')
       AND activity_day BETWEEN greatest(aligned_from,month_start) AND last_day
), grid AS (
    SELECT d::date AS day, app
      FROM period CROSS JOIN LATERAL generate_series(month_start,last_day,interval '1 day') d
      CROSS JOIN (VALUES ('ALL'),('ANDROID'),('IOS'),('RUSTORE')) apps(app)
), people AS (
    -- Deduplicate at both grains before summing. The total is not the sum of stores.
    SELECT day, coalesce(platform,'ALL') AS app, player_id, bool_or(event='START') AS newcomer
      FROM facts, period WHERE day >= first_day
     GROUP BY GROUPING SETS ((day,platform,player_id),(day,player_id))
    HAVING bool_or(event='PLAY')
), activity AS (
    SELECT day, app, count(*) AS dau, count(*) FILTER (WHERE newcomer) AS newcomers
      FROM people GROUP BY day,app
), first_plays AS (
    -- Count each character once, on its first active date in a month, even across stores.
    SELECT coalesce(platform,'ALL') AS app, player_id,
           min(day) FILTER (WHERE event='PLAY') AS first_play,
           min(day) FILTER (WHERE event='START') AS created
      FROM facts
     GROUP BY date_trunc('month',day), player_id, GROUPING SETS ((platform),())
), first_counts AS (
    SELECT first_play AS day, app, count(*) AS players,
           count(*) FILTER (WHERE created<=first_play) AS starters
      FROM first_plays WHERE first_play IS NOT NULL GROUP BY first_play,app
), audience AS (
    SELECT day, app, coalesce(dau,0) AS dau, coalesce(newcomers,0) AS newcomers,
           sum(coalesce(players,0)) OVER m AS mau, sum(coalesce(starters,0)) OVER m AS month_new
      FROM grid LEFT JOIN activity USING(day,app) LEFT JOIN first_counts USING(day,app)
    WINDOW m AS (PARTITION BY app,date_trunc('month',day) ORDER BY day)
), orders AS (
    SELECT player_id, ((initiated_at AT TIME ZONE game_zone) AT TIME ZONE 'Europe/Moscow')::date AS day,
           CASE operator WHEN 'playmarket' THEN 'ANDROID' WHEN 'apple' THEN 'IOS' WHEN 'rustore' THEN 'RUSTORE' END AS app,
           sum_rub_total AS gross, sum_rub_our AS net
      FROM payment, period
     WHERE payment_status='GEMS_TAKEN' AND player_id NOT IN (87019) AND sum_rub_total > 0
       AND (first_day+30<=today OR operator IN ('playmarket','apple','rustore'))
       AND initiated_at >= ((first_day::timestamp AT TIME ZONE 'Europe/Moscow') AT TIME ZONE game_zone)
       AND initiated_at < (((order_end+1)::timestamp AT TIME ZONE 'Europe/Moscow') AT TIME ZONE game_zone)
), buyers AS (
    SELECT day, coalesce(app,'ALL') AS app, player_id, sum(gross) AS gross, sum(net) AS net
      FROM orders, period WHERE app IS NOT NULL AND day <= last_day
     GROUP BY GROUPING SETS ((day,app,player_id),(day,player_id))
), sales AS (
    SELECT day, app, sum(gross) AS gross, sum(net) AS net, count(*) AS payers,
           count(p.player_id) AS active_payers
      FROM buyers LEFT JOIN people p USING(day,app,player_id)
     GROUP BY day, app
), starts AS (
    SELECT day, platform AS app, player_id, today, world, aligned_from FROM facts, period
     WHERE day >= first_day AND event='START'
), retention AS (
    -- Check four exact (day, player) keys. A web and an app return count only once.
    SELECT s.day, coalesce(s.app,'ALL') AS app, count(*) FILTER (WHERE age=1) AS cohort,
           count(hit) FILTER (WHERE age=1) AS r1, count(hit) FILTER (WHERE age=2) AS r2,
           count(hit) FILTER (WHERE age=7) AS r7, count(hit) FILTER (WHERE age=30) AS r30
      FROM starts s CROSS JOIN (VALUES (1),(2),(7),(30)) ages(age)
      LEFT JOIN LATERAL (
          SELECT 1 AS hit FROM play_platform_day p
           WHERE s.day+age<s.today AND (s.world='RU' OR s.day+age<s.aligned_from)
             AND p.activity_day=s.day+age AND p.player_id=s.player_id AND p.confirmed AND p.event='PLAY'
          UNION ALL
          SELECT 1 FROM :"msk_table" p
           WHERE s.day+age<s.today AND s.world='EN' AND s.day+age>=s.aligned_from
             AND p.activity_day=s.day+age AND p.player_id=s.player_id AND p.event='PLAY'
          LIMIT 1
      ) v ON true
     GROUP BY GROUPING SETS ((s.day,s.app),(s.day))
), lifetime AS (
    -- First 30 days of a start cohort include all payment routes of its characters.
    SELECT s.day, coalesce(s.app,'ALL') AS app, sum(o.gross) AS revenue30
      FROM starts s JOIN orders o ON o.player_id=s.player_id AND o.day BETWEEN s.day AND s.day+29
     WHERE s.day+30 <= s.today
     GROUP BY GROUPING SETS ((s.day,s.app),(s.day))
)
SELECT world, day, app, captured, day >= aligned_from AS aligned,
       dau, newcomers, mau, month_new, coalesce(gross,0), coalesce(net,0), coalesce(payers,0),
       coalesce(active_payers,0), coalesce(cohort,0),
       CASE WHEN day+1 < today THEN coalesce(r1,0) END,
       CASE WHEN day+2 < today THEN coalesce(r2,0) END,
       CASE WHEN day+7 < today THEN coalesce(r7,0) END,
       CASE WHEN day+30 < today THEN coalesce(r30,0) END,
       CASE WHEN day+30 <= today THEN coalesce(revenue30,0) END
  FROM audience LEFT JOIN sales USING(day,app) LEFT JOIN retention USING(day,app) LEFT JOIN lifetime USING(day,app)
 CROSS JOIN period
 WHERE day BETWEEN first_day AND last_day
 ORDER BY day,app
) TO STDOUT WITH (FORMAT csv);
