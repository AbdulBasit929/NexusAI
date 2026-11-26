package main

// The video overview of one video evidence item (programme step MF-1, docs/data/video-overview-preregistration-20261125.md): what the worker stored when FORENSIC_VIDEO_OVERVIEW was on (a probe, the intervals
// in which the picture changes and the cuts between shots, contract forensics.video-overview/v1) and what the plate reader says about how much of the video it read. Read only: it queries the stored artifacts
// and the evidence item of one video in one collection; it writes nothing and invents nothing (a video without an overview answers available=false). Every number is a measurement of the picture that a person
// has to check, never a statement about people or events.

import (
	"errors"
	"math"
	"net/http"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"
)

const videoOverviewReading = "Measurements of the picture, not statements about people or events: the intervals say where the picture changes and the cuts where it changes abruptly. Check them against the video."

func videoOverviewHandler(db *pgxpool.Pool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			writeError(w, http.StatusMethodNotAllowed, errors.New("method not allowed"))
			return
		}
		if db == nil {
			writeError(w, http.StatusServiceUnavailable, errors.New("FORENSIC_DATABASE_URL is not configured"))
			return
		}
		evidenceID := strings.TrimSpace(r.PathValue("evidence_id"))
		if evidenceID == "" {
			writeError(w, http.StatusBadRequest, errors.New("evidence_id is required"))
			return
		}
		scope, err := bindForensicScope(r, r.URL.Query().Get("tenant_id"), r.URL.Query().Get("collection_id"), "", "")
		if err != nil {
			writeScopeError(w, err)
			return
		}
		if scope.CollectionID == "" {
			writeError(w, http.StatusBadRequest, errors.New("collection_id is required for the video overview"))
			return
		}
		artifacts, err := queryRows(r.Context(), db, scope.TenantID, `
SELECT d.metadata ->> 'observation_type' AS kind,
       (d.metadata -> 'observation' ->> 'start_seconds')::double precision AS start_seconds,
       (d.metadata -> 'observation' ->> 'end_seconds')::double precision AS end_seconds,
       (d.citation_locator ->> 'timestamp_seconds')::double precision AS at_seconds,
       (d.metadata -> 'observation' ->> 'score')::double precision AS score,
       (d.metadata -> 'observation' ->> 'run_detections')::double precision AS run_detections,
       (d.metadata -> 'observation' ->> 'run_end_seconds')::double precision AS run_end_seconds,
       d.metadata -> 'observation' ->> 'readable' AS readable,
       d.metadata -> 'observation' ->> 'reason' AS reason,
       (d.metadata -> 'observation' ->> 'duration_seconds')::double precision AS duration_seconds,
       (d.metadata -> 'observation' ->> 'width')::double precision AS width,
       (d.metadata -> 'observation' ->> 'height')::double precision AS height,
       (d.metadata -> 'observation' ->> 'fps')::double precision AS fps,
       d.metadata -> 'observation' ->> 'container' AS container,
       d.metadata -> 'observation' ->> 'video_codec' AS video_codec,
       d.metadata -> 'observation' ->> 'has_audio' AS has_audio,
       d.metadata -> 'observation' -> 'reading_contract' ->> 'tier' AS tier
FROM forensic.derived_artifacts d
WHERE d.tenant_id = $1 AND d.collection_id = $2 AND d.evidence_id = $3::uuid
  AND d.artifact_type = 'forensics.video-overview/v1' AND d.processing_status = 'completed'
ORDER BY (d.citation_locator ->> 'timestamp_seconds')::double precision NULLS FIRST, d.created_at`,
			scope.TenantID, scope.CollectionID, evidenceID)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		}
		// the plate reader's statement is stored under video_anpr_v4 by the production worker image and under video_anpr_v2 by the repository's own pipeline: either is read
		coverageRows, err := queryRows(r.Context(), db, scope.TenantID, `
SELECT (x.v #>> '{coverage,source_duration_seconds}')::double precision AS video_seconds,
       (x.v ->> 'frames_base')::double precision AS frames_read,
       (x.v ->> 'effective_frames_per_second')::double precision AS frames_per_second_read,
       (x.v ->> 'support_required')::double precision AS reads_needed_for_a_plate,
       x.v #>> '{coverage,resource_stop}' AS stopped_at_time_budget,
       x.v ->> 'execution_state' AS execution_state,
       (x.v ->> 'group_count')::double precision AS plate_groups_found,
       x.v ->> 'coverage_note' AS coverage_note
FROM (
  SELECT coalesce(e.metadata #> '{media_processing,metadata,video_anpr_v4}', e.metadata #> '{media_processing,metadata,video_anpr_v2}') AS v
  FROM forensic.evidence_items e
  WHERE e.tenant_id = $1 AND e.collection_id = $2 AND e.evidence_id = $3::uuid AND e.modality = 'video'
) x
WHERE x.v IS NOT NULL AND x.v -> 'coverage' IS NOT NULL`,
			scope.TenantID, scope.CollectionID, evidenceID)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		}
		var coverage map[string]any
		if len(coverageRows) > 0 {
			coverage = coverageRows[0]
		}
		writeJSON(w, http.StatusOK, shapeVideoOverview(evidenceID, artifacts, coverage))
	}
}

// overviewNumber reads a number the database driver may return as any of several numeric types; ok is false for NULL.
func overviewNumber(value any) (float64, bool) {
	switch typed := value.(type) {
	case float64:
		return typed, true
	case float32:
		return float64(typed), true
	case int:
		return float64(typed), true
	case int32:
		return float64(typed), true
	case int64:
		return float64(typed), true
	default:
		return 0, false
	}
}

func overviewRound(value float64, places int) float64 {
	factor := math.Pow(10, float64(places))
	return math.Round(value*factor) / factor
}

// shapeVideoOverview turns the stored rows of one video into the answer of the route. artifacts are the overview observations (probe, motion intervals, shot cuts) and coverage the plate reader's own statement
// about how much of the video it read (nil when it has none). It is a pure function: the same rows give the same answer.
func shapeVideoOverview(evidenceID string, artifacts []map[string]any, coverage map[string]any) map[string]any {
	out := map[string]any{"evidence_id": evidenceID, "available": false, "overview": nil, "motion_intervals": []map[string]any{}, "shot_cuts": []map[string]any{},
		"plate_coverage": nil, "needs_review": true, "reading": videoOverviewReading}
	intervals := []map[string]any{}
	cuts := []map[string]any{}
	var probe map[string]any
	covered := 0.0
	for _, row := range artifacts {
		switch stringValueAny(row["kind"]) {
		case "video_overview_probe_observation":
			probe = row
		case "video_motion_interval_observation":
			start, okStart := overviewNumber(row["start_seconds"])
			end, okEnd := overviewNumber(row["end_seconds"])
			if okStart && okEnd && end >= start {
				intervals = append(intervals, map[string]any{"start_seconds": overviewRound(start, 2), "end_seconds": overviewRound(end, 2), "duration_seconds": overviewRound(end-start, 2)})
				covered += end - start
			}
		case "video_shot_cut_observation":
			at, ok := overviewNumber(row["at_seconds"])
			if ok {
				cut := map[string]any{"at_seconds": overviewRound(at, 2)}
				if score, okScore := overviewNumber(row["score"]); okScore {
					cut["score"] = overviewRound(score, 3)
				}
				// a cut stored by the worker that merges close detections stands for several: how many fired and when the last one did (older stored cuts have neither and stand for one)
				if detections, okDetections := overviewNumber(row["run_detections"]); okDetections && detections > 1 {
					cut["detections"] = int(detections)
					if end, okEnd := overviewNumber(row["run_end_seconds"]); okEnd && end >= at {
						cut["end_seconds"] = overviewRound(end, 2)
					}
				}
				cuts = append(cuts, cut)
			}
		}
	}
	if probe != nil || len(intervals) > 0 || len(cuts) > 0 {
		out["available"] = true
		out["motion_intervals"] = intervals
		out["shot_cuts"] = cuts
		overview := map[string]any{"readable": stringValueAny(probe["readable"]) == "true", "motion_interval_count": len(intervals), "motion_covered_seconds": overviewRound(covered, 2), "shot_cut_count": len(cuts)}
		if reason := stringValueAny(probe["reason"]); reason != "" {
			overview["unreadable_reason"] = reason
		}
		if duration, ok := overviewNumber(probe["duration_seconds"]); ok && duration > 0 {
			overview["duration_seconds"] = overviewRound(duration, 2)
			overview["motion_covered_fraction"] = overviewRound(covered/duration, 4)
		}
		for _, key := range []string{"width", "height", "fps"} {
			if v, ok := overviewNumber(probe[key]); ok {
				overview[key] = overviewRound(v, 3)
			}
		}
		for _, key := range []string{"container", "video_codec", "tier"} {
			if v := stringValueAny(probe[key]); v != "" {
				overview[key] = v
			}
		}
		if v := stringValueAny(probe["has_audio"]); v != "" {
			overview["has_audio"] = v == "true"
		}
		out["overview"] = overview
	}
	if coverage != nil {
		plate := map[string]any{"coverage_note": stringValueAny(coverage["coverage_note"]), "execution_state": stringValueAny(coverage["execution_state"]),
			"stopped_at_time_budget": stringValueAny(coverage["stopped_at_time_budget"]) == "true"}
		for key, name := range map[string]string{"video_seconds": "video_seconds", "frames_read": "frames_read", "frames_per_second_read": "frames_per_second_read",
			"reads_needed_for_a_plate": "reads_needed_for_a_plate", "plate_groups_found": "plate_groups_found"} {
			if v, ok := overviewNumber(coverage[key]); ok {
				plate[name] = overviewRound(v, 3)
			}
		}
		out["plate_coverage"] = plate
	}
	return out
}
