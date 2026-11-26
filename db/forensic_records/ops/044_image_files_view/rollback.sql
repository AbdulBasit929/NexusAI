-- Rollback for 044_image_files_view.sql: drops the view (it holds no data) and, when migration 046 is present, puts its allow-list of replaced reading kinds back as 046 set it (three kinds, without
-- forensics.image-metadata/v1). Nothing else is touched; no reading is deleted or changed.
BEGIN;
DROP VIEW IF EXISTS analyst.v_image_files;
DO $$
BEGIN
  IF to_regprocedure('forensic.supersedable_artifact_types()') IS NOT NULL THEN
    EXECUTE $f$
      CREATE OR REPLACE FUNCTION forensic.supersedable_artifact_types() RETURNS text[]
      LANGUAGE sql IMMUTABLE AS $q$
        SELECT ARRAY['forensics.anpr-observation/v1', 'forensics.video-anpr-plate-group/v1', 'forensics.video-overview/v1']::text[]
      $q$
    $f$;
  END IF;
  RAISE NOTICE 'migration 044 rolled back: the view is gone and the allow-list is as migration 046 set it';
END
$$;
COMMIT;
