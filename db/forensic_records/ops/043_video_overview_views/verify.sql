-- Read-only verification of migration 043. Any exception means the migration is incomplete or was altered.
BEGIN TRANSACTION READ ONLY;

DO $$
DECLARE
  v text;
  problem text;
  expected jsonb := '{
    "v_video_overview": ["evidence_id","original_filename","readable","unreadable_reason","duration_seconds","width_pixels","height_pixels","frames_per_second","container","video_codec","has_audio","motion_interval_count","motion_covered_seconds","motion_covered_fraction","shot_cut_count","tier","needs_review","created_at"],
    "v_video_motion_intervals": ["evidence_id","original_filename","start_seconds","end_seconds","duration_seconds","method","tier","needs_review","created_at"],
    "v_video_shot_cuts": ["evidence_id","original_filename","at_seconds","score","method","tier","needs_review","created_at"],
    "v_video_plate_coverage": ["evidence_id","original_filename","video_seconds","frames_read","frames_per_second_read","reads_needed_for_a_plate","stopped_at_time_budget","execution_state","plate_groups_found","coverage_note","needs_review","created_at"]
  }';
BEGIN
  FOR v IN SELECT jsonb_object_keys(expected)
  LOOP
    IF to_regclass('analyst.' || v) IS NULL THEN
      RAISE EXCEPTION 'analyst.% is missing', v;
    END IF;
    SELECT string_agg(c.attname, ', ') INTO problem
    FROM jsonb_array_elements_text(expected -> v) WITH ORDINALITY AS e(name, n)
    FULL JOIN (SELECT a.attname, a.attnum::bigint - 0 AS n FROM pg_attribute a WHERE a.attrelid = ('analyst.' || v)::regclass AND a.attnum > 0 AND NOT a.attisdropped) c ON c.attname = e.name AND c.n = e.n
    WHERE c.attname IS NULL OR e.name IS NULL;
    IF problem IS NOT NULL THEN
      RAISE EXCEPTION 'analyst.% does not have exactly the expected columns in order (difference: %)', v, problem;
    END IF;
    IF obj_description(('analyst.' || v)::regclass, 'pg_class') IS NULL THEN
      RAISE EXCEPTION 'analyst.% has no description', v;
    END IF;
    SELECT string_agg(a.attname, ', ') INTO problem
    FROM pg_attribute a WHERE a.attrelid = ('analyst.' || v)::regclass AND a.attnum > 0 AND NOT a.attisdropped AND col_description(a.attrelid, a.attnum) IS NULL;
    IF problem IS NOT NULL THEN
      RAISE EXCEPTION 'analyst.% has columns without a description: %', v, problem;
    END IF;
    IF NOT has_table_privilege('forensic_analyst_ro', 'analyst.' || v, 'SELECT') THEN
      RAISE EXCEPTION 'forensic_analyst_ro cannot SELECT analyst.%', v;
    END IF;
    IF has_table_privilege('forensic_analyst_ro', 'analyst.' || v, 'INSERT') OR has_table_privilege('forensic_analyst_ro', 'analyst.' || v, 'UPDATE')
       OR has_table_privilege('forensic_analyst_ro', 'analyst.' || v, 'DELETE') THEN
      RAISE EXCEPTION 'forensic_analyst_ro has a write privilege on analyst.%', v;
    END IF;
    IF has_table_privilege('public', 'analyst.' || v, 'SELECT') THEN
      RAISE EXCEPTION 'PUBLIC can SELECT analyst.%', v;
    END IF;
  END LOOP;
  RAISE NOTICE 'migration_043_verified';
END
$$;

ROLLBACK;
