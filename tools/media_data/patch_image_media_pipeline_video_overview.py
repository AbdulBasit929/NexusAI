#!/usr/bin/env python3
"""Patch of the production worker image's own media_pipeline.py for the video overview (docs/data/video-overview-preregistration-20261125.md, programme step MF-1).

    python patch_image_media_pipeline_video_overview.py <image media_pipeline.py> <output>

The image's file is an older build than the repository's, so the repository's file is never copied over it. This patch makes two edits, each anchored on text that must occur EXACTLY ONCE, else nothing is
written and the exit code is 1:
 1. just before the video result is built, the overview is run when the switch FORENSIC_VIDEO_OVERVIEW is on (default off) and its observations (contract forensics.video-overview/v1) are added; a failure of the
    overview never loses what was read before it and is stated in the limitations;
 2. the video result's metadata carries the overview's state (NOT_RUN, COMPLETE_RESULTS, COMPLETE_ZERO_RESULTS or FAILED).
With the switch off the behaviour of the image is unchanged except for the extra metadata key.
"""
import sys

path_in, path_out = sys.argv[1], sys.argv[2]
text = open(path_in, "rb").read().decode("utf-8")
if "\r\n" in text:
    raise SystemExit("the image file has CRLF line endings; this patch expects LF")
if "video_overview" in text:
    raise SystemExit("the image file already mentions video_overview; nothing was written")


def replace(old: str, new: str) -> None:
    global text
    if text.count(old) != 1:
        raise SystemExit(f"anchor found {text.count(old)} times, expected once: {old[:80]!r}")
    text = text.replace(old, new)


replace('''        finally:
            cleanup_sampled_frames(frames)
        return MediaProcessResult(
            modality="video",''', '''        finally:
            cleanup_sampled_frames(frames)
        video_overview_state = "NOT_RUN"
        try:
            from video_overview import overview_enabled, overview_packets
            if overview_enabled():
                overview_items, overview_summary = overview_packets(path, context)
                observations.extend(MediaObservation(**item) for item in overview_items)
                video_overview_state = "COMPLETE_RESULTS" if overview_summary.get("readable") else "COMPLETE_ZERO_RESULTS"
        except Exception as exc:   # the overview is additional: its failure never loses the readings above
            video_overview_state = "FAILED"
            limitations.append(f"video overview failed: {type(exc).__name__}")
        return MediaProcessResult(
            modality="video",''')

replace('''            metadata={"sampled_frame_count": len(frames), ''', '''            metadata={"video_overview": video_overview_state, "sampled_frame_count": len(frames), ''')

import ast

ast.parse(text)
open(path_out, "wb").write(text.encode("utf-8"))
print("patched:", path_out)
