-- Synthetic acceptance checks for migration 046. DISPOSABLE DATABASE ONLY; one rolled-back transaction.
-- Proves, on a made-up video with two runs: a first run records nothing to supersede; a replay that reproduces some readings (ignored by ON CONFLICT, yet recorded for the run), adds new ones and drops others
-- supersedes exactly the dropped ones of the allow-listed kinds and nothing else (a reproduced reading kept under the OLD run stays 'completed'; a kind outside the allow-list, another video, another
-- tenant and a run that stored none of the kinds are untouched); the audit and the restore work; a run that completes out of order does not supersede newer readings; the runtime role can store readings (the
-- trigger records them) but cannot read the bookkeeping tables or call the functions.
BEGIN;

CREATE FUNCTION pg_temp.expect(p_label text, p_actual text, p_expected text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_actual IS DISTINCT FROM p_expected THEN
    RAISE EXCEPTION 'smoke check failed: % (got %, expected %)', p_label, p_actual, p_expected;
  END IF;
END
$$;

CREATE FUNCTION pg_temp.mk_video(p_tenant text, p_collection text, p_evidence uuid, p_sha text, p_name text, OUT version_id uuid)
LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO forensic.evidence_items (
    evidence_id, tenant_id, collection_id, case_id, user_id, original_filename, source_file, content_type, extension,
    size_bytes, sha256, modality, detected_type, classifier_confidence, processing_route, processing_status, raw_storage_ref, metadata)
  VALUES (p_evidence, p_tenant, p_collection, 'k1', 'supersede-smoke-user', p_name, p_name, 'video/mp4', 'mp4',
    1000, p_sha, 'video', 'video', 1, 'unified_media_worker', 'completed', 'immutable://supersede-smoke/sha256/' || p_sha, '{}'::jsonb);
  SELECT e.current_version_id INTO version_id FROM forensic.evidence_items e WHERE e.evidence_id = p_evidence;
END
$$;

CREATE FUNCTION pg_temp.mk_run(p_tenant text, p_collection text, p_evidence uuid, p_version uuid, p_requested timestamptz) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  rid uuid := gen_random_uuid();
BEGIN
  INSERT INTO forensic.processing_runs (run_id, tenant_id, collection_id, evidence_id, version_id, run_kind, pipeline_id, idempotency_key, status, requested_at, input_sha256)
  VALUES (rid, p_tenant, p_collection, p_evidence, p_version, 'ingest', 'supersede-smoke', 'supersede-smoke:' || rid::text, 'running', p_requested, repeat('a', 64));
  RETURN rid;
END
$$;

-- stores a reading the way the worker does: ON CONFLICT (artifact_id) DO NOTHING
CREATE FUNCTION pg_temp.put(p_tenant text, p_collection text, p_evidence uuid, p_version uuid, p_run uuid, p_artifact uuid, p_type text) RETURNS void LANGUAGE sql AS $$
  INSERT INTO forensic.derived_artifacts (artifact_id, tenant_id, collection_id, evidence_id, version_id, run_id, artifact_type, media_type, processing_status, citation_locator, metadata)
  VALUES (p_artifact, p_tenant, p_collection, p_evidence, p_version, p_run, p_type, 'application/json', 'completed', '{}'::jsonb, '{}'::jsonb)
  ON CONFLICT (artifact_id) DO NOTHING
$$;

CREATE FUNCTION pg_temp.finish(p_run uuid) RETURNS void LANGUAGE sql AS $$ UPDATE forensic.processing_runs SET status = 'succeeded' WHERE run_id = p_run $$;
CREATE FUNCTION pg_temp.status_of(p_artifact uuid) RETURNS text LANGUAGE sql AS $$ SELECT processing_status FROM forensic.derived_artifacts WHERE artifact_id = p_artifact $$;
CREATE FUNCTION pg_temp.u(n integer) RETURNS uuid LANGUAGE sql AS $$ SELECT ('46000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

DO $$
DECLARE
  tenant text := 'supersede-smoke';
  col text := 'c1';
  e1 uuid := '46000000-0000-4000-8000-0000000000e1';
  e2 uuid := '46000000-0000-4000-8000-0000000000e2';
  e3 uuid := '46000000-0000-4000-8000-0000000000e3';
  v1 uuid; v2 uuid; v3 uuid;
  ra uuid; rb uuid; rc uuid; rd uuid; rf uuid; rg uuid; rh uuid;
  grp text := 'forensics.video-anpr-plate-group/v1';
  obs text := 'forensics.anpr-observation/v1';
  ovw text := 'forensics.video-overview/v1';
  aud text := 'forensics.audio-timestamp-segment/v1';
  n integer;
  denied boolean;
BEGIN
  v1 := pg_temp.mk_video(tenant, col, e1, repeat('1', 64), 'clip-1.mp4');
  v2 := pg_temp.mk_video(tenant, col, e2, repeat('2', 64), 'clip-2.mp4');
  v3 := pg_temp.mk_video('supersede-smoke-b', col, e3, repeat('3', 64), 'clip-3.mp4');

  -- another video of the same case and another tenant, each with a finished first run: they must stay as they are
  rf := pg_temp.mk_run(tenant, col, e2, v2, '2026-01-01 08:00+00');
  PERFORM pg_temp.put(tenant, col, e2, v2, rf, pg_temp.u(901), grp);
  PERFORM pg_temp.put(tenant, col, e2, v2, rf, pg_temp.u(902), obs);
  PERFORM pg_temp.finish(rf);
  rg := pg_temp.mk_run('supersede-smoke-b', col, e3, v3, '2026-01-01 08:00+00');
  PERFORM pg_temp.put('supersede-smoke-b', col, e3, v3, rg, pg_temp.u(903), grp);
  PERFORM pg_temp.finish(rg);

  -- run A (the first reading of clip 1): three groups, four observations, three overview rows, one audio segment
  ra := pg_temp.mk_run(tenant, col, e1, v1, '2026-01-02 08:00+00');
  PERFORM pg_temp.put(tenant, col, e1, v1, ra, pg_temp.u(i), grp) FROM generate_series(1, 3) i;
  PERFORM pg_temp.put(tenant, col, e1, v1, ra, pg_temp.u(i), obs) FROM generate_series(11, 14) i;
  PERFORM pg_temp.put(tenant, col, e1, v1, ra, pg_temp.u(i), ovw) FROM generate_series(21, 23) i;
  PERFORM pg_temp.put(tenant, col, e1, v1, ra, pg_temp.u(31), aud);
  PERFORM pg_temp.finish(ra);
  SELECT count(*) INTO n FROM forensic.artifact_supersessions WHERE tenant_id = tenant;
  PERFORM pg_temp.expect('the first run supersedes nothing', n::text, '0');
  SELECT count(*) INTO n FROM forensic.derived_artifacts WHERE evidence_id = e1 AND processing_status <> 'completed';
  PERFORM pg_temp.expect('after run A every reading of clip 1 is completed', n::text, '0');
  SELECT count(*) INTO n FROM forensic.run_artifacts WHERE run_id = ra;
  PERFORM pg_temp.expect('run A recorded the 10 readings of allow-listed kinds and not the audio segment', n::text, '10');

  -- run B (the replay): reproduces group 2 and observation 12 (ignored by ON CONFLICT), adds group 4, observation 15 and overview row 24, drops the rest, stores no audio
  rb := pg_temp.mk_run(tenant, col, e1, v1, '2026-01-03 08:00+00');
  PERFORM pg_temp.put(tenant, col, e1, v1, rb, pg_temp.u(2), grp);
  PERFORM pg_temp.put(tenant, col, e1, v1, rb, pg_temp.u(4), grp);
  PERFORM pg_temp.put(tenant, col, e1, v1, rb, pg_temp.u(12), obs);
  PERFORM pg_temp.put(tenant, col, e1, v1, rb, pg_temp.u(15), obs);
  PERFORM pg_temp.put(tenant, col, e1, v1, rb, pg_temp.u(24), ovw);
  SELECT count(*) INTO n FROM forensic.run_artifacts WHERE run_id = rb;
  PERFORM pg_temp.expect('run B recorded its five readings, the two ignored ones included', n::text, '5');
  PERFORM pg_temp.expect('a reproduced reading stays under the old run', (SELECT run_id::text FROM forensic.derived_artifacts WHERE artifact_id = pg_temp.u(2)), ra::text);
  PERFORM pg_temp.finish(rb);
  PERFORM pg_temp.expect('group 1 was replaced', pg_temp.status_of(pg_temp.u(1)), 'superseded');
  PERFORM pg_temp.expect('group 3 was replaced', pg_temp.status_of(pg_temp.u(3)), 'superseded');
  PERFORM pg_temp.expect('group 2 was reproduced and stays', pg_temp.status_of(pg_temp.u(2)), 'completed');
  PERFORM pg_temp.expect('group 4 is new', pg_temp.status_of(pg_temp.u(4)), 'completed');
  PERFORM pg_temp.expect('observations 11, 13 and 14 were replaced', (SELECT string_agg(pg_temp.status_of(pg_temp.u(i)), ',' ORDER BY i) FROM unnest(ARRAY[11, 13, 14]) i), 'superseded,superseded,superseded');
  PERFORM pg_temp.expect('observations 12 and 15 stay', (SELECT string_agg(pg_temp.status_of(pg_temp.u(i)), ',' ORDER BY i) FROM unnest(ARRAY[12, 15]) i), 'completed,completed');
  PERFORM pg_temp.expect('overview rows 21 to 23 were replaced', (SELECT string_agg(pg_temp.status_of(pg_temp.u(i)), ',' ORDER BY i) FROM generate_series(21, 23) i), 'superseded,superseded,superseded');
  PERFORM pg_temp.expect('overview row 24 is new', pg_temp.status_of(pg_temp.u(24)), 'completed');
  PERFORM pg_temp.expect('a kind outside the allow-list is untouched', pg_temp.status_of(pg_temp.u(31)), 'completed');
  PERFORM pg_temp.expect('another video of the case is untouched', pg_temp.status_of(pg_temp.u(901)) || ',' || pg_temp.status_of(pg_temp.u(902)), 'completed,completed');
  PERFORM pg_temp.expect('another tenant is untouched', pg_temp.status_of(pg_temp.u(903)), 'completed');
  SELECT count(*) INTO n FROM forensic.artifact_supersessions WHERE superseded_by_run = rb AND restored_at IS NULL;
  PERFORM pg_temp.expect('the audit lists the 8 replaced readings', n::text, '8');
  SELECT count(*) INTO n FROM forensic.derived_artifacts WHERE evidence_id = e1 AND artifact_type = grp AND processing_status = 'completed';
  PERFORM pg_temp.expect('what a reader of completed rows sees is the latest reading: 2 groups', n::text, '2');
  SELECT count(*) INTO n FROM forensic.derived_artifacts WHERE evidence_id = e1 AND artifact_type = grp;
  PERFORM pg_temp.expect('no reading was deleted: 4 group rows are still stored', n::text, '4');

  -- the function reports 0 for a run that has not succeeded and for an unknown run
  PERFORM pg_temp.expect('an unknown run supersedes nothing', forensic.supersede_replaced_artifacts(gen_random_uuid())::text, '0');
  rh := pg_temp.mk_run(tenant, col, e1, v1, '2026-01-09 08:00+00');
  PERFORM pg_temp.put(tenant, col, e1, v1, rh, pg_temp.u(5), grp);
  PERFORM pg_temp.expect('a run that is still running supersedes nothing', forensic.supersede_replaced_artifacts(rh)::text, '0');
  PERFORM pg_temp.expect('group 4 is not touched by a run that is still running', pg_temp.status_of(pg_temp.u(4)), 'completed');
  UPDATE forensic.processing_runs SET status = 'failed' WHERE run_id = rh;
  PERFORM pg_temp.expect('a failed run supersedes nothing', pg_temp.status_of(pg_temp.u(4)), 'completed');

  -- restore: everything run B replaced comes back and the audit says so
  PERFORM pg_temp.expect('restore returns the 8 readings', forensic.restore_superseded_artifacts(rb)::text, '8');
  SELECT count(*) INTO n FROM forensic.derived_artifacts WHERE evidence_id = e1 AND processing_status <> 'completed';
  PERFORM pg_temp.expect('after the restore every reading of clip 1 is completed', n::text, '0');
  SELECT count(*) INTO n FROM forensic.artifact_supersessions WHERE superseded_by_run = rb AND restored_at IS NOT NULL;
  PERFORM pg_temp.expect('the audit marks the 8 as restored', n::text, '8');
  PERFORM pg_temp.expect('superseding again gives the same 8 (idempotent)', forensic.supersede_replaced_artifacts(rb)::text, '8');

  -- run C stores only a kind outside the allow-list: nothing is superseded
  rc := pg_temp.mk_run(tenant, col, e1, v1, '2026-01-04 08:00+00');
  PERFORM pg_temp.put(tenant, col, e1, v1, rc, pg_temp.u(32), aud);
  PERFORM pg_temp.finish(rc);
  PERFORM pg_temp.expect('a run that stored none of the kinds leaves group 4 alone', pg_temp.status_of(pg_temp.u(4)), 'completed');
  PERFORM pg_temp.expect('and the audio segment of run A alone', pg_temp.status_of(pg_temp.u(31)), 'completed');

  -- run D was requested BEFORE run B but completes after it: it must not supersede what the newer run B stored
  rd := pg_temp.mk_run(tenant, col, e1, v1, '2026-01-02 20:00+00');
  PERFORM pg_temp.put(tenant, col, e1, v1, rd, pg_temp.u(9), grp);
  PERFORM pg_temp.finish(rd);
  PERFORM pg_temp.expect('a run that completes out of order leaves the newer readings alone', pg_temp.status_of(pg_temp.u(4)) || ',' || pg_temp.status_of(pg_temp.u(15)) || ',' || pg_temp.status_of(pg_temp.u(24)), 'completed,completed,completed');
  PERFORM pg_temp.expect('nor a reading a newer run reproduced (group 2 belongs to run B too)', pg_temp.status_of(pg_temp.u(2)), 'completed');
  PERFORM pg_temp.expect('but it does replace what only older runs stored (group 1)', pg_temp.status_of(pg_temp.u(1)), 'superseded');

  -- the runtime role: it stores a reading (the trigger records it) and can neither read the bookkeeping nor call the functions
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forensic_runtime') THEN
    rh := pg_temp.mk_run(tenant, col, e1, v1, '2026-01-20 08:00+00');
    PERFORM set_config('app.tenant_id', tenant, true);
    EXECUTE 'SET LOCAL ROLE forensic_runtime';
    INSERT INTO forensic.derived_artifacts (artifact_id, tenant_id, collection_id, evidence_id, version_id, run_id, artifact_type, media_type, processing_status, citation_locator, metadata)
    VALUES ('46000000-0000-4000-8000-000000000041', tenant, col, e1, v1, rh, ovw, 'application/json', 'completed', '{}'::jsonb, '{}'::jsonb) ON CONFLICT (artifact_id) DO NOTHING;
    denied := false;
    BEGIN
      PERFORM count(*) FROM forensic.run_artifacts;
    EXCEPTION WHEN insufficient_privilege THEN denied := true;
    END;
    PERFORM pg_temp.expect('the runtime role cannot read forensic.run_artifacts', denied::text, 'true');
    denied := false;
    BEGIN
      PERFORM forensic.supersede_replaced_artifacts(rh);
    EXCEPTION WHEN insufficient_privilege THEN denied := true;
    END;
    PERFORM pg_temp.expect('the runtime role cannot call the supersede function', denied::text, 'true');
    EXECUTE 'RESET ROLE';
    SELECT count(*) INTO n FROM forensic.run_artifacts WHERE run_id = rh AND artifact_id = '46000000-0000-4000-8000-000000000041';
    PERFORM pg_temp.expect('the reading stored by the runtime role was recorded for its run', n::text, '1');
  END IF;

  RAISE NOTICE 'migration_046_smoke_passed';
END
$$;

ROLLBACK;
