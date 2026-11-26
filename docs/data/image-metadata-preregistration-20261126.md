# MF-2 images: pre-registration (2026-11-26)

Programme step MF-2 of `docs/roadmap/master-roadmap-20261124/03_media_first_programme.md` (section 4). Written BEFORE any code of this step exists. Marks: [R] read in this repository or on the live system today; [P] a primary page read;
[S] a search summary only; [K] known, not re-verified today. Nothing here is a verdict about a picture: every output is "the file states" or "an indicator", with the reading contract of MF-0 (tier UNMEASURED until a gate below is recorded).

## 1. What MF-2 builds, in the order it will be built

| Part | What | Needs from the owner |
|---|---|---|
| **2a** | **Image metadata**: what a picture file states about itself (camera, lens, time with offset, place, software, edits, colour profile, size) read at ingest into one typed observation per picture, an analyst view `analyst.v_image_files`, and indicators | nothing to build and measure; applying the migration and switching the worker on need the owner's word |
| 2b | Content Credentials (C2PA) reader, run out of process | a download of the reader and of the public test files (see 3) |
| 2c | Screenshot detector (separates chat and screen captures from photographs) | public screenshots to score on (see 3) |
| 2d | Scale: a case of 10,000 pictures searched as fast as one of 100 | nothing |
| 2e | Category hints ("probably a document") from a fixed word list and the existing text-to-image model | labelled public photographs (Open Images, already on disk) |

2a first: it is deterministic, has exact truth, and closes a visible gap [R]: the worker stores, for a picture, only the fields admitted at upload (`source_metadata`), reads no EXIF at all, and the analyst schema has views for audio and video
but none for images, so "photos taken with this camera or at this place" cannot be answered today. Of the 1,299 public Open Images test photographs on disk, 2 carry EXIF (the rest are stripped), so truth for the gate comes from planted
fields, not from the wild.

## 2. Part 2a in detail

**Reader** (`ingestion/forensic_records/image_metadata.py`, Pillow and the standard library only; no new dependency in the worker image [R: Pillow is in it, no EXIF library is]). Formats: JPEG, PNG, TIFF, WebP (EXIF and XMP chunks), and the EXIF item of
HEIF/HEIC/AVIF files read from the ISO-BMFF container without decoding pixels (phone photographs are HEIC). Sources read: EXIF (IFD0, Exif IFD, GPS IFD, the embedded thumbnail's size), XMP packets (a bounded, hand-written reader: no
external entities, size and depth limits), IPTC-IIM records, PNG text chunks, the ICC profile description, and file facts (format, pixel size, frame count, resolution). Tag numbers and meanings follow CIPA DC-008 (Exif 3.0, 2024, technically
equal to JEITA CP-3451G; it adds a UTF-8 tag type and lets ASCII-type tags hold UTF-8) [S: search results of 2026-11-26 name the standard and the UTF-8 change; the table entry of OffsetTimeOriginal was not seen, its type is known from practice [K]].

**What is reported.** Camera (make, model, lens make and model, body and lens serial numbers as stated), capture time as stated (the three EXIF times, their sub-seconds and their stated offsets; a UTC instant ONLY when an offset is stated, otherwise the local
time stays local and says so), software and tool names (EXIF Software, XMP CreatorTool, PNG Software), edit history names from XMP, orientation, exposure fields, GPS (latitude and longitude as signed degrees, altitude with its reference, the stated horizontal
positioning error when present, datum, GPS date and time, direction), IPTC caption, keywords, credit and place names, PNG text keys (and the keys that generators of images write), ICC profile name. Every field not present is null, never a default.

**Indicators (never a verdict; each says what it compares).** `software_stated`; `edited_after_capture` (EXIF DateTime later than DateTimeOriginal); `thumbnail_aspect_differs` (the embedded thumbnail's aspect ratio differs from the picture's);
`xmp_history_present`; `gps_without_camera` (a place but no camera); `time_offset_missing`; `generator_text_present` (a PNG text chunk of the kind image generators write). Absence of metadata proves nothing: metadata is trivially editable and stripped by most
platforms, so every answer reads "the file states", never "was taken".

**Storage.** One observation per picture, contract `forensics.image-metadata/v1`, with the MF-0 reading contract; only fields are stored (no thumbnail bytes, no pixel data). Behind a switch `FORENSIC_IMAGE_METADATA` (default off). Migration 044
(the number assigned to this step) adds `analyst.v_image_files` (one row per picture: file facts, camera, capture time and offset, GPS, software, colour profile, flags, indicators) and nothing else; it is rehearsed on a throwaway database and
applied only on the owner's word. The map shows a GPS point labelled "stated".

## 3. Data

* **Planted set** (generator `tools/showcase/build_image_metadata_set.py`, seeded): pictures whose metadata is written by hand from the specifications (a byte-level EXIF, XMP, IPTC and PNG-chunk writer that shares no code with the reader), with random
  values drawn from the seed: cameras and lenses with non-ASCII names, times with and without offsets, GPS in all four hemispheres with and without error and altitude, software names, edit histories, multi-valued keywords, empty strings.
  **Partition:** seeds 1 to 20 are DEVELOPMENT (used while building); seeds 101 to 200 are SEALED (generated once after the code is frozen and read once; the result is recorded whatever it is). A change to the reader after the sealed read starts a new sealed range.
* **Stripped and wild files:** the 1,299 Open Images test photographs and the 150 pictures of the image-search test pack on disk [R] (public datasets), for "no metadata says nothing" and for crash safety on real files.
* **Hostile files** (generated from the planted set by a fixed list of mutations: truncation at every structure boundary, IFD offset loops and out-of-range offsets, claimed counts of 2^31, XMP with entity bombs and 10,000-level nesting, oversize text): 100 files.
* **For 2b:** the C2PA public test files (c2pa.org/public-testfiles, positive and negative cases, licence CC BY-SA [S: search summary of 2026-11-26; check the repository LICENSE before use]); they stay outside this repository. The reader is `c2pa-rs` / `c2patool`
  (MIT and Apache-2.0 [P: 2026-11-24 per the programme document]). Both need a download: the owner's word first, naming file, source and size.
* **For 2c:** public screenshots (the screen capture side) and Open Images photographs (the photograph side). If no public screenshot set is approved, screenshots are captured from public web pages at fixed device sizes and the limit is stated: no real chat captures.
* **For 2e:** Open Images class annotations on disk [R] (`openimages/test-annotations-bbox.csv`).

## 4. Gates for 2a (fixed now; "met" or "NOT met", never softened)

| Gate | Statement | On |
|---|---|---|
| **MF2-M1** | Every planted field is read back equal: strings and numbers exactly, times exactly, GPS within 1e-6 degree; 100% of fields | sealed planted set |
| **MF2-M2** | No invented field: every field that was not planted is null; 0 invented across the sealed set; a stripped file reports "no metadata found" and nothing else (0 invented on the 1,449 wild files) | sealed set and wild files |
| **MF2-M3** | Time semantics: a UTC instant is reported only where an offset was planted (100%); local time without offset is never converted | sealed set |
| **MF2-M4** | Safety: on the hostile files 0 crashes, 0 reads longer than 2 s, every one answers "metadata unreadable" or a partial result with the reason; no memory growth beyond 200 MB on any file | hostile set |
| **MF2-M5** | Indicators: each indicator is true exactly where its planted cause is present and false otherwise (100%; the planted set has both) | sealed set |
| **MF2-M6** | The view: one row per picture, the same values as the observation, no row of another tenant or collection (throwaway-database smoke with a role test) | rehearsal |
| **MF2-M7** | No pixel data and no thumbnail bytes are stored (checked by size and by content of the stored rows) | rehearsal and sealed set |
| **MF2-M8** | The real-file check: the 2 Open Images photographs that carry EXIF read the same fields as `ffprobe` (an independent reader) reports for them; any difference is listed | wild files |

## 5. Gates carried from the programme document for 2b to 2e (to be refined by an amendment before each is built)

* 2b: every public sample file with credentials reads and reports signer, claim generator, actions and validation status; every file with a broken manifest is reported invalid; files without credentials say so; 0 wrong.
* 2c: precision and recall at least 95% on the public mix (the mix and its limits are stated before scoring).
* 2d: a case of 10,000 pictures answers a copy search in at most 2 s at p95 with results identical to the exact scan; no cross-case leakage in the role test. Exact scans were 22 ms per 1,000 and 169 ms per 10,000 vectors [R], so an exact scan may already meet it: the amendment decides by measurement whether an index is needed at all.
* 2e: shown as hints ("probably"), never as labels; the amendment fixes the word list and the gate from the Open Images classes before building.

## 6. What this cannot show (stated in advance)

Metadata says what the file states, not what happened: it is editable and usually stripped. A reader that agrees with a planted writer proves the reader follows the specification as the writer understood it, not that every camera follows it (maker notes are not read).
The wild check has only 2 files with EXIF, so real-camera variety is thin until public camera samples are approved (a download). No indicator is a statement about manipulation.

## 7. Amendments

* **A1 (2026-11-26, after the first development measurements and the wild-file check, before any sealed picture was generated; no gate statement changed).** What was found and what changed:
  1. **Development result of the first build:** MF2-M1 2802 of 2802 planted fields, M2 0 invented (planted and stripped), M3 109 of 109 UTC instants and 0 without an offset, M5 1120 of 1120 indicators, on 160 planted and 40 stripped pictures (seeds 1 to 20; JPEG, PNG, TIFF, WebP). The writer was validated by a third reader (Pillow's own EXIF parser agrees with the planted truth on 68 core checks, every file decodes), and four deliberate breakages of the reader (GPS hemisphere sign, UTC offset sign, Latin-1 before UTF-8, `>=` for "edited after capture") are each rejected by the scorer.
  2. **Hostile set (M4):** 120 files, 0 crashes, 0 reads over 2 s, 0 over 200 MB; 114 of them report a reason.
  3. **Wild files (M2, M8):** 1,449 public pictures, 0 crashes, longest read 0.05 s, no field without a source in the file; the 2 real EXIF photographs agree with ffprobe on make, model, original and modified time. **A real-file finding the planted set did not contain:** 4 of the 150 test-pack pictures carry their XMP in an APP1 whose signature is `XMP\0://ns.adobe.com/xap/1.0/` (the form some software writes) instead of `http://...`; the first reader skipped them. The reader now accepts both, and the generator plants the non-standard form in about one picture in six of the development set. After the fix the reader finds XMP in 5 of the 1,449 pictures, as the raw scan does.
  4. **The thumbnail indicator is withdrawn.** Both real unedited camera photographs have a 160x120 (4:3) EXIF thumbnail under a 3984x2240 (16:9) and a 3872x2592 (3:2) picture, so "the thumbnail's shape differs from the picture's" would raise an alarm on honest files. The reader and the generator no longer produce `thumbnail_aspect_differs`; the thumbnail's size stays a stated field (`thumbnail.width`, `thumbnail.height`). MF2-M5 is therefore measured on six indicators (software or firmware stated, edited after capture, XMP history present, GPS without camera, time offset missing, generator text present).
  5. **Scope of the sealed run:** the sealed seeds (101 to 200) cover JPEG, PNG, TIFF and WebP. HEIF/HEIC/AVIF (phone photographs) are read by a separate container reader that is built after the sealed read; it gets its own planted set and the same gates, as a later amendment. The sealed range is unchanged and still unused.
* **A2 (2026-11-26, after the first sealed read; a deviation recorded as it happened).** The sealed range 101 to 200 was generated once and read once with the reader committed as 2d6ef36 (SHA-256 of `image_metadata.py` f865d72f...). **Result, as recorded:** planted pictures (800 planted, 200 stripped) MF2-M1 13,977 of 13,977 fields MET; MF2-M2 0 invented MET; MF2-M3 504 of 504 UTC instants and 0 without an offset MET; MF2-M5 4,800 of 4,800 indicators MET; no read over 2 s. Wild files (1,449): 0 crashes, no field without a source, MET. **MF2-M4 on the hostile set made from seeds 101 to 105 (120 files) is NOT MET by one file:** `hostile-02-offset.jpg` carried an out-of-range Orientation (the mutation overwrote an inline value, 65,520), which the reader refused to report, correctly, but without saying so, while the gate requires a reason for every refusal. 0 crashes, 0 slow reads, 0 over 200 MB, 111 of 120 files reported a reason. **Cause:** the reader dropped a stated value that was unusable (an out-of-range orientation, a non-positive exposure, a zero denominator) without a trace. **Change:** every numeric field the file states and the reader cannot use is now reported in `problems` with its label (a new helper `_num`; version 1.0.1); no field value changed for a usable value. Because the reader changed after the sealed read, the sealed range 101 to 200 is spent and the reader as changed is measured on a NEW sealed range, seeds 201 to 300 (generated once after the change, read once), with the hostile set made from seeds 201 to 205; whatever that gives is recorded, and the 101 to 200 result stays as written above.
* **A3 (2026-11-26, after the first plan run of the metadata-only backfill on the owner's Orion case; before any sealed picture of the new range was generated).** **Result of the second sealed read, as recorded:** seeds 201 to 300 with reader 1.0.1: M1 13,658 of 13,658, M2 0 invented, M3 518 of 518, M5 4,800 of 4,800, hostile (120 files) MET, wild (1,449) MET; see the results document. **Finding on real files:** of the 98 pictures of the Orion case (all JPEG, all read), 56 carry metadata and 34 reported a problem; 32 of the 34 were one message, "GPS IFD present without a usable latitude and longitude", and every one of those 32 pictures has a GPS block holding ONLY the version id (`GPSVersionID`), the stub that cameras and apps write when location is off. Nothing was dropped there, yet the stored `problem_count`, which the view describes as "some of the file was not read", would have been 1 for each. The other 2 were genuinely malformed XMP (reported correctly). **Change (reader 1.0.2):** a GPS block that holds only the version id is silent; a GPS block with any other tag and no usable position is still named (an unreported GPS time, a latitude without a longitude, a zero denominator), with the message "GPS tags present without a usable latitude and longitude"; no field value changes. The generator now plants stubs (about 12% of EXIF pictures) and partial blocks (about 8%) with a note in the truth. **New gate MF2-M9:** a stub reports no GPS problem (100%) and a partial block reports one and no position (100%), on the planted pictures of the range below. Because the reader changed after the 201 to 300 read, that range is spent; the reader as changed is measured on a NEW sealed range, seeds 301 to 400 (generated once after the change, read once), with the hostile set from seeds 301 to 305, M1 to M5 and M9 on the planted pictures and the wild files again; whatever that gives is recorded.
