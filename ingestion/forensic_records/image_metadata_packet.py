"""What the worker stores for a picture when the image metadata switch is on (programme step MF-2a, docs/data/image-metadata-preregistration-20261126.md): ONE observation of contract
forensics.image-metadata/v1 with the fields the file states, the container facts, which metadata blocks were present, the indicators and the problems met, carrying the reading contract of MF-0 (tier UNMEASURED
until the sealed measurement is recorded, method, version, input SHA-256, candidate). Only fields are stored: no pixel data and no thumbnail bytes. Off unless FORENSIC_IMAGE_METADATA is set.

This file is the only thing between the reader (image_metadata.py, frozen for the sealed measurement) and the pipeline; it adds nothing to what the reader found.
"""
from __future__ import annotations

import os
import uuid
from pathlib import Path
from typing import Any

try:
    from ingestion.forensic_records.image_metadata import IMAGE_METADATA_CONTRACT, IMAGE_METADATA_VERSION, flatten, read_image_metadata
except ImportError:  # the worker image keeps the modules side by side
    from image_metadata import IMAGE_METADATA_CONTRACT, IMAGE_METADATA_VERSION, flatten, read_image_metadata

READING = ("What the picture file states about itself. Metadata is easily edited and is stripped by most platforms: an empty or odd field proves nothing, and nothing here says what happened. "
           "A time without a stated offset is a local time; a place is the position the file states, not where the picture was taken.")


def metadata_enabled() -> bool:
    return os.getenv("FORENSIC_IMAGE_METADATA", "false").strip().lower() in {"1", "true", "yes", "on"}


def _without_nul(value: Any) -> Any:
    """PostgreSQL's jsonb refuses the NUL character (\\u0000), which one stray PNG text value could carry: it would fail the whole row and, in the worker, the job. Every string is stored without it."""
    if isinstance(value, str):
        return value.replace("\x00", "")
    if isinstance(value, dict):
        return {_without_nul(k): _without_nul(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_without_nul(v) for v in value]
    return value


def image_metadata_packets(path: str | Path, context: dict[str, Any]) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """The observation of one picture (as a dict of MediaObservation fields) and a summary for the result metadata. The id derives from the source hash and the reader's version, so the same file and the
    same reader give the same id (a replay stores nothing twice) and a newer reader stores a reading of its own (migration 046 then replaces the older one)."""
    sha, source_file = str(context["source_sha256"]), str(context["source_file"])
    read = read_image_metadata(path)
    read = _without_nul(read)
    payload = {
        "metadata": read["fields"], "file": read["file"], "present": read["present"], "indicators": read["indicators"], "problems": read["problems"], "metadata_found": read["metadata_found"],
        "readable": read["readable"], "reading": READING,
        "reading_contract": {"family": "image_metadata_observation", "tier": "UNMEASURED", "method": "bounded-exif-xmp-iptc-icc-reader", "version": IMAGE_METADATA_VERSION, "input_sha256": sha,
                             "measured_error": None, "candidate": True},
        "parent_evidence_id": context.get("evidence_id"), "parent_version_id": context.get("version_id"), "manual_review_required": True,
    }
    warnings = ["The file states this; metadata is easily edited or stripped and does not show what happened: check against the picture"]
    if not read["readable"]:
        warnings.append("The file is not a picture this reader recognises (JPEG, PNG, TIFF or WebP)")
    item = {
        "observation_id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"{sha}:image-metadata:{IMAGE_METADATA_VERSION}")), "contract_version": IMAGE_METADATA_CONTRACT,
        "observation_type": "image_metadata_observation", "confidence": None, "citation_locator": {"source_file": source_file, "scope": "full_image"}, "payload": payload, "warnings": warnings,
    }
    summary = {"image_metadata_version": IMAGE_METADATA_VERSION, "readable": read["readable"], "metadata_found": read["metadata_found"], "field_count": len(flatten(read["fields"])), "problems": len(read["problems"])}
    return [item], summary
