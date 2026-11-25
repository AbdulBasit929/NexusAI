-- Synthetic acceptance checks for migration 043. DISPOSABLE DATABASE ONLY; one rolled-back transaction.
-- Proves: a video with a probe, two motion intervals and one cut shows up in the four views with the right numbers (counts, covered seconds and share, the cut second, the plate coverage statement); an
-- unreadable file is listed with its reason; a video of another tenant is invisible; a video without overview rows or a plate coverage statement is not invented; the analyst role can read the views and cannot write.
BEGIN;

-- One video evidence item with its processing run; returns the version and run ids. The registration trigger of migration 008 creates the evidence version.
CREATE FUNCTION pg_temp.mk_video(p_tenant text, p_collection text, p_evidence uuid, p_sha text, p_name text, p_metadata jsonb, OUT version_id uuid, OUT run_id uuid)
LANGUAGE plpgsql AS $$
BEGIN
  run_id := gen_random_uuid();
  INSERT INTO forensic.evidence_items (
    evidence_id, tenant_id, collection_id, case_id, user_id, original_filename, source_file, content_type, extension,
    size_bytes, sha256, modality, detected_type, classifier_confidence, processing_route, processing_status, raw_storage_ref, metadata
  ) VALUES (
    p_evidence, p_tenant, p_collection, 'k1', 'overview-smoke-user', p_name, p_name, 'video/mp4', 'mp4',
    1000, p_sha, 'video', 'video', 1, 'unified_media_worker', 'completed', 'immutable://overview-smoke/sha256/' || p_sha, p_metadata);
  SELECT e.current_version_id INTO version_id FROM forensic.evidence_items e WHERE e.evidence_id = p_evidence;
  INSERT INTO forensic.processing_runs (run_id, tenant_id, collection_id, evidence_id, version_id, run_kind, pipeline_id, idempotency_key, status, input_sha256)
  VALUES (run_id, p_tenant, p_collection, p_evidence, version_id, 'ingest', 'overview-smoke', 'overview-smoke:' || run_id::text, 'succeeded', p_sha);
END
$$;

CREATE FUNCTION pg_temp.put_overview(p_tenant text, p_collection text, p_evidence uuid, p_version uuid, p_run uuid, p_type text, p_locator jsonb, p_payload jsonb) RETURNS void
LANGUAGE sql AS $$
  INSERT INTO forensic.derived_artifacts (artifact_id, tenant_id, collection_id, evidence_id, version_id, run_id, artifact_type, media_type, processing_status, citation_locator, metadata)
  VALUES (gen_random_uuid(), p_tenant, p_collection, p_evidence, p_version, p_run, 'forensics.video-overview/v1', 'application/json', 'completed', p_locator,
          jsonb_build_object('observation_type', p_type, 'observation', p_payload))
$$;

DO $$
DECLARE
  v1 uuid := '43000000-0000-4000-8000-0000000000a1';   -- readable, with an overview and a plate coverage statement
  v2 uuid := '43000000-0000-4000-8000-0000000000a2';   -- unreadable
  v3 uuid := '43000000-0000-4000-8000-0000000000a3';   -- no overview rows at all
  v4 uuid := '43000000-0000-4000-8000-0000000000f0';   -- another tenant
  m record;
  r record;
  contract jsonb := '{"family":"x","tier":"UNMEASURED","method":"frame-difference-160x90-grey","version":"t","input_sha256":"x","measured_error":null,"candidate":true}';
BEGIN
  SELECT * INTO m FROM pg_temp.mk_video('overview-smoke', 'c1', v1, repeat('1', 64), 'night-3.mp4',
    '{"media_processing":{"metadata":{"video_anpr_v4":{"frames_base":300,"effective_frames_per_second":0.056,"support_required":2,"execution_state":"resource_stopped","group_count":4,
      "coverage_note":"300 of 300 planned frames were read","coverage":{"source_duration_seconds":5400,"resource_stop":true}}}}}');
  PERFORM pg_temp.put_overview('overview-smoke', 'c1', v1, m.version_id, m.run_id, 'video_overview_probe_observation', '{"timestamp_seconds":0}',
    jsonb_build_object('readable', true, 'duration_seconds', 5400, 'width', 1280, 'height', 720, 'fps', 25, 'container', 'mov', 'video_codec', 'h264', 'has_audio', false, 'reading_contract', contract));
  PERFORM pg_temp.put_overview('overview-smoke', 'c1', v1, m.version_id, m.run_id, 'video_motion_interval_observation', '{"timestamp_seconds":10,"end_seconds":40}',
    jsonb_build_object('start_seconds', 10, 'end_seconds', 40, 'reading_contract', contract));
  PERFORM pg_temp.put_overview('overview-smoke', 'c1', v1, m.version_id, m.run_id, 'video_motion_interval_observation', '{"timestamp_seconds":100,"end_seconds":130}',
    jsonb_build_object('start_seconds', 100, 'end_seconds', 130, 'reading_contract', contract));
  PERFORM pg_temp.put_overview('overview-smoke', 'c1', v1, m.version_id, m.run_id, 'video_shot_cut_observation', '{"timestamp_seconds":70}',
    jsonb_build_object('seconds', 70, 'score', 0.61, 'reading_contract', contract));

  SELECT * INTO m FROM pg_temp.mk_video('overview-smoke', 'c1', v2, repeat('2', 64), 'broken.mp4', '{}');
  PERFORM pg_temp.put_overview('overview-smoke', 'c1', v2, m.version_id, m.run_id, 'video_overview_probe_observation', '{"timestamp_seconds":0}',
    jsonb_build_object('readable', false, 'reason', 'the file is empty (zero bytes)', 'reading_contract', contract));

  PERFORM pg_temp.mk_video('overview-smoke', 'c1', v3, repeat('3', 64), 'untouched.mp4', '{}');

  SELECT * INTO m FROM pg_temp.mk_video('overview-other', 'c1', v4, repeat('4', 64), 'foreign.mp4', '{}');
  PERFORM pg_temp.put_overview('overview-other', 'c1', v4, m.version_id, m.run_id, 'video_overview_probe_observation', '{"timestamp_seconds":0}',
    jsonb_build_object('readable', true, 'duration_seconds', 60, 'reading_contract', contract));

  PERFORM set_config('app.tenant_id', 'overview-smoke', true);
  PERFORM set_config('app.collection_id', 'c1', true);

  -- the overview of the readable video
  SELECT * INTO r FROM analyst.v_video_overview WHERE original_filename = 'night-3.mp4';
  IF r IS NULL OR r.readable IS DISTINCT FROM true OR r.duration_seconds <> 5400 OR r.width_pixels <> 1280 OR r.has_audio IS DISTINCT FROM false OR r.container <> 'mov'
     OR r.motion_interval_count <> 2 OR r.motion_covered_seconds <> 60.00 OR r.motion_covered_fraction <> 0.0111 OR r.shot_cut_count <> 1 OR r.tier <> 'UNMEASURED' OR r.needs_review IS NOT TRUE THEN
    RAISE EXCEPTION 'smoke: the overview row of night-3.mp4 is wrong: %', to_jsonb(r);
  END IF;
  -- the unreadable one is listed with its reason and no invented numbers
  SELECT * INTO r FROM analyst.v_video_overview WHERE original_filename = 'broken.mp4';
  IF r IS NULL OR r.readable IS DISTINCT FROM false OR r.unreadable_reason NOT LIKE '%empty%' OR r.duration_seconds IS NOT NULL OR r.motion_interval_count <> 0 OR r.motion_covered_fraction IS NOT NULL THEN
    RAISE EXCEPTION 'smoke: the overview row of broken.mp4 is wrong: %', to_jsonb(r);
  END IF;
  -- a video without overview rows is not listed; another tenant's video is invisible
  IF EXISTS (SELECT 1 FROM analyst.v_video_overview WHERE original_filename IN ('untouched.mp4', 'foreign.mp4')) THEN
    RAISE EXCEPTION 'smoke: a video without overview rows, or of another tenant, appears in v_video_overview';
  END IF;
  IF (SELECT count(*) FROM analyst.v_video_overview) <> 2 THEN
    RAISE EXCEPTION 'smoke: v_video_overview should have exactly 2 rows';
  END IF;
  -- the intervals and the cut
  IF (SELECT count(*) FROM analyst.v_video_motion_intervals) <> 2
     OR NOT EXISTS (SELECT 1 FROM analyst.v_video_motion_intervals WHERE start_seconds = 10 AND end_seconds = 40 AND duration_seconds = 30 AND method = 'frame-difference-160x90-grey' AND tier = 'UNMEASURED')
     OR NOT EXISTS (SELECT 1 FROM analyst.v_video_motion_intervals WHERE start_seconds = 100 AND end_seconds = 130) THEN
    RAISE EXCEPTION 'smoke: v_video_motion_intervals is wrong';
  END IF;
  IF (SELECT count(*) FROM analyst.v_video_shot_cuts) <> 1 OR NOT EXISTS (SELECT 1 FROM analyst.v_video_shot_cuts WHERE at_seconds = 70 AND score = 0.61) THEN
    RAISE EXCEPTION 'smoke: v_video_shot_cuts is wrong';
  END IF;
  -- the plate coverage statement
  SELECT * INTO r FROM analyst.v_video_plate_coverage;
  IF r IS NULL OR (SELECT count(*) FROM analyst.v_video_plate_coverage) <> 1 OR r.original_filename <> 'night-3.mp4' OR r.video_seconds <> 5400 OR r.frames_read <> 300 OR r.reads_needed_for_a_plate <> 2
     OR r.stopped_at_time_budget IS DISTINCT FROM true OR r.execution_state <> 'resource_stopped' OR r.plate_groups_found <> 4 OR r.coverage_note NOT LIKE '300 of 300%' THEN
    RAISE EXCEPTION 'smoke: v_video_plate_coverage is wrong: %', to_jsonb(r);
  END IF;
  -- the other tenant sees only its own
  PERFORM set_config('app.tenant_id', 'overview-other', true);
  IF (SELECT count(*) FROM analyst.v_video_overview) <> 1 OR (SELECT count(*) FROM analyst.v_video_motion_intervals) <> 0 THEN
    RAISE EXCEPTION 'smoke: the other tenant does not see exactly its own overview';
  END IF;
  PERFORM set_config('app.tenant_id', 'overview-smoke', true);

  RAISE NOTICE 'views: ok';
END
$$;

-- the analyst role reads the views and cannot write them
SET LOCAL ROLE forensic_analyst_ro;
DO $$
BEGIN
  IF (SELECT count(*) FROM analyst.v_video_overview) <> 2 THEN
    RAISE EXCEPTION 'smoke: the analyst role does not read v_video_overview';
  END IF;
  -- a write is refused either by the privilege check or because the view is not updatable (these views join several tables); the role also holds no write privilege (verify.sql checks that too)
  BEGIN
    EXECUTE 'DELETE FROM analyst.v_video_overview';
    RAISE EXCEPTION 'smoke: the analyst role could write to a view';
  EXCEPTION WHEN insufficient_privilege OR object_not_in_prerequisite_state THEN
    NULL;
  END;
  IF has_table_privilege('forensic_analyst_ro', 'analyst.v_video_overview', 'DELETE') OR has_table_privilege('forensic_analyst_ro', 'analyst.v_video_motion_intervals', 'UPDATE') THEN
    RAISE EXCEPTION 'smoke: the analyst role holds a write privilege on a view';
  END IF;
END
$$;
RESET ROLE;

DO $$
BEGIN
  RAISE NOTICE 'migration_043_smoke_passed';
END
$$;
ROLLBACK;
