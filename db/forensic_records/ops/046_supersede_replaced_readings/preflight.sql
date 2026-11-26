-- Read-only compatibility gate for migration 046 (a reprocess replaces the earlier machine reading). Any exception means: do not apply.
BEGIN TRANSACTION READ ONLY;

DO $$
DECLARE
  missing text;
  def text;
BEGIN
  IF to_regclass('forensic.processing_runs') IS NULL OR to_regclass('forensic.derived_artifacts') IS NULL OR to_regclass('forensic.evidence_items') IS NULL THEN
    RAISE EXCEPTION 'migration 008 must be applied before migration 046 (forensic.processing_runs, forensic.derived_artifacts or forensic.evidence_items is missing)';
  END IF;
  SELECT string_agg(c.name, ', ') INTO missing
  FROM (VALUES ('run_id'), ('tenant_id'), ('collection_id'), ('evidence_id'), ('version_id'), ('status'), ('requested_at')) AS c(name)
  WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns k WHERE k.table_schema = 'forensic' AND k.table_name = 'processing_runs' AND k.column_name = c.name);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'forensic.processing_runs lacks the columns the migration reads: %', missing;
  END IF;
  SELECT string_agg(c.name, ', ') INTO missing
  FROM (VALUES ('artifact_id'), ('tenant_id'), ('collection_id'), ('evidence_id'), ('version_id'), ('run_id'), ('artifact_type'), ('processing_status'), ('updated_at')) AS c(name)
  WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns k WHERE k.table_schema = 'forensic' AND k.table_name = 'derived_artifacts' AND k.column_name = c.name);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'forensic.derived_artifacts lacks the columns the migration uses: %', missing;
  END IF;
  SELECT pg_get_constraintdef(oid) INTO def FROM pg_constraint WHERE conrelid = 'forensic.derived_artifacts'::regclass AND conname = 'derived_artifacts_status_chk';
  IF def IS NULL OR def NOT LIKE '%superseded%' THEN
    RAISE EXCEPTION 'derived_artifacts_status_chk does not allow the status superseded; the migration needs it';
  END IF;
  SELECT pg_get_constraintdef(oid) INTO def FROM pg_constraint WHERE conrelid = 'forensic.processing_runs'::regclass AND conname = 'processing_runs_status_chk';
  IF def IS NOT NULL AND def NOT LIKE '%succeeded%' THEN
    RAISE EXCEPTION 'processing_runs does not use the status succeeded';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'forensic' AND c.relname IN ('run_artifacts', 'artifact_supersessions') AND c.relkind <> 'r') THEN
    RAISE EXCEPTION 'an object that is not a table already has one of the names 046 creates';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'forensic.derived_artifacts'::regclass AND NOT tgisinternal AND tgname <> 'derived_artifacts_record_run_artifact') THEN
    RAISE NOTICE 'forensic.derived_artifacts already has other triggers; 046 adds one BEFORE INSERT trigger for three reading kinds';
  END IF;
  RAISE NOTICE 'preflight passed: migration 046 can be applied (it adds two bookkeeping tables, five functions and two triggers and changes no existing row)';
END
$$;

ROLLBACK;
