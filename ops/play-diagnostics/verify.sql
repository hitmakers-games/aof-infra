DO $verify$
DECLARE
    proof text := '25bb0e58ab90e3b00a4ed3b4ac260d54a4020568787d552069a08466d9ec4f95';
    actual text;
    item record;
BEGIN
    ASSERT NOT has_table_privilege('play_gateway','mobile.play_diagnostics','SELECT');
    ASSERT NOT has_table_privilege('play_gateway','play_diag.event','INSERT');
    ASSERT NOT has_function_privilege('play_gateway','mobile_api.aof_play_import_v1(jsonb)','EXECUTE');
    SET LOCAL ROLE play_gateway;
    BEGIN
        PERFORM play_signal.aof_play_event_v1(repeat('a',64),'RESULT',1,0,77);
        RAISE EXCEPTION 'Unknown attempt accepted';
    EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL; END;
    BEGIN
        PERFORM play_signal.aof_play_event_v1(proof,'CREDITED',0,0,77);
        RAISE EXCEPTION 'Client can award purchases';
    EXCEPTION WHEN SQLSTATE 'PT400' THEN NULL; END;
    RESET ROLE;
    ASSERT (SELECT count(*) FROM play_diag.event)=0;
    ASSERT (SELECT count(*) FROM mobile.play_diagnostics WHERE outcome='UNKNOWN')=2;
    FOR item IN SELECT * FROM (VALUES
        ('START',0,0,'UNKNOWN'),('OPENED',0,0,'UNKNOWN'),('EMPTY',0,0,'UNKNOWN'),
        ('VALIDATION',5,0,'ERROR'),('PRODUCT',12,0,'ERROR'),('UNAVAILABLE',3,0,'ERROR'),
        ('LAUNCH',4,0,'ERROR'),('RESULT',1,0,'CANCELED'),('RESULT',1,1,'ERROR'),
        ('RESULT',6,1,'ERROR'),('PENDING',0,0,'PENDING'),('PURCHASED',0,0,'PURCHASED'),
        ('DELIVERY',503,0,'DELIVERY_ERROR'),('DELIVERY',0,0,'DELIVERY_ERROR'),('DELIVERY',204,0,'GRANTING'),
        ('DELIVERY',0,1,'DELIVERY_ERROR'),('DELIVERY',0,2,'DELIVERY_ERROR')
    ) v(step,code,detail,expected) LOOP
        DELETE FROM play_diag.event;
        SET LOCAL ROLE play_gateway;
        PERFORM play_signal.aof_play_event_v1(proof,item.step,item.code,item.detail,77);
        PERFORM play_signal.aof_play_event_v1(proof,item.step,item.code,item.detail,77);
        RESET ROLE;
        ASSERT (SELECT count(*) FROM play_diag.event)=1;
        SELECT outcome INTO actual FROM mobile.play_diagnostics WHERE player='7';
        ASSERT actual=item.expected, item.step||' -> '||actual;
    END LOOP;
    DELETE FROM play_diag.event;
    SET LOCAL ROLE play_gateway;
    PERFORM play_signal.aof_play_event_v1(proof,'DELIVERY',204,0,77);
    PERFORM play_signal.aof_play_event_v1(proof,'DELIVERY',503,0,77);
    PERFORM play_signal.aof_play_event_v1(proof,'RESULT',1,0,77);
    PERFORM play_signal.aof_play_event_v1(proof,'PENDING',0,0,77);
    PERFORM play_signal.aof_play_event_v1(proof,'OPENED',0,0,77);
    RESET ROLE;
    ASSERT (SELECT outcome='GRANTING' AND code=503 FROM mobile.play_diagnostics WHERE player='7');
    UPDATE play_diag.attempt SET state='GEMS_TAKEN' WHERE player=7;
    SET LOCAL ROLE mobile_reader;
    ASSERT (SELECT outcome='CREDITED' AND code=503 FROM mobile.play_diagnostics WHERE player='7');
    ASSERT (SELECT outcome='UNKNOWN' AND code IS NULL FROM mobile.play_diagnostics WHERE player='8');
    RESET ROLE;
    UPDATE play_diag.attempt SET state='REFUNDED' WHERE player=7;
    ASSERT (SELECT outcome='REFUNDED' FROM mobile.play_diagnostics WHERE player='7');
END $verify$;
