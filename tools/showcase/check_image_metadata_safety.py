"""Gate MF2-M4 (hostile files) and the wild-file part of MF2-M2 / M8 for the image metadata reader (docs/data/image-metadata-preregistration-20261126.md).

  python check_image_metadata_safety.py hostile DIR      every hostile-* file in DIR: no crash, no read over 2 s, peak memory growth under 200 MB, and the refusals the mutation calls for are reported
  python check_image_metadata_safety.py wild DIR [DIR..] real pictures: no crash, no read over 2 s, no field without a source (compared with Pillow's own view of the file), and what the reader found
Prints counts and the failures; never prints the values of a real file's metadata, only field names and counts.
"""
from __future__ import annotations

import sys
import time
import tracemalloc
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from ingestion.forensic_records.image_metadata import flatten, read_image_metadata  # noqa: E402

MEMORY_LIMIT = 200 * 1024 * 1024


def hostile(root: Path) -> int:
    files = sorted(root.glob("hostile-*"))
    crashes = slow = heavy = 0
    expectation_failures: list[str] = []
    with_problem = 0
    for f in files:
        tracemalloc.start()
        started = time.monotonic()
        try:
            result = read_image_metadata(f)
        except BaseException as exc:      # the reader must not raise
            crashes += 1
            expectation_failures.append(f"{f.name}: raised {type(exc).__name__}")
            tracemalloc.stop()
            continue
        elapsed = time.monotonic() - started
        _, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()
        if elapsed > 2.0:
            slow += 1
            expectation_failures.append(f"{f.name}: {elapsed:.2f} s")
        if peak > MEMORY_LIMIT:
            heavy += 1
            expectation_failures.append(f"{f.name}: peak {peak // 1024 // 1024} MB")
        problems = " | ".join(result["problems"])
        if result["problems"]:
            with_problem += 1
        name = f.name
        if "-loop" in name and "loop" not in problems:
            expectation_failures.append(f"{name}: an IFD loop was not reported")
        if ("-count" in name or "-offset" in name or "huge-ascii" in name) and not result["problems"]:
            expectation_failures.append(f"{name}: an impossible count or offset was not reported")
        if "xmp-bomb" in name and "refused" not in problems:
            expectation_failures.append(f"{name}: the entity bomb was not refused")
        if "xmp-deep" in name and "XMP" not in problems:
            expectation_failures.append(f"{name}: the deep XMP was not reported")
        if name in ("hostile-empty.jpg", "hostile-noise.png") and result["readable"]:
            expectation_failures.append(f"{name}: reported readable")
        if "xmp-bomb" in name and "software" in result["fields"] and "xmp_creator_tool" in result["fields"]["software"]:
            expectation_failures.append(f"{name}: a value came out of the entity bomb")
    ok = crashes == 0 and slow == 0 and heavy == 0 and not expectation_failures
    print(f"{len(files)} hostile files; crashes {crashes}; reads over 2 s {slow}; peak memory over 200 MB {heavy}; reported a problem: {with_problem}")
    print(f"M4 -> {'MET' if ok else 'NOT MET'}")
    for line in expectation_failures[:20]:
        print("  fail:", line)
    return 0 if ok else 1


def wild(roots: list[Path]) -> int:
    from PIL import Image

    exts = {".jpg", ".jpeg", ".png", ".webp", ".tif", ".tiff"}
    files = [p for r in roots for p in sorted(r.rglob("*")) if p.suffix.lower() in exts]
    crashes = slow = unreadable = 0
    found = {"exif": 0, "xmp": 0, "iptc": 0, "icc": 0, "png_text": 0}
    unsourced: list[str] = []
    field_names: dict[str, int] = {}
    longest = 0.0
    for f in files:
        started = time.monotonic()
        try:
            result = read_image_metadata(f)
        except BaseException:
            crashes += 1
            continue
        elapsed = time.monotonic() - started
        longest = max(longest, elapsed)
        if elapsed > 2.0:
            slow += 1
        if not result["readable"]:
            unreadable += 1
        for k, v in result["present"].items():
            found[k] += 1 if v else 0
        flat = flatten(result["fields"])
        for k in flat:
            field_names[k] = field_names.get(k, 0) + 1
        beyond = [k for k in flat if k not in ("width", "height") and not k.startswith("icc.") and not k.startswith("png.text") and k != "software.png"]
        if beyond:
            # an independent view: Pillow must also see EXIF, or the raw bytes must carry an XMP packet or a Photoshop block
            try:
                with Image.open(f) as im:
                    has_exif = len(im.getexif()) > 0
                    has_ps = "photoshop" in im.info
            except Exception:
                has_exif = has_ps = False
            raw = f.read_bytes()[:400000]
            has_xmp = b"<x:xmpmeta" in raw or b"http://ns.adobe.com/xap/1.0/" in raw
            if not (has_exif or has_ps or has_xmp):
                unsourced.append(f"{f.name}: {beyond[:4]}")
    print(f"{len(files)} wild pictures; crashes {crashes}; reads over 2 s {slow} (longest {longest:.2f} s); not recognised as a picture {unreadable}")
    print("found:", found)
    print("field names read (count of pictures):", dict(sorted(field_names.items(), key=lambda kv: -kv[1])[:20]))
    print(f"M2 (wild) fields without any source in the file: {len(unsourced)} -> {'MET' if not unsourced and crashes == 0 and slow == 0 else 'NOT MET'}")
    for line in unsourced[:10]:
        print("  fail:", line)
    return 0 if not unsourced and crashes == 0 and slow == 0 else 1


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "hostile":
        sys.exit(hostile(Path(sys.argv[2])))
    if mode == "wild":
        sys.exit(wild([Path(p) for p in sys.argv[2:]]))
    print(__doc__)
    sys.exit(2)
