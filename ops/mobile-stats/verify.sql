SET timezone='Europe/Moscow';
SET ROLE mobile_reader;
DO $checks$
DECLARE result mobile.report%ROWTYPE;
BEGIN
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
