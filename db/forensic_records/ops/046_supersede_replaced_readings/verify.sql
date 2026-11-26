-- Read-only verification of migration 046. Any exception means the migration is incomplete or was altered.
BEGIN TRANSACTION READ ONLY;

DO $$
DECLARE
  t text;
  f text;
  problem text;
BEGIN
  FOREACH t IN ARRAY ARRAY['run_artifacts', 'artifact_supersessions']
  LOOP
    IF to_regclass('forensic.' || t) IS NULL THEN
      RAISE EXCEPTION 'forensic.% is missing', t;
    END IF;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = ('forensic.' || t)::regclass) THEN
      RAISE EXCEPTION 'row-level security is not enabled on forensic.%', t;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = ('forensic.' || t)::regclass) THEN
      RAISE EXCEPTION 'forensic.% has no tenant policy', t;
    END IF;
    IF obj_description(('forensic.' || t)::regclass, 'pg_class') IS NULL THEN
      RAISE EXCEPTION 'forensic.% has no description', t;
    END IF;
    SELECT string_agg(r.rolname || ':' || p.priv, ', ') INTO problem
    FROM pg_roles r CROSS JOIN (VALUES ('SELECT'), ('INSERT'), ('UPDATE'), ('DELETE')) AS p(priv)
    WHERE r.rolname IN ('forensic_runtime', 'forensic_analyst_ro') AND has_table_privilege(r.oid, ('forensic.' || t)::regclass, p.priv);
    IF problem IS NOT NULL THEN
      RAISE EXCEPTION 'forensic.% must be internal bookkeeping but is open to: %', t, problem;
    END IF;
  END LOOP;

  FOREACH f IN ARRAY ARRAY['forensic.supersedable_artifact_types()', 'forensic.record_run_artifact()', 'forensic.supersede_replaced_artifacts(uuid)', 'forensic.restore_superseded_artifacts(uuid)', 'forensic.on_run_succeeded()']
  LOOP
    IF to_regprocedure(f) IS NULL THEN
      RAISE EXCEPTION 'function % is missing', f;
    END IF;
  END LOOP;
  FOREACH f IN ARRAY ARRAY['forensic.record_run_artifact()', 'forensic.supersede_replaced_artifacts(uuid)', 'forensic.restore_superseded_artifacts(uuid)', 'forensic.on_run_succeeded()']
  LOOP
    IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = to_regprocedure(f)) THEN
      RAISE EXCEPTION 'function % must be SECURITY DEFINER', f;
    END IF;
    IF (SELECT has_function_privilege('public', to_regprocedure(f), 'EXECUTE')) THEN
      RAISE EXCEPTION 'function % is executable by PUBLIC', f;
    END IF;
  END LOOP;
  -- the three kinds migration 046 sets must be there; a later migration may add kinds (044 adds forensics.image-metadata/v1)
  IF NOT (ARRAY['forensics.anpr-observation/v1', 'forensics.video-anpr-plate-group/v1', 'forensics.video-overview/v1']::text[] <@ forensic.supersedable_artifact_types()) THEN
    RAISE EXCEPTION 'the allow-list of reading kinds lacks one that migration 046 sets: %', forensic.supersedable_artifact_types();
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'forensic.derived_artifacts'::regclass AND tgname = 'derived_artifacts_record_run_artifact' AND tgenabled = 'O' AND (tgtype & 2) = 2 AND (tgtype & 4) = 4) THEN
    RAISE EXCEPTION 'the BEFORE INSERT trigger derived_artifacts_record_run_artifact is missing, disabled or not BEFORE INSERT';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'forensic.processing_runs'::regclass AND tgname = 'processing_runs_supersede_replaced' AND tgenabled = 'O' AND (tgtype & 2) = 0 AND (tgtype & 16) = 16) THEN
    RAISE EXCEPTION 'the AFTER UPDATE trigger processing_runs_supersede_replaced is missing, disabled or not AFTER UPDATE';
  END IF;
  RAISE NOTICE 'migration_046_verified';
END
$$;

ROLLBACK;
