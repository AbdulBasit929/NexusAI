package main

import (
	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
)

var _ = Describe("The video overview of one video", func() {
	probe := map[string]any{"kind": "video_overview_probe_observation", "readable": "true", "duration_seconds": 5400.0, "width": 1280.0, "height": 720.0, "fps": 25.0,
		"container": "mov", "video_codec": "h264", "has_audio": "false", "tier": "UNMEASURED"}

	It("answers with the counts, the covered share, the cut and the plate coverage statement", func() {
		rows := []map[string]any{
			probe,
			{"kind": "video_motion_interval_observation", "start_seconds": 10.0, "end_seconds": 40.0},
			{"kind": "video_motion_interval_observation", "start_seconds": 100.0, "end_seconds": 130.0},
			{"kind": "video_shot_cut_observation", "at_seconds": 70.0, "score": 0.612},
		}
		coverage := map[string]any{"video_seconds": 5400.0, "frames_read": int32(300), "frames_per_second_read": 0.056, "reads_needed_for_a_plate": int32(2),
			"stopped_at_time_budget": "true", "execution_state": "resource_stopped", "plate_groups_found": 4.0, "coverage_note": "300 of 300 planned frames were read"}

		got := shapeVideoOverview("e-1", rows, coverage)

		Expect(got["available"]).To(BeTrue())
		overview := got["overview"].(map[string]any)
		Expect(overview["readable"]).To(BeTrue())
		Expect(overview["motion_interval_count"]).To(Equal(2))
		Expect(overview["motion_covered_seconds"]).To(Equal(60.0))
		Expect(overview["motion_covered_fraction"]).To(Equal(0.0111))
		Expect(overview["shot_cut_count"]).To(Equal(1))
		Expect(overview["duration_seconds"]).To(Equal(5400.0))
		Expect(overview["has_audio"]).To(BeFalse())
		Expect(overview["tier"]).To(Equal("UNMEASURED"))
		Expect(got["motion_intervals"].([]map[string]any)[1]["start_seconds"]).To(Equal(100.0))
		Expect(got["shot_cuts"].([]map[string]any)[0]).To(Equal(map[string]any{"at_seconds": 70.0, "score": 0.612}))
		plate := got["plate_coverage"].(map[string]any)
		Expect(plate["frames_read"]).To(Equal(300.0))
		Expect(plate["reads_needed_for_a_plate"]).To(Equal(2.0))
		Expect(plate["stopped_at_time_budget"]).To(BeTrue())
		Expect(plate["coverage_note"]).To(HavePrefix("300 of 300"))
		Expect(got["needs_review"]).To(BeTrue())
	})

	It("says how many detections a stored cut stands for and when the last fired, and leaves older cuts as one", func() {
		rows := []map[string]any{
			probe,
			{"kind": "video_shot_cut_observation", "at_seconds": 14.0, "score": 0.339, "run_detections": 27.0, "run_end_seconds": 19.8},
			{"kind": "video_shot_cut_observation", "at_seconds": 30.0, "score": 0.4, "run_detections": 1.0, "run_end_seconds": 30.0},
			{"kind": "video_shot_cut_observation", "at_seconds": 34.12, "score": 0.33},
		}
		cuts := shapeVideoOverview("e-4", rows, nil)["shot_cuts"].([]map[string]any)
		Expect(cuts).To(HaveLen(3))
		Expect(cuts[0]).To(Equal(map[string]any{"at_seconds": 14.0, "score": 0.339, "detections": 27, "end_seconds": 19.8}))
		Expect(cuts[1]).To(Equal(map[string]any{"at_seconds": 30.0, "score": 0.4}))
		Expect(cuts[2]).To(Equal(map[string]any{"at_seconds": 34.12, "score": 0.33}))
	})

	It("invents nothing for a video that has no overview and no plate statement", func() {
		got := shapeVideoOverview("e-2", nil, nil)
		Expect(got["available"]).To(BeFalse())
		Expect(got["overview"]).To(BeNil())
		Expect(got["plate_coverage"]).To(BeNil())
		Expect(got["motion_intervals"]).To(BeEmpty())
		Expect(got["shot_cuts"]).To(BeEmpty())
	})

	It("lists an unreadable file with its reason and no invented numbers", func() {
		got := shapeVideoOverview("e-3", []map[string]any{{"kind": "video_overview_probe_observation", "readable": "false", "reason": "the file is empty (zero bytes)"}}, nil)
		Expect(got["available"]).To(BeTrue())
		overview := got["overview"].(map[string]any)
		Expect(overview["readable"]).To(BeFalse())
		Expect(overview["unreadable_reason"]).To(ContainSubstring("empty"))
		Expect(overview).NotTo(HaveKey("duration_seconds"))
		Expect(overview).NotTo(HaveKey("motion_covered_fraction"))
	})

	It("shows the plate coverage of a video the overview never saw, without calling the overview available", func() {
		got := shapeVideoOverview("e-4", nil, map[string]any{"video_seconds": 90.0, "coverage_note": "x", "execution_state": "complete_results"})
		Expect(got["available"]).To(BeFalse())
		Expect(got["plate_coverage"]).NotTo(BeNil())
	})

	It("ignores an interval that ends before it starts", func() {
		got := shapeVideoOverview("e-5", []map[string]any{probe, {"kind": "video_motion_interval_observation", "start_seconds": 50.0, "end_seconds": 40.0}}, nil)
		Expect(got["overview"].(map[string]any)["motion_interval_count"]).To(Equal(0))
	})
})
