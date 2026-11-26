"""Fixture for the rehearsal of the metadata-only backfill (db/forensic_records/ops/image_metadata_backfill/Rehearse-ImageMetadataBackfill.ps1).

Builds, under --out, a made-up spool laid out like the real one (objects/<scope>/<hash[:2]>/<hash>), a seed.sql that registers the pictures as evidence of tenant 'bf-smoke' (case 'c1', one more in case 'c2') through the
normal registration trigger (so versions and storage objects exist as they do live), and expect.json with what the rehearsal must find. The pictures are the planted ones of tools/showcase/build_image_metadata_set.py.

Case c1: five readable pictures (JPEG, PNG, TIFF, WebP and a stripped JPEG), one whose original was changed after it was recorded (same size), one whose original is not in the spool, one whose storage is not marked
verified, and one that already has a metadata observation. Case c2: one picture that must never be touched when c1 is backfilled.
"""
from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_image_metadata_set as gen  # noqa: E402

SCOPE = "b" * 64
TENANT = "bf-smoke"


def main() -> int:
    out = Path(sys.argv[1])
    spool = out / "spool"
    spool.mkdir(parents=True, exist_ok=True)
    seed: list[str] = []
    expect: dict = {"emitted": [], "skipped": {}, "preexisting": None, "other_case": None}
    counter = [0]

    def evidence(case: str, name: str, data: bytes, fmt: str, retain: bool = True, verified: bool = True, tamper: bool = False, truth: dict | None = None) -> str:
        counter[0] += 1
        n = counter[0]
        sha = hashlib.sha256(data).hexdigest()
        if retain:
            target = spool / "objects" / SCOPE / sha[:2] / sha
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(bytes([data[0] ^ 1]) + data[1:] if tamper else data)
        eid = f"00000000-0000-4000-8000-{n:012d}"
        meta = {"request_id": "bf", "storage_layout_version": "sha256-scope-v1", "storage_scope_key": SCOPE, "storage_write_once": "true" if verified else "false"}
        if verified:
            meta["storage_integrity_state"] = "verified"
        ext = {"JPEG": "jpg", "PNG": "png", "TIFF": "tif", "WEBP": "webp"}[fmt]
        seed.append(
            "INSERT INTO forensic.evidence_items (evidence_id, tenant_id, collection_id, case_id, user_id, original_filename, source_file, content_type, extension, size_bytes, sha256, modality, detected_type, "
            "classifier_confidence, processing_route, processing_status, raw_storage_ref, metadata) VALUES "
            f"('{eid}', '{TENANT}', '{case}', 'k1', 'bf-user', '{name}', '{name}', 'image/{ext}', '{ext}', {len(data)}, '{sha}', 'image', 'image', 1, 'unified_media_worker', 'completed', "
            f"'forensic-spool://sha256-scope-v1/{SCOPE}/{sha}', '{json.dumps(meta)}'::jsonb);")
        return eid

    for label, (seed_no, index, fmt) in {"good.jpg": (3, 0, "JPEG"), "good.png": (3, 3, "PNG"), "good.tif": (3, 4, "TIFF"), "good.webp": (3, 5, "WEBP")}.items():
        data, truth, _ = gen.plant(seed_no, index, fmt)
        eid = evidence("c1", label, data, fmt, truth=truth)
        expect["emitted"].append({"evidence_id": eid, "file": label, "make": truth.get("camera.make"), "model": truth.get("camera.model"), "width": truth["width"], "metadata_found": True})
    stripped = gen.stripped(3, "JPEG")
    eid = evidence("c1", "stripped.jpg", stripped, "JPEG")
    expect["emitted"].append({"evidence_id": eid, "file": "stripped.jpg", "make": None, "model": None, "width": 64, "metadata_found": False})

    tampered, _, _ = gen.plant(4, 0, "JPEG")
    expect["skipped"]["tampered.jpg"] = "SHA-256"
    evidence("c1", "tampered.jpg", tampered, "JPEG", tamper=True)
    gone, _, _ = gen.plant(4, 1, "JPEG")
    expect["skipped"]["missing.jpg"] = "not in the spool"
    evidence("c1", "missing.jpg", gone, "JPEG", retain=False)
    unverified, _, _ = gen.plant(4, 2, "JPEG")
    expect["skipped"]["unverified.jpg"] = "verified and write-once"
    evidence("c1", "unverified.jpg", unverified, "JPEG", verified=False)

    pre, _, _ = gen.plant(5, 0, "JPEG")
    pre_id = evidence("c1", "has-observation.jpg", pre, "JPEG")
    expect["preexisting"] = pre_id
    seed.append(
        "DO $$ DECLARE v uuid; r uuid := gen_random_uuid(); BEGIN "
        f"SELECT current_version_id INTO v FROM forensic.evidence_items WHERE evidence_id = '{pre_id}'; "
        f"INSERT INTO forensic.processing_runs (run_id, tenant_id, collection_id, evidence_id, version_id, run_kind, pipeline_id, idempotency_key, status, requested_at, input_sha256) VALUES (r, '{TENANT}', 'c1', '{pre_id}', v, 'ingest', 'bf-seed', 'bf-seed:' || r::text, 'succeeded', now(), repeat('a', 64)); "
        f"INSERT INTO forensic.derived_artifacts (artifact_id, tenant_id, collection_id, evidence_id, version_id, run_id, artifact_type, media_type, processing_status, citation_locator, metadata) VALUES "
        f"(gen_random_uuid(), '{TENANT}', 'c1', '{pre_id}', v, r, 'forensics.image-metadata/v1', 'application/json', 'completed', '{{\"scope\":\"full_image\"}}'::jsonb, "
        "'{\"observation_type\":\"image_metadata_observation\",\"observation\":{\"readable\":true,\"metadata_found\":true,\"file\":{\"format\":\"JPEG\",\"width\":1,\"height\":1},\"metadata\":{\"camera\":{\"make\":\"EARLIER\"}},\"indicators\":{},\"problems\":[],\"reading_contract\":{\"tier\":\"UNMEASURED\",\"version\":\"v-earlier\"}}}'::jsonb); END $$;")

    other, other_truth, _ = gen.plant(6, 0, "JPEG")
    expect["other_case"] = evidence("c2", "other-case.jpg", other, "JPEG")
    # a copy of good.jpg (the same bytes) registered in the other case: its content id is the one good.jpg's observation gets, so it must be stored under an id of its own (found on the first live apply)
    good_data, _, _ = gen.plant(3, 0, "JPEG")
    expect["copy_of_good"] = {"evidence_id": evidence("c2", "copy-of-good.jpg", good_data, "JPEG"), "file": "copy-of-good.jpg", "sha256": hashlib.sha256(good_data).hexdigest()}

    (out / "seed.sql").write_text("\n".join(seed) + "\n", encoding="utf-8")
    (out / "expect.json").write_text(json.dumps(expect, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"{counter[0]} pictures registered in the seed; {len(expect['emitted'])} expected to be written, {len(expect['skipped'])} to be skipped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
