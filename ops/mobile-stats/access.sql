-- Run in the dedicated statistics DB as a role with CREATEROLE. Set each password out of band.
BEGIN;
DO $roles$
DECLARE principal text;
BEGIN
    FOREACH principal IN ARRAY ARRAY['mobile_ru','mobile_en','mobile_reader'] LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname=principal) THEN
            EXECUTE format('CREATE ROLE %I LOGIN',principal);
        END IF;
    END LOOP;
END $roles$;
GRANT USAGE ON SCHEMA mobile TO mobile_ru,mobile_en,mobile_reader;
GRANT SELECT ON mobile.report TO mobile_reader;
GRANT SELECT, INSERT, UPDATE ON mobile.daily, mobile.checkpoint TO mobile_ru,mobile_en;
GRANT DELETE ON mobile.checkpoint TO mobile_ru,mobile_en;
ALTER TABLE mobile.daily ENABLE ROW LEVEL SECURITY;
ALTER TABLE mobile.checkpoint ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS writer_world ON mobile.daily;
CREATE POLICY writer_world ON mobile.daily TO mobile_ru,mobile_en
    USING (current_user = 'mobile_' || lower(world)) WITH CHECK (current_user = 'mobile_' || lower(world));
DROP POLICY IF EXISTS writer_world ON mobile.checkpoint;
CREATE POLICY writer_world ON mobile.checkpoint TO mobile_ru,mobile_en
    USING (current_user = 'mobile_' || lower(world)) WITH CHECK (current_user = 'mobile_' || lower(world));
COMMIT;
