-- Synthetic acceptance checks for migration 044. DISPOSABLE DATABASE ONLY; one rolled-back transaction.
-- Proves: a picture with a full reading shows its camera, time, place, software, history and flags in the right types; a capture time without a stated offset has no UTC instant; a stripped picture is listed
-- as found-nothing with nothing invented; a picture read again by a newer reader shows ONE row (the newer one) and, with migration 046 present, the older observation is superseded; two completed observations
-- of one picture without 046's help still give one row; another tenant's picture is invisible; the analyst role reads the view and cannot write it; a picture without any metadata observation is not listed.
BEGIN;

CREATE FUNCTION pg_temp.mk_image(p_tenant text, p_collection text, p_evidence uuid, p_sha text, p_name text, OUT version_id uuid)
LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO forensic.evidence_items (
    evidence_id, tenant_id, collection_id, case_id, user_id, original_filename, source_file, content_type, extension,
    size_bytes, sha256, modality, detected_type, classifier_confidence, processing_route, processing_status, raw_storage_ref, metadata)
  VALUES (p_evidence, p_tenant, p_collection, 'k1', 'image-smoke-user', p_name, p_name, 'image/jpeg', 'jpg',
    1000, p_sha, 'image', 'image', 1, 'unified_media_worker', 'completed', 'immutable://image-smoke/sha256/' || p_sha, '{}'::jsonb);
  SELECT e.current_version_id INTO version_id FROM forensic.evidence_items e WHERE e.evidence_id = p_evidence;
END
$$;

CREATE FUNCTION pg_temp.mk_run(p_tenant text, p_collection text, p_evidence uuid, p_version uuid, p_requested timestamptz) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  rid uuid := gen_random_uuid();
BEGIN
  INSERT INTO forensic.processing_runs (run_id, tenant_id, collection_id, evidence_id, version_id, run_kind, pipeline_id, idempotency_key, status, requested_at, input_sha256)
  VALUES (rid, p_tenant, p_collection, p_evidence, p_version, 'ingest', 'image-smoke', 'image-smoke:' || rid::text, 'running', p_requested, repeat('a', 64));
  RETURN rid;
END
$$;

CREATE FUNCTION pg_temp.put_meta(p_tenant text, p_collection text, p_evidence uuid, p_version uuid, p_run uuid, p_artifact uuid, p_payload jsonb) RETURNS void LANGUAGE sql AS $$
  INSERT INTO forensic.derived_artifacts (artifact_id, tenant_id, collection_id, evidence_id, version_id, run_id, artifact_type, media_type, processing_status, citation_locator, metadata, created_at)
  VALUES (p_artifact, p_tenant, p_collection, p_evidence, p_version, p_run, 'forensics.image-metadata/v1', 'application/json', 'completed', '{"scope":"full_image"}'::jsonb,
          jsonb_build_object('observation_type', 'image_metadata_observation', 'observation', p_payload), clock_timestamp())     -- clock_timestamp: now() is the same for the whole transaction
$$;

CREATE FUNCTION pg_temp.expect(p_label text, p_actual text, p_expected text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_actual IS DISTINCT FROM p_expected THEN
    RAISE EXCEPTION 'smoke check failed: % (got %, expected %)', p_label, p_actual, p_expected;
  END IF;
END
$$;

DO $$
DECLARE
  t text := 'image-smoke';
  c text := 'c1';
  p1 uuid := '44000000-0000-4000-8000-0000000000a1';   -- a full reading
  p2 uuid := '44000000-0000-4000-8000-0000000000a2';   -- stripped
  p3 uuid := '44000000-0000-4000-8000-0000000000a3';   -- a time without an offset, read twice by different readers (replay)
  p4 uuid := '44000000-0000-4000-8000-0000000000a4';   -- no metadata observation at all
  p5 uuid := '44000000-0000-4000-8000-0000000000a5';   -- two completed observations without a replay
  p6 uuid := '44000000-0000-4000-8000-0000000000f0';   -- another tenant
  v1 uuid; v2 uuid; v3 uuid; v4 uuid; v5 uuid; v6 uuid;
  ra uuid; rb uuid; r1 uuid; r2 uuid; r5 uuid; r6 uuid;
  rec record;
  contract jsonb := '{"family":"image_metadata_observation","tier":"UNMEASURED","method":"bounded-exif-xmp-iptc-icc-reader","version":"image-metadata-1.0.1-development","candidate":true}';
  full_payload jsonb := jsonb_build_object(
    'readable', true, 'metadata_found', true,
    'file', jsonb_build_object('format', 'JPEG', 'width', 4000, 'height', 3000, 'frames', 1, 'size_bytes', 1000),
    'metadata', '{"camera":{"make":"Canon","model":"EOS 5D Mark IV","lens_model":"EF24-70mm f/2.8L II USM","body_serial":"123456789"},"orientation":6,
      "time":{"original":{"local":"2024-03-05T14:07:09.123","offset":"+05:00","utc":"2024-03-05T09:07:09.123Z"},"digitized":{"local":"2024-03-05T14:07:09"},"modified":{"local":"2024-03-06T10:00:00"}},
      "gps":{"latitude":31.5497,"longitude":-74.3436,"altitude_m":-217.5,"horizontal_error_m":12.5,"datum":"WGS-84","timestamp_utc":"2024-03-05T09:07:05Z","direction_deg":271.5},
      "exposure":{"iso":400,"exposure_time_s":0.004,"f_number":2.8,"focal_length_mm":50.0,"flash":0},"software":{"exif":"Adobe Photoshop 25.1","xmp_creator_tool":"GIMP 2.10"},
      "exif":{"artist":"Zoë Øverland","copyright":"© A. Khan"},"xmp":{"create_date":"2024-03-05T14:07:09+05:00","creators":["A. Khan","María López"],"title":"Market at dusk","history_actions":["saved","converted"],"history_software":["Adobe Photoshop 25.1","GIMP 2.10"]},
      "iptc":{"caption":"Crowd near the main gate","keywords":["street","night"],"credit":"Self","city":"Lahore","country":"Pakistan"},"icc":{"description":"sRGB IEC61966-2.1"},"thumbnail":{"width":160,"height":120},"width":4000,"height":3000}'::jsonb,
    'indicators', '{"software_stated":true,"edited_after_capture":true,"xmp_history_present":true,"gps_without_camera":false,"time_offset_missing":false,"generator_text_present":null}'::jsonb,
    'problems', '["EXIF: tag 0x927C: read of 5000000 bytes is beyond the end of the data"]'::jsonb, 'reading_contract', contract);
BEGIN
  v1 := pg_temp.mk_image(t, c, p1, repeat('1', 64), 'market.jpg');
  v2 := pg_temp.mk_image(t, c, p2, repeat('2', 64), 'stripped.png');
  v3 := pg_temp.mk_image(t, c, p3, repeat('3', 64), 'replayed.jpg');
  v4 := pg_temp.mk_image(t, c, p4, repeat('4', 64), 'untouched.jpg');
  v5 := pg_temp.mk_image(t, c, p5, repeat('5', 64), 'doubled.jpg');
  v6 := pg_temp.mk_image('image-smoke-other', c, p6, repeat('6', 64), 'foreign.jpg');

  r1 := pg_temp.mk_run(t, c, p1, v1, '2026-01-01 08:00+00');
  PERFORM pg_temp.put_meta(t, c, p1, v1, r1, '44000000-0000-4000-8000-000000000101', full_payload);
  r2 := pg_temp.mk_run(t, c, p2, v2, '2026-01-01 08:00+00');
  PERFORM pg_temp.put_meta(t, c, p2, v2, r2, '44000000-0000-4000-8000-000000000102', jsonb_build_object('readable', true, 'metadata_found', false,
    'file', '{"format":"PNG","width":64,"height":48,"frames":1}'::jsonb, 'metadata', '{"width":64,"height":48}'::jsonb,
    'indicators', '{"software_stated":false,"edited_after_capture":null,"xmp_history_present":false,"gps_without_camera":null,"time_offset_missing":null,"generator_text_present":false}'::jsonb,
    'problems', '[]'::jsonb, 'reading_contract', contract));

  -- p3: run A with the first reader, run B (a replay) with the newer reader: ids differ because the id carries the reader version
  ra := pg_temp.mk_run(t, c, p3, v3, '2026-01-02 08:00+00');
  PERFORM pg_temp.put_meta(t, c, p3, v3, ra, '44000000-0000-4000-8000-000000000301', '{"readable":true,"metadata_found":true,"file":{"format":"JPEG","width":100,"height":80,"frames":1},
    "metadata":{"camera":{"make":"OLD READER"},"time":{"original":{"local":"2020-01-01T10:00:00"}}},"indicators":{},"problems":[],"reading_contract":{"tier":"UNMEASURED","version":"v-old"}}'::jsonb);
  UPDATE forensic.processing_runs SET status = 'succeeded' WHERE run_id = ra;
  rb := pg_temp.mk_run(t, c, p3, v3, '2026-01-03 08:00+00');
  PERFORM pg_temp.put_meta(t, c, p3, v3, rb, '44000000-0000-4000-8000-000000000302', '{"readable":true,"metadata_found":true,"file":{"format":"JPEG","width":100,"height":80,"frames":1},
    "metadata":{"camera":{"make":"NEW READER"},"time":{"original":{"local":"2020-01-01T10:00:00"}}},"indicators":{"time_offset_missing":true},"problems":[],"reading_contract":{"tier":"UNMEASURED","version":"v-new"}}'::jsonb);
  UPDATE forensic.processing_runs SET status = 'succeeded' WHERE run_id = rb;

  -- p5: two completed observations stored by ONE run (nothing replaces the older): still one row, the newest
  r5 := pg_temp.mk_run(t, c, p5, v5, '2026-01-04 08:00+00');
  PERFORM pg_temp.put_meta(t, c, p5, v5, r5, '44000000-0000-4000-8000-000000000501', '{"readable":true,"metadata_found":true,"file":{"format":"JPEG","width":10,"height":10,"frames":1},"metadata":{"camera":{"make":"FIRST"}},"indicators":{},"problems":[],"reading_contract":{"version":"v1"}}'::jsonb);
  PERFORM pg_sleep(0.02);
  PERFORM pg_temp.put_meta(t, c, p5, v5, r5, '44000000-0000-4000-8000-000000000502', '{"readable":true,"metadata_found":true,"file":{"format":"JPEG","width":10,"height":10,"frames":1},"metadata":{"camera":{"make":"SECOND"}},"indicators":{},"problems":[],"reading_contract":{"version":"v2"}}'::jsonb);

  r6 := pg_temp.mk_run('image-smoke-other', c, p6, v6, '2026-01-01 08:00+00');
  PERFORM pg_temp.put_meta('image-smoke-other', c, p6, v6, r6, '44000000-0000-4000-8000-000000000601', full_payload);

  PERFORM set_config('app.tenant_id', t, true);
  PERFORM set_config('app.collection_id', c, true);

  -- the full reading, in the right types
  SELECT * INTO rec FROM analyst.v_image_files WHERE original_filename = 'market.jpg';
  IF rec IS NULL THEN RAISE EXCEPTION 'smoke: market.jpg is not in the view'; END IF;
  PERFORM pg_temp.expect('camera', rec.camera_make || '|' || rec.camera_model || '|' || rec.lens_model || '|' || rec.body_serial_number, 'Canon|EOS 5D Mark IV|EF24-70mm f/2.8L II USM|123456789');
  PERFORM pg_temp.expect('size', rec.image_format || '|' || rec.width_pixels || '|' || rec.height_pixels || '|' || rec.frames || '|' || rec.orientation, 'JPEG|4000|3000|1|6');
  PERFORM pg_temp.expect('taken_local keeps the sub-second and has no zone', to_char(rec.taken_local, 'YYYY-MM-DD HH24:MI:SS.MS'), '2024-03-05 14:07:09.123');
  PERFORM pg_temp.expect('taken_offset', rec.taken_offset, '+05:00');
  PERFORM pg_temp.expect('taken_utc', to_char(rec.taken_utc AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS.MS'), '2024-03-05 09:07:09.123');
  PERFORM pg_temp.expect('digitized and modified', to_char(rec.digitized_local, 'YYYY-MM-DD HH24:MI:SS') || '|' || to_char(rec.modified_local, 'YYYY-MM-DD HH24:MI:SS'), '2024-03-05 14:07:09|2024-03-06 10:00:00');
  PERFORM pg_temp.expect('position', rec.gps_latitude::text || '|' || rec.gps_longitude::text || '|' || rec.gps_altitude_m::text || '|' || rec.gps_error_m::text || '|' || rec.gps_datum || '|' || rec.gps_direction_degrees::text, '31.5497|-74.3436|-217.5|12.5|WGS-84|271.5');
  PERFORM pg_temp.expect('gps time', to_char(rec.gps_time_utc AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS'), '2024-03-05 09:07:05');
  PERFORM pg_temp.expect('exposure', rec.iso::text || '|' || rec.exposure_time_seconds::text || '|' || rec.f_number::text || '|' || rec.focal_length_mm::text || '|' || rec.flash::text, '400|0.004|2.8|50|0');
  PERFORM pg_temp.expect('software', rec.software_exif || '|' || rec.software_xmp || '|' || coalesce(rec.software_png, 'none'), 'Adobe Photoshop 25.1|GIMP 2.10|none');
  PERFORM pg_temp.expect('people', rec.artist || '|' || rec.copyright || '|' || array_to_string(rec.xmp_creators, ';'), 'Zoë Øverland|© A. Khan|A. Khan;María López');
  PERFORM pg_temp.expect('history', array_to_string(rec.xmp_history_actions, ',') || '|' || array_to_string(rec.xmp_history_software, ','), 'saved,converted|Adobe Photoshop 25.1,GIMP 2.10');
  PERFORM pg_temp.expect('iptc', array_to_string(rec.iptc_keywords, ',') || '|' || rec.iptc_city || '|' || rec.iptc_country || '|' || rec.iptc_caption, 'street,night|Lahore|Pakistan|Crowd near the main gate');
  PERFORM pg_temp.expect('profile and thumbnail', rec.color_profile || '|' || rec.thumbnail_width_pixels || 'x' || rec.thumbnail_height_pixels, 'sRGB IEC61966-2.1|160x120');
  PERFORM pg_temp.expect('flags', rec.software_stated::text || rec.edited_after_capture::text || rec.xmp_history_present::text || rec.gps_without_camera::text || rec.time_offset_missing::text || coalesce(rec.generator_text_present::text, 'null'), 'truetruetruefalsefalsenull');
  PERFORM pg_temp.expect('problems and contract', rec.problem_count::text || '|' || rec.tier || '|' || rec.reader_version || '|' || rec.needs_review::text, '1|UNMEASURED|image-metadata-1.0.1-development|true');

  -- a stripped picture: found nothing, nothing invented
  SELECT * INTO rec FROM analyst.v_image_files WHERE original_filename = 'stripped.png';
  PERFORM pg_temp.expect('stripped is listed as found-nothing', rec.readable::text || '|' || rec.metadata_found::text || '|' || rec.width_pixels::text, 'true|false|64');
  IF rec.camera_make IS NOT NULL OR rec.taken_local IS NOT NULL OR rec.gps_latitude IS NOT NULL OR rec.software_exif IS NOT NULL OR rec.xmp_creators IS NOT NULL OR rec.iptc_keywords IS NOT NULL THEN
    RAISE EXCEPTION 'smoke: a stripped picture shows invented values: %', to_jsonb(rec);
  END IF;

  -- the replayed picture: one row, the newer reader, and with 046 the older observation is superseded
  PERFORM pg_temp.expect('a replayed picture has one row', (SELECT count(*) FROM analyst.v_image_files WHERE original_filename = 'replayed.jpg')::text, '1');
  SELECT * INTO rec FROM analyst.v_image_files WHERE original_filename = 'replayed.jpg';
  PERFORM pg_temp.expect('the newer reader is shown', rec.camera_make || '|' || rec.reader_version, 'NEW READER|v-new');
  PERFORM pg_temp.expect('no offset means no UTC instant', coalesce(rec.taken_utc::text, 'null') || '|' || rec.taken_local::text, 'null|2020-01-01 10:00:00');
  IF to_regprocedure('forensic.supersedable_artifact_types()') IS NOT NULL THEN
    PERFORM pg_temp.expect('with 046 the older observation is superseded', (SELECT processing_status FROM forensic.derived_artifacts WHERE artifact_id = '44000000-0000-4000-8000-000000000301'), 'superseded');
    PERFORM pg_temp.expect('and the newer one is completed', (SELECT processing_status FROM forensic.derived_artifacts WHERE artifact_id = '44000000-0000-4000-8000-000000000302'), 'completed');
  END IF;

  -- two completed observations of one picture without a replay: still one row, the newest
  PERFORM pg_temp.expect('two completed observations give one row', (SELECT count(*) FROM analyst.v_image_files WHERE original_filename = 'doubled.jpg')::text, '1');
  PERFORM pg_temp.expect('the newest of them', (SELECT camera_make FROM analyst.v_image_files WHERE original_filename = 'doubled.jpg'), 'SECOND');

  -- a picture without a metadata observation is not listed; another tenant is invisible
  IF EXISTS (SELECT 1 FROM analyst.v_image_files WHERE original_filename IN ('untouched.jpg', 'foreign.jpg')) THEN
    RAISE EXCEPTION 'smoke: a picture without an observation, or of another tenant, appears in the view';
  END IF;
  PERFORM pg_temp.expect('the view has the four pictures of this tenant', (SELECT count(*) FROM analyst.v_image_files)::text, '4');
  PERFORM set_config('app.tenant_id', 'image-smoke-other', true);
  PERFORM pg_temp.expect('the other tenant sees only its own', (SELECT count(*) FROM analyst.v_image_files)::text, '1');
  PERFORM set_config('app.tenant_id', t, true);

  RAISE NOTICE 'view: ok';
END
$$;

-- the analyst role reads the view and cannot write it
SET LOCAL ROLE forensic_analyst_ro;
DO $$
BEGIN
  IF (SELECT count(*) FROM analyst.v_image_files) <> 4 THEN
    RAISE EXCEPTION 'smoke: the analyst role does not read v_image_files';
  END IF;
  BEGIN
    EXECUTE 'DELETE FROM analyst.v_image_files';
    RAISE EXCEPTION 'smoke: the analyst role could write to the view';
  EXCEPTION WHEN insufficient_privilege OR object_not_in_prerequisite_state THEN
    NULL;
  END;
  IF has_table_privilege('forensic_analyst_ro', 'analyst.v_image_files', 'DELETE') OR has_table_privilege('forensic_analyst_ro', 'analyst.v_image_files', 'UPDATE') THEN
    RAISE EXCEPTION 'smoke: the analyst role holds a write privilege on the view';
  END IF;
END
$$;
RESET ROLE;

DO $$
BEGIN
  RAISE NOTICE 'migration_044_smoke_passed';
END
$$;
ROLLBACK;
