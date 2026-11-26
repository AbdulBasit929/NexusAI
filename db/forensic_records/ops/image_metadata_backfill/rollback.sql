-- Rollback of a metadata-only picture backfill for ONE case (tools/dev/live-window/17-backfill-image-metadata.sh). Run as the table owner:
--   psql -v ON_ERROR_STOP=1 -v tenant=default -v collection=orion-lahore-reference-20261030 -f rollback.sql
-- It does not delete anything. The observations written by runs of the pipeline 'image-metadata-backfill' in that case become 'superseded' (so no view or answer shows them) and each is listed in
-- forensic.artifact_supersessions against its own run, which is the mark that forensic.restore_superseded_artifacts(run_id) (migration 046) reads to bring it back. The runs stay as history; an audit line is added.
-- Needs migration 046. Then, to undo the rollback for a run: SELECT forensic.restore_superseded_artifacts('<run id>');
BEGIN;
WITH runs AS (
  SELECT run_id FROM forensic.processing_runs
  WHERE pipeline_id = 'image-metadata-backfill' AND tenant_id = :'tenant' AND collection_id = :'collection'
), flipped AS (
  UPDATE forensic.derived_artifacts d
  SET processing_status = 'superseded', updated_at = now()
  FROM runs
  WHERE d.run_id = runs.run_id AND d.tenant_id = :'tenant' AND d.collection_id = :'collection' AND d.processing_status = 'completed'
  RETURNING d.tenant_id, d.collection_id, d.evidence_id, d.version_id, d.artifact_id, d.artifact_type, d.run_id
), logged AS (
  INSERT INTO forensic.artifact_supersessions (tenant_id, collection_id, evidence_id, version_id, artifact_id, artifact_type, superseded_by_run)
  SELECT f.tenant_id, f.collection_id, f.evidence_id, f.version_id, f.artifact_id, f.artifact_type, f.run_id FROM flipped f
  ON CONFLICT (artifact_id, superseded_by_run) DO UPDATE SET restored_at = NULL, superseded_at = now()
  RETURNING 1
)
INSERT INTO forensic.records_audit_log (tenant_id, user_id, action, collection_id, file_id, batch_id, details)
SELECT :'tenant', 'operator:media-session', 'media.backfill.image_metadata.rollback', :'collection', NULL, NULL, jsonb_build_object('withdrawn_observations', (SELECT count(*) FROM logged));
SELECT 'withdrawn observations: ' || count(*) FROM forensic.artifact_supersessions s
WHERE s.tenant_id = :'tenant' AND s.collection_id = :'collection' AND s.restored_at IS NULL AND s.superseded_by_run IN (SELECT run_id FROM forensic.processing_runs WHERE pipeline_id = 'image-metadata-backfill');
COMMIT;
