-- Rollback for 046_supersede_replaced_readings.sql. It FIRST puts back every reading a run superseded (status 'completed' again, so no reading stays hidden), THEN removes the two triggers, the five functions and
-- the two bookkeeping tables. No evidence, no artifact and no record is deleted. Run as the table owner. Afterwards the reprocess behaviour is the old one again (earlier readings stay next to the new).
BEGIN;

DO $$
DECLARE
  run uuid;
  restored integer := 0;
  n integer;
BEGIN
  IF to_regclass('forensic.artifact_supersessions') IS NOT NULL AND to_regprocedure('forensic.restore_superseded_artifacts(uuid)') IS NOT NULL THEN
    FOR run IN SELECT DISTINCT superseded_by_run FROM forensic.artifact_supersessions WHERE restored_at IS NULL
    LOOP
      n := forensic.restore_superseded_artifacts(run);
      restored := restored + n;
    END LOOP;
    IF EXISTS (SELECT 1 FROM forensic.artifact_supersessions s JOIN forensic.derived_artifacts d ON d.artifact_id = s.artifact_id WHERE s.restored_at IS NULL AND d.processing_status = 'superseded') THEN
      RAISE EXCEPTION 'some superseded readings could not be restored; nothing was rolled back';
    END IF;
  END IF;
  RAISE NOTICE 'restored % superseded readings', restored;
END
$$;

DROP TRIGGER IF EXISTS processing_runs_supersede_replaced ON forensic.processing_runs;
DROP TRIGGER IF EXISTS derived_artifacts_record_run_artifact ON forensic.derived_artifacts;
DROP FUNCTION IF EXISTS forensic.on_run_succeeded();
DROP FUNCTION IF EXISTS forensic.supersede_replaced_artifacts(uuid);
DROP FUNCTION IF EXISTS forensic.restore_superseded_artifacts(uuid);
DROP FUNCTION IF EXISTS forensic.record_run_artifact();
DROP FUNCTION IF EXISTS forensic.supersedable_artifact_types();
DROP TABLE IF EXISTS forensic.artifact_supersessions;
DROP TABLE IF EXISTS forensic.run_artifacts;

DO $$
BEGIN
  RAISE NOTICE 'migration 046 rolled back: superseded readings restored, triggers, functions and the two tables removed';
END
$$;
COMMIT;
