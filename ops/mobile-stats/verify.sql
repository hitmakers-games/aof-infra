SET timezone='Europe/Moscow';
SET ROLE mobile_reader;
DO $checks$
DECLARE result mobile.report%ROWTYPE;
BEGIN
    IF mobile.quarter_slot('2026-01-01 00:14:59+03') <> 0 OR mobile.quarter_slot('2026-01-01 00:15:00+03') <> 1
        OR mobile.quarter_slot('2026-01-01 23:59:59+03') <> 95 THEN
        RAISE EXCEPTION 'Invalid quarter-hour boundaries';
    END IF;
    IF (SELECT count(*) FROM mobile.report) <> 46*12 THEN RAISE EXCEPTION 'Incomplete history'; END IF;
    SELECT * INTO STRICT result FROM mobile.report WHERE day=current_date AND world='ALL' AND app='ALL';
    IF (result.dau,result.newcomers,result.gross,result.payers,result.conversion,result.arpu,result.arppu,result.r1)
        IS DISTINCT FROM (3::bigint,2::bigint,700::numeric,2::bigint,66.67::numeric,233.33::numeric,350::numeric,NULL::numeric) THEN
        RAISE EXCEPTION 'Invalid combined report %',result;
    END IF;
    SELECT * INTO STRICT result FROM mobile.report WHERE day=current_date-45 AND world='ALL' AND app='ANDROID';
    IF (result.r1,result.r30,result.ltv30) IS DISTINCT FROM (66.67::numeric,33.33::numeric,33.33::numeric) THEN
        RAISE EXCEPTION 'Retention or lifetime error %',result;
    END IF;
    SELECT * INTO STRICT result FROM mobile.report WHERE day=current_date AND world='RU' AND app='ALL';
    IF result.stale THEN RAISE EXCEPTION 'Unexpected stale flag'; END IF;
    IF result.dau<>2 OR result.gross<>300 OR result.net<>255 OR result.payers<>1 THEN
        RAISE EXCEPTION 'Duplicated a player or counted other operators %',result;
    END IF;
    IF EXISTS (SELECT FROM mobile.report WHERE month_new>mau OR newcomers>dau OR conversion>100) THEN
        RAISE EXCEPTION 'Invalid audience counts';
    END IF;
    IF EXISTS (SELECT FROM mobile.report WHERE NOT aligned) THEN RAISE EXCEPTION 'Wrong cutover flag'; END IF;
    IF has_table_privilege('mobile_reader','mobile.daily','UPDATE') THEN RAISE EXCEPTION 'Reader can update'; END IF;
END $checks$;
RESET ROLE;
SET ROLE mobile_ru;
DO $checks$
BEGIN
    IF EXISTS (SELECT FROM mobile.daily WHERE world='EN') THEN RAISE EXCEPTION 'Wrong world'; END IF;
END $checks$;

RESET ROLE;

-- Check the yesterday comparison and the freshness threshold independently of the wall clock.
BEGIN;
UPDATE mobile.daily SET captured=now()-interval '16 minutes' WHERE day=current_date;
INSERT INTO mobile.checkpoint(world,day,app,slot,dau,newcomers,gross,payers)
    SELECT world,day-1,app,mobile.quarter_slot(captured),11,3,200,2 FROM mobile.daily
    WHERE day=current_date
ON CONFLICT (world,day,app,slot) DO UPDATE SET dau=excluded.dau;
DO $checks$
BEGIN
    IF EXISTS (SELECT FROM mobile.report WHERE day=current_date AND stale) THEN
        RAISE EXCEPTION 'One delayed run should not mark the report stale';
    END IF;
END $checks$;
-- Anchor at noon for the calendar-day predicate, including tests running just after midnight.
UPDATE mobile.daily SET captured=current_date+time '12:14:59' WHERE day=current_date;
UPDATE mobile.checkpoint SET slot=48 WHERE day=current_date-1;
DO $checks$
BEGIN
    IF (SELECT prev_dau FROM mobile.report WHERE day=current_date AND world='ALL' AND app='ALL') IS DISTINCT FROM 22::bigint THEN
        RAISE EXCEPTION 'Invalid comparison with previous day';
    END IF;
END $checks$;
UPDATE mobile.daily SET captured=now()-interval '33 minutes' WHERE day=current_date AND world='EN';
DO $checks$
BEGIN
    IF EXISTS (SELECT FROM mobile.report WHERE day=current_date AND world='ALL' AND NOT stale) THEN
        RAISE EXCEPTION 'Late EN sample hidden in the combined report';
    END IF;
END $checks$;
ROLLBACK;

-- Local fixture only. A writer may not submit another world's four rows, even with valid dates.
SET ROLE mobile_ru;
DO $check$
DECLARE wrong_world jsonb;
BEGIN
    SELECT jsonb_agg(to_jsonb(d) || jsonb_build_object('world','EN')) INTO wrong_world
        FROM mobile.daily d WHERE d.day=current_date;
    BEGIN
        PERFORM mobile_api.aof_mobile_ingest_v1(wrong_world,0,0,10);
        RAISE EXCEPTION 'The receiver accepted a different world';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    IF has_function_privilege('mobile_reader','mobile_api.aof_mobile_ingest_v1(jsonb,integer,integer,integer)','EXECUTE') THEN
        RAISE EXCEPTION 'Dashboard reader has writer permissions';
    END IF;
END $check$;
RESET ROLE;
