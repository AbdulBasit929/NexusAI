#!/usr/bin/env python3
"""Measures the cost of the video overview on the one-hour 720p video (docs/data/video-overview-preregistration-20261125.md, gate MF1-B): probe, motion index, shot cuts, clock (one reading a minute),
proxy and thumbnails at every shot start of one hour of 1280x720 video, in at most 20 minutes with 4 threads and at most 2 GB of memory (median of three; run the container three times).

    docker run --rm --network none --cpus 4 --memory 2048m --entrypoint python -v <repo>:/repo:ro -v <budget dir>:/budget -v <work>:/work nexusai-media-eval:latest \
        /repo/tools/showcase/measure_budget.py --video /budget/budget/budget.mp4 --truth /budget/budget/budget.truth.json

The memory limit of the container is the test: a run that finishes inside it used at most that much (the peak of the container's cgroup is printed too, when the system gives it). The time is the wall time of
all parts together; the parts are printed so that the slowest can be seen.
"""
import argparse
import json
import os
import sys
import time

sys.path.insert(0, "/repo/ingestion/forensic_records")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "ingestion", "forensic_records"))

import video_overview as vo  # noqa: E402


def cgroup_peak_mb():
    for path in ("/sys/fs/cgroup/memory.peak", "/sys/fs/cgroup/memory/memory.max_usage_in_bytes"):
        try:
            return round(int(open(path).read().strip()) / 1048576.0)
        except (OSError, ValueError):
            continue
    return None


def rss_mb():
    """Largest resident set (RSS, page cache not included) of this process and of its largest child (ffmpeg, tesseract), in MB. The container's cgroup peak includes the file cache of the 1 GB video it reads."""
    import resource

    own = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024.0
    child = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 1024.0
    return round(own), round(child)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--video", required=True)
    parser.add_argument("--truth", required=True)
    parser.add_argument("--work", default="/work")
    args = parser.parse_args()
    truth = json.load(open(args.truth))
    os.makedirs(os.path.join(args.work, "thumbs"), exist_ok=True)
    timings = {}

    def timed(name, fn):
        t0 = time.perf_counter()
        out = fn()
        timings[name] = round(time.perf_counter() - t0, 1)
        print(f"  {name:22} {timings[name]:7.1f} s", flush=True)
        return out

    t_all = time.perf_counter()
    probe = timed("probe", lambda: vo.probe_video(args.video))
    print(f"video {probe['width']}x{probe['height']} {probe['fps']} fps {probe['duration_seconds']:.0f} s", flush=True)
    motion = timed("motion index", lambda: vo.motion_index(args.video))
    cuts = timed("shot cuts", lambda: vo.shot_cuts_window(args.video))
    box = tuple(truth["clock_box_xywh"])
    samples = timed("clock (1 per minute)", lambda: vo.read_clock_samples(args.video, box, every_seconds=60.0))
    analysis = vo.analyse_clock(samples, truth["clock"]["start_time_of_day_s"])
    proxy = timed("proxy", lambda: vo.make_proxy(args.video, os.path.join(args.work, "proxy.mp4")))
    starts = [0.0] + [c["seconds"] for c in cuts["cuts"]]
    thumbs = timed("thumbnails", lambda: vo.thumbnails_at(args.video, starts, os.path.join(args.work, "thumbs")))
    total = time.perf_counter() - t_all
    print(f"TOTAL {total:.0f} s = {total / 60:.1f} min for {probe['duration_seconds'] / 60:.0f} min of video | gate: at most 20 min and 2 GB | resident memory: this process {rss_mb()[0]} MB, largest child process {rss_mb()[1]} MB (RSS) | cgroup peak incl. file cache {cgroup_peak_mb()} MB")
    exact = sum(1 for s in samples if s["shown_seconds_of_day"] is not None)
    print(f"motion intervals {motion['interval_count']} (truth {len(truth['intervals'])}), cuts found {len(cuts['cuts'])} (planted hard cuts {len(truth['hard_cut_frames'])}), clock readable {exact}/{len(samples)}, "
          f"clock jumps found {len(analysis['jumps'])} (planted {len(truth['clock']['jumps'])}), proxy ratio {proxy['duration_ratio']}, thumbnails decodable {sum(t['decodable'] for t in thumbs)}/{len(thumbs)}")


if __name__ == "__main__":
    main()
