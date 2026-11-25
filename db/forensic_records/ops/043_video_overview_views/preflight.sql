-- Read-only compatibility gate for migration 043 (analyst views over the video overview). Any exception means: do not apply.
BEGIN TRANSACTION READ ONLY;

DO $$
DECLARE
  missing text;
BEGIN
  IF to_regclass('forensic.evidence_items') IS NULL OR to_regclass('forensic.derived_artifacts') IS NULL THEN
    RAISE EXCEPTION 'migration 008 must be applied before migration 043 (forensic.evidence_items or forensic.derived_artifacts is missing)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'analyst') THEN
    RAISE EXCEPTION 'migration 017 (the analyst schema) must be applied before migration 043';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forensic_analyst_ro') THEN
    RAISE EXCEPTION 'the role forensic_analyst_ro does not exist (migration 017)';
  END IF;
  SELECT string_agg(c.name, ', ') INTO missing
  FROM (VALUES ('evidence_id'), ('tenant_id'), ('collection_id'), ('modality'), ('original_filename'), ('metadata'), ('created_at')) AS c(name)
  WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns k WHERE k.table_schema = 'forensic' AND k.table_name = 'evidence_items' AND k.column_name = c.name);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'forensic.evidence_items lacks the columns the views read: %', missing;
  END IF;
  SELECT string_agg(c.name, ', ') INTO missing
  FROM (VALUES ('artifact_id'), ('evidence_id'), ('tenant_id'), ('collection_id'), ('artifact_type'), ('metadata'), ('citation_locator'), ('processing_status'), ('created_at')) AS c(name)
  WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns k WHERE k.table_schema = 'forensic' AND k.table_name = 'derived_artifacts' AND k.column_name = c.name);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'forensic.derived_artifacts lacks the columns the views read: %', missing;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'analyst' AND c.relname IN ('v_video_overview', 'v_video_motion_intervals', 'v_video_shot_cuts', 'v_video_plate_coverage')
             AND c.relkind <> 'v') THEN
    RAISE EXCEPTION 'an object that is not a view already has one of the names 043 creates';
  END IF;
  RAISE NOTICE 'preflight passed: migration 043 can be applied (it only creates or replaces four views)';
END
$$;

ROLLBACK;
