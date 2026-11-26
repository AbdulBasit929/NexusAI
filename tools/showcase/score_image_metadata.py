"""Scores the image metadata reader on a planted set (docs/data/image-metadata-preregistration-20261126.md, gates MF2-M1, M2, M3, M5 on planted pictures, and M2 on stripped ones).

  python score_image_metadata.py DIR              (DIR holds manifest.json and the pictures built by build_image_metadata_set.py)
Prints, per gate, the counts and the first failures (file, field, read, planted). The truth and the reader share no code. Nothing here changes the reader.
"""
from __future__ import annotations

import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from ingestion.forensic_records.image_metadata import flatten, read_image_metadata  # noqa: E402

GPS_TOLERANCE = 1e-6
STRUCTURAL = {"width", "height"}


def equal(path: str, read, planted) -> bool:
    if isinstance(planted, float) or isinstance(read, float):
        if not isinstance(read, (int, float)) or not isinstance(planted, (int, float)):
            return False
        tolerance = GPS_TOLERANCE if path in ("gps.latitude", "gps.longitude") else max(1e-9, abs(planted) * 1e-9)
        return abs(read - planted) <= tolerance
    return read == planted


def main() -> int:
    root = Path(sys.argv[1])
    manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
    planted = [f for f in manifest["files"] if f["kind"] == "planted"]
    stripped = [f for f in manifest["files"] if f["kind"] == "stripped"]
    fields_total = fields_wrong = invented_total = 0
    utc_expected = utc_wrong = utc_invented = 0
    ind_total = ind_wrong = 0
    gps_total = gps_wrong = 0
    failures: dict[str, list] = {"M1": [], "M2": [], "M3": [], "M5": [], "M9": []}
    slow = 0
    for entry in planted:
        started = time.monotonic()
        result = read_image_metadata(root / entry["file"])
        if time.monotonic() - started > 2.0:
            slow += 1
        flat = flatten(result["fields"])
        truth = entry["truth"]
        note = truth.get("_gps_note")             # amendment A3: a GPS block with only the version id is silent, one with other tags and no position is named
        if note in ("stub", "partial"):
            gps_total += 1
            named = any("GPS" in p for p in result["problems"])
            if named != (note == "partial"):
                gps_wrong += 1
                failures["M9"].append((entry["file"], note, "a GPS problem was reported" if named else "no GPS problem was reported", "silent" if note == "stub" else "named"))
        for path, value in truth.items():
            if path.startswith("_"):
                continue
            fields_total += 1
            read = flat.get(path)
            if path.startswith("time.") and path.endswith(".utc"):
                utc_expected += 1
                if not equal(path, read, value):
                    utc_wrong += 1
                    failures["M3"].append((entry["file"], path, read, value))
            if not equal(path, read, value):
                fields_wrong += 1
                failures["M1"].append((entry["file"], path, read, value))
        for path, value in flat.items():
            if path not in truth:
                invented_total += 1
                failures["M2"].append((entry["file"], path, value, None))
                if path.startswith("time.") and path.endswith(".utc"):
                    utc_invented += 1
                    failures["M3"].append((entry["file"], path, value, "not planted"))
        for name, expected in entry["indicators"].items():
            ind_total += 1
            got = result["indicators"].get(name)
            if got != expected:
                ind_wrong += 1
                failures["M5"].append((entry["file"], name, got, expected))
    stripped_invented = 0
    stripped_found = 0
    for entry in stripped:
        result = read_image_metadata(root / entry["file"])
        flat = flatten(result["fields"])
        extra = [k for k in flat if k not in STRUCTURAL]
        if extra or result["metadata_found"]:
            stripped_found += 1
            failures["M2"].append((entry["file"], "stripped", extra or "metadata_found", None))
        stripped_invented += len(extra)
    print(f"{len(planted)} planted pictures, {len(stripped)} stripped; reads over 2 s: {slow}")
    print(f"M1 planted fields read back equal: {fields_total - fields_wrong}/{fields_total}  -> {'MET' if fields_wrong == 0 else 'NOT MET'}")
    print(f"M2 invented fields: planted set {invented_total}, stripped files with anything beyond the size {stripped_found} (fields {stripped_invented})  -> {'MET' if invented_total == 0 and stripped_found == 0 else 'NOT MET'}")
    print(f"M3 time semantics: UTC instants right {utc_expected - utc_wrong}/{utc_expected}, UTC without a planted offset {utc_invented}  -> {'MET' if utc_wrong == 0 and utc_invented == 0 else 'NOT MET'}")
    print(f"M5 indicators right: {ind_total - ind_wrong}/{ind_total}  -> {'MET' if ind_wrong == 0 else 'NOT MET'}")
    print(f"M9 GPS stubs silent and partial GPS blocks named: {gps_total - gps_wrong}/{gps_total}  -> {'MET' if gps_wrong == 0 and gps_total > 0 else 'NOT MET'}")
    for gate, rows in failures.items():
        for row in rows[:12]:
            print(f"  {gate} fail:", row)
        if len(rows) > 12:
            print(f"  {gate} ... and {len(rows) - 12} more")
    return 0 if not any(failures.values()) and slow == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
