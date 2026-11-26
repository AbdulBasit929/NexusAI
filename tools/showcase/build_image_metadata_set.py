"""Planted-metadata picture set for MF-2a (docs/data/image-metadata-preregistration-20261126.md).

Every picture's metadata is written here BYTE BY BYTE from the specifications (CIPA DC-008 / TIFF 6.0 for EXIF, Adobe XMP, IPTC-IIM in a Photoshop 3.0 resource block, ICC, PNG chunks, RIFF/WebP), with
random values drawn from a seed. This file shares no code with ingestion/forensic_records/image_metadata.py (the reader): it imports only Pillow, to make the pixels, and the standard library.
Next to every picture the manifest holds the TRUTH: the planted fields under dotted paths (camera.make, time.original.local, gps.latitude ...) and the expected indicators. Fields that were not planted are absent
from the truth, and the reader must report them as null.

Partition (fixed in the pre-registration): seeds 1 to 20 are DEVELOPMENT; seeds 101 to 200 are SEALED and need --allow-sealed (generated once, after the reader is frozen, and read once).
Usage:
  python build_image_metadata_set.py --out DIR --seeds 1-20
  python build_image_metadata_set.py --out DIR --seeds 101-200 --allow-sealed
  python build_image_metadata_set.py --out DIR --hostile --seeds 1-5       (adds the hostile mutations of those pictures)
"""
from __future__ import annotations

import argparse
import io
import json
import random
import struct
import sys
import zlib
from datetime import datetime, timedelta
from pathlib import Path

from PIL import Image

DEV = range(1, 21)
SEALED = range(101, 401)    # 101-200 and 201-300 were read once on 2026-11-26 (spent); 301-400 are the range for the reader as changed by amendment A3

# TIFF types
BYTE, ASCII, SHORT, LONG, RATIONAL, UNDEFINED, SRATIONAL = 1, 2, 3, 4, 5, 7, 10

MAKES = ["Canon", "NIKON CORPORATION", "SONY", "samsung", "Xiaomi", "Apple", "HUAWEI", "FUJIFILM", "OLYMPUS IMAGING CORP.", "Hüawei Tëst", "Ünïcode Cámera", "カメラ株式会社"]
MODELS = ["EOS 5D Mark IV", "NIKON D850", "ILCE-7M3", "SM-G991B", "M2102J20SG", "iPhone 13 Pro", "ELS-NX9", "X-T4", "E-M1MarkIII", "Modèle Ä1", "テストモデル 7"]
LENS_MAKES = ["Canon", "Nikon", "Sony", "Sigma", "TAMRON", "Zeiss"]
LENS_MODELS = ["EF24-70mm f/2.8L II USM", "AF-S NIKKOR 70-200mm f/2.8E", "FE 35mm F1.8", "24-70mm F2.8 DG DN | Art 019", "iPhone 13 Pro back camera 5.7mm f/1.5", "Objectif Œil 50mm"]
SOFTWARES = ["Adobe Photoshop 25.1 (Windows)", "GIMP 2.10.36", "Snapseed 2.0", "darktable 4.6.0", "Lightroom Classic 13.0", "ver.1.01", "Pixelmator Pro", "Fotos 7.2"]
CREATORS = ["A. Khan", "María López", "Zoë Øverland", "photographer-17", "山田 太郎"]
TITLES = ["Market at dusk", "Bridge, north side", "Sans titre", "車両の写真", "Untitled 4"]
CAPTIONS = ["Crowd near the main gate", "Vehicle parked outside, rear plate not visible", "Reçu du 12 mars", "Handwritten note on the wall"]
KEYWORDS = ["street", "night", "vehicle", "document", "crowd", "bridge", "market", "mosque", "école", "雨"]
CREDITS = ["Staff photographer", "Agence Test", "Self", "NexusAI test generator"]
CITIES = ["Lahore", "Karachi", "Zürich", "São Paulo", "Islamabad", "Peshawar"]
COUNTRIES = ["Pakistan", "Switzerland", "Brazil", "France"]
ICC_NAMES = ["sRGB IEC61966-2.1", "Display P3", "Adobe RGB (1998)", "Custom Phone Profile 7", "Prófil Tëst"]
GENERATOR_KEYS = ["parameters", "prompt", "workflow", "Dream", "sd-metadata", "invokeai_metadata"]
HISTORY_ACTIONS = ["created", "saved", "converted", "derived", "edited"]


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# TIFF / EXIF writer
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def _value_bytes(e: str, typ: int, value) -> tuple[int, bytes]:
    if typ in (BYTE, UNDEFINED, ASCII):
        data = bytes(value)
        return len(data), data
    if typ == SHORT:
        return len(value), struct.pack(e + "H" * len(value), *value)
    if typ == LONG:
        return len(value), struct.pack(e + "I" * len(value), *value)
    if typ == RATIONAL:
        return len(value), b"".join(struct.pack(e + "II", n, d) for n, d in value)
    if typ == SRATIONAL:
        return len(value), b"".join(struct.pack(e + "ii", n, d) for n, d in value)
    raise ValueError(typ)


def _ifd_block(e: str, entries: list[tuple[int, int, object]], base: int, next_ifd: int = 0) -> bytes:
    """One IFD at file offset `base`: the count, the 12-byte entries, the next-IFD offset and, after them, the values that do not fit in 4 bytes (offsets are from the start of the TIFF header)."""
    entries = sorted(entries, key=lambda t: t[0])
    head = struct.pack(e + "H", len(entries))
    external = b""
    ext_base = base + 2 + 12 * len(entries) + 4
    body = b""
    for tag, typ, value in entries:
        count, data = _value_bytes(e, typ, value)
        if len(data) <= 4:
            body += struct.pack(e + "HHI", tag, typ, count) + data.ljust(4, b"\0")
        else:
            body += struct.pack(e + "HHII", tag, typ, count, ext_base + len(external))
            external += data + (b"\0" if len(data) % 2 else b"")
    return head + body + struct.pack(e + "I", next_ifd) + external


def _ifd_size(e: str, entries) -> int:
    return len(_ifd_block(e, entries, 0))


def build_tiff(e_name: str, ifd0, exif=None, gps=None, thumbnail: bytes | None = None, thumb_dims: tuple[int, int] | None = None, blob: bytes = b"", blob_tag: int | None = None, blob_count_tag: int | None = None) -> bytes:
    """A TIFF structure. ifd0, exif, gps: lists of (tag, type, value). A thumbnail makes an IFD1 (compression 6, JPEG interchange format and length, and its width and length when thumb_dims is given). `blob` (strip data of a TIFF picture)
    is placed last; blob_tag is the StripOffsets tag to point at it and blob_count_tag the StripByteCounts tag."""
    e = "<" if e_name == "II" else ">"
    ifd0 = list(ifd0)
    if exif is not None:
        ifd0.append((0x8769, LONG, [0]))
    if gps is not None:
        ifd0.append((0x8825, LONG, [0]))
    if blob_tag is not None:
        ifd0.append((blob_tag, LONG, [0]))
        ifd0.append((blob_count_tag, LONG, [len(blob)]))
    ifd1 = None
    if thumbnail is not None:
        ifd1 = [(0x0103, SHORT, [6]), (0x0201, LONG, [0]), (0x0202, LONG, [len(thumbnail)])]
        if thumb_dims:
            ifd1 += [(0x0100, LONG, [thumb_dims[0]]), (0x0101, LONG, [thumb_dims[1]])]
    # sizes do not depend on the pointer values (LONG fits inline), so lay out first and serialise after
    off = 8
    off0 = off
    off += _ifd_size(e, ifd0)
    off_exif = off if exif is not None else 0
    off += _ifd_size(e, exif) if exif is not None else 0
    off_gps = off if gps is not None else 0
    off += _ifd_size(e, gps) if gps is not None else 0
    off_ifd1 = off if ifd1 is not None else 0
    off += _ifd_size(e, ifd1) if ifd1 is not None else 0
    off_thumb = off if thumbnail is not None else 0
    off += len(thumbnail) if thumbnail is not None else 0
    off += off % 2
    off_blob = off
    fixed0 = []
    for tag, typ, value in ifd0:
        if tag == 0x8769:
            value = [off_exif]
        elif tag == 0x8825:
            value = [off_gps]
        elif tag == blob_tag:
            value = [off_blob]
        fixed0.append((tag, typ, value))
    if ifd1 is not None:
        ifd1 = [(t, ty, [off_thumb] if t == 0x0201 else v) for t, ty, v in ifd1]
    out = (b"II" if e_name == "II" else b"MM") + struct.pack(e + "HI", 42, 8)
    out += _ifd_block(e, fixed0, off0, off_ifd1)
    if exif is not None:
        out += _ifd_block(e, exif, off_exif)
    if gps is not None:
        out += _ifd_block(e, gps, off_gps)
    if ifd1 is not None:
        out += _ifd_block(e, ifd1, off_ifd1)
        out += thumbnail
    if len(out) % 2:
        out += b"\0"
    if blob:
        out += blob
    return out


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# XMP, IPTC, ICC writers
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def _xml(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def build_xmp(rng: random.Random, fields: dict) -> bytes:
    """An XMP packet. Simple properties are written as attributes or as child elements (both are valid RDF); history entries as attribute-style or resource-style list items."""
    attr_form = rng.random() < 0.5
    attrs, children = [], []

    def simple(prefix: str, name: str, value: str) -> None:
        (attrs if attr_form else children).append((prefix, name, value))

    if "creator_tool" in fields:
        simple("xmp", "CreatorTool", fields["creator_tool"])
    if "create_date" in fields:
        simple("xmp", "CreateDate", fields["create_date"])
    if "modify_date" in fields:
        simple("xmp", "ModifyDate", fields["modify_date"])
    inner = ""
    for prefix, name, value in children:
        inner += f"<{prefix}:{name}>{_xml(value)}</{prefix}:{name}>\n"
    if "creators" in fields:
        inner += "<dc:creator><rdf:Seq>" + "".join(f"<rdf:li>{_xml(c)}</rdf:li>" for c in fields["creators"]) + "</rdf:Seq></dc:creator>\n"
    if "title" in fields:
        inner += f'<dc:title><rdf:Alt><rdf:li xml:lang="x-default">{_xml(fields["title"])}</rdf:li></rdf:Alt></dc:title>\n'
    if "history" in fields:
        items = ""
        for action, agent in fields["history"]:
            if rng.random() < 0.5:
                items += f'<rdf:li stEvt:action="{_xml(action)}" stEvt:softwareAgent="{_xml(agent)}"/>'
            else:
                items += f'<rdf:li rdf:parseType="Resource"><stEvt:action>{_xml(action)}</stEvt:action><stEvt:softwareAgent>{_xml(agent)}</stEvt:softwareAgent></rdf:li>'
        inner += f"<xmpMM:History><rdf:Seq>{items}</rdf:Seq></xmpMM:History>\n"
    attr_text = "".join(f' {p}:{n}="{_xml(v)}"' for p, n, v in attrs)
    packet = ('<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?>\n<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="planted">\n'
              '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
              '<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/" '
              f'xmlns:stEvt="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"{attr_text}>\n{inner}</rdf:Description>\n</rdf:RDF>\n</x:xmpmeta>\n<?xpacket end="w"?>')
    return packet.encode("utf-8")


def build_iptc_block(fields: dict) -> bytes:
    """IPTC-IIM datasets inside a Photoshop 3.0 image resource block (8BIM, resource 0x0404), as a JPEG APP13 payload."""
    def dataset(record: int, number: int, value: bytes) -> bytes:
        return b"\x1c" + bytes([record, number]) + struct.pack(">H", len(value)) + value

    out = b""
    text = json.dumps(fields, ensure_ascii=False)
    if any(ord(ch) > 127 for ch in text):
        out += dataset(1, 90, b"\x1b%G")              # coded character set: UTF-8
    out += dataset(2, 0, b"\x00\x04")                 # record version
    if "caption" in fields:
        out += dataset(2, 120, fields["caption"].encode("utf-8"))
    for keyword in fields.get("keywords", []):
        out += dataset(2, 25, keyword.encode("utf-8"))
    if "credit" in fields:
        out += dataset(2, 110, fields["credit"].encode("utf-8"))
    if "city" in fields:
        out += dataset(2, 90, fields["city"].encode("utf-8"))
    if "country" in fields:
        out += dataset(2, 101, fields["country"].encode("utf-8"))
    data = out + (b"\0" if len(out) % 2 else b"")
    return b"Photoshop 3.0\0" + b"8BIM" + struct.pack(">H", 0x0404) + b"\x00\x00" + struct.pack(">I", len(out)) + data


def build_icc(rng: random.Random, description: str) -> bytes:
    """A minimal ICC profile with one tag, 'desc': the version 2 textDescriptionType or the version 4 multiLocalizedUnicodeType."""
    v4 = rng.random() < 0.4
    if v4:
        text = description.encode("utf-16-be")
        tag = b"mluc" + b"\0\0\0\0" + struct.pack(">II", 1, 12) + b"enUS" + struct.pack(">II", len(text), 28) + text
    else:
        ascii_text = description.encode("latin-1", "replace") + b"\0"
        tag = b"desc" + b"\0\0\0\0" + struct.pack(">I", len(ascii_text)) + ascii_text + struct.pack(">II", 0, 0) + b"\0\0" + b"\0" + b"\0" * 67
    tag += b"\0" * (-len(tag) % 4)
    table = struct.pack(">I", 1) + b"desc" + struct.pack(">II", 128 + 4 + 12, len(tag))
    size = 128 + len(table) + len(tag)
    header = struct.pack(">I", size) + b"test" + (b"\x04\x20\x00\x00" if v4 else b"\x02\x10\x00\x00") + b"mntr" + b"RGB " + b"XYZ " + b"\0" * 12 + b"acsp" + b"\0" * 4 + b"\0" * 4 + b"\0" * 4 + b"\0" * 8 + b"\0" * 4 + b"\0" * 12 + b"\0" * 4 + b"\0" * 16 + b"\0" * 28
    header = header[:128].ljust(128, b"\0")
    return header + table + tag


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# picture bytes
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def pixels(rng: random.Random, width: int, height: int) -> Image.Image:
    image = Image.new("RGB", (width, height))
    px = image.load()
    base = [rng.randrange(256) for _ in range(3)]
    for y in range(height):
        for x in range(width):
            px[x, y] = ((base[0] + x * 3) % 256, (base[1] + y * 4) % 256, (base[2] + x + y) % 256)
    return image


def jpeg_bytes(image: Image.Image) -> bytes:
    buf = io.BytesIO()
    image.save(buf, "JPEG", quality=80)
    return buf.getvalue()


def jpeg_insert(base: bytes, segments: list[bytes]) -> bytes:
    """Insert APPn segments after SOI and after a JFIF APP0 if there is one."""
    pos = 2
    if base[2:4] == b"\xff\xe0":
        pos = 4 + struct.unpack(">H", base[4:6])[0]
    return base[:pos] + b"".join(segments) + base[pos:]


def app(marker: int, payload: bytes) -> bytes:
    if len(payload) + 2 > 0xFFFF:
        raise ValueError("segment too large")
    return b"\xff" + bytes([marker]) + struct.pack(">H", len(payload) + 2) + payload


def png_chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def png_insert(base: bytes, chunks: list[bytes]) -> bytes:
    """Insert chunks before the first IDAT."""
    pos = 8
    while pos < len(base):
        length, kind = struct.unpack(">I4s", base[pos:pos + 8])
        if kind == b"IDAT":
            break
        pos += 12 + length
    return base[:pos] + b"".join(chunks) + base[pos:]


def webp_with_chunks(image: Image.Image, exif: bytes | None, xmp: bytes | None, icc: bytes | None) -> bytes:
    buf = io.BytesIO()
    image.save(buf, "WEBP", lossless=True)
    base = buf.getvalue()
    assert base[:4] == b"RIFF" and base[8:12] == b"WEBP"
    body = base[12:]
    flags = (0x20 if icc else 0) | (0x08 if exif else 0) | (0x04 if xmp else 0)
    w, h = image.size
    vp8x = bytes([flags, 0, 0, 0]) + (w - 1).to_bytes(3, "little") + (h - 1).to_bytes(3, "little")

    def chunk(kind: bytes, data: bytes) -> bytes:
        return kind + struct.pack("<I", len(data)) + data + (b"\0" if len(data) % 2 else b"")

    out = chunk(b"VP8X", vp8x)
    if icc:
        out += chunk(b"ICCP", icc)
    out += body
    if exif:
        out += chunk(b"EXIF", exif)
    if xmp:
        out += chunk(b"XMP ", xmp)
    return b"RIFF" + struct.pack("<I", 4 + len(out)) + b"WEBP" + out


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# one planted picture
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def _pick(rng: random.Random, items):
    return items[rng.randrange(len(items))]


def _rat(value: float, den: int) -> tuple[int, int]:
    return (int(round(value * den)), den)


def _dms(rng: random.Random, absolute: float) -> tuple[list[tuple[int, int]], float]:
    deg = int(absolute)
    minutes_total = (absolute - deg) * 60
    minutes = int(minutes_total)
    seconds = round((minutes_total - minutes) * 60, 3)
    if seconds >= 60:
        seconds = 59.999
    truth = deg + minutes / 60 + seconds / 3600
    return [(deg, 1), (minutes, 1), (int(round(seconds * 1000)), 1000)], truth


def _iso_offset(offset_minutes: int) -> str:
    sign = "+" if offset_minutes >= 0 else "-"
    a = abs(offset_minutes)
    return f"{sign}{a // 60:02d}:{a % 60:02d}"


def plant(seed: int, index: int, fmt: str) -> tuple[bytes, dict, dict]:
    """One picture of format fmt ('JPEG', 'PNG', 'TIFF', 'WEBP') with planted metadata; returns (bytes, truth, indicators). `truth` maps dotted field paths to the planted values."""
    rng = random.Random(seed * 1000 + index)
    width, height = rng.randrange(40, 121), rng.randrange(30, 91)
    image = pixels(rng, width, height)
    truth: dict[str, object] = {}
    e_name = _pick(rng, ["II", "MM"])
    e = "<" if e_name == "II" else ">"
    caps_exif = True
    ifd0: list[tuple[int, int, object]] = []
    exif: list[tuple[int, int, object]] = []
    gps: list[tuple[int, int, object]] = []

    def text(value: str) -> bytes:
        return value.encode("utf-8") + b"\0"

    def maybe(p: float = 0.7) -> bool:
        return rng.random() < p

    has_exif = fmt != "PNG" or maybe(0.8)
    if maybe(0.12):
        has_exif = False
    time_original = time_digitized = time_modified = None
    if has_exif:
        if maybe(0.85):
            make = _pick(rng, MAKES)
            truth["camera.make"] = make
            ifd0.append((0x010F, ASCII, text(make)))
        if maybe(0.85):
            model = _pick(rng, MODELS)
            truth["camera.model"] = model
            ifd0.append((0x0110, ASCII, text(model)))
        if maybe(0.5):
            sw = _pick(rng, SOFTWARES)
            truth["software.exif"] = sw
            ifd0.append((0x0131, ASCII, text(sw)))
        if maybe(0.5):
            artist = _pick(rng, CREATORS)
            truth["exif.artist"] = artist
            ifd0.append((0x013B, ASCII, text(artist)))
        if maybe(0.3):
            rights = "© " + _pick(rng, CREATORS)
            truth["exif.copyright"] = rights
            ifd0.append((0x8298, ASCII, text(rights)))
        if maybe(0.7):
            orientation = rng.randrange(1, 9)
            truth["orientation"] = orientation
            ifd0.append((0x0112, SHORT, [orientation]))
        if maybe(0.4):
            ifd0 += [(0x011A, RATIONAL, [(rng.choice([72, 96, 300]), 1)]), (0x011B, RATIONAL, [(rng.choice([72, 96, 300]), 1)]), (0x0128, SHORT, [2])]
        if maybe(0.85):
            base_time = datetime(2005, 1, 1) + timedelta(seconds=rng.randrange(0, 21 * 365 * 86400))
            time_original = base_time
            sub = f"{rng.randrange(0, 1000):03d}" if maybe(0.5) else None
            offset_minutes = rng.choice([300, 330, -480, 0, 60, -300, 345]) if maybe(0.6) else None
            exif.append((0x9003, ASCII, text(base_time.strftime("%Y:%m:%d %H:%M:%S"))))
            local = base_time.strftime("%Y-%m-%dT%H:%M:%S") + (f".{sub}" if sub else "")
            truth["time.original.local"] = local
            if sub:
                exif.append((0x9291, ASCII, text(sub)))
            if offset_minutes is not None:
                exif.append((0x9011, ASCII, text(_iso_offset(offset_minutes))))
                truth["time.original.offset"] = _iso_offset(offset_minutes)
                utc = base_time - timedelta(minutes=offset_minutes)
                truth["time.original.utc"] = utc.strftime("%Y-%m-%dT%H:%M:%S") + (f".{sub}" if sub else "") + "Z"
            if maybe(0.6):
                time_digitized = base_time
                exif.append((0x9004, ASCII, text(base_time.strftime("%Y:%m:%d %H:%M:%S"))))
                truth["time.digitized.local"] = base_time.strftime("%Y-%m-%dT%H:%M:%S")
            if maybe(0.7):
                delta = rng.choice([0, 0, 5, 3600, 86400 * 3, -60]) if maybe(0.9) else 0
                time_modified = base_time + timedelta(seconds=delta)
                ifd0.append((0x0132, ASCII, text(time_modified.strftime("%Y:%m:%d %H:%M:%S"))))
                truth["time.modified.local"] = time_modified.strftime("%Y-%m-%dT%H:%M:%S")
                if maybe(0.4):
                    off2 = rng.choice([300, 0, -480])
                    exif.append((0x9010, ASCII, text(_iso_offset(off2))))
                    truth["time.modified.offset"] = _iso_offset(off2)
                    truth["time.modified.utc"] = (time_modified - timedelta(minutes=off2)).strftime("%Y-%m-%dT%H:%M:%S") + "Z"
        elif maybe(0.3):
            time_modified = datetime(2005, 1, 1) + timedelta(seconds=rng.randrange(0, 21 * 365 * 86400))
            ifd0.append((0x0132, ASCII, text(time_modified.strftime("%Y:%m:%d %H:%M:%S"))))
            truth["time.modified.local"] = time_modified.strftime("%Y-%m-%dT%H:%M:%S")
        if maybe(0.4):
            exif.append((0xA431, ASCII, text(f"{rng.randrange(10**7, 10**10)}")))
            truth["camera.body_serial"] = exif[-1][2][:-1].decode()
        if maybe(0.4):
            lm, lmd = _pick(rng, LENS_MAKES), _pick(rng, LENS_MODELS)
            exif += [(0xA433, ASCII, text(lm)), (0xA434, ASCII, text(lmd))]
            truth["camera.lens_make"], truth["camera.lens_model"] = lm, lmd
        if maybe(0.2):
            exif.append((0xA435, ASCII, text(f"L{rng.randrange(10**5, 10**8)}")))
            truth["camera.lens_serial"] = exif[-1][2][:-1].decode()
        if maybe(0.6):
            n = rng.choice([30, 60, 125, 250, 500, 1000, 4000])
            exif.append((0x829A, RATIONAL, [(1, n)]))
            truth["exposure.exposure_time_s"] = 1 / n
        if maybe(0.6):
            f10 = rng.choice([14, 18, 28, 40, 56, 80])
            exif.append((0x829D, RATIONAL, [(f10, 10)]))
            truth["exposure.f_number"] = f10 / 10
        if maybe(0.6):
            iso = rng.choice([50, 100, 200, 400, 800, 1600, 3200, 25600])
            exif.append((0x8827, SHORT, [iso]))
            truth["exposure.iso"] = iso
        if maybe(0.5):
            fl10 = rng.choice([35, 240, 500, 850, 2000])
            exif.append((0x920A, RATIONAL, [(fl10, 10)]))
            truth["exposure.focal_length_mm"] = fl10 / 10
        if maybe(0.4):
            flash = rng.choice([0, 1, 16, 24])
            exif.append((0x9209, SHORT, [flash]))
            truth["exposure.flash"] = flash
        if exif:
            exif.append((0x9000, UNDEFINED, b"0232"))
        gps_roll = rng.random()
        if gps_roll >= 0.88:
            # the stub cameras write when location is off: only the version id (amendment A3: the reader must say nothing about it)
            gps.append((0x0000, BYTE, bytes([2, 3, 0, 0])))
            truth["_gps_note"] = "stub"
        elif gps_roll >= 0.80:
            # a partial block: a latitude with no reference pair for the longitude (amendment A3: the reader must name it, and report no position)
            gps += [(0x0000, BYTE, bytes([2, 3, 0, 0])), (0x0001, ASCII, b"N\0"), (0x0002, RATIONAL, [(10, 1), (0, 1), (0, 1)])]
            truth["_gps_note"] = "partial"
        elif gps_roll < 0.55:
            lat = rng.uniform(0, 89.9999) * rng.choice([1, -1])
            lon = rng.uniform(0, 179.9999) * rng.choice([1, -1])
            lat_r, lat_t = _dms(rng, abs(lat))
            lon_r, lon_t = _dms(rng, abs(lon))
            gps += [(0x0000, BYTE, bytes([2, 3, 0, 0])), (0x0001, ASCII, b"N\0" if lat >= 0 else b"S\0"), (0x0002, RATIONAL, lat_r),
                    (0x0003, ASCII, b"E\0" if lon >= 0 else b"W\0"), (0x0004, RATIONAL, lon_r)]
            truth["gps.latitude"] = lat_t if lat >= 0 else -lat_t
            truth["gps.longitude"] = lon_t if lon >= 0 else -lon_t
            if maybe(0.6):
                alt = round(rng.uniform(0, 4500), 2)
                below = maybe(0.15)
                gps += [(0x0005, BYTE, bytes([1 if below else 0])), (0x0006, RATIONAL, [_rat(alt, 100)])]
                truth["gps.altitude_m"] = -alt if below else alt
            if maybe(0.5):
                err = round(rng.uniform(1, 80), 1)
                gps.append((0x001F, RATIONAL, [_rat(err, 10)]))
                truth["gps.horizontal_error_m"] = err
            if maybe(0.6):
                gps.append((0x0012, ASCII, b"WGS-84\0"))
                truth["gps.datum"] = "WGS-84"
            if maybe(0.5):
                t = datetime(2010, 1, 1) + timedelta(seconds=rng.randrange(0, 15 * 365 * 86400))
                gps += [(0x0007, RATIONAL, [(t.hour, 1), (t.minute, 1), (t.second, 1)]), (0x001D, ASCII, text(t.strftime("%Y:%m:%d")))]
                truth["gps.timestamp_utc"] = t.strftime("%Y-%m-%dT%H:%M:%SZ")
            if maybe(0.4):
                d = round(rng.uniform(0, 359.9), 1)
                gps += [(0x0010, ASCII, b"T\0"), (0x0011, RATIONAL, [_rat(d, 10)])]
                truth["gps.direction_deg"] = d

    xmp_fields: dict = {}
    if maybe(0.5):
        if maybe(0.7):
            xmp_fields["creator_tool"] = _pick(rng, SOFTWARES)
            truth["software.xmp_creator_tool"] = xmp_fields["creator_tool"]
        if maybe(0.5):
            d = datetime(2005, 1, 1) + timedelta(seconds=rng.randrange(0, 21 * 365 * 86400))
            xmp_fields["create_date"] = d.strftime("%Y-%m-%dT%H:%M:%S") + _pick(rng, ["+05:00", "Z", "-08:00", ""])
            truth["xmp.create_date"] = xmp_fields["create_date"]
        if maybe(0.4):
            d = datetime(2005, 1, 1) + timedelta(seconds=rng.randrange(0, 21 * 365 * 86400))
            xmp_fields["modify_date"] = d.strftime("%Y-%m-%dT%H:%M:%S") + _pick(rng, ["+05:00", "Z", ""])
            truth["xmp.modify_date"] = xmp_fields["modify_date"]
        if maybe(0.5):
            xmp_fields["creators"] = [_pick(rng, CREATORS) for _ in range(rng.randrange(1, 3))]
            truth["xmp.creators"] = list(xmp_fields["creators"])
        if maybe(0.4):
            xmp_fields["title"] = _pick(rng, TITLES)
            truth["xmp.title"] = xmp_fields["title"]
        if maybe(0.45):
            xmp_fields["history"] = [(_pick(rng, HISTORY_ACTIONS), _pick(rng, SOFTWARES)) for _ in range(rng.randrange(1, 4))]
            truth["xmp.history_actions"] = [a for a, _ in xmp_fields["history"]]
            truth["xmp.history_software"] = [s for _, s in xmp_fields["history"]]
        if not xmp_fields:
            xmp_fields["title"] = _pick(rng, TITLES)
            truth["xmp.title"] = xmp_fields["title"]
    xmp_bytes = build_xmp(rng, xmp_fields) if xmp_fields else None

    iptc_fields: dict = {}
    if fmt == "JPEG" and maybe(0.45):
        if maybe(0.8):
            iptc_fields["caption"] = _pick(rng, CAPTIONS)
        if maybe(0.7):
            iptc_fields["keywords"] = rng.sample(KEYWORDS, rng.randrange(1, 4))
        if maybe(0.5):
            iptc_fields["credit"] = _pick(rng, CREDITS)
        if maybe(0.5):
            iptc_fields["city"] = _pick(rng, CITIES)
        if maybe(0.4):
            iptc_fields["country"] = _pick(rng, COUNTRIES)
        if not iptc_fields:
            iptc_fields["credit"] = _pick(rng, CREDITS)
        for key, value in iptc_fields.items():
            truth["iptc." + key] = list(value) if isinstance(value, list) else value

    icc_bytes = None
    if fmt != "PNG" or maybe(0.5):
        if maybe(0.4):
            name = _pick(rng, ICC_NAMES)
            icc_bytes = build_icc(rng, name)
            truth["icc.description"] = name

    png_text: dict[str, str] = {}
    png_chunks: list[bytes] = []
    if fmt == "PNG":
        if maybe(0.6):
            png_text["Software"] = _pick(rng, SOFTWARES)
            png_chunks.append(png_chunk(b"tEXt", b"Software\0" + png_text["Software"].encode("latin-1", "replace")))
            truth["software.png"] = png_text["Software"].encode("latin-1", "replace").decode("latin-1")
        if maybe(0.5):
            png_text["Comment"] = "note-" + str(rng.randrange(10**6))
            png_chunks.append(png_chunk(b"tEXt", b"Comment\0" + png_text["Comment"].encode("latin-1")))
        if maybe(0.4):
            png_text["Description"] = _pick(rng, CAPTIONS)
            png_chunks.append(png_chunk(b"iTXt", b"Description\0\0\0\0\0" + png_text["Description"].encode("utf-8")))
        if maybe(0.3):
            key = _pick(rng, GENERATOR_KEYS)
            png_text[key] = "steps: 20, sampler: euler, seed: " + str(rng.randrange(10**9))
            compressed = maybe(0.5)
            if compressed:
                png_chunks.append(png_chunk(b"zTXt", key.encode() + b"\0\0" + zlib.compress(png_text[key].encode("latin-1"))))
            else:
                png_chunks.append(png_chunk(b"tEXt", key.encode() + b"\0" + png_text[key].encode("latin-1")))
        for key, value in png_text.items():
            truth["png.text." + key] = value

    # thumbnail (JPEG with EXIF only)
    thumbnail = thumb_dims = None
    if fmt == "JPEG" and has_exif and maybe(0.5):
        if maybe(0.7):
            tw = 64
            th = max(1, round(tw * height / width))
        else:
            tw, th = 64, 64 if abs(width / height - 1) > 0.05 else 36
        thumbnail = jpeg_bytes(pixels(rng, tw, th))
        thumb_dims = (tw, th)
        truth["thumbnail.width"], truth["thumbnail.height"] = tw, th

    # assemble
    if fmt == "JPEG":
        data = jpeg_bytes(image)
        segments: list[bytes] = []
        if has_exif:
            segments.append(app(0xE1, b"Exif\0\0" + build_tiff(e_name, ifd0, exif or None, gps or None, thumbnail, thumb_dims)))
        if xmp_bytes:
            # some software writes "XMP\0" in place of "http" in the signature (seen in real public photographs): about one picture in six
            signature = b"XMP\0://ns.adobe.com/xap/1.0/\0" if rng.random() < 0.17 else b"http://ns.adobe.com/xap/1.0/\0"
            segments.append(app(0xE1, signature + xmp_bytes))
        if icc_bytes:
            segments.append(app(0xE2, b"ICC_PROFILE\0" + bytes([1, 1]) + icc_bytes))
        if iptc_fields:
            segments.append(app(0xED, build_iptc_block(iptc_fields)))
        data = jpeg_insert(data, segments)
    elif fmt == "PNG":
        buf = io.BytesIO()
        image.save(buf, "PNG")
        chunks = list(png_chunks)
        if has_exif:
            chunks.append(png_chunk(b"eXIf", build_tiff(e_name, ifd0, exif or None, gps or None)))
        if xmp_bytes:
            chunks.append(png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0" + xmp_bytes))
        if icc_bytes:
            chunks.append(png_chunk(b"iCCP", b"icc\0\0" + zlib.compress(icc_bytes)))
        data = png_insert(buf.getvalue(), chunks)
    elif fmt == "TIFF":
        gray = bytes(image.convert("L").tobytes())
        base_tags = [(0x0100, LONG, [width]), (0x0101, LONG, [height]), (0x0102, SHORT, [8]), (0x0103, SHORT, [1]), (0x0106, SHORT, [1]), (0x0115, SHORT, [1]), (0x0116, LONG, [height])]
        extra = []
        if xmp_bytes:
            extra.append((0x02BC, BYTE, xmp_bytes))
        if icc_bytes:
            extra.append((0x8773, UNDEFINED, icc_bytes))
        data = build_tiff(e_name, base_tags + ifd0 + extra, exif or None, gps or None, None, None, gray, 0x0111, 0x0117)
    elif fmt == "WEBP":
        exif_bytes = build_tiff(e_name, ifd0, exif or None, gps or None) if has_exif else None
        data = webp_with_chunks(image, exif_bytes, xmp_bytes, icc_bytes)
    else:
        raise ValueError(fmt)

    # expected indicators, from the planted values (independent of the reader)
    software_stated = any(k in truth for k in ("software.exif", "software.xmp_creator_tool", "software.png"))
    if time_original is not None and time_modified is not None:
        edited = time_modified > time_original
    else:
        edited = None
    has_gps = "gps.latitude" in truth
    camera = "camera.make" in truth or "camera.model" in truth
    any_time = "time.original.local" in truth
    indicators = {
        "software_stated": software_stated,
        "edited_after_capture": edited,
        "xmp_history_present": "xmp.history_actions" in truth,
        "gps_without_camera": (not camera) if has_gps else None,
        "time_offset_missing": ("time.original.offset" not in truth) if any_time else None,
        "generator_text_present": any(k in png_text for k in GENERATOR_KEYS) if fmt == "PNG" else None,
    }
    truth["width"], truth["height"] = width, height
    return data, truth, indicators


FORMATS = ["JPEG", "JPEG", "JPEG", "PNG", "TIFF", "WEBP", "JPEG", "PNG"]
EXT = {"JPEG": "jpg", "PNG": "png", "TIFF": "tif", "WEBP": "webp"}


def stripped(seed: int, fmt: str) -> bytes:
    rng = random.Random(seed * 7 + 1)
    image = pixels(rng, 64, 48)
    buf = io.BytesIO()
    image.save(buf, fmt, **({"quality": 80} if fmt == "JPEG" else {}))
    return buf.getvalue()


def build(out: Path, seeds: list[int], hostile: bool) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    manifest = {"seeds": seeds, "files": []}
    for seed in seeds:
        for index, fmt in enumerate(FORMATS):
            data, truth, indicators = plant(seed, index, fmt)
            name = f"mm-{seed:03d}-{index}.{EXT[fmt]}"
            (out / name).write_bytes(data)
            manifest["files"].append({"file": name, "format": fmt, "seed": seed, "truth": truth, "indicators": indicators, "kind": "planted"})
        for fmt in ("JPEG", "PNG"):
            name = f"mm-{seed:03d}-stripped.{EXT[fmt]}"
            (out / name).write_bytes(stripped(seed, fmt))
            manifest["files"].append({"file": name, "format": fmt, "seed": seed, "truth": {}, "indicators": {}, "kind": "stripped"})
    if hostile:
        manifest["hostile"] = build_hostile(out, [f for f in manifest["files"] if f["kind"] == "planted"])
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=1), encoding="utf-8")
    return manifest


def build_hostile(out: Path, planted: list[dict]) -> list[str]:
    """Fixed list of mutations of planted pictures: truncations at several points, IFD offset loops, absurd counts, an XMP entity bomb, deep XMP nesting, oversize text."""
    made: list[str] = []

    def save(name: str, data: bytes) -> None:
        (out / name).write_bytes(data)
        made.append(name)

    jpegs = [f for f in planted if f["format"] == "JPEG" and any(k.startswith("camera.") for k in f["truth"])]
    pngs = [f for f in planted if f["format"] == "PNG"]
    for n, f in enumerate(jpegs[:12]):
        data = (out / f["file"]).read_bytes()
        for cut_name, cut in (("t1", len(data) // 3), ("t2", len(data) // 2), ("t3", 40), ("t4", 200)):
            save(f"hostile-{n:02d}-{cut_name}.jpg", data[:cut])
        # IFD0 next-offset pointing back to the IFD0 itself: a loop
        marker = data.find(b"Exif\0\0")
        if marker > 0:
            tiff = marker + 6
            bo = data[tiff:tiff + 2]
            e = "<" if bo == b"II" else ">"
            ifd0 = tiff + struct.unpack(e + "I", data[tiff + 4:tiff + 8])[0]
            count = struct.unpack(e + "H", data[ifd0:ifd0 + 2])[0]
            nxt = ifd0 + 2 + 12 * count
            mutated = bytearray(data)
            mutated[nxt:nxt + 4] = struct.pack(e + "I", 8)       # IFD1 = IFD0
            save(f"hostile-{n:02d}-loop.jpg", bytes(mutated))
            big = bytearray(data)
            big[ifd0 + 2 + 4:ifd0 + 2 + 8] = struct.pack(e + "I", 0x7FFFFFFF)   # first entry claims 2^31 values
            save(f"hostile-{n:02d}-count.jpg", bytes(big))
            far = bytearray(data)
            far[ifd0 + 2 + 8:ifd0 + 2 + 12] = struct.pack(e + "I", 0x7FFFFFF0)  # first entry's value offset far outside the file
            save(f"hostile-{n:02d}-offset.jpg", bytes(far))
    bomb = ('<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?><!DOCTYPE x [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;"><!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">'
            '<!ENTITY d "&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;"><!ENTITY e "&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;"><!ENTITY f "&e;&e;&e;&e;&e;&e;&e;&e;&e;&e;"><!ENTITY g "&f;&f;&f;&f;&f;&f;&f;&f;&f;&f;"><!ENTITY h "&g;&g;&g;&g;&g;&g;&g;&g;&g;&g;">]>'
            '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:CreatorTool="&h;"/></rdf:RDF></x:xmpmeta>').encode("utf-8")
    deep = ("<a>" * 10000 + "</a>" * 10000)
    deep_xmp = ('<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">' + deep + '</rdf:RDF></x:xmpmeta>').encode("utf-8")
    base_jpeg = jpeg_bytes(pixels(random.Random(99), 64, 48))
    for n in range(8):
        save(f"hostile-xmp-bomb-{n}.jpg", jpeg_insert(base_jpeg, [app(0xE1, b"http://ns.adobe.com/xap/1.0/\0" + bomb)]))
        save(f"hostile-xmp-deep-{n}.jpg", jpeg_insert(base_jpeg, [app(0xE1, b"http://ns.adobe.com/xap/1.0/\0" + deep_xmp[:60000])]))
    huge = struct.pack("<2sHI", b"II", 42, 8) + struct.pack("<H", 1) + struct.pack("<HHII", 0x010F, ASCII, 5_000_000, 26) + struct.pack("<I", 0) + b"x" * 40
    save("hostile-huge-ascii.jpg", jpeg_insert(base_jpeg, [app(0xE1, b"Exif\0\0" + huge)]))
    for n, f in enumerate(pngs[:8]):
        data = (out / f["file"]).read_bytes()
        save(f"hostile-png-{n}-trunc.png", data[: len(data) // 2])
        bad = bytearray(data)
        i = bad.find(b"IDAT")
        if i > 4:
            bad[i - 4:i] = struct.pack(">I", 0x7FFFFFF0)     # a chunk that claims 2 GB
        save(f"hostile-png-{n}-length.png", bytes(bad))
    save("hostile-empty.jpg", b"")
    save("hostile-soi.jpg", b"\xff\xd8")
    save("hostile-noise.png", bytes(random.Random(5).randrange(256) for _ in range(5000)))
    return made


def parse_seeds(text: str) -> list[int]:
    out: list[int] = []
    for part in text.split(","):
        if "-" in part:
            a, b = part.split("-")
            out += list(range(int(a), int(b) + 1))
        else:
            out.append(int(part))
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--seeds", default="1-20")
    ap.add_argument("--hostile", action="store_true")
    ap.add_argument("--allow-sealed", action="store_true")
    args = ap.parse_args()
    seeds = parse_seeds(args.seeds)
    if any(s in SEALED for s in seeds) and not args.allow_sealed:
        print("seeds 101-200 are SEALED: generate them once, after the reader is frozen, with --allow-sealed", file=sys.stderr)
        return 2
    if any(s not in DEV and s not in SEALED for s in seeds):
        print("seeds outside 1-20 and 101-200 are not part of the registered partition", file=sys.stderr)
        return 2
    manifest = build(Path(args.out), seeds, args.hostile)
    print(f"{len(manifest['files'])} pictures for seeds {seeds[0]}..{seeds[-1]}" + (f", {len(manifest.get('hostile', []))} hostile files" if args.hostile else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
