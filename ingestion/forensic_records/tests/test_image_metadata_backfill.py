"""Unit tests of the metadata-only backfill tool (ingestion/forensic_records/image_metadata_backfill.py). The database side is rehearsed by tools/media_data/Rehearse-ImageMetadataBackfill.ps1.
Run: python -m unittest ingestion.forensic_records.tests.test_image_metadata_backfill (in the media evaluation image)."""
from __future__ import annotations

import hashlib
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "tools" / "showcase"))

import build_image_metadata_set as gen  # noqa: E402
from ingestion.forensic_records import image_metadata_backfill as bf  # noqa: E402

SCOPE = "a" * 64


def retain(spool: Path, data: bytes) -> str:
    """Lay a picture out the way the spool does and return its hash."""
    sha = hashlib.sha256(data).hexdigest()
    target = spool / "objects" / SCOPE / sha[:2] / sha
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
    return sha


def row(sha: str, n: int, name: str = "photo.jpg", size: int | None = None, state: str = "verified", write_once: bool = True) -> dict:
    return {"tenant_id": "t1", "collection_id": "c1", "evidence_id": f"00000000-0000-4000-8000-{n:012d}", "version_id": f"11111111-1111-4111-8111-{n:012d}", "sha256": sha, "size_bytes": size,
            "original_filename": name, "storage_uri": f"forensic-spool://sha256-scope-v1/{SCOPE}/{sha}", "immutability_state": state, "write_once": write_once}


class Paths(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.spool = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_an_original_is_found_only_by_its_content_address_and_must_match_its_record(self):
        data, _, _ = gen.plant(1, 0, "JPEG")
        sha = retain(self.spool, data)
        r = row(sha, 1)
        path = bf.object_path(self.spool, r["storage_uri"], sha)
        bf.verify_original(path, sha, len(data))
        self.assertEqual(path.read_bytes(), data)
        other = hashlib.sha256(b"x").hexdigest()
        for uri, why in ((r["storage_uri"].replace("forensic-spool", "file"), "not a content-addressed"), (f"forensic-spool://sha256-scope-v1/{SCOPE}/{other}", "different hash"),
                         (f"forensic-spool://sha256-scope-v1/{SCOPE}/../../etc/passwd", "not a content-addressed"), ("", "not a content-addressed")):
            with self.assertRaises(bf.Skip) as ctx:
                bf.object_path(self.spool, uri, sha)
            self.assertIn(why, str(ctx.exception))
        with self.assertRaises(bf.Skip):       # a file that is not there
            bf.object_path(self.spool, f"forensic-spool://sha256-scope-v1/{SCOPE}/{other}", other)
        with self.assertRaises(bf.Skip) as ctx:  # a record that is wrong about the size, and one that is wrong about the hash
            bf.verify_original(path, sha, len(data) + 1)
        self.assertIn("bytes", str(ctx.exception))
        with self.assertRaises(bf.Skip) as ctx:
            bf.verify_original(path, other, len(data))
        self.assertIn("SHA-256", str(ctx.exception))

    def test_an_unreadable_spool_is_a_reason_not_a_crash(self):
        # found on the live plan run: the spool is owned by the worker's user and a different user gets "permission denied"
        from unittest import mock

        data, _, _ = gen.plant(6, 0, "JPEG")
        sha = retain(self.spool, data)
        uri = f"forensic-spool://sha256-scope-v1/{SCOPE}/{sha}"
        with mock.patch.object(Path, "is_symlink", side_effect=PermissionError(13, "Permission denied")):
            with self.assertRaises(bf.Skip) as ctx:
                bf.object_path(self.spool, uri, sha)
        self.assertIn("cannot be read here", str(ctx.exception))
        path = bf.object_path(self.spool, uri, sha)
        with mock.patch.object(Path, "open", side_effect=PermissionError(13, "Permission denied")):
            with self.assertRaises(bf.Skip) as ctx:
                bf.verify_original(path, sha, len(data))
        self.assertIn("cannot be read here", str(ctx.exception))
        rows = [row(sha, 1, "a.jpg", len(data))]
        with mock.patch.object(Path, "is_symlink", side_effect=PermissionError(13, "Permission denied")):
            sql, summary = bf.build(rows, self.spool, "operator:test", "owner, chat")
        self.assertEqual((summary["emitted"], len(summary["skipped"])), (0, 1))
        self.assertIn("COMMIT;", sql)

    def test_a_symbolic_link_in_the_spool_is_refused(self):
        data, _, _ = gen.plant(2, 0, "JPEG")
        sha = hashlib.sha256(data).hexdigest()
        real = self.spool / "outside.bin"
        real.write_bytes(data)
        link = self.spool / "objects" / SCOPE / sha[:2] / sha
        link.parent.mkdir(parents=True)
        try:
            link.symlink_to(real)
        except (OSError, NotImplementedError):
            self.skipTest("symbolic links are not available here")
        with self.assertRaises(bf.Skip) as ctx:
            bf.object_path(self.spool, f"forensic-spool://sha256-scope-v1/{SCOPE}/{sha}", sha)
        self.assertIn("symbolic link", str(ctx.exception))


class Build(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.spool = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_good_pictures_become_sql_and_every_other_one_is_skipped_with_its_reason(self):
        good1, _, _ = gen.plant(3, 0, "JPEG")
        good2, _, _ = gen.plant(3, 3, "PNG")
        tampered, _, _ = gen.plant(3, 4, "TIFF")
        sha1, sha2, sha3 = retain(self.spool, good1), retain(self.spool, good2), retain(self.spool, tampered)
        (self.spool / "objects" / SCOPE / sha3[:2] / sha3).write_bytes(bytes([tampered[0] ^ 1]) + tampered[1:])   # one byte changed after it was recorded (same size)
        missing = hashlib.sha256(b"never retained").hexdigest()
        rows = [row(sha1, 1, "O'Brien ü.jpg", len(good1)), row(sha2, 2, "b.png", len(good2)), row(sha3, 3, "tampered.tif", len(tampered)), row(missing, 4, "gone.jpg"),
                row(sha1, 5, "unverified.jpg", state="unverified"), row(sha1, 6, "writable.jpg", write_once=False), {**row(sha1, 7), "evidence_id": "not-a-uuid"}]
        sql, summary = bf.build(rows, self.spool, "operator:test", "owner, chat")
        self.assertEqual(summary["emitted"], 2)
        reasons = {s["file"]: s["reason"] for s in summary["skipped"]}
        self.assertEqual(len(reasons), 5)
        self.assertIn("SHA-256", reasons["tampered.tif"])
        self.assertIn("not in the spool", reasons["gone.jpg"])
        self.assertIn("verified and write-once", reasons["unverified.jpg"])
        self.assertIn("verified and write-once", reasons["writable.jpg"])
        self.assertIn("malformed", reasons["photo.jpg"])
        self.assertIn("O''Brien ü.jpg", sql)                                              # quoted for SQL
        self.assertTrue(sql.startswith("-- Metadata-only backfill"))
        self.assertIn("BEGIN;", sql)
        self.assertTrue(sql.rstrip().endswith("COMMIT;"))
        self.assertEqual(sql.count("INSERT INTO forensic.derived_artifacts"), 2)
        self.assertEqual(sql.count("ON CONFLICT (artifact_id) DO NOTHING"), 2)
        self.assertEqual(sql.count("ON CONFLICT (tenant_id, collection_id, idempotency_key) DO NOTHING"), 2)
        self.assertNotIn("DELETE", sql.upper().replace("-- ", ""))                             # nothing is deleted
        self.assertNotIn("tampered", sql)                                                      # a skipped picture leaves no trace in the SQL
        self.assertEqual(summary["formats"], {"JPEG": 1, "PNG": 1})

    def test_the_same_input_gives_the_same_sql(self):
        data, _, _ = gen.plant(4, 0, "JPEG")
        sha = retain(self.spool, data)
        rows = [row(sha, 1, "a.jpg", len(data))]
        first, _ = bf.build(rows, self.spool, "operator:test", "owner, chat")
        second, _ = bf.build(rows, self.spool, "operator:test", "owner, chat")
        self.assertEqual(first, second)
        again, summary = bf.build(rows, self.spool, "operator:test", "owner, chat", limit=0)
        self.assertEqual(summary["emitted"], 0)

    def test_the_observation_in_the_sql_is_the_one_the_worker_would_store(self):
        import json
        import re

        from ingestion.forensic_records.image_metadata_packet import image_metadata_packets

        data, truth, _ = gen.plant(5, 0, "JPEG")
        sha = retain(self.spool, data)
        r = row(sha, 1, "a.jpg", len(data))
        sql, _ = bf.build([r], self.spool, "operator:test", "owner, chat")
        path = self.spool / "objects" / SCOPE / sha[:2] / sha
        items, _ = image_metadata_packets(path, {"source_sha256": sha, "source_file": "a.jpg", "evidence_id": r["evidence_id"], "version_id": r["version_id"]})
        self.assertIn(items[0]["observation_id"], sql)
        line = next(l for l in sql.splitlines() if l.startswith("SELECT CASE WHEN EXISTS"))      # json.dumps never writes a physical newline, so the artifact is one line
        m = re.search(r"NULL, '(\{.*?\})'::jsonb, '(\{.*\})'::jsonb, '(\[[^']*\])'::jsonb$", line)
        self.assertIsNotNone(m)
        # a copy of the same bytes in another evidence version gets the id the worker would give it (media_artifact_scope): uuid5 of "<version id>:<content id>"
        import uuid

        scoped = str(uuid.uuid5(uuid.NAMESPACE_URL, f"{r['version_id']}:{items[0]['observation_id']}"))
        id_line = line
        self.assertIn(f"THEN '{scoped}'::uuid ELSE '{items[0]['observation_id']}'::uuid END", id_line)
        self.assertIn(f"x.version_id <> '{r['version_id']}'::uuid", id_line)
        self.assertEqual(json.loads(m.group(1))["scope"], "full_image")
        stored = json.loads(m.group(2).replace("''", "'"))
        self.assertEqual(stored["observation"], items[0]["payload"])
        self.assertEqual(stored["source_truth_state"], "derived_technical_observation")
        self.assertEqual(stored["observation"]["file"]["width"], truth["width"])


if __name__ == "__main__":
    unittest.main()
