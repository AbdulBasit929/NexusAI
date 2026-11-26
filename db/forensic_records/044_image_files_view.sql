-- Migration 044: the analyst view over what a picture file states about itself (programme step MF-2a, docs/data/image-metadata-preregistration-20261126.md and image-metadata-results-20261126.md).
--
-- Why. With FORENSIC_IMAGE_METADATA on, the worker stores for every picture one observation (contract forensics.image-metadata/v1, in forensic.derived_artifacts like every machine reading) holding what the file
-- states: camera and lens, the capture time as written (with its stated offset), the position, software, edit history, colour profile and the IPTC and XMP text. A question such as "photos taken with this camera",
-- "pictures from before 2020" or "pictures that state a place" cannot be answered from that JSON without getting the paths wrong; a view with named, described columns lets it be
-- `SELECT original_filename FROM analyst.v_image_files WHERE camera_model = 'iPhone 13 Pro'`. Until now the analyst schema had views for audio and video but none for pictures.
-- Nothing is interpreted here: every value is what the FILE says. Metadata is easily edited and is stripped by most platforms, so an empty column proves nothing and a filled one proves only that the file says so
-- (the column descriptions say this too, because the Ask engine words its answers from them). A capture time without a stated offset is a local time (taken_local) and never has a UTC instant (taken_utc is null);
-- a place is the position the file states (gps_latitude, gps_longitude), not where the picture was taken.
--
-- What is added: one view, analyst.v_image_files (one row per picture that went through the metadata read: the latest completed observation of the evidence item), readable by the analyst role, scoped by tenant
-- and collection from the transaction settings like every analyst view. Nothing existing changes and no table is touched. Additionally, when migration 046 is present, the kind of this observation is added to the
-- list of reading kinds that a reprocess replaces (forensic.supersedable_artifact_types()), so that a picture read again by a newer reader shows ONE row, not two; without 046 the view still shows one row
-- (the latest) because it takes the newest observation per picture.
-- Apply by hand on a retained database: ops/044_image_files_view/preflight.sql first, verify.sql after; smoke.sql is for disposable databases only; rollback.sql drops the view and puts the allow-list back as
-- migration 046 set it. The Ask engine learns the view only when its catalogue is regenerated; this migration does not change it. Needs migration 017 (the analyst schema and role).
BEGIN;

CREATE OR REPLACE VIEW analyst.v_image_files AS
SELECT
  x.evidence_id,
  x.original_filename,
  (x.o ->> 'readable')::boolean AS readable,
  (x.o ->> 'metadata_found')::boolean AS metadata_found,
  x.o #>> '{file,format}' AS image_format,
  (x.o #>> '{file,width}')::integer AS width_pixels,
  (x.o #>> '{file,height}')::integer AS height_pixels,
  (x.o #>> '{file,frames}')::integer AS frames,
  x.o #>> '{metadata,camera,make}' AS camera_make,
  x.o #>> '{metadata,camera,model}' AS camera_model,
  x.o #>> '{metadata,camera,lens_make}' AS lens_make,
  x.o #>> '{metadata,camera,lens_model}' AS lens_model,
  x.o #>> '{metadata,camera,body_serial}' AS body_serial_number,
  x.o #>> '{metadata,camera,lens_serial}' AS lens_serial_number,
  (x.o #>> '{metadata,orientation}')::integer AS orientation,
  (x.o #>> '{metadata,time,original,local}')::timestamp AS taken_local,
  x.o #>> '{metadata,time,original,offset}' AS taken_offset,
  (x.o #>> '{metadata,time,original,utc}')::timestamptz AS taken_utc,
  (x.o #>> '{metadata,time,digitized,local}')::timestamp AS digitized_local,
  (x.o #>> '{metadata,time,modified,local}')::timestamp AS modified_local,
  (x.o #>> '{metadata,gps,latitude}')::double precision AS gps_latitude,
  (x.o #>> '{metadata,gps,longitude}')::double precision AS gps_longitude,
  (x.o #>> '{metadata,gps,altitude_m}')::double precision AS gps_altitude_m,
  (x.o #>> '{metadata,gps,horizontal_error_m}')::double precision AS gps_error_m,
  x.o #>> '{metadata,gps,datum}' AS gps_datum,
  (x.o #>> '{metadata,gps,timestamp_utc}')::timestamptz AS gps_time_utc,
  (x.o #>> '{metadata,gps,direction_deg}')::double precision AS gps_direction_degrees,
  (x.o #>> '{metadata,exposure,iso}')::integer AS iso,
  (x.o #>> '{metadata,exposure,exposure_time_s}')::double precision AS exposure_time_seconds,
  (x.o #>> '{metadata,exposure,f_number}')::double precision AS f_number,
  (x.o #>> '{metadata,exposure,focal_length_mm}')::double precision AS focal_length_mm,
  (x.o #>> '{metadata,exposure,flash}')::integer AS flash,
  x.o #>> '{metadata,software,exif}' AS software_exif,
  x.o #>> '{metadata,software,xmp_creator_tool}' AS software_xmp,
  x.o #>> '{metadata,software,png}' AS software_png,
  x.o #>> '{metadata,exif,artist}' AS artist,
  x.o #>> '{metadata,exif,copyright}' AS copyright,
  x.o #>> '{metadata,xmp,create_date}' AS xmp_create_date,
  x.o #>> '{metadata,xmp,modify_date}' AS xmp_modify_date,
  CASE WHEN jsonb_typeof(x.o #> '{metadata,xmp,creators}') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(x.o #> '{metadata,xmp,creators}')) END AS xmp_creators,
  x.o #>> '{metadata,xmp,title}' AS xmp_title,
  CASE WHEN jsonb_typeof(x.o #> '{metadata,xmp,history_actions}') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(x.o #> '{metadata,xmp,history_actions}')) END AS xmp_history_actions,
  CASE WHEN jsonb_typeof(x.o #> '{metadata,xmp,history_software}') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(x.o #> '{metadata,xmp,history_software}')) END AS xmp_history_software,
  x.o #>> '{metadata,iptc,caption}' AS iptc_caption,
  CASE WHEN jsonb_typeof(x.o #> '{metadata,iptc,keywords}') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(x.o #> '{metadata,iptc,keywords}')) END AS iptc_keywords,
  x.o #>> '{metadata,iptc,credit}' AS iptc_credit,
  x.o #>> '{metadata,iptc,city}' AS iptc_city,
  x.o #>> '{metadata,iptc,country}' AS iptc_country,
  x.o #>> '{metadata,icc,description}' AS color_profile,
  (x.o #>> '{metadata,thumbnail,width}')::integer AS thumbnail_width_pixels,
  (x.o #>> '{metadata,thumbnail,height}')::integer AS thumbnail_height_pixels,
  (x.o #>> '{indicators,software_stated}')::boolean AS software_stated,
  (x.o #>> '{indicators,edited_after_capture}')::boolean AS edited_after_capture,
  (x.o #>> '{indicators,xmp_history_present}')::boolean AS xmp_history_present,
  (x.o #>> '{indicators,gps_without_camera}')::boolean AS gps_without_camera,
  (x.o #>> '{indicators,time_offset_missing}')::boolean AS time_offset_missing,
  (x.o #>> '{indicators,generator_text_present}')::boolean AS generator_text_present,
  CASE WHEN jsonb_typeof(x.o -> 'problems') = 'array' THEN jsonb_array_length(x.o -> 'problems') ELSE 0 END AS problem_count,
  x.o -> 'reading_contract' ->> 'tier' AS tier,
  x.o -> 'reading_contract' ->> 'version' AS reader_version,
  true AS needs_review,
  x.created_at
FROM (
  SELECT DISTINCT ON (d.tenant_id, d.collection_id, d.evidence_id)
         d.evidence_id, e.original_filename, d.metadata -> 'observation' AS o, d.created_at
  FROM forensic.derived_artifacts d
  JOIN forensic.evidence_items e
    ON e.tenant_id = d.tenant_id AND e.collection_id = d.collection_id AND e.evidence_id = d.evidence_id
  WHERE d.artifact_type = 'forensics.image-metadata/v1'
    AND e.modality = 'image'
    AND d.processing_status = 'completed'
    AND d.tenant_id = current_setting('app.tenant_id', true)
    AND d.collection_id = current_setting('app.collection_id', true)
  ORDER BY d.tenant_id, d.collection_id, d.evidence_id, d.created_at DESC, d.artifact_id
) x;

COMMENT ON VIEW analyst.v_image_files IS
  'One row per picture whose file was read for what it states about itself (camera, lens, capture time, position, software, edit history, colour profile, IPTC and XMP text). Everything is what the FILE says: metadata is easily edited and stripped by most platforms, so an empty column proves nothing and a filled one proves only that the file states it. Use it for: photos from a given camera or phone, photos from a time window, photos that state a place, photos that carry editing software. Times: taken_local is the time as written, without a zone; taken_utc exists only when the file also states an offset.';

DO $$
DECLARE
  d record;
BEGIN
  FOR d IN SELECT * FROM (VALUES
      ('evidence_id', 'Identifier of the picture evidence item.'),
      ('original_filename', 'File name of the picture as it was added.'),
      ('readable', 'True when the file is a picture the reader recognises (JPEG, PNG, TIFF or WebP).'),
      ('metadata_found', 'True when the file carries any metadata block (EXIF, XMP, IPTC, a colour profile or PNG text). False for a stripped file: that proves nothing about the picture.'),
      ('image_format', 'File format: JPEG, PNG, TIFF or WEBP.'),
      ('width_pixels', 'Picture width in pixels, from the file structure.'),
      ('height_pixels', 'Picture height in pixels, from the file structure.'),
      ('frames', 'Number of images in the file (1 for an ordinary picture).'),
      ('camera_make', 'Camera maker as the file states it (EXIF Make).'),
      ('camera_model', 'Camera or phone model as the file states it (EXIF Model).'),
      ('lens_make', 'Lens maker as the file states it.'),
      ('lens_model', 'Lens model as the file states it.'),
      ('body_serial_number', 'Camera body serial number as the file states it.'),
      ('lens_serial_number', 'Lens serial number as the file states it.'),
      ('orientation', 'EXIF orientation 1 to 8 (1 is upright); how the picture is meant to be rotated or mirrored for display.'),
      ('taken_local', 'Capture time as the file states it (EXIF DateTimeOriginal), a LOCAL time without a time zone. The file states it; it is not proof of when the picture was taken.'),
      ('taken_offset', 'The UTC offset the file states for the capture time, such as +05:00; empty when the file does not state one.'),
      ('taken_utc', 'The capture time in UTC, derived ONLY when the file states an offset; null otherwise (a local time is never converted by guessing).'),
      ('digitized_local', 'Time the picture was digitised as the file states it, local, without a zone.'),
      ('modified_local', 'Time of the last modification as the file states it (EXIF DateTime), local, without a zone.'),
      ('gps_latitude', 'Latitude in degrees (north positive) as the file states it. The position the file states, not necessarily where the picture was taken.'),
      ('gps_longitude', 'Longitude in degrees (east positive) as the file states it.'),
      ('gps_altitude_m', 'Altitude in metres as the file states it (negative below sea level).'),
      ('gps_error_m', 'Horizontal positioning error in metres, when the file states one.'),
      ('gps_datum', 'The geodetic datum the file states for the position, for example WGS-84.'),
      ('gps_time_utc', 'The GPS date and time the file states, UTC.'),
      ('gps_direction_degrees', 'Direction the camera pointed, in degrees from north, when the file states it.'),
      ('iso', 'ISO sensitivity as the file states it.'),
      ('exposure_time_seconds', 'Exposure time in seconds as the file states it.'),
      ('f_number', 'Aperture f-number as the file states it.'),
      ('focal_length_mm', 'Focal length in millimetres as the file states it.'),
      ('flash', 'EXIF flash code as the file states it (0 means the flash did not fire).'),
      ('software_exif', 'Software or firmware named in the EXIF data (camera firmware, or an editing program).'),
      ('software_xmp', 'Creator tool named in the XMP data.'),
      ('software_png', 'Software named in a PNG text chunk.'),
      ('artist', 'Artist or photographer name as the file states it (EXIF).'),
      ('copyright', 'Copyright text as the file states it (EXIF).'),
      ('xmp_create_date', 'Creation date as written in the XMP data (text, as stated).'),
      ('xmp_modify_date', 'Modification date as written in the XMP data (text, as stated).'),
      ('xmp_creators', 'Creator names in the XMP data.'),
      ('xmp_title', 'Title in the XMP data.'),
      ('xmp_history_actions', 'Actions recorded in the XMP edit history, in order (for example saved, converted).'),
      ('xmp_history_software', 'Software named in the XMP edit history, in order.'),
      ('iptc_caption', 'Caption in the IPTC data.'),
      ('iptc_keywords', 'Keywords in the IPTC data.'),
      ('iptc_credit', 'Credit line in the IPTC data.'),
      ('iptc_city', 'City named in the IPTC data.'),
      ('iptc_country', 'Country named in the IPTC data.'),
      ('color_profile', 'Description of the embedded ICC colour profile, for example sRGB IEC61966-2.1.'),
      ('thumbnail_width_pixels', 'Width of the thumbnail inside the EXIF data. Many cameras write a fixed 4:3 thumbnail whatever the picture shape.'),
      ('thumbnail_height_pixels', 'Height of the thumbnail inside the EXIF data.'),
      ('software_stated', 'True when the file names any software or firmware (camera firmware counts). Not a sign of editing by itself.'),
      ('edited_after_capture', 'True when the modification time the file states is later than its capture time; false when it is not; empty when either is missing. An indicator only: both times are editable.'),
      ('xmp_history_present', 'True when the file carries an XMP edit history.'),
      ('gps_without_camera', 'True when the file states a position but names no camera maker or model (a position added by software is one reason); empty when there is no position.'),
      ('time_offset_missing', 'True when the capture time has no stated UTC offset (so it is a local time of unknown zone); false when it has one; empty when there is no capture time.'),
      ('generator_text_present', 'For PNG files: true when a text chunk of the kind image generators write is present; false otherwise; empty for other formats. An indicator only.'),
      ('problem_count', 'How many problems the reader met in this file (damaged or unusable fields, refused or cut structures). Nonzero means some of the file was not read.'),
      ('tier', 'The reading tier of the stored measurement: UNMEASURED until its accuracy has been recorded in the reading error register.'),
      ('reader_version', 'The version of the reader that produced the row.'),
      ('needs_review', 'True: a reading that a person must check against the picture (always true).'),
      ('created_at', 'When the reading was stored, UTC.')
    ) AS t(column_name, description)
  LOOP
    EXECUTE format('COMMENT ON COLUMN analyst.v_image_files.%I IS %L', d.column_name, d.description);
  END LOOP;
END
$$;

REVOKE ALL ON analyst.v_image_files FROM PUBLIC;
GRANT SELECT ON analyst.v_image_files TO forensic_analyst_ro;

-- A picture read again by a newer reader replaces the earlier reading (migration 046), when 046 is there.
DO $$
BEGIN
  IF to_regprocedure('forensic.supersedable_artifact_types()') IS NOT NULL THEN
    EXECUTE $f$
      CREATE OR REPLACE FUNCTION forensic.supersedable_artifact_types() RETURNS text[]
      LANGUAGE sql IMMUTABLE AS $q$
        SELECT ARRAY['forensics.anpr-observation/v1', 'forensics.video-anpr-plate-group/v1', 'forensics.video-overview/v1', 'forensics.image-metadata/v1']::text[]
      $q$
    $f$;
    RAISE NOTICE 'the allow-list of replaced reading kinds now includes forensics.image-metadata/v1';
  ELSE
    RAISE NOTICE 'migration 046 is not applied: the view shows the newest observation per picture';
  END IF;
END
$$;
COMMIT;
