"""Unit tests of the image metadata reader (docs/data/image-metadata-preregistration-20261126.md). The planted pictures come from tools/showcase/build_image_metadata_set.py, which shares no code with the reader.
Run: python -m unittest ingestion.forensic_records.tests.test_image_metadata (in the media evaluation image; Pillow is needed only to make the pixels)."""
from __future__ import annotations

import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "tools" / "showcase"))

import build_image_metadata_set as gen  # noqa: E402
from ingestion.forensic_records.image_metadata import flatten, read_image_metadata  # noqa: E402
from ingestion.forensic_records.image_metadata_packet import image_metadata_packets  # noqa: E402


def same(path: str, read, planted) -> bool:
    if isinstance(planted, float) or isinstance(read, float):
        tolerance = 1e-6 if path in ("gps.latitude", "gps.longitude") else max(1e-9, abs(planted) * 1e-9)
        return isinstance(read, (int, float)) and abs(read - planted) <= tolerance
    return read == planted


class PlantedPictures(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_every_planted_field_is_read_back_and_nothing_else_is_invented(self):
        manifest = gen.build(self.dir, [1, 2, 3], hostile=False)
        for entry in manifest["files"]:
            read = read_image_metadata(self.dir / entry["file"])
            flat = flatten(read["fields"])
            for path, value in entry["truth"].items():
                if path.startswith("_"):      # notes about the planting, not fields
                    continue
                self.assertTrue(same(path, flat.get(path), value), (entry["file"], path, flat.get(path), value))
            self.assertEqual(sorted(set(flat) - set(entry["truth"]) - {"width", "height"}), [], entry["file"])   # the picture's size is a container fact, present even in a stripped file
            for name, expected in entry["indicators"].items():
                self.assertEqual(read["indicators"][name], expected, (entry["file"], name))
            if entry["kind"] == "stripped":
                self.assertFalse(read["metadata_found"], entry["file"])

    def test_a_utc_instant_exists_only_where_the_file_states_an_offset(self):
        manifest = gen.build(self.dir, [4, 5], hostile=False)
        with_offset = without = 0
        for entry in manifest["files"]:
            flat = flatten(read_image_metadata(self.dir / entry["file"])["fields"])
            for key in ("original", "digitized", "modified"):
                if f"time.{key}.local" in flat:
                    if f"time.{key}.offset" in flat:
                        with_offset += 1
                        self.assertIn(f"time.{key}.utc", flat)
                    else:
                        without += 1
                        self.assertNotIn(f"time.{key}.utc", flat, entry["file"])
        self.assertGreater(with_offset, 0)
        self.assertGreater(without, 0)

    def test_the_nonstandard_xmp_signature_some_software_writes_is_read(self):
        rng_image = gen.pixels(gen.random.Random(1), 64, 48)
        xmp = gen.build_xmp(gen.random.Random(2), {"creator_tool": "Test tool 1.0", "title": "Ein Titel"})
        for signature in (b"http://ns.adobe.com/xap/1.0/\0", b"XMP\0://ns.adobe.com/xap/1.0/\0"):
            data = gen.jpeg_insert(gen.jpeg_bytes(rng_image), [gen.app(0xE1, signature + xmp)])
            (self.dir / "x.jpg").write_bytes(data)
            flat = flatten(read_image_metadata(self.dir / "x.jpg")["fields"])
            self.assertEqual(flat.get("software.xmp_creator_tool"), "Test tool 1.0", signature)
            self.assertEqual(flat.get("xmp.title"), "Ein Titel")


class Hostile(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_hostile_files_never_raise_never_run_long_and_say_why(self):
        manifest = gen.build(self.dir, [1, 2], hostile=True)
        files = sorted(self.dir.glob("hostile-*"))
        self.assertGreater(len(files), 50)
        for f in files:
            started = time.monotonic()
            read = read_image_metadata(f)
            self.assertLess(time.monotonic() - started, 2.0, f.name)
            self.assertIsInstance(read["problems"], list)
            if "xmp-bomb" in f.name:
                self.assertTrue(any("refused" in p for p in read["problems"]), f.name)
            if f.name in ("hostile-empty.jpg", "hostile-noise.png"):
                self.assertFalse(read["readable"], f.name)
        self.assertTrue(manifest["hostile"])

    def test_a_stated_value_the_reader_cannot_use_is_reported_never_dropped_silently(self):
        # an out-of-range orientation, a zero denominator in the exposure time and a non-positive ISO: each is named in the problems and absent from the fields
        ifd0 = [(0x0112, gen.SHORT, [65520])]
        exif = [(0x829A, gen.RATIONAL, [(1, 0)]), (0x8827, gen.SHORT, [0]), (0x829D, gen.RATIONAL, [(28, 10)])]
        tiff = gen.build_tiff("II", ifd0, exif)
        data = gen.jpeg_insert(gen.jpeg_bytes(gen.pixels(gen.random.Random(3), 64, 48)), [gen.app(0xE1, b"Exif\0\0" + tiff)])
        (self.dir / "bad.jpg").write_bytes(data)
        read = read_image_metadata(self.dir / "bad.jpg")
        flat = flatten(read["fields"])
        self.assertNotIn("orientation", flat)
        self.assertNotIn("exposure.exposure_time_s", flat)
        self.assertNotIn("exposure.iso", flat)
        self.assertEqual(flat.get("exposure.f_number"), 2.8)
        text = " | ".join(read["problems"])
        for label in ("orientation", "exposure time", "ISO"):
            self.assertIn(label, text)

    def test_a_gps_stub_is_silent_and_a_gps_block_with_other_tags_but_no_position_is_named(self):
        # found on the live backfill plan: 32 of 98 real pictures carry a GPS block with only the version id (location off); that is not a problem. A block with other tags and no usable position is.
        def read(gps):
            tiff = gen.build_tiff("II", [(0x010F, gen.ASCII, b"Cam\0")], None, gps)
            data = gen.jpeg_insert(gen.jpeg_bytes(gen.pixels(gen.random.Random(4), 64, 48)), [gen.app(0xE1, b"Exif\0\0" + tiff)])
            (self.dir / "gps.jpg").write_bytes(data)
            return read_image_metadata(self.dir / "gps.jpg")

        stub = read([(0x0000, gen.BYTE, bytes([2, 3, 0, 0]))])
        self.assertEqual([p for p in stub["problems"] if "GPS" in p], [])
        self.assertNotIn("gps", stub["fields"])
        for extra in ([(0x0000, gen.BYTE, bytes([2, 3, 0, 0])), (0x001D, gen.ASCII, b"2024:03:05\0")],
                      [(0x0001, gen.ASCII, b"N\0"), (0x0002, gen.RATIONAL, [(10, 1), (0, 1), (0, 1)])],
                      [(0x0001, gen.ASCII, b"N\0"), (0x0002, gen.RATIONAL, [(10, 1), (0, 0), (0, 1)]), (0x0003, gen.ASCII, b"E\0"), (0x0004, gen.RATIONAL, [(70, 1), (0, 1), (0, 1)])]):
            named = read(extra)
            self.assertTrue(any("GPS" in p for p in named["problems"]), extra)
            self.assertNotIn("gps", named["fields"])

    def test_a_file_that_is_missing_is_reported_not_raised(self):
        read = read_image_metadata(self.dir / "nope.jpg")
        self.assertFalse(read["readable"])
        self.assertTrue(read["problems"])


class Packet(unittest.TestCase):
    def test_the_observation_carries_the_reading_contract_a_version_bound_id_and_no_pixels(self):
        with tempfile.TemporaryDirectory() as tmp:
            data, truth, _ = gen.plant(1, 0, "JPEG")
            path = Path(tmp) / "p.jpg"
            path.write_bytes(data)
            context = {"source_sha256": "c" * 64, "source_file": "p.jpg", "evidence_id": "e-1", "version_id": "v-1"}
            items, summary = image_metadata_packets(path, context)
            again, _ = image_metadata_packets(path, context)
            self.assertEqual(items[0]["observation_id"], again[0]["observation_id"])
            item = items[0]
            self.assertEqual(item["contract_version"], "forensics.image-metadata/v1")
            rc = item["payload"]["reading_contract"]
            self.assertEqual((rc["tier"], rc["input_sha256"], rc["candidate"], rc["measured_error"]), ("UNMEASURED", "c" * 64, True, None))
            self.assertTrue(item["payload"]["manual_review_required"])
            self.assertEqual(item["payload"]["file"]["width"], truth["width"])
            self.assertGreater(summary["field_count"], 0)
            self.assertLess(len(repr(item)), 20000)   # fields only: a thumbnail or pixel data would be larger


class NulText(unittest.TestCase):
    def test_a_nul_inside_a_text_value_never_reaches_the_stored_observation(self):
        # jsonb refuses \u0000: a PNG text chunk whose value holds a NUL must come out without it, and the observation must be serialisable
        import json

        base = io_bytes_png()
        chunk = gen.png_chunk(b"tEXt", b"Comment\0va\0lue") + gen.png_chunk(b"tEXt", b"Soft\0ware\0X")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "nul.png"
            path.write_bytes(gen.png_insert(base, [chunk]))
            items, _ = image_metadata_packets(path, {"source_sha256": "f" * 64, "source_file": "nul.png", "evidence_id": "e", "version_id": "v"})
        text = json.dumps(items[0]["payload"], ensure_ascii=True)
        self.assertNotIn("\\u0000", text)
        self.assertEqual(items[0]["payload"]["metadata"]["png"]["text"]["Comment"], "value")


def io_bytes_png() -> bytes:
    import io

    buf = io.BytesIO()
    gen.pixels(gen.random.Random(7), 32, 24).save(buf, "PNG")
    return buf.getvalue()


class Pipeline(unittest.TestCase):
    def test_the_pipeline_stores_the_metadata_observation_only_when_the_switch_is_on(self):
        from unittest import mock

        from ingestion.forensic_records import media_pipeline as mp

        with tempfile.TemporaryDirectory() as tmp:
            data, truth, _ = gen.plant(1, 0, "JPEG")
            source = Path(tmp) / "pipeline.jpg"
            source.write_bytes(data)
            context = dict(evidence_id="e-1", version_id="v-1", source_sha256="c" * 64, source_file="pipeline.jpg", admitted_metadata={})

            def run(switch):
                with mock.patch.dict("os.environ", {"FORENSIC_IMAGE_METADATA": switch}):
                    return mp.DeterministicMediaProcessor().process(source, modality="image", **context)

            off = run("false")
            self.assertEqual(off.metadata["result_states"]["image_metadata"], "NOT_RUN")
            self.assertFalse([o for o in off.observations if o.contract_version == "forensics.image-metadata/v1"])
            on = run("true")
            self.assertEqual(on.metadata["result_states"]["image_metadata"], "COMPLETE_RESULTS")
            found = [o for o in on.observations if o.contract_version == "forensics.image-metadata/v1"]
            self.assertEqual(len(found), 1)
            self.assertEqual(found[0].payload["file"]["width"], truth["width"])
            self.assertEqual(len(on.observations) - 1, len(off.observations))     # everything else is untouched

    def test_a_failure_of_the_metadata_read_never_loses_the_other_readings(self):
        from unittest import mock

        from ingestion.forensic_records import image_metadata_packet as packet
        from ingestion.forensic_records import media_pipeline as mp

        with tempfile.TemporaryDirectory() as tmp:
            data, _, _ = gen.plant(2, 0, "JPEG")
            source = Path(tmp) / "pipeline.jpg"
            source.write_bytes(data)

            def boom(*_args, **_kwargs):
                raise RuntimeError("the reader fell over")

            with mock.patch.dict("os.environ", {"FORENSIC_IMAGE_METADATA": "true"}), mock.patch.object(packet, "read_image_metadata", boom):
                result = mp.DeterministicMediaProcessor().process(source, modality="image", evidence_id="e-1", version_id="v-1", source_sha256="d" * 64, source_file="pipeline.jpg", admitted_metadata={})
            self.assertEqual(result.metadata["result_states"]["image_metadata"], "FAILED")
            self.assertEqual({o.contract_version for o in result.observations} & {"forensics.image-metadata/v1"}, set())
            self.assertTrue(any("metadata read failed" in text for text in result.limitations))
            self.assertGreaterEqual(len(result.observations), 2)       # the technical observation and the fingerprint are still there


if __name__ == "__main__":
    unittest.main()
