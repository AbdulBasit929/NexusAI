-- Rollback for 043_video_overview_views.sql: drops the four views. They hold no data (they only read forensic.derived_artifacts and forensic.evidence_items), so nothing is lost and no gate setting is needed.
-- Nothing else is touched.
BEGIN;
DROP VIEW IF EXISTS analyst.v_video_overview;
DROP VIEW IF EXISTS analyst.v_video_motion_intervals;
DROP VIEW IF EXISTS analyst.v_video_shot_cuts;
DROP VIEW IF EXISTS analyst.v_video_plate_coverage;
DO $$
BEGIN
  RAISE NOTICE 'migration 043 rolled back: the four views are gone';
END
$$;
COMMIT;
