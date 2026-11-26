-- Correction of the audit lines of the first backfill apply (2026-11-26): for the pictures whose content id was already held by a copy of the same bytes in another case, the first apply wrote a run and an audit line
-- but no observation (ON CONFLICT ignored the insert). The second apply wrote the observation under a scoped id. This adds one audit line per such run naming the artifact that is actually stored. Nothing is changed or deleted.
BEGIN;
INSERT INTO forensic.records_audit_log (tenant_id, user_id, action, collection_id, file_id, batch_id, details)
SELECT r.tenant_id, 'operator:media-session', 'media.backfill.image_metadata.correction', r.collection_id, NULL, NULL,
       jsonb_build_object('run_id', r.run_id, 'evidence_id', r.evidence_id, 'version_id', r.version_id, 'stored_artifact_id', d.artifact_id,
                          'reason', 'the first apply of the backfill wrote this run and an audit line but no observation, because the content id was already held by a copy of the same bytes in another case; a second apply wrote the observation under a scoped id',
                          'approval', 'owner, chat 2026-11-26: "Yes, do both"')
FROM forensic.processing_runs r
JOIN forensic.derived_artifacts d ON d.run_id = r.run_id AND d.artifact_type = 'forensics.image-metadata/v1'
WHERE r.pipeline_id = 'image-metadata-backfill' AND d.artifact_id::text <> d.metadata ->> 'observation_id'
  AND NOT EXISTS (SELECT 1 FROM forensic.records_audit_log a WHERE a.action = 'media.backfill.image_metadata.correction' AND a.details ->> 'run_id' = r.run_id::text);
SELECT 'audit lines of the correction: ' || count(*) FROM forensic.records_audit_log WHERE action = 'media.backfill.image_metadata.correction';
COMMIT;
