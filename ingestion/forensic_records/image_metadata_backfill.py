"""Metadata-only backfill of pictures that are already stored (programme step MF-2a, docs/data/image-metadata-results-20261126.md, section 5).

A picture added before the metadata read was switched on has no forensics.image-metadata/v1 observation, so it is missing from analyst.v_image_files. Reprocessing it would re-run every reading (OCR, plates, vectors).
This tool reads ONLY the metadata, with the same code the worker uses (image_metadata_packet), and writes nothing itself: it turns a list of pictures into ONE reviewable SQL transaction that an operator applies with psql
as the table owner (the way the layout registry is applied). Per picture the SQL records a processing run (kind 'extract', pipeline 'image-metadata-backfill', a deterministic id and idempotency key so applying the
same file twice stores nothing twice), the observation exactly as the worker would store it, the run's completion (which fires migration 046's bookkeeping) and an audit line. Nothing is deleted, no existing reading is
touched, no original is opened for writing.

Safety: an original is located ONLY from the storage URI recorded for its evidence version (forensic-spool://sha256-scope-v1/<scope>/<hash>), at <spool>/objects/<scope>/<hash[:2]>/<hash>, must not be a symbolic link,
must stay inside <spool>/objects, must be marked verified and write-once like the worker requires, and its SHA-256 and size are checked against the record before a byte of it is interpreted. A picture that fails any check is
SKIPPED and listed with the reason; nothing is guessed. The input is one JSON object per line (see targets_sql in tools/dev/live-window/17-backfill-image-metadata.sh); the output is SQL on stdout and a JSON summary on stderr.

  python image_metadata_backfill.py --spool-root /data/forensic/spool --operator "operator:media-session" --approval "owner, chat 2026-11-26" < rows.jsonl > backfill.sql
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import uuid
from pathlib import Path
from typing import Any

try:
    from ingestion.forensic_records.image_metadata import IMAGE_METADATA_VERSION
    from ingestion.forensic_records.image_metadata_packet import image_metadata_packets
except ImportError:  # the worker image keeps the modules side by side
    from image_metadata import IMAGE_METADATA_VERSION
    from image_metadata_packet import image_metadata_packets

PIPELINE_ID = "image-metadata-backfill"
URI = re.compile(r"^forensic-spool://sha256-scope-v1/([0-9a-f]{64})/([0-9a-f]{64})$")
SHA = re.compile(r"^[0-9a-f]{64}$")
UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")


class Skip(Exception):
    """A picture that cannot be read safely; the message is the reason that goes into the summary."""


def object_path(spool_root: Path, storage_uri: str, sha256: str) -> Path:
    """The path of a retained original, from its storage URI only, with the worker's checks (no symbolic link, inside objects/, the URI's hash is the record's hash)."""
    match = URI.fullmatch(storage_uri or "")
    if match is None:
        raise Skip("the storage URI is not a content-addressed spool URI")
    scope, content_hash = match.groups()
    if content_hash != sha256:
        raise Skip("the storage URI names a different hash than the evidence record")
    root = spool_root.resolve(strict=True) / "objects"
    candidate = root / scope / content_hash[:2] / content_hash
    try:
        if candidate.is_symlink():
            raise Skip("the original is a symbolic link")
        resolved = candidate.resolve(strict=True)
    except FileNotFoundError:
        raise Skip("the original is not in the spool")
    except OSError as exc:      # for example the spool is not readable by this user: a reason, never a crash
        raise Skip(f"the original cannot be read here ({exc.strerror or type(exc).__name__})")
    if not resolved.is_relative_to(root):
        raise Skip("the original resolves outside the spool")
    return resolved


def verify_original(path: Path, sha256: str, size_bytes: int | None) -> None:
    """The SHA-256 (and size, when recorded) of the file must equal the record before the file is interpreted; read in blocks, never fully in memory."""
    digest = hashlib.sha256()
    total = 0
    try:
        with path.open("rb") as handle:
            for block in iter(lambda: handle.read(1 << 20), b""):
                digest.update(block)
                total += len(block)
    except OSError as exc:
        raise Skip(f"the original cannot be read here ({exc.strerror or type(exc).__name__})")
    if size_bytes is not None and total != int(size_bytes):
        raise Skip(f"the original has {total} bytes, the record says {size_bytes}")
    if digest.hexdigest() != sha256:
        raise Skip("the original's SHA-256 differs from the record")


def q(text: Any) -> str:
    """A SQL string literal (standard_conforming_strings is set on in the file); None is NULL."""
    if text is None:
        return "NULL"
    return "'" + str(text).replace("'", "''") + "'"


def qj(value: Any) -> str:
    return q(json.dumps(value, ensure_ascii=False, sort_keys=True)) + "::jsonb"


def picture_sql(row: dict[str, Any], item: dict[str, Any], summary: dict[str, Any], operator: str, approval: str) -> str:
    t, c, e, v, sha = row["tenant_id"], row["collection_id"], row["evidence_id"], row["version_id"], row["sha256"]
    run_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"{PIPELINE_ID}:{t}:{c}:{e}:{v}:{IMAGE_METADATA_VERSION}"))
    key = f"{PIPELINE_ID}:{e}:{v}:{IMAGE_METADATA_VERSION}"
    scoped_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"{v}:{item['observation_id']}"))      # the same formula as media_artifact_scope.scoped_artifact_id
    payload = item["payload"]
    artifact_metadata = {
        "observation_id": item["observation_id"], "observation_contract": item["contract_version"], "observation_type": item["observation_type"], "observation": payload, "candidate": payload.get("candidate"),
        "crop": None, "face_crop": None, "processor": PIPELINE_ID, "processor_revision": IMAGE_METADATA_VERSION, "source_truth_state": "derived_technical_observation",
    }
    run_metadata = {"backfill": True, "approval": approval, "reader_version": IMAGE_METADATA_VERSION, "original_filename": row.get("original_filename")}
    audit = {"evidence_id": e, "version_id": v, "run_id": run_id, "observation_id": item["observation_id"], "reader_version": IMAGE_METADATA_VERSION, "approval": approval,
             "metadata_found": summary["metadata_found"], "readable": summary["readable"], "problems": summary["problems"]}
    return "\n".join([
        f"-- {row.get('original_filename')}  ({e})",
        "INSERT INTO forensic.processing_runs (run_id, tenant_id, collection_id, evidence_id, version_id, run_kind, pipeline_id, pipeline_revision, adapter_id, adapter_revision, parameters, idempotency_key, status, attempt_count,",
        "  requested_by, requested_at, started_at, input_sha256, output_manifest, metadata)",
        f"VALUES ({q(run_id)}, {q(t)}, {q(c)}, {q(e)}, {q(v)}, 'extract', {q(PIPELINE_ID)}, {q(IMAGE_METADATA_VERSION)}, 'image_metadata', {q(IMAGE_METADATA_VERSION)}, {qj({'switch': 'metadata only; no other reading is run'})},",
        f"  {q(key)}, 'running', 1, {q(operator)}, now(), now(), {q(sha)}, '{{}}'::jsonb, {qj(run_metadata)})",
        "ON CONFLICT (tenant_id, collection_id, idempotency_key) DO NOTHING;",
        # The artifact id is a content id (the file's hash and the reader version), the same for every copy of the same bytes. Like the worker (media_artifact_scope.resolve_media_artifact_id) a copy that lives in
        # another evidence version gets an id of its own, uuid5(version id : content id); without this the second copy's insert is ignored by ON CONFLICT and that picture ends up with a run and no observation
        # (found on the first live apply: 6 of 146 pictures are copies of a picture in another case).
        "INSERT INTO forensic.derived_artifacts (artifact_id, tenant_id, collection_id, evidence_id, version_id, run_id, artifact_type, media_type, processing_status, confidence, citation_locator, metadata, warnings)",
        f"SELECT CASE WHEN EXISTS (SELECT 1 FROM forensic.derived_artifacts x WHERE x.artifact_id = {q(item['observation_id'])}::uuid AND x.version_id <> {q(v)}::uuid) THEN {q(scoped_id)}::uuid ELSE {q(item['observation_id'])}::uuid END, "
        f"{q(t)}, {q(c)}, {q(e)}::uuid, {q(v)}::uuid, {q(run_id)}::uuid, {q(item['contract_version'])}, 'application/json', 'completed', NULL, {qj(item['citation_locator'])}, {qj(artifact_metadata)}, {qj(list(item['warnings']))}",
        "ON CONFLICT (artifact_id) DO NOTHING;",
        f"UPDATE forensic.processing_runs SET status = 'succeeded', completed_at = now(), output_manifest = jsonb_build_object('observation_count', (SELECT count(*) FROM forensic.derived_artifacts d WHERE d.run_id = {q(run_id)}::uuid), 'backfill', true) WHERE run_id = {q(run_id)} AND status = 'running';",
        "INSERT INTO forensic.records_audit_log (tenant_id, user_id, action, collection_id, file_id, batch_id, details)",
        f"SELECT {q(t)}, {q(operator)}, 'media.backfill.image_metadata', {q(c)}, NULL, NULL, {qj(audit)} || jsonb_build_object('stored_artifact_id', (SELECT d.artifact_id FROM forensic.derived_artifacts d WHERE d.run_id = {q(run_id)}::uuid AND d.artifact_type = {q(item['contract_version'])} LIMIT 1))",
        f"WHERE NOT EXISTS (SELECT 1 FROM forensic.records_audit_log a WHERE a.tenant_id = {q(t)} AND a.action = 'media.backfill.image_metadata' AND a.details ->> 'run_id' = {q(run_id)});",
        "",
    ])


def build(rows: list[dict[str, Any]], spool_root: Path, operator: str, approval: str, limit: int | None = None) -> tuple[str, dict[str, Any]]:
    """The SQL for the pictures that can be read safely, and a summary with every skipped picture and its reason."""
    statements: list[str] = []
    skipped: list[dict[str, str]] = []
    formats: dict[str, int] = {}
    found = with_problems = 0
    for row in rows:
        if limit is not None and len(statements) >= limit:
            break
        try:
            for field in ("tenant_id", "collection_id", "evidence_id", "version_id", "sha256", "storage_uri"):
                if not row.get(field):
                    raise Skip(f"the record has no {field}")
            if not SHA.fullmatch(row["sha256"]) or not UUID.fullmatch(row["evidence_id"]) or not UUID.fullmatch(row["version_id"]):
                raise Skip("an identifier or hash in the record is malformed")
            if row.get("immutability_state") != "verified" or row.get("write_once") is not True:
                raise Skip("the retained original is not marked verified and write-once")
            path = object_path(spool_root, row["storage_uri"], row["sha256"])
            verify_original(path, row["sha256"], row.get("size_bytes"))
            items, summary = image_metadata_packets(path, {"source_sha256": row["sha256"], "source_file": row.get("original_filename") or row["evidence_id"], "evidence_id": row["evidence_id"], "version_id": row["version_id"]})
        except Skip as exc:
            skipped.append({"evidence_id": str(row.get("evidence_id")), "file": str(row.get("original_filename")), "reason": str(exc)})
            continue
        statements.append(picture_sql(row, items[0], summary, operator, approval))
        formats[str(items[0]["payload"]["file"].get("format"))] = formats.get(str(items[0]["payload"]["file"].get("format")), 0) + 1
        found += 1 if summary["metadata_found"] else 0
        with_problems += 1 if summary["problems"] else 0
    header = [
        f"-- Metadata-only backfill of pictures already stored: reader {IMAGE_METADATA_VERSION}, {len(statements)} pictures, {len(skipped)} skipped. Operator {operator}; approval: {approval}.",
        "-- One transaction. Idempotent: run ids, idempotency keys and artifact ids are deterministic and every insert is ON CONFLICT DO NOTHING. Review, then apply with psql as the table owner.",
        "SET standard_conforming_strings = on;",
        "BEGIN;",
        "",
    ]
    sql = "\n".join(header + statements + ["COMMIT;", ""])
    summary = {"reader_version": IMAGE_METADATA_VERSION, "pictures_in_list": len(rows), "emitted": len(statements), "skipped": skipped, "formats": formats, "metadata_found": found, "with_problems": with_problems}
    return sql, summary


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--spool-root", required=True)
    ap.add_argument("--operator", required=True)
    ap.add_argument("--approval", required=True, help="who approved this backfill and where (recorded in the run and the audit line)")
    ap.add_argument("--limit", type=int)
    args = ap.parse_args(argv)
    rows = [json.loads(line) for line in sys.stdin if line.strip()]
    sql, summary = build(rows, Path(args.spool_root), args.operator, args.approval, args.limit)
    sys.stdout.write(sql)
    sys.stderr.write(json.dumps(summary, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
