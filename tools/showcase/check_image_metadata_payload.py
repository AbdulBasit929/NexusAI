"""MF2-M7: only fields are stored. Over every picture of a set, the stored observation payload is JSON (no bytes), small, and holds no key that could carry pixels or a thumbnail."""
import json
import sys
from pathlib import Path

sys.path.insert(0, "/repo")
from ingestion.forensic_records.image_metadata import flatten
from ingestion.forensic_records.image_metadata_packet import image_metadata_packets

sizes = []
suspect = set()
files = sorted(p for p in Path(sys.argv[1]).iterdir() if p.suffix.lower() in (".jpg", ".png", ".tif", ".webp") and p.name.startswith("mm-"))
for p in files:
    items, _ = image_metadata_packets(p, {"source_sha256": "a" * 64, "source_file": p.name, "evidence_id": "e", "version_id": "v"})
    text = json.dumps(items[0]["payload"], ensure_ascii=False)       # raises on bytes
    sizes.append(len(text.encode("utf-8")))
    for key, value in flatten(items[0]["payload"]).items():
        if isinstance(value, str) and len(value) > 2000:
            suspect.add(key)
        if any(segment.lower() in ("thumbnail_bytes", "thumbnail_data", "pixels", "pixel_data", "data", "blob", "image_data", "bytes") for segment in key.split(".")):
            suspect.add(key)
print(f"{len(files)} pictures; stored payload bytes: min {min(sizes)}, median {sorted(sizes)[len(sizes) // 2]}, max {max(sizes)}; suspect keys or long strings: {sorted(suspect)}")
print("M7 ->", "MET" if max(sizes) < 20000 and not suspect else "NOT MET")
