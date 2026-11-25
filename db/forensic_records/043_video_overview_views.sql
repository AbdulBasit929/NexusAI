-- Migration 043: analyst views over the video overview (programme step MF-1, docs/data/video-overview-preregistration-20261125.md) and over how much of a video the plate reader read.
--
-- Why. With FORENSIC_VIDEO_OVERVIEW on, the worker stores, for a video, one probe observation, one observation per motion interval and one per shot cut (contract forensics.video-overview/v1, in
-- forensic.derived_artifacts like every machine reading). A question such as "when does anything move in night-3.mp4" or "how many minutes of video are in this case" cannot be answered from the JSON by a model writing
-- SQL without getting the paths wrong; a view with named, described columns lets it be `SELECT start_seconds, end_seconds FROM analyst.v_video_motion_intervals WHERE original_filename = 'night-3.mp4'`. The plate
-- reader also states how much of a video it read (a long video is read coarse to fine inside a time budget); view 4 exposes that statement so that an answer about plates in a video can say "read 31 of 90 minutes".
-- Nothing is interpreted here: every row is one machine measurement of the picture ("the picture changed here"), never a statement about what moved or who, with its method and the fact that a person has to check
-- it (needs_review). The tier of the reading contract (MF-0) is shown as stored: UNMEASURED until the sealed measurement of the pre-registration is recorded.
--
-- What is added (four views; nothing existing changes; no table is touched; no data is written):
--   * analyst.v_video_overview          one row per video that has been through the overview: whether the file could be read (and why not), duration, size, frame rate, container, sound, and how many motion intervals
--                                       and shot cuts were found and what share of the video the motion intervals cover.
--   * analyst.v_video_motion_intervals  one row per interval in which the picture changed: start and end in seconds from the start of the video.
--   * analyst.v_video_shot_cuts         one row per point at which the picture changes abruptly and stays changed (a cut between two shots): the second of the first frame of the new shot.
--   * analyst.v_video_plate_coverage    one row per video the plate reader processed: the length of the video, how many frames were read, at what rate, how many reads a plate needed to become a group, whether the run
--                                       stopped at its time budget, and the reader's own sentence about it.
--
-- Same scope as every analyst view (tenant and collection from the transaction settings), same role (forensic_analyst_ro gets SELECT on each new view only). Additive and idempotent.
-- Apply by hand on a retained database: ops/043_video_overview_views/preflight.sql first, verify.sql after; rollback.sql drops the four views (they hold no data). The Ask engine learns the views only when its
-- catalogue is regenerated; this migration does not change it. Needs migration 017 (the analyst schema and role) and the evidence and artifact tables.
BEGIN;

CREATE OR REPLACE VIEW analyst.v_video_motion_intervals AS
SELECT
  d.evidence_id,
  e.original_filename,
  (d.metadata -> 'observation' ->> 'start_seconds')::numeric AS start_seconds,
  (d.metadata -> 'observation' ->> 'end_seconds')::numeric AS end_seconds,
  round(((d.metadata -> 'observation' ->> 'end_seconds')::numeric) - ((d.metadata -> 'observation' ->> 'start_seconds')::numeric), 2) AS duration_seconds,
  d.metadata -> 'observation' -> 'reading_contract' ->> 'method' AS method,
  d.metadata -> 'observation' -> 'reading_contract' ->> 'tier' AS tier,
  true AS needs_review,
  d.created_at
FROM forensic.derived_artifacts d
JOIN forensic.evidence_items e
  ON e.tenant_id = d.tenant_id AND e.collection_id = d.collection_id AND e.evidence_id = d.evidence_id
WHERE d.artifact_type = 'forensics.video-overview/v1'
  AND d.metadata ->> 'observation_type' = 'video_motion_interval_observation'
  AND e.modality = 'video'
  AND d.processing_status = 'completed'
  AND d.tenant_id = current_setting('app.tenant_id', true)
  AND d.collection_id = current_setting('app.collection_id', true);

CREATE OR REPLACE VIEW analyst.v_video_shot_cuts AS
SELECT
  d.evidence_id,
  e.original_filename,
  (d.citation_locator ->> 'timestamp_seconds')::numeric AS at_seconds,
  (d.metadata -> 'observation' ->> 'score')::numeric AS score,
  d.metadata -> 'observation' -> 'reading_contract' ->> 'method' AS method,
  d.metadata -> 'observation' -> 'reading_contract' ->> 'tier' AS tier,
  true AS needs_review,
  d.created_at
FROM forensic.derived_artifacts d
JOIN forensic.evidence_items e
  ON e.tenant_id = d.tenant_id AND e.collection_id = d.collection_id AND e.evidence_id = d.evidence_id
WHERE d.artifact_type = 'forensics.video-overview/v1'
  AND d.metadata ->> 'observation_type' = 'video_shot_cut_observation'
  AND e.modality = 'video'
  AND d.processing_status = 'completed'
  AND d.tenant_id = current_setting('app.tenant_id', true)
  AND d.collection_id = current_setting('app.collection_id', true);

CREATE OR REPLACE VIEW analyst.v_video_overview AS
SELECT
  e.evidence_id,
  e.original_filename,
  (p.payload ->> 'readable')::boolean AS readable,
  p.payload ->> 'reason' AS unreadable_reason,
  (p.payload ->> 'duration_seconds')::numeric AS duration_seconds,
  (p.payload ->> 'width')::integer AS width_pixels,
  (p.payload ->> 'height')::integer AS height_pixels,
  (p.payload ->> 'fps')::numeric AS frames_per_second,
  p.payload ->> 'container' AS container,
  p.payload ->> 'video_codec' AS video_codec,
  (p.payload ->> 'has_audio')::boolean AS has_audio,
  coalesce(m.intervals, 0)::integer AS motion_interval_count,
  round(coalesce(m.covered, 0), 2) AS motion_covered_seconds,
  CASE WHEN (p.payload ->> 'duration_seconds')::numeric > 0 THEN round(coalesce(m.covered, 0) / (p.payload ->> 'duration_seconds')::numeric, 4) END AS motion_covered_fraction,
  coalesce(c.cuts, 0)::integer AS shot_cut_count,
  p.payload -> 'reading_contract' ->> 'tier' AS tier,
  true AS needs_review,
  p.created_at
FROM forensic.evidence_items e
JOIN LATERAL (
  SELECT d.metadata -> 'observation' AS payload, d.created_at
  FROM forensic.derived_artifacts d
  WHERE d.tenant_id = e.tenant_id AND d.collection_id = e.collection_id AND d.evidence_id = e.evidence_id
    AND d.artifact_type = 'forensics.video-overview/v1'
    AND d.metadata ->> 'observation_type' = 'video_overview_probe_observation'
    AND d.processing_status = 'completed'
  ORDER BY d.created_at DESC
  LIMIT 1
) p ON true
LEFT JOIN LATERAL (
  SELECT count(*) AS intervals, sum(((d.metadata -> 'observation' ->> 'end_seconds')::numeric) - ((d.metadata -> 'observation' ->> 'start_seconds')::numeric)) AS covered
  FROM forensic.derived_artifacts d
  WHERE d.tenant_id = e.tenant_id AND d.collection_id = e.collection_id AND d.evidence_id = e.evidence_id
    AND d.artifact_type = 'forensics.video-overview/v1' AND d.metadata ->> 'observation_type' = 'video_motion_interval_observation' AND d.processing_status = 'completed'
) m ON true
LEFT JOIN LATERAL (
  SELECT count(*) AS cuts
  FROM forensic.derived_artifacts d
  WHERE d.tenant_id = e.tenant_id AND d.collection_id = e.collection_id AND d.evidence_id = e.evidence_id
    AND d.artifact_type = 'forensics.video-overview/v1' AND d.metadata ->> 'observation_type' = 'video_shot_cut_observation' AND d.processing_status = 'completed'
) c ON true
WHERE e.modality = 'video'
  AND e.tenant_id = current_setting('app.tenant_id', true)
  AND e.collection_id = current_setting('app.collection_id', true);

CREATE OR REPLACE VIEW analyst.v_video_plate_coverage AS
SELECT
  e.evidence_id,
  e.original_filename,
  (e.metadata #>> '{media_processing,metadata,video_anpr_v2,coverage,source_duration_seconds}')::numeric AS video_seconds,
  (e.metadata #>> '{media_processing,metadata,video_anpr_v2,frames_base}')::integer AS frames_read,
  (e.metadata #>> '{media_processing,metadata,video_anpr_v2,effective_frames_per_second}')::numeric AS frames_per_second_read,
  (e.metadata #>> '{media_processing,metadata,video_anpr_v2,support_required}')::integer AS reads_needed_for_a_plate,
  coalesce((e.metadata #>> '{media_processing,metadata,video_anpr_v2,coverage,resource_stop}')::boolean, false) AS stopped_at_time_budget,
  e.metadata #>> '{media_processing,metadata,video_anpr_v2,execution_state}' AS execution_state,
  (e.metadata #>> '{media_processing,metadata,video_anpr_v2,group_count}')::integer AS plate_groups_found,
  e.metadata #>> '{media_processing,metadata,video_anpr_v2,coverage_note}' AS coverage_note,
  true AS needs_review,
  e.created_at
FROM forensic.evidence_items e
WHERE e.modality = 'video'
  AND e.metadata #> '{media_processing,metadata,video_anpr_v2,coverage}' IS NOT NULL
  AND e.tenant_id = current_setting('app.tenant_id', true)
  AND e.collection_id = current_setting('app.collection_id', true);

COMMENT ON VIEW analyst.v_video_overview IS
  'One row per video that went through the video overview: whether the file could be read (and why not), its length, size, frame rate, container and sound, how many motion intervals and shot cuts were found and what share of the video the motion intervals cover. Use it for questions about how long a video is, how much of it has anything moving, or how many shots it has. A measurement of the picture that needs review: never a statement about people or events.';
COMMENT ON VIEW analyst.v_video_motion_intervals IS
  'Intervals of a video in which the picture changes, one row each, with start and end in seconds from the start of the video. Use it to find when anything happens in a long recording or to skip the quiet parts. It says the picture changed, not what moved. Needs review.';
COMMENT ON VIEW analyst.v_video_shot_cuts IS
  'Points at which the picture of a video changes abruptly and stays changed (a cut from one shot to another), one row each, with the second of the first frame of the new shot. Dissolves and fades are mostly not found. Needs review.';
COMMENT ON VIEW analyst.v_video_plate_coverage IS
  'How much of each video the number plate reader read: the length of the video, the frames read and the rate, how many reads one plate needed to count as a group, whether the run stopped at its time budget, and the reader''s sentence about it. Use it with v_plate_reads to say how far a plate answer reaches (a plate that is not found may not have been looked for in the unread part).';

DO $$
DECLARE
  d record;
BEGIN
  FOR d IN SELECT * FROM (VALUES
      ('v_video_overview', 'evidence_id', 'Identifier of the video evidence item.'),
      ('v_video_overview', 'original_filename', 'File name of the video as it was added.'),
      ('v_video_overview', 'readable', 'True when the container could be read; false when the file is empty, cut off, corrupt or not a video (see unreadable_reason).'),
      ('v_video_overview', 'unreadable_reason', 'Why the file could not be read; empty for a readable video.'),
      ('v_video_overview', 'duration_seconds', 'Length of the video in seconds (frames over frame rate).'),
      ('v_video_overview', 'width_pixels', 'Picture width in pixels.'),
      ('v_video_overview', 'height_pixels', 'Picture height in pixels.'),
      ('v_video_overview', 'frames_per_second', 'Frame rate of the video.'),
      ('v_video_overview', 'container', 'Container format, for example mov or matroska.'),
      ('v_video_overview', 'video_codec', 'Video codec, for example h264.'),
      ('v_video_overview', 'has_audio', 'True when the file also has an audio track.'),
      ('v_video_overview', 'motion_interval_count', 'How many intervals in which the picture changes were found.'),
      ('v_video_overview', 'motion_covered_seconds', 'Total seconds covered by those intervals.'),
      ('v_video_overview', 'motion_covered_fraction', 'Share of the video covered by motion intervals, 0 to 1; a small value means a mostly static recording.'),
      ('v_video_overview', 'shot_cut_count', 'How many cuts between shots were found.'),
      ('v_video_overview', 'tier', 'The reading tier of the stored measurement: UNMEASURED until its accuracy has been recorded.'),
      ('v_video_overview', 'needs_review', 'True: a measurement that a person must check (always true).'),
      ('v_video_overview', 'created_at', 'When the overview was stored, UTC.'),
      ('v_video_motion_intervals', 'evidence_id', 'Identifier of the video evidence item.'),
      ('v_video_motion_intervals', 'original_filename', 'File name of the video as it was added.'),
      ('v_video_motion_intervals', 'start_seconds', 'Second of the video at which the picture starts to change.'),
      ('v_video_motion_intervals', 'end_seconds', 'Second of the video at which the picture stops changing.'),
      ('v_video_motion_intervals', 'duration_seconds', 'Length of the interval in seconds.'),
      ('v_video_motion_intervals', 'method', 'The method that produced the interval.'),
      ('v_video_motion_intervals', 'tier', 'The reading tier of the measurement: UNMEASURED until its accuracy has been recorded.'),
      ('v_video_motion_intervals', 'needs_review', 'True: a measurement that a person must check (always true).'),
      ('v_video_motion_intervals', 'created_at', 'When the interval was stored, UTC.'),
      ('v_video_shot_cuts', 'evidence_id', 'Identifier of the video evidence item.'),
      ('v_video_shot_cuts', 'original_filename', 'File name of the video as it was added.'),
      ('v_video_shot_cuts', 'at_seconds', 'Second of the video of the first frame of the new shot.'),
      ('v_video_shot_cuts', 'score', 'Share of the picture that changed at the cut, 0 to 1.'),
      ('v_video_shot_cuts', 'method', 'The method that found the cut.'),
      ('v_video_shot_cuts', 'tier', 'The reading tier of the measurement: UNMEASURED until its accuracy has been recorded.'),
      ('v_video_shot_cuts', 'needs_review', 'True: a measurement that a person must check (always true).'),
      ('v_video_shot_cuts', 'created_at', 'When the cut was stored, UTC.'),
      ('v_video_plate_coverage', 'evidence_id', 'Identifier of the video evidence item.'),
      ('v_video_plate_coverage', 'original_filename', 'File name of the video as it was added.'),
      ('v_video_plate_coverage', 'video_seconds', 'Length of the video in seconds.'),
      ('v_video_plate_coverage', 'frames_read', 'How many frames the plate reader read in its main pass.'),
      ('v_video_plate_coverage', 'frames_per_second_read', 'Frames read per second of video: a low value means the video was read sparsely.'),
      ('v_video_plate_coverage', 'reads_needed_for_a_plate', 'How many reads of one plate were needed to make a plate group (3 normally, 2 when the video was read sparsely).'),
      ('v_video_plate_coverage', 'stopped_at_time_budget', 'True when the run stopped because its time budget ended.'),
      ('v_video_plate_coverage', 'execution_state', 'The reader''s own state for the run, for example complete_results or resource_stopped.'),
      ('v_video_plate_coverage', 'plate_groups_found', 'How many plate groups the run produced.'),
      ('v_video_plate_coverage', 'coverage_note', 'The reader''s sentence on how much of the video it read.'),
      ('v_video_plate_coverage', 'needs_review', 'True: a model candidate that a person must check (always true).'),
      ('v_video_plate_coverage', 'created_at', 'When the evidence item was added, UTC.')
    ) AS t(view_name, column_name, description)
  LOOP
    EXECUTE format('COMMENT ON COLUMN analyst.%I.%I IS %L', d.view_name, d.column_name, d.description);
  END LOOP;
END
$$;

REVOKE ALL ON analyst.v_video_overview, analyst.v_video_motion_intervals, analyst.v_video_shot_cuts, analyst.v_video_plate_coverage FROM PUBLIC;
GRANT SELECT ON analyst.v_video_overview, analyst.v_video_motion_intervals, analyst.v_video_shot_cuts, analyst.v_video_plate_coverage TO forensic_analyst_ro;
COMMIT;
