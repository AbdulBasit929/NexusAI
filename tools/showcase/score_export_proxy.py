#!/usr/bin/env python3
"""Scores clip export, proxy and thumbnails of ingestion/forensic_records/video_overview.py (docs/data/video-overview-preregistration-20261125.md: gates V-F and MF1-T).

    docker run --rm --network none --entrypoint python -v <repo>:/repo:ro -v <scenes>:/scenes:ro -v <work>:/work nexusai-media-eval:latest /repo/tools/showcase/score_export_proxy.py --scenes /scenes --ids ...

V-F: every exported clip decodes, its frame count equals the requested interval, the source SHA-256 in the manifest is the source's and is unchanged by the export, and the output SHA-256 in the manifest equals the
file's (30 exports required). MF1-T: every proxy decodes with a duration within 0.5% of the source, and a decodable thumbnail exists at every shot start (100%). Dev scenes only until the sealed run.
"""
import argparse
import json
import os
import random
import shutil
import sys

sys.path.insert(0, "/repo/ingestion/forensic_records")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "ingestion", "forensic_records"))

import video_overview as vo  # noqa: E402


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenes", required=True)
    parser.add_argument("--ids", required=True)
    parser.add_argument("--work", default="/work")
    parser.add_argument("--per-scene", type=int, default=4)
    parser.add_argument("--seed", type=int, default=20261125)
    args = parser.parse_args()
    rng = random.Random(args.seed)
    args.work = os.path.join(args.work, "run")          # a subfolder: the folder given may be a mount point that cannot be removed
    shutil.rmtree(args.work, ignore_errors=True)
    os.makedirs(args.work)
    n = ok = bad_decode = bad_frames = bad_source = bad_output = 0
    problems = []
    for sid in args.ids.split(","):
        src = os.path.join(args.scenes, sid, "motion.mp4")
        truth = json.load(open(os.path.join(args.scenes, sid, "motion.truth.json")))
        before = vo.file_sha256(src)
        for k in range(args.per_scene):
            length = round(rng.uniform(2.0, 20.0), 1)
            start = round(rng.uniform(0.0, truth["duration_s"] - length - 1.0), 1)
            dst = os.path.join(args.work, f"{sid}-{k}.mp4")
            n += 1
            try:
                m = vo.export_clip(src, start, start + length, dst)
            except Exception as exc:       # an export that fails is a failure of the gate
                problems.append((sid, k, start, length, f"exception: {exc}"))
                continue
            good = True
            if not m["decodes"]:
                bad_decode += 1
                good = False
            if not m["frame_count_matches"]:
                bad_frames += 1
                good = False
                problems.append((sid, k, start, length, f"frames {m['output_frames']} expected {m['expected_frames']}"))
            if m["source_sha256"] != before or vo.file_sha256(src) != before:
                bad_source += 1
                good = False
            if m["output_sha256"] != vo.file_sha256(dst):
                bad_output += 1
                good = False
            ok += good
    print(f"EXPORT {ok}/{n} exports pass (decode failures {bad_decode}, frame-count mismatches {bad_frames}, source hash problems {bad_source}, output hash problems {bad_output})")
    for p in problems[:8]:
        print("  ", p)
    proxies = proxies_ok = thumbs = thumbs_ok = 0
    worst = 0.0
    for sid in args.ids.split(","):
        src = os.path.join(args.scenes, sid, "cuts.mp4")
        if not os.path.exists(src):
            continue
        truth = json.load(open(os.path.join(args.scenes, sid, "cuts.truth.json")))
        proxy = vo.make_proxy(src, os.path.join(args.work, f"{sid}-proxy.mp4"))
        proxies += 1
        deviation = abs((proxy["duration_ratio"] or 0) - 1.0)
        worst = max(worst, deviation)
        proxies_ok += bool(proxy["decodes"] and deviation <= 0.005)
        starts = [s["start_frame"] / truth["fps"] for s in truth["shots"]]
        for t in vo.thumbnails_at(src, starts, os.path.join(args.work, f"{sid}-thumbs")):
            thumbs += 1
            thumbs_ok += t["decodable"]
    print(f"PROXY {proxies_ok}/{proxies} proxies decode with a duration within 0.5% (worst deviation {100 * worst:.3f}%) | THUMBNAILS {thumbs_ok}/{thumbs} decodable at shot starts")


if __name__ == "__main__":
    main()
