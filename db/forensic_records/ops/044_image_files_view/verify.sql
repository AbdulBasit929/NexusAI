-- Read-only verification of migration 044. Any exception means the migration is incomplete or was altered.
BEGIN TRANSACTION READ ONLY;

DO $$
DECLARE
  problem text;
  required text[] := ARRAY['evidence_id', 'original_filename', 'readable', 'metadata_found', 'image_format', 'width_pixels', 'height_pixels', 'camera_make', 'camera_model', 'taken_local', 'taken_offset', 'taken_utc',
                           'gps_latitude', 'gps_longitude', 'software_exif', 'xmp_history_actions', 'iptc_keywords', 'color_profile', 'edited_after_capture', 'time_offset_missing', 'problem_count', 'tier', 'needs_review', 'created_at'];
BEGIN
  IF to_regclass('analyst.v_image_files') IS NULL THEN
    RAISE EXCEPTION 'analyst.v_image_files is missing';
  END IF;
  SELECT string_agg(r, ', ') INTO problem FROM unnest(required) r
  WHERE NOT EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = 'analyst.v_image_files'::regclass AND a.attname = r AND a.attnum > 0 AND NOT a.attisdropped);
  IF problem IS NOT NULL THEN
    RAISE EXCEPTION 'analyst.v_image_files lacks columns: %', problem;
  END IF;
  IF obj_description('analyst.v_image_files'::regclass, 'pg_class') IS NULL THEN
    RAISE EXCEPTION 'analyst.v_image_files has no description';
  END IF;
  SELECT string_agg(a.attname, ', ') INTO problem
  FROM pg_attribute a WHERE a.attrelid = 'analyst.v_image_files'::regclass AND a.attnum > 0 AND NOT a.attisdropped
    AND col_description('analyst.v_image_files'::regclass, a.attnum) IS NULL;
  IF problem IS NOT NULL THEN
    RAISE EXCEPTION 'columns of analyst.v_image_files without a description: %', problem;
  END IF;
  IF NOT has_table_privilege('forensic_analyst_ro', 'analyst.v_image_files', 'SELECT') THEN
    RAISE EXCEPTION 'the analyst role cannot read analyst.v_image_files';
  END IF;
  IF has_table_privilege('forensic_analyst_ro', 'analyst.v_image_files', 'INSERT') OR has_table_privilege('forensic_analyst_ro', 'analyst.v_image_files', 'UPDATE')
     OR has_table_privilege('forensic_analyst_ro', 'analyst.v_image_files', 'DELETE') THEN
    RAISE EXCEPTION 'the analyst role holds a write privilege on analyst.v_image_files';
  END IF;
  IF has_table_privilege('public', 'analyst.v_image_files', 'SELECT') THEN
    RAISE EXCEPTION 'analyst.v_image_files is readable by PUBLIC';
  END IF;
  IF to_regprocedure('forensic.supersedable_artifact_types()') IS NOT NULL AND NOT ('forensics.image-metadata/v1' = ANY (forensic.supersedable_artifact_types())) THEN
    RAISE EXCEPTION 'migration 046 is present but its allow-list of replaced reading kinds does not include forensics.image-metadata/v1';
  END IF;
  RAISE NOTICE 'migration_044_verified';
END
$$;

ROLLBACK;
