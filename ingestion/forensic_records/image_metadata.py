"""What a picture file STATES about itself (programme step MF-2a, docs/data/image-metadata-preregistration-20261126.md).

A bounded reader of the metadata structures of JPEG, PNG, TIFF and WebP files: EXIF (IFD0, Exif IFD, GPS IFD, the embedded thumbnail's size), XMP, IPTC-IIM, PNG text chunks, the ICC profile description and file facts.
It reads fields, never pixels, and stores no thumbnail bytes. Every number and string is a statement of the file, which is trivially editable and usually stripped: nothing here says what happened, and an absent field is
absent (never a default). Time: the three EXIF times are kept as written (local, without a zone); a UTC instant is derived ONLY when the file states an offset for that time.

Safety (hostile files): every read goes through a Source that refuses reads beyond the file or beyond a cap, IFD walks keep a visited set and a count cap, text is cut at a size cap, XMP is refused when it declares a DOCTYPE or an
entity (an XMP packet never needs one) and is parsed with a nesting limit, and the whole read has a time limit. A file that cannot be read in full still returns what was read, with the reason in `problems`.

The writer of the test files (tools/showcase/build_image_metadata_set.py) shares no code with this module.
"""
from __future__ import annotations

import io
import re
import struct
import time
import xml.etree.ElementTree as ET
import zlib
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

IMAGE_METADATA_VERSION = "image-metadata-1.0.2-development"
IMAGE_METADATA_CONTRACT = "forensics.image-metadata/v1"

MAX_READ = 16 * 1024 * 1024          # no single read is larger than this
MAX_XMP = 4 * 1024 * 1024
MAX_ICC = 8 * 1024 * 1024
MAX_TEXT = 1024 * 1024
MAX_IFD_ENTRIES = 1024
MAX_IFDS = 64
MAX_VALUE_COUNT = 1 << 20            # a rational/short list longer than this is not a metadata value
MAX_SEGMENTS = 4096
MAX_CHUNKS = 100_000
MAX_XML_DEPTH = 64
TIME_LIMIT_SECONDS = 2.0
# The XMP APP1 signature: the standard one, and the form some software writes ("XMP\0" in place of "http"; found in 4 of the 150 public test-pack pictures on 2026-11-26).
XMP_JPEG_SIGNATURES = (b"http://ns.adobe.com/xap/1.0/\0", b"XMP\0://ns.adobe.com/xap/1.0/\0")
GENERATOR_TEXT_KEYS = {"parameters", "prompt", "workflow", "dream", "sd-metadata", "invokeai_metadata"}

_TYPE_SIZE = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4, 129: 1}


class Unreadable(Exception):
    """The structure cannot be followed any further (the reason is the message)."""


class Source:
    """Random access to the bytes of a file or a buffer with bounds and a deadline."""

    def __init__(self, handle, size: int, deadline: float):
        self.h, self.size, self.deadline = handle, size, deadline

    def read(self, offset: int, n: int) -> bytes:
        if time.monotonic() > self.deadline:
            raise Unreadable("time limit reached")
        if offset < 0 or n < 0 or n > MAX_READ:
            raise Unreadable(f"read of {n} bytes at {offset} refused")
        if offset + n > self.size:
            raise Unreadable(f"read of {n} bytes at {offset} is beyond the end of the data ({self.size} bytes)")
        self.h.seek(offset)
        data = self.h.read(n)
        if len(data) != n:
            raise Unreadable("short read")
        return data

    def sub(self, offset: int, n: int) -> "Source":
        return Source(io.BytesIO(self.read(offset, n)), n, self.deadline)


def _text(raw: bytes) -> str | None:
    """A string field: cut at the first NUL, UTF-8 when valid (Exif 3.0 allows it, phones write it), otherwise Latin-1; trailing blanks are removed. Empty is absent."""
    raw = raw.split(b"\0", 1)[0]
    try:
        value = raw.decode("utf-8")
    except UnicodeDecodeError:
        value = raw.decode("latin-1")
    value = value.rstrip()
    return value or None


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# TIFF / EXIF
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def _read_ifd(src: Source, e: str, offset: int, problems: list[str], visited: set[int], label: str) -> tuple[dict[int, Any], int]:
    """One IFD: {tag: value} and the offset of the next IFD (0 when none). Values: str for ASCII/UTF-8, bytes for BYTE/UNDEFINED, lists of int or float for the numeric types (rationals are floats, None for x/0)."""
    if offset in visited:
        problems.append(f"{label}: IFD loop at offset {offset}")
        return {}, 0
    visited.add(offset)
    count = struct.unpack(e + "H", src.read(offset, 2))[0]
    if count > MAX_IFD_ENTRIES:
        problems.append(f"{label}: {count} entries claimed, only {MAX_IFD_ENTRIES} read")
    out: dict[int, Any] = {}
    n = min(count, MAX_IFD_ENTRIES)
    entries = src.read(offset + 2, 12 * n) if n else b""
    for i in range(n):
        tag, typ, cnt = struct.unpack(e + "HHI", entries[12 * i:12 * i + 8])
        size = _TYPE_SIZE.get(typ)
        if size is None or (typ not in (1, 2, 6, 7, 129) and cnt > MAX_VALUE_COUNT) or cnt > MAX_READ:
            problems.append(f"{label}: tag 0x{tag:04X} has type {typ} count {cnt}, skipped")
            continue
        total = size * cnt
        try:
            if total <= 4:
                data = entries[12 * i + 8:12 * i + 8 + total]
            else:
                voff = struct.unpack(e + "I", entries[12 * i + 8:12 * i + 12])[0]
                if total > MAX_READ:
                    problems.append(f"{label}: tag 0x{tag:04X} is {total} bytes, skipped")
                    continue
                data = src.read(voff, total)
        except Unreadable as exc:
            problems.append(f"{label}: tag 0x{tag:04X}: {exc}")
            continue
        if typ in (2, 129):
            out[tag] = _text(data)
        elif typ in (1, 7, 6):
            out[tag] = data
        elif typ == 3:
            out[tag] = list(struct.unpack(e + "H" * cnt, data))
        elif typ == 8:
            out[tag] = list(struct.unpack(e + "h" * cnt, data))
        elif typ == 4:
            out[tag] = list(struct.unpack(e + "I" * cnt, data))
        elif typ == 9:
            out[tag] = list(struct.unpack(e + "i" * cnt, data))
        elif typ == 5:
            vals = struct.unpack(e + "II" * cnt, data)
            out[tag] = [(vals[2 * k] / vals[2 * k + 1]) if vals[2 * k + 1] else None for k in range(cnt)]
        elif typ == 10:
            vals = struct.unpack(e + "ii" * cnt, data)
            out[tag] = [(vals[2 * k] / vals[2 * k + 1]) if vals[2 * k + 1] else None for k in range(cnt)]
        elif typ == 11:
            out[tag] = list(struct.unpack(e + "f" * cnt, data))
        elif typ == 12:
            out[tag] = list(struct.unpack(e + "d" * cnt, data))
    try:
        nxt = struct.unpack(e + "I", src.read(offset + 2 + 12 * n, 4))[0]
    except Unreadable:
        nxt = 0
    return out, nxt


def parse_tiff(src: Source, problems: list[str]) -> dict[str, Any]:
    """The IFDs of a TIFF structure: {'ifd0', 'exif', 'gps', 'ifd1', 'frames', 'endian'}."""
    header = src.read(0, 8)
    if header[:2] == b"II":
        e = "<"
    elif header[:2] == b"MM":
        e = ">"
    else:
        raise Unreadable("no TIFF byte order mark")
    if struct.unpack(e + "H", header[2:4])[0] != 42:
        raise Unreadable("TIFF magic number is not 42")
    first = struct.unpack(e + "I", header[4:8])[0]
    visited: set[int] = set()
    ifd0, nxt = _read_ifd(src, e, first, problems, visited, "IFD0")
    result: dict[str, Any] = {"ifd0": ifd0, "exif": {}, "gps": {}, "ifd1": {}, "frames": 1, "endian": e}
    for key, tag, label in (("exif", 0x8769, "Exif IFD"), ("gps", 0x8825, "GPS IFD")):
        pointer = ifd0.get(tag)
        if isinstance(pointer, list) and pointer:
            try:
                result[key], _ = _read_ifd(src, e, pointer[0], problems, visited, label)
            except Unreadable as exc:
                problems.append(f"{label}: {exc}")
    frames = 1
    seen = 0
    follow = nxt
    while follow and seen < MAX_IFDS:
        seen += 1
        try:
            ifd, after = _read_ifd(src, e, follow, problems, visited, f"IFD{seen}")
        except Unreadable as exc:
            problems.append(f"IFD{seen}: {exc}")
            break
        if seen == 1:
            result["ifd1"] = ifd
        frames += 1
        follow = after
    result["frames"] = frames
    return result


def _jpeg_size(data: bytes) -> tuple[int, int] | None:
    """Width and height from the SOF marker of a (small) JPEG, such as an EXIF thumbnail."""
    i = 2
    while i + 4 <= len(data):
        if data[i] != 0xFF:
            i += 1
            continue
        marker = data[i + 1]
        if marker == 0xFF:
            i += 1
            continue
        if marker in (0xD8, 0x01) or 0xD0 <= marker <= 0xD7:
            i += 2
            continue
        length = struct.unpack(">H", data[i + 2:i + 4])[0]
        if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC) and i + 9 <= len(data):
            h, w = struct.unpack(">HH", data[i + 5:i + 9])
            return w, h
        if marker == 0xDA:
            return None
        i += 2 + length
    return None


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# field extraction
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
_EXIF_TIME = re.compile(r"^(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})$")
_OFFSET = re.compile(r"^([+-])(\d{2}):(\d{2})$")


def _put(fields: dict, path: str, value: Any) -> None:
    if value is None or value == "" or value == []:
        return
    node = fields
    parts = path.split(".")
    for part in parts[:-1]:
        node = node.setdefault(part, {})
    node[parts[-1]] = value


def _exif_time(fields: dict, prefix: str, stated: str | None, sub: str | None, offset: str | None, problems: list[str]) -> datetime | None:
    if not stated:
        return None
    m = _EXIF_TIME.match(stated.strip())
    if not m:
        problems.append(f"{prefix}: '{stated[:30]}' is not an EXIF time")
        return None
    try:
        local = datetime(*(int(g) for g in m.groups()))
    except ValueError:
        problems.append(f"{prefix}: '{stated}' is not a real date")
        return None
    text = local.strftime("%Y-%m-%dT%H:%M:%S")
    digits = "".join(ch for ch in (sub or "") if ch.isdigit())
    if digits:
        text += "." + digits
    _put(fields, prefix + ".local", text)
    off = _OFFSET.match(offset.strip()) if offset else None
    if offset and not off:
        problems.append(f"{prefix}: offset '{offset[:12]}' is not +-HH:MM")
    if off:
        minutes = (int(off.group(2)) * 60 + int(off.group(3))) * (1 if off.group(1) == "+" else -1)
        _put(fields, prefix + ".offset", offset.strip())
        utc = local - timedelta(minutes=minutes)
        _put(fields, prefix + ".utc", utc.strftime("%Y-%m-%dT%H:%M:%S") + ("." + digits if digits else "") + "Z")
    return local


def _first(v: Any) -> Any:
    return v[0] if isinstance(v, list) and v else None


def _num(ifd: dict, tag: int, label: str, problems: list[str], integer: bool = False, low: float | None = None, high: float | None = None, exclusive_low: bool = False) -> Any:
    """A number the file states: the value when it has the right kind and is in range, otherwise None WITH the reason in `problems` (a stated value is never dropped silently). Absent is absent."""
    if tag not in ifd:
        return None
    value = _first(ifd[tag])
    kind_ok = isinstance(value, int) and not isinstance(value, bool) if integer else isinstance(value, (int, float)) and not isinstance(value, bool)
    in_range = kind_ok and (low is None or (value > low if exclusive_low else value >= low)) and (high is None or value <= high)
    if not in_range:
        shown = value if isinstance(value, (int, float)) else "(not a number)"
        problems.append(f"{label}: the file states {shown}, which is not usable: not reported")
        return None
    return value


def _gps_coordinate(values: Any, ref: Any, positive: str, negative: str, limit: float, label: str, problems: list[str]) -> float | None:
    if not isinstance(values, list) or len(values) != 3 or any(x is None for x in values) or not isinstance(ref, str) or not ref:
        return None
    degrees = values[0] + values[1] / 60 + values[2] / 3600
    sign = {positive: 1, negative: -1}.get(ref[0].upper())
    if sign is None or degrees > limit:
        problems.append(f"GPS {label}: reference '{ref[:3]}' or value {degrees:.4f} is not valid")
        return None
    return sign * degrees


def fields_from_exif(tiff: dict[str, Any], fields: dict, problems: list[str]) -> dict[str, Any]:
    """Fills `fields` from the IFDs. Returns facts the indicators need: the original and modified times and the thumbnail size."""
    ifd0, exif, gps, ifd1 = tiff["ifd0"], tiff["exif"], tiff["gps"], tiff["ifd1"]
    s = lambda d, t: d.get(t) if isinstance(d.get(t), str) else None
    _put(fields, "camera.make", s(ifd0, 0x010F))
    _put(fields, "camera.model", s(ifd0, 0x0110))
    _put(fields, "camera.lens_make", s(exif, 0xA433))
    _put(fields, "camera.lens_model", s(exif, 0xA434))
    _put(fields, "camera.body_serial", s(exif, 0xA431))
    _put(fields, "camera.lens_serial", s(exif, 0xA435))
    _put(fields, "software.exif", s(ifd0, 0x0131))
    _put(fields, "exif.artist", s(ifd0, 0x013B))
    _put(fields, "exif.copyright", s(ifd0, 0x8298))
    _put(fields, "orientation", _num(ifd0, 0x0112, "orientation", problems, integer=True, low=1, high=8))
    original = _exif_time(fields, "time.original", s(exif, 0x9003), s(exif, 0x9291), s(exif, 0x9011), problems)
    _exif_time(fields, "time.digitized", s(exif, 0x9004), s(exif, 0x9292), s(exif, 0x9012), problems)
    modified = _exif_time(fields, "time.modified", s(ifd0, 0x0132), s(exif, 0x9290), s(exif, 0x9010), problems)
    _put(fields, "exposure.exposure_time_s", _num(exif, 0x829A, "exposure time", problems, low=0.0, exclusive_low=True))
    _put(fields, "exposure.f_number", _num(exif, 0x829D, "f-number", problems, low=0.0, exclusive_low=True))
    _put(fields, "exposure.iso", _num(exif, 0x8827, "ISO", problems, integer=True, low=1))
    _put(fields, "exposure.focal_length_mm", _num(exif, 0x920A, "focal length", problems, low=0.0, exclusive_low=True))
    _put(fields, "exposure.flash", _num(exif, 0x9209, "flash", problems, integer=True, low=0))
    lat = _gps_coordinate(gps.get(0x0002), gps.get(0x0001), "N", "S", 90.0, "latitude", problems)
    lon = _gps_coordinate(gps.get(0x0004), gps.get(0x0003), "E", "W", 180.0, "longitude", problems)
    if lat is not None and lon is not None:
        _put(fields, "gps.latitude", lat)
        _put(fields, "gps.longitude", lon)
        altitude = _num(gps, 0x0006, "GPS altitude", problems, low=0.0)
        if altitude is not None:
            below = gps.get(0x0005)
            _put(fields, "gps.altitude_m", -altitude if isinstance(below, bytes) and below[:1] == b"\x01" else altitude)
        _put(fields, "gps.horizontal_error_m", _num(gps, 0x001F, "GPS positioning error", problems, low=0.0))
        _put(fields, "gps.datum", s(gps, 0x0012))
        _put(fields, "gps.direction_deg", _num(gps, 0x0011, "GPS direction", problems, low=0.0, high=360.0))
        stamp, date = gps.get(0x0007), s(gps, 0x001D)
        if isinstance(stamp, list) and len(stamp) == 3 and None not in stamp and date and re.match(r"^\d{4}:\d{2}:\d{2}$", date):
            try:
                moment = datetime.strptime(date, "%Y:%m:%d") + timedelta(hours=stamp[0], minutes=stamp[1], seconds=stamp[2])
                _put(fields, "gps.timestamp_utc", moment.strftime("%Y-%m-%dT%H:%M:%SZ"))
            except (ValueError, OverflowError):
                problems.append("GPS time stamp is not a real time")
    elif set(gps) - {0x0000}:
        # a GPS block that holds only the version id is the stub cameras write when location is off (32 of 98 real Orion pictures): nothing was dropped, so nothing is reported (amendment A3);
        # any other GPS tag without a usable position is something the file states that is not reported, so it is named
        problems.append("GPS tags present without a usable latitude and longitude")
    return {"original": original, "modified": modified, "thumb": ifd1}


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# XMP
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
_NS_XMP = "{http://ns.adobe.com/xap/1.0/}"
_NS_DC = "{http://purl.org/dc/elements/1.1/}"
_NS_MM = "{http://ns.adobe.com/xap/1.0/mm/}"
_NS_EVT = "{http://ns.adobe.com/xap/1.0/sType/ResourceEvent#}"
_NS_RDF = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}"
_NS_XML_LANG = "{http://www.w3.org/XML/1998/namespace}lang"


def parse_xmp(data: bytes, fields: dict, problems: list[str]) -> None:
    if len(data) > MAX_XMP:
        problems.append("XMP packet larger than the limit, not read")
        return
    lowered = data[:200000].lower()
    if b"<!doctype" in lowered or b"<!entity" in lowered:
        problems.append("XMP packet declares a DOCTYPE or an entity: refused")
        return
    depth = 0
    try:
        events = ET.iterparse(io.BytesIO(data), events=("start", "end"))
        root = None
        for event, element in events:
            if event == "start":
                depth += 1
                if depth > MAX_XML_DEPTH:
                    problems.append("XMP nesting deeper than the limit: not read")
                    return
                if root is None:
                    root = element
            else:
                depth -= 1
    except ET.ParseError as exc:
        problems.append(f"XMP is not well-formed: {str(exc)[:60]}")
        return
    if root is None:
        return
    for desc in root.iter(_NS_RDF + "Description"):
        for tag, path in ((_NS_XMP + "CreatorTool", "software.xmp_creator_tool"), (_NS_XMP + "CreateDate", "xmp.create_date"), (_NS_XMP + "ModifyDate", "xmp.modify_date")):
            value = desc.attrib.get(tag)
            if value is None:
                child = desc.find(tag)
                value = child.text if child is not None else None
            if value is not None:
                _put(fields, path, value.strip() or None)
        creator = desc.find(_NS_DC + "creator")
        if creator is not None:
            names = [(li.text or "").strip() for li in creator.iter(_NS_RDF + "li")]
            _put(fields, "xmp.creators", [n for n in names if n])
        title = desc.find(_NS_DC + "title")
        if title is not None:
            items = list(title.iter(_NS_RDF + "li"))
            chosen = next((li for li in items if li.attrib.get(_NS_XML_LANG) == "x-default"), items[0] if items else None)
            if chosen is not None:
                _put(fields, "xmp.title", (chosen.text or "").strip() or None)
        history = desc.find(_NS_MM + "History")
        if history is not None:
            actions, agents = [], []
            for li in history.iter(_NS_RDF + "li"):
                action = li.attrib.get(_NS_EVT + "action")
                agent = li.attrib.get(_NS_EVT + "softwareAgent")
                if action is None:
                    node = li.find(_NS_EVT + "action")
                    action = node.text if node is not None else None
                if agent is None:
                    node = li.find(_NS_EVT + "softwareAgent")
                    agent = node.text if node is not None else None
                if action:
                    actions.append(action.strip())
                if agent:
                    agents.append(agent.strip())
            _put(fields, "xmp.history_actions", actions)
            _put(fields, "xmp.history_software", agents)


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# IPTC and ICC
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def parse_iptc(payload: bytes, fields: dict, problems: list[str]) -> bool:
    """A JPEG APP13 payload (Photoshop 3.0): the IPTC-IIM datasets of resource 0x0404. True when an IPTC block was found."""
    if not payload.startswith(b"Photoshop 3.0\0"):
        return False
    pos = len(b"Photoshop 3.0\0")
    found = False
    blocks = 0
    while pos + 12 <= len(payload) and payload[pos:pos + 4] == b"8BIM" and blocks < 1000:
        blocks += 1
        rid = struct.unpack(">H", payload[pos + 4:pos + 6])[0]
        name_len = payload[pos + 6]
        pos2 = pos + 7 + name_len
        if (1 + name_len) % 2:       # the Pascal string is padded to an even length
            pos2 += 1
        if pos2 + 4 > len(payload):
            break
        size = struct.unpack(">I", payload[pos2:pos2 + 4])[0]
        data = payload[pos2 + 4:pos2 + 4 + size]
        pos = pos2 + 4 + size + (size % 2)
        if rid != 0x0404:
            continue
        found = True
        utf8 = False
        i = 0
        keywords: list[str] = []
        values: dict[tuple[int, int], str] = {}
        while i + 5 <= len(data) and data[i] == 0x1C:
            record, number = data[i + 1], data[i + 2]
            length = struct.unpack(">H", data[i + 3:i + 5])[0]
            if length & 0x8000:
                problems.append("IPTC extended dataset: stopped")
                break
            value = data[i + 5:i + 5 + length]
            i += 5 + length
            if (record, number) == (1, 90):
                utf8 = value == b"\x1b%G"
                continue
            if record != 2:
                continue
            try:
                decoded = value.decode("utf-8") if utf8 else (_text(value) or "")
            except UnicodeDecodeError:
                decoded = value.decode("latin-1")
            decoded = decoded.rstrip()
            if (record, number) == (2, 25):
                if decoded:
                    keywords.append(decoded)
            else:
                values[(record, number)] = decoded
        _put(fields, "iptc.caption", values.get((2, 120)))
        _put(fields, "iptc.keywords", keywords)
        _put(fields, "iptc.credit", values.get((2, 110)))
        _put(fields, "iptc.city", values.get((2, 90)))
        _put(fields, "iptc.country", values.get((2, 101)))
    return found


def parse_icc(profile: bytes, fields: dict, problems: list[str]) -> bool:
    """The description of an ICC profile (version 2 'desc' or version 4 'mluc')."""
    if len(profile) < 132 or profile[36:40] != b"acsp":
        problems.append("ICC profile is not valid")
        return False
    count = struct.unpack(">I", profile[128:132])[0]
    for k in range(min(count, 256)):
        entry = profile[132 + 12 * k:144 + 12 * k]
        if len(entry) < 12:
            break
        sig, offset, size = struct.unpack(">4sII", entry)
        if sig != b"desc":
            continue
        tag = profile[offset:offset + min(size, 65536)]
        kind = tag[:4]
        try:
            if kind == b"desc":
                n = struct.unpack(">I", tag[8:12])[0]
                _put(fields, "icc.description", _text(tag[12:12 + n]))
            elif kind == b"mluc":
                records = struct.unpack(">I", tag[8:12])[0]
                if records:
                    length, off = struct.unpack(">II", tag[20:28])
                    _put(fields, "icc.description", tag[off:off + length].decode("utf-16-be", "replace").rstrip("\0 ") or None)
        except struct.error:
            problems.append("ICC description is truncated")
        return True
    return True


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# containers
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
class _Facts:
    def __init__(self) -> None:
        self.width: int | None = None
        self.height: int | None = None
        self.frames = 1
        self.exif: bytes | None = None
        self.xmp: bytes | None = None
        self.icc: bytes | None = None
        self.iptc_payload: bytes | None = None
        self.png_text: dict[str, str] = {}
        self.tiff_struct: dict[str, Any] | None = None
        self.exif_source: Source | None = None


def _read_jpeg(src: Source, facts: _Facts, problems: list[str]) -> None:
    pos = 2
    icc_parts: dict[int, bytes] = {}
    for _ in range(MAX_SEGMENTS):
        try:
            head = src.read(pos, 2)
        except Unreadable:
            break
        if head[0] != 0xFF:
            pos += 1
            continue
        marker = head[1]
        if marker == 0xFF:
            pos += 1
            continue
        if marker in (0xD8, 0x01) or 0xD0 <= marker <= 0xD7:
            pos += 2
            continue
        if marker in (0xD9, 0xDA):       # end of image or start of the scan: the metadata segments are before it
            break
        try:
            length = struct.unpack(">H", src.read(pos + 2, 2))[0]
        except Unreadable:
            problems.append("JPEG segment header is truncated")
            break
        if length < 2:
            problems.append("JPEG segment with an impossible length")
            break
        body_len = length - 2
        try:
            if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
                h, w = struct.unpack(">HH", src.read(pos + 5, 4))
                facts.width, facts.height = w, h
            elif marker == 0xE1:
                body = src.read(pos + 4, body_len)
                if body.startswith(b"Exif\0\0") and facts.exif is None:
                    facts.exif = body[6:]
                elif facts.xmp is None and any(body.startswith(sig) for sig in XMP_JPEG_SIGNATURES):
                    facts.xmp = body[len(XMP_JPEG_SIGNATURES[0]):]
            elif marker == 0xE2:
                body = src.read(pos + 4, body_len)
                if body.startswith(b"ICC_PROFILE\0") and len(body) > 14:
                    icc_parts[body[12]] = body[14:]
            elif marker == 0xED and facts.iptc_payload is None:
                facts.iptc_payload = src.read(pos + 4, body_len)
        except Unreadable as exc:
            problems.append(f"JPEG segment 0x{marker:02X}: {exc}")
            break
        pos += 2 + length
    if icc_parts:
        facts.icc = b"".join(icc_parts[k] for k in sorted(icc_parts))[:MAX_ICC]


def _inflate(data: bytes, limit: int, problems: list[str]) -> bytes | None:
    d = zlib.decompressobj()
    try:
        out = d.decompress(data, limit)
    except zlib.error:
        problems.append("a compressed PNG chunk is damaged")
        return None
    if d.unconsumed_tail:
        problems.append("a compressed PNG chunk expands beyond the limit: cut")
    return out


def _read_png(src: Source, facts: _Facts, problems: list[str]) -> None:
    pos = 8
    for _ in range(MAX_CHUNKS):
        try:
            length, kind = struct.unpack(">I4s", src.read(pos, 8))
        except Unreadable:
            problems.append("PNG ends without IEND")
            return
        if length > src.size - pos - 12:
            problems.append(f"PNG chunk {kind!r} claims {length} bytes, more than the file holds")
            return
        body_pos = pos + 8
        try:
            if kind == b"IHDR" and length >= 8:
                facts.width, facts.height = struct.unpack(">II", src.read(body_pos, 8))
            elif kind == b"eXIf" and length <= MAX_READ:
                facts.exif = src.read(body_pos, length)
            elif kind == b"tEXt" and length <= MAX_TEXT:
                key, _, value = src.read(body_pos, length).partition(b"\0")
                facts.png_text.setdefault(key.decode("latin-1")[:80], value.decode("latin-1"))
            elif kind == b"zTXt" and length <= MAX_TEXT:
                body = src.read(body_pos, length)
                key, _, rest = body.partition(b"\0")
                text = _inflate(rest[1:], MAX_TEXT, problems)
                if text is not None:
                    facts.png_text.setdefault(key.decode("latin-1")[:80], text.decode("latin-1"))
            elif kind == b"iTXt" and length <= MAX_XMP:
                body = src.read(body_pos, length)
                key, _, rest = body.partition(b"\0")
                if len(rest) >= 2:
                    flag = rest[0]
                    after = rest[2:]
                    _, _, after = after.partition(b"\0")     # language tag
                    _, _, text = after.partition(b"\0")      # translated keyword
                    if flag == 1:
                        text = _inflate(text, MAX_XMP, problems) or b""
                    name = key.decode("utf-8", "replace")[:80]
                    if name == "XML:com.adobe.xmp":
                        facts.xmp = text
                    else:
                        facts.png_text.setdefault(name, text.decode("utf-8", "replace"))
            elif kind == b"iCCP" and length <= MAX_ICC:
                body = src.read(body_pos, length)
                _, _, rest = body.partition(b"\0")
                profile = _inflate(rest[1:], MAX_ICC, problems)
                if profile:
                    facts.icc = profile
            elif kind == b"IEND":
                return
        except Unreadable as exc:
            problems.append(f"PNG chunk {kind!r}: {exc}")
            return
        pos = body_pos + length + 4


def _read_webp(src: Source, facts: _Facts, problems: list[str]) -> None:
    pos = 12
    for _ in range(MAX_CHUNKS):
        try:
            kind, length = struct.unpack("<4sI", src.read(pos, 8))
        except Unreadable:
            return
        if length > src.size - pos - 8:
            problems.append(f"WebP chunk {kind!r} claims {length} bytes, more than the file holds")
            return
        body_pos = pos + 8
        try:
            if kind == b"VP8X" and length >= 10:
                body = src.read(body_pos, 10)
                facts.width = int.from_bytes(body[4:7], "little") + 1
                facts.height = int.from_bytes(body[7:10], "little") + 1
            elif kind == b"VP8L" and length >= 5 and facts.width is None:
                b = src.read(body_pos, 5)
                bits = int.from_bytes(b[1:5], "little")
                facts.width, facts.height = (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
            elif kind == b"VP8 " and length >= 10 and facts.width is None:
                b = src.read(body_pos, 10)
                facts.width, facts.height = struct.unpack("<HH", b[6:10])
                facts.width &= 0x3FFF
                facts.height &= 0x3FFF
            elif kind == b"EXIF" and length <= MAX_READ:
                data = src.read(body_pos, length)
                facts.exif = data[6:] if data.startswith(b"Exif\0\0") else data
            elif kind == b"XMP " and length <= MAX_XMP:
                facts.xmp = src.read(body_pos, length)
            elif kind == b"ICCP" and length <= MAX_ICC:
                facts.icc = src.read(body_pos, length)
        except Unreadable as exc:
            problems.append(f"WebP chunk {kind!r}: {exc}")
            return
        pos = body_pos + length + (length % 2)


# ----------------------------------------------------------------------------------------------------------------------------------------------------------
# the reader
# ----------------------------------------------------------------------------------------------------------------------------------------------------------
def read_image_metadata(path: str | Path, time_limit: float = TIME_LIMIT_SECONDS) -> dict[str, Any]:
    """Reads one picture file. Returns {'readable', 'format', 'fields', 'file', 'present', 'indicators', 'problems', 'metadata_found'}.
    `fields` holds only what the file states (absent fields are absent); `file` holds the container facts; `indicators` each compare two stated things (see the module description) and are None when they cannot be decided."""
    problems: list[str] = []
    fields: dict[str, Any] = {}
    deadline = time.monotonic() + time_limit
    result: dict[str, Any] = {"contract": IMAGE_METADATA_CONTRACT, "version": IMAGE_METADATA_VERSION, "readable": False, "format": None, "fields": fields, "file": {}, "present": {"exif": False, "xmp": False, "iptc": False, "icc": False, "png_text": False},
                              "indicators": {}, "problems": problems, "metadata_found": False}
    facts = _Facts()
    exif_facts: dict[str, Any] = {}
    try:
        with open(path, "rb") as handle:
            handle.seek(0, 2)
            size = handle.tell()
            result["file"]["size_bytes"] = size
            src = Source(handle, size, deadline)
            try:
                head = src.read(0, min(size, 16)) if size else b""
            except Unreadable:
                head = b""
            fmt = None
            try:
                if head[:3] == b"\xff\xd8\xff":
                    fmt = "JPEG"
                    _read_jpeg(src, facts, problems)
                elif head[:8] == b"\x89PNG\r\n\x1a\n":
                    fmt = "PNG"
                    _read_png(src, facts, problems)
                elif head[:4] == b"RIFF" and head[8:12] == b"WEBP":
                    fmt = "WEBP"
                    _read_webp(src, facts, problems)
                elif head[:2] in (b"II", b"MM") and size >= 8:
                    fmt = "TIFF"
                    facts.tiff_struct = parse_tiff(src, problems)
                    ifd0 = facts.tiff_struct["ifd0"]
                    w, h = _first(ifd0.get(0x0100)), _first(ifd0.get(0x0101))
                    facts.width, facts.height, facts.frames = w, h, facts.tiff_struct["frames"]
                    xmp = ifd0.get(0x02BC)
                    if isinstance(xmp, bytes):
                        facts.xmp = xmp[:MAX_XMP]
                    icc = ifd0.get(0x8773)
                    if isinstance(icc, bytes):
                        facts.icc = icc[:MAX_ICC]
                else:
                    problems.append("not a JPEG, PNG, TIFF or WebP file")
            except Unreadable as exc:
                problems.append(str(exc))
            result["format"] = fmt
            result["file"].update({"format": fmt, "width": facts.width, "height": facts.height, "frames": facts.frames})
            result["readable"] = fmt is not None

            if facts.exif:
                try:
                    exif_src = Source(io.BytesIO(facts.exif), len(facts.exif), deadline)
                    tiff = parse_tiff(exif_src, problems)
                    exif_facts = fields_from_exif(tiff, fields, problems)
                    result["present"]["exif"] = True
                    thumb = exif_facts.get("thumb") or {}
                    offs, length = _first(thumb.get(0x0201)), _first(thumb.get(0x0202))
                    dims = None
                    if isinstance(offs, int) and isinstance(length, int) and 0 < length <= 1024 * 1024:
                        try:
                            dims = _jpeg_size(exif_src.read(offs, length))
                        except Unreadable:
                            dims = None
                    if dims is None and isinstance(_first(thumb.get(0x0100)), int) and isinstance(_first(thumb.get(0x0101)), int):
                        dims = (_first(thumb.get(0x0100)), _first(thumb.get(0x0101)))
                    if dims:
                        _put(fields, "thumbnail.width", dims[0])
                        _put(fields, "thumbnail.height", dims[1])
                except Unreadable as exc:
                    problems.append(f"EXIF: {exc}")
            elif facts.tiff_struct is not None and (facts.tiff_struct["exif"] or facts.tiff_struct["gps"] or facts.tiff_struct["ifd0"]):
                exif_facts = fields_from_exif(facts.tiff_struct, fields, problems)
                result["present"]["exif"] = any(t in facts.tiff_struct["ifd0"] for t in (0x010F, 0x0110, 0x0131, 0x0132, 0x013B, 0x8298, 0x0112)) or bool(facts.tiff_struct["exif"] or facts.tiff_struct["gps"])
            if facts.xmp:
                result["present"]["xmp"] = True
                parse_xmp(facts.xmp, fields, problems)
            if facts.iptc_payload:
                result["present"]["iptc"] = parse_iptc(facts.iptc_payload, fields, problems)
            if facts.icc:
                result["present"]["icc"] = parse_icc(facts.icc, fields, problems)
            if facts.png_text:
                result["present"]["png_text"] = True
                for key, value in facts.png_text.items():
                    _put(fields, "png.text." + key.replace(".", "_"), value)
                if "Software" in facts.png_text:
                    _put(fields, "software.png", facts.png_text["Software"].strip() or None)
            if facts.width and facts.height:
                _put(fields, "width", facts.width)
                _put(fields, "height", facts.height)
    except OSError as exc:
        problems.append(f"the file cannot be opened: {exc}")
    except Exception as exc:  # a reader must never take the worker down: whatever went wrong is reported, what was read stays
        problems.append(f"unexpected {type(exc).__name__}: {str(exc)[:80]}")
    result["metadata_found"] = any(result["present"].values())
    result["indicators"] = indicators(fields, exif_facts, result["format"], facts)
    return result


def indicators(fields: dict, exif_facts: dict, fmt: str | None, facts: _Facts) -> dict[str, Any]:
    """Each indicator compares two things the file states; None when one of them is missing. None of them says that anything was manipulated."""
    def has(path: str) -> bool:
        node: Any = fields
        for part in path.split("."):
            if not isinstance(node, dict) or part not in node:
                return False
            node = node[part]
        return True

    original, modified = exif_facts.get("original"), exif_facts.get("modified")
    # No indicator compares the thumbnail's shape with the picture's: of the 2 real unedited camera photographs on disk, both have a fixed 160x120 (4:3) thumbnail under a 16:9 or 3:2 picture, so it would
    # raise an alarm on honest files (amendment A1). The thumbnail's size stays a stated field.
    has_gps = has("gps.latitude")
    return {
        "software_stated": has("software.exif") or has("software.xmp_creator_tool") or has("software.png"),
        "edited_after_capture": (modified > original) if original is not None and modified is not None else None,
        "xmp_history_present": has("xmp.history_actions"),
        "gps_without_camera": (not (has("camera.make") or has("camera.model"))) if has_gps else None,
        "time_offset_missing": (not has("time.original.offset")) if has("time.original.local") else None,
        "generator_text_present": (any(k.lower() in GENERATOR_TEXT_KEYS for k in facts.png_text) if fmt == "PNG" else None),
    }


def flatten(node: Any, prefix: str = "") -> dict[str, Any]:
    """{'camera': {'make': 'X'}} -> {'camera.make': 'X'} (lists stay lists); used by the scorers and the observation."""
    out: dict[str, Any] = {}
    if isinstance(node, dict):
        for key, value in node.items():
            out.update(flatten(value, f"{prefix}.{key}" if prefix else key))
    else:
        out[prefix] = node
    return out
