-- Migration 046: a reprocess REPLACES the earlier machine reading of the same kinds instead of adding to it (found on the owner's five Orion clips, 2026-11-26).
--
-- The problem. A machine reading of a video (a plate read, a group of plate reads, an overview observation) gets a content id from the file's SHA-256 and the reading's own position, and the worker stores it
-- with ON CONFLICT (artifact_id) DO NOTHING (ingestion/forensic_records/media_artifact_scope.py). A reprocess of the same version therefore keeps every reading it reproduces under the OLD run, adds the
-- readings that are new, and leaves every old reading it no longer finds as 'completed': plate groups, sightings and overview cuts are counted twice (traffic-control clip: the reader states 28 plate groups,
-- 53 rows are 'completed'; junction clip: its one stated group sits entirely under the old run, so "the rows of the latest run" would say none). The views, the routes and the engine all read 'completed' rows,
-- so the fix has to say which rows the latest reading REPLACED, and "from an older run" does not say that.
--
-- What is added (no existing table or row changes at apply time; data changes only when a later run succeeds):
--   * forensic.run_artifacts           (run, artifact): every reading of an allow-listed kind that a run stored OR re-produced. A BEFORE INSERT trigger on forensic.derived_artifacts records it, which also fires
--                                      for a row that ON CONFLICT then ignores, so the readings a replay reproduces are known exactly.
--   * forensic.artifact_supersessions  the audit of what a run replaced, with a restore mark.
--   * forensic.supersedable_artifact_types()   the allow-list: forensics.anpr-observation/v1, forensics.video-anpr-plate-group/v1, forensics.video-overview/v1. A later migration extends it.
--   * forensic.supersede_replaced_artifacts(run)   when a run has succeeded: for each allow-listed kind the run stored, the 'completed' readings of the SAME evidence version and kind that an EARLIER run stored
--                                      and this run did not reproduce become 'superseded' (a status the table already allows). Nothing is deleted and no original is touched; a kind the run did not produce at all is left alone.
--   * forensic.restore_superseded_artifacts(run)   puts them back (operator use, as the table owner).
--   * a trigger on forensic.processing_runs (status becomes 'succeeded') that calls the function; it can never block an ingest: a failure is a WARNING and the run still completes.
--
-- Not changed, stated on purpose: the typed plate rows the worker also writes into forensic.records (record_type 'anpr', derived_from_media) keep one row per reading and are not flagged; readers of those
-- rows still see the earlier readings. Runs that finished before this migration have no membership rows, so the data already stored is corrected the next time its video is reprocessed, not at apply time.
-- The worker needs no change. Additive and idempotent. Apply by hand on a retained database: ops/046_supersede_replaced_readings/preflight.sql first, verify.sql after; smoke.sql is for disposable databases
-- only; rollback.sql restores every superseded reading and removes the triggers, functions and the two tables. Needs migration 008 (processing_runs, derived_artifacts).
BEGIN;
SET LOCAL lock_timeout = '10s';

CREATE TABLE IF NOT EXISTS forensic.run_artifacts (
  tenant_id text NOT NULL,
  collection_id text NOT NULL,
  run_id uuid NOT NULL,
  evidence_id uuid NOT NULL,
  version_id uuid NOT NULL,
  artifact_id uuid NOT NULL,
  artifact_type text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (run_id, artifact_id)
);
CREATE INDEX IF NOT EXISTS run_artifacts_version_kind_idx ON forensic.run_artifacts (tenant_id, collection_id, evidence_id, version_id, artifact_type, run_id);

CREATE TABLE IF NOT EXISTS forensic.artifact_supersessions (
  tenant_id text NOT NULL,
  collection_id text NOT NULL,
  evidence_id uuid NOT NULL,
  version_id uuid NOT NULL,
  artifact_id uuid NOT NULL,
  artifact_type text NOT NULL,
  superseded_by_run uuid NOT NULL,
  superseded_at timestamptz NOT NULL DEFAULT now(),
  restored_at timestamptz,
  PRIMARY KEY (artifact_id, superseded_by_run)
);
CREATE INDEX IF NOT EXISTS artifact_supersessions_run_idx ON forensic.artifact_supersessions (superseded_by_run) WHERE restored_at IS NULL;

-- Internal bookkeeping: nobody but the table owner and the definer functions below touches these tables. Row-level security is on with a tenant policy so a later grant cannot widen the scope by accident.
ALTER TABLE forensic.run_artifacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE forensic.artifact_supersessions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_isolation_run_artifacts ON forensic.run_artifacts;
CREATE POLICY tenant_isolation_run_artifacts ON forensic.run_artifacts USING (tenant_id = current_setting('app.tenant_id', true)) WITH CHECK (tenant_id = current_setting('app.tenant_id', true));
DROP POLICY IF EXISTS tenant_isolation_artifact_supersessions ON forensic.artifact_supersessions;
CREATE POLICY tenant_isolation_artifact_supersessions ON forensic.artifact_supersessions USING (tenant_id = current_setting('app.tenant_id', true)) WITH CHECK (tenant_id = current_setting('app.tenant_id', true));
REVOKE ALL ON TABLE forensic.run_artifacts FROM PUBLIC;
REVOKE ALL ON TABLE forensic.artifact_supersessions FROM PUBLIC;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forensic_runtime') THEN
    EXECUTE 'REVOKE ALL ON TABLE forensic.run_artifacts FROM forensic_runtime';
    EXECUTE 'REVOKE ALL ON TABLE forensic.artifact_supersessions FROM forensic_runtime';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forensic_analyst_ro') THEN
    EXECUTE 'REVOKE ALL ON TABLE forensic.run_artifacts FROM forensic_analyst_ro';
    EXECUTE 'REVOKE ALL ON TABLE forensic.artifact_supersessions FROM forensic_analyst_ro';
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION forensic.supersedable_artifact_types() RETURNS text[]
LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['forensics.anpr-observation/v1', 'forensics.video-anpr-plate-group/v1', 'forensics.video-overview/v1']::text[]
$$;

-- Every reading of an allow-listed kind that a run stores or re-produces. BEFORE INSERT fires before ON CONFLICT is decided, so an identical reading that is ignored is still recorded for the run.
CREATE OR REPLACE FUNCTION forensic.record_run_artifact() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, forensic AS $$
BEGIN
  IF NEW.run_id IS NOT NULL AND NEW.processing_status = 'completed' THEN
    INSERT INTO forensic.run_artifacts (tenant_id, collection_id, run_id, evidence_id, version_id, artifact_id, artifact_type)
    VALUES (NEW.tenant_id, NEW.collection_id, NEW.run_id, NEW.evidence_id, NEW.version_id, NEW.artifact_id, NEW.artifact_type)
    ON CONFLICT (run_id, artifact_id) DO NOTHING;
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS derived_artifacts_record_run_artifact ON forensic.derived_artifacts;
CREATE TRIGGER derived_artifacts_record_run_artifact
  BEFORE INSERT ON forensic.derived_artifacts
  FOR EACH ROW WHEN (NEW.artifact_type = ANY (forensic.supersedable_artifact_types()))
  EXECUTE FUNCTION forensic.record_run_artifact();

-- The readings an earlier run stored that this run replaced. Returns how many were superseded.
CREATE OR REPLACE FUNCTION forensic.supersede_replaced_artifacts(p_run uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, forensic AS $$
DECLARE
  r forensic.processing_runs%ROWTYPE;
  n integer := 0;
BEGIN
  SELECT * INTO r FROM forensic.processing_runs WHERE run_id = p_run;
  IF NOT FOUND OR r.status <> 'succeeded' THEN
    RETURN 0;
  END IF;
  WITH produced AS (
    SELECT DISTINCT ra.artifact_type
    FROM forensic.run_artifacts ra
    WHERE ra.run_id = p_run AND ra.tenant_id = r.tenant_id AND ra.collection_id = r.collection_id
      AND ra.artifact_type = ANY (forensic.supersedable_artifact_types())
  ), flipped AS (
    UPDATE forensic.derived_artifacts d
    SET processing_status = 'superseded', updated_at = now()
    FROM produced p
    WHERE d.tenant_id = r.tenant_id AND d.collection_id = r.collection_id
      AND d.evidence_id = r.evidence_id AND d.version_id = r.version_id
      AND d.artifact_type = p.artifact_type
      AND d.processing_status = 'completed'
      AND d.run_id IN (SELECT pr.run_id FROM forensic.processing_runs pr
                       WHERE pr.tenant_id = r.tenant_id AND pr.collection_id = r.collection_id AND pr.evidence_id = r.evidence_id AND pr.version_id = r.version_id
                         AND pr.run_id <> p_run AND pr.requested_at < r.requested_at)
      AND NOT EXISTS (SELECT 1 FROM forensic.run_artifacts ra WHERE ra.run_id = p_run AND ra.artifact_id = d.artifact_id)
      -- a reading that a LATER, succeeded run reproduced is not this run's to replace (a run that completes out of order)
      AND NOT EXISTS (SELECT 1 FROM forensic.run_artifacts ra2 JOIN forensic.processing_runs pr2 ON pr2.run_id = ra2.run_id
                      WHERE ra2.artifact_id = d.artifact_id AND pr2.status = 'succeeded' AND pr2.requested_at > r.requested_at)
    RETURNING d.tenant_id, d.collection_id, d.evidence_id, d.version_id, d.artifact_id, d.artifact_type
  ), logged AS (
    INSERT INTO forensic.artifact_supersessions (tenant_id, collection_id, evidence_id, version_id, artifact_id, artifact_type, superseded_by_run)
    SELECT f.tenant_id, f.collection_id, f.evidence_id, f.version_id, f.artifact_id, f.artifact_type, p_run FROM flipped f
    ON CONFLICT (artifact_id, superseded_by_run) DO UPDATE SET restored_at = NULL, superseded_at = now()
    RETURNING 1
  )
  SELECT count(*) INTO n FROM logged;
  RETURN n;
END
$$;

-- Operator use (the table owner): put back what a run superseded, for example after a reprocess turned out worse than the reading it replaced.
CREATE OR REPLACE FUNCTION forensic.restore_superseded_artifacts(p_run uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, forensic AS $$
DECLARE
  n integer := 0;
BEGIN
  WITH back AS (
    UPDATE forensic.derived_artifacts d
    SET processing_status = 'completed', updated_at = now()
    FROM forensic.artifact_supersessions s
    WHERE s.superseded_by_run = p_run AND s.restored_at IS NULL
      AND d.artifact_id = s.artifact_id AND d.processing_status = 'superseded'
    RETURNING d.artifact_id
  ), marked AS (
    UPDATE forensic.artifact_supersessions s SET restored_at = now()
    WHERE s.superseded_by_run = p_run AND s.restored_at IS NULL AND s.artifact_id IN (SELECT artifact_id FROM back)
    RETURNING 1
  )
  SELECT count(*) INTO n FROM marked;
  RETURN n;
END
$$;
REVOKE ALL ON FUNCTION forensic.supersede_replaced_artifacts(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION forensic.restore_superseded_artifacts(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION forensic.record_run_artifact() FROM PUBLIC;

-- The call when a run succeeds. A failure here must never fail the ingest: it is reported as a WARNING and the run still completes (the earlier readings then simply stay 'completed').
CREATE OR REPLACE FUNCTION forensic.on_run_succeeded() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, forensic AS $$
BEGIN
  BEGIN
    PERFORM forensic.supersede_replaced_artifacts(NEW.run_id);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'supersede_replaced_artifacts(%) failed: % (%)', NEW.run_id, SQLERRM, SQLSTATE;
  END;
  RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION forensic.on_run_succeeded() FROM PUBLIC;

DROP TRIGGER IF EXISTS processing_runs_supersede_replaced ON forensic.processing_runs;
CREATE TRIGGER processing_runs_supersede_replaced
  AFTER UPDATE OF status ON forensic.processing_runs
  FOR EACH ROW WHEN (NEW.status = 'succeeded' AND OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION forensic.on_run_succeeded();

COMMENT ON TABLE forensic.run_artifacts IS 'Every machine reading of an allow-listed kind that a run stored or re-produced (migration 046); what a later run replaced is whatever an earlier run stored that is not here.';
COMMENT ON TABLE forensic.artifact_supersessions IS 'Readings a later run replaced (migration 046), with the run and a restore mark; the reading itself stays in forensic.derived_artifacts with status superseded.';
COMMENT ON FUNCTION forensic.supersedable_artifact_types() IS 'The reading kinds a reprocess replaces (migration 046).';

DO $$
BEGIN
  RAISE NOTICE 'migration 046 applied: from now on a succeeded run supersedes the earlier readings of the same version and kind that it did not reproduce; nothing existing was changed';
END
$$;
COMMIT;
