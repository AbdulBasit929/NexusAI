# MF-2a image metadata: results (2026-11-26)

Pre-registration: `docs/data/image-metadata-preregistration-20261126.md` (gates MF2-M1 to M8; amendments A1 and A2). Every number below was produced by `tools/showcase/score_image_metadata.py` and `tools/showcase/check_image_metadata_safety.py`
on pictures written by `tools/showcase/build_image_metadata_set.py`, which shares no code with the reader (`ingestion/forensic_records/image_metadata.py`). The pictures themselves are not in the repository (generated into C:/tmp on demand from the seeds).

## 1. Sealed measurements

| | First sealed read, seeds 101-200 (reader 1.0.0, commit 2d6ef36) | Second sealed read, seeds 201-300 (reader 1.0.1, commit 0d615d9) |
|---|---|---|
| Pictures | 800 planted (JPEG, PNG, TIFF, WebP) + 200 stripped | 800 planted + 200 stripped |
| MF2-M1 planted fields read back equal | 13,977 / 13,977 **MET** | 13,658 / 13,658 **MET** |
| MF2-M2 invented fields (planted set; stripped files) | 0; 0 **MET** | 0; 0 **MET** |
| MF2-M3 UTC instants right / UTC without a planted offset | 504 / 504; 0 **MET** | 518 / 518; 0 **MET** |
| MF2-M5 indicators right (six per picture) | 4,800 / 4,800 **MET** | 4,800 / 4,800 **MET** |
| MF2-M4 hostile files (120: truncations, IFD loops, absurd counts and offsets, entity bomb, deep XMP, oversize text, chunk lengths of 2 GB, empty and noise files) | 0 crashes, 0 reads over 2 s, 0 over 200 MB, 111 give a reason: **NOT MET** by one file (an out-of-range orientation dropped without a reason; amendment A2) | 0 crashes, 0 reads over 2 s, 0 over 200 MB, 109 give a reason: **MET** |
| Wild files (1,449 public pictures: Open Images test photographs and the image-search test pack) | 0 crashes, longest read 0.02 s, no field without a source in the file: **MET** | the same: longest read 0.03 s, 0 unsourced: **MET** |
| Reads over 2 s | 0 | 0 |

The first sealed range is spent; the reader changed after it (every numeric value the file states and the reader cannot use is now named in `problems`; nothing about a usable value changed), so the changed reader was measured on a new range, as registered.
SHA-256 of the files measured (LF-normalised, from the commit): second read: `image_metadata.py` a8415534215939ae15726c0084789e2734ec37aa9babb1e0ce2c6d833e602339, `build_image_metadata_set.py` 004916b7b7e154a53947389e81fac15e840d57a016995744430ed37245953e0b,
`score_image_metadata.py` 235baf4abb085809399571401ee61bd649ec3255c0db91bf7d6a01772bbeac50, `check_image_metadata_safety.py` 9db9aca1f7ba8acc38a71741a2f0957c80d593916dd80da64b489121414bde89.
First read: `image_metadata.py` f865d72ff01c5bba573cdb508c856cb70a3c693030e251807a9b3939573f761c, `build_image_metadata_set.py` 6411ee605b59895b62944c2d0fc59195742adee05a770e79b84bce1a286c284c (the other two as above).

## 2. MF2-M8, the real-file check

The 2 Open Images photographs that carry EXIF agree with `ffprobe` (an independent reader) on make, model, original time and modified time (SONY HDR-CX260V and NIKON 1 J1 files); ISO agrees on the one that states it. **MET.** Real-file findings on the way, both recorded in A1:
the non-standard XMP signature `XMP\0://ns.adobe.com/xap/1.0/` in 4 of the 150 test-pack pictures (the reader now reads it), and the thumbnail-shape indicator, withdrawn because both unedited camera photographs have a fixed 160x120 (4:3) thumbnail under a 16:9 or 3:2 picture.

## 3. What these results do and do not show

They show that the reader returns exactly what a specification-following writer planted, invents nothing, keeps local times local, survives hostile files within the stated limits, and finds nothing in pictures that have nothing. They do not show that every camera follows the specification
(maker notes are not read; 2 real EXIF files are all the wild data holds), that HEIF/HEIC files (phone photographs) are read (a separate container reader, to be built with its own planted set), or anything about manipulation: every output is "the file states".
The tier of the reading contract stays UNMEASURED in the stored observations until the owner decides to record these measurements in the reading error register.

## 4. The view and the stored observation (MF2-M6, MF2-M7)

**MF2-M6, the analyst view: MET on a throwaway database.** Migration 044 (`db/forensic_records/044_image_files_view.sql`, `analyst.v_image_files`, 62 described columns, readable by the analyst role, scoped by tenant and collection) was rehearsed with `ops/044_image_files_view/Rehearse-044.ps1`
(22 s; 046 applied first because 044 adds `forensics.image-metadata/v1` to 046's allow-list of replaced reading kinds): preflight, apply, verify, smoke (synthetic, rolled back), 046's verify and smoke again, a second apply, a check that nothing was written, the rollback (drops the view, puts 046's allow-list back), re-application, verify and smoke again, all pass.
The smoke covers a full reading in the right types (camera, time with sub-second, offset and UTC, position with a negative altitude, exposure, software, edit history, IPTC, colour profile, thumbnail size, flags), a stripped picture (found nothing, nothing invented), a picture without an offset (no UTC instant), a replay by a newer reader (one row, the newer; the older observation superseded by 046), two completed observations without a replay (one row, the newest), a picture without an observation (not listed), another tenant (invisible),
and the analyst role (reads, cannot write). Two mutation checks (no newest-per-picture selection; no tenant filter) are each rejected by the smoke.

**MF2-M7, only fields are stored: MET.** Over all 1,000 pictures of the second sealed range the stored observation payload is JSON (no bytes), between 1,171 and 2,202 bytes (median 1,641), with no key that could carry pixels or a thumbnail (`tools/showcase/check_image_metadata_payload.py`). The pipeline hook stores one observation per picture behind `FORENSIC_IMAGE_METADATA`
(default off): with the switch off the pipeline output is unchanged, on it adds exactly one observation, and a failing read never loses the other readings (unit tests). The live image's older `media_pipeline.py` is patched by `tools/media_data/patch_image_media_pipeline_image_metadata.py` (three anchored edits, refuses unless each occurs once); the patched image `nexusai-forensic-records-worker:image-metadata-20261126` was built beside the running one
and run offline on a planted picture: switch off 2 observations, switch on 3, the camera read correctly. The live-window script `tools/dev/live-window/15-recreate-worker-image-metadata.ps1` has a dry run that reproduces the running configuration (the new setting is the only change).

## 5. Applied live (2026-11-26, on the owner's word), and what is open

**Migration 044** was applied on the live database at 06:57 UTC after a validated backup (window 20261126T065502Z: dump 535,080,251 bytes, sha256 df9badb7d4d01d65138442f6bd0c8ba90b8b1c4a9c077781adc19c86a2678a38, 7,129 entries; script `tools/dev/live-window/16-migration-044.sh`): preflight, apply and verify passed, 046 still verifies, all derived readings unchanged (9,077 completed, 862 superseded), the allow-list of replaced reading kinds now has four kinds, `analyst.v_image_files` exists (62 columns, no rows yet). The only row-count difference in the window was 3 known-set `check` events the API itself wrote at 06:56:41 to 06:56:54 (someone used the watch lists), not the migration.
**The worker** was switched at 06:57 UTC to `nexusai-forensic-records-worker:image-metadata-20261126` (0217ae6fae46; rollback image tag `before-image-metadata-20261126` = 4bc9ab3072d6, `15-recreate-worker-image-metadata.ps1 -Rollback`): healthy, FORENSIC_IMAGE_METADATA=true, the video overview switch and all other switches as before. Checked in the live container on a planted picture without writing to the database: switch off 2 observations, on 3, the camera read correctly. No picture has been read by the new switch yet: pictures already in the cases have no metadata observation until they are read again (a reprocess re-runs every reading of a picture) or a metadata-only backfill is built; new uploads get it at once.
Open registered work: HEIF/HEIC (a container reader and its own planted set), parts 2b to 2e (Content Credentials, screenshots, scale, category hints).

## 6. Third sealed read (reader 1.0.2, amendment A3) and the metadata-only backfill

**Third sealed range, seeds 301-400, reader 1.0.2 (commit 99e155e), read once:** 800 planted + 200 stripped pictures: MF2-M1 13,925 / 13,925 **MET**; MF2-M2 0 invented (planted and stripped) **MET**; MF2-M3 506 / 506 UTC instants, 0 without an offset **MET**; MF2-M5 4,800 / 4,800 indicators **MET**; **MF2-M9** (a GPS block with only the version id is silent, a block with other tags and no usable position is named and reports no position) 119 / 119 **MET**; MF2-M4 on the hostile set of seeds 301-305 (120 files) 0 crashes, 0 slow reads, 0 over 200 MB, 116 give a reason **MET**; wild files (1,449) 0 crashes, 0 fields without a source **MET**. The range 201-300 and its reader 1.0.1 are spent.
SHA-256 of the files measured: `image_metadata.py` 23fe88e8fdcc6359e86baa8de69eb6fc873b1c7b6b546a8a385d6f7b908fda57, `build_image_metadata_set.py` bd0496b359f2625062d819c18ba35f5392921674432adb9fd2ff88ceab5675ba, `score_image_metadata.py` 4f962d4f462877c4d7267e320425b7640e14b6964847483c691edd8a3fea956c, `check_image_metadata_safety.py` 9db9aca1f7ba8acc38a71741a2f0957c80d593916dd80da64b489121414bde89.

**The backfill (tools/dev/live-window/17-backfill-image-metadata.sh, ingestion/forensic_records/image_metadata_backfill.py).** Pictures that were stored before the switch have no metadata observation. The tool reads only their metadata, offline, from the retained originals (found by the recorded storage URI, not a symbolic link, marked verified and write-once, SHA-256 and size equal to the record), with the worker's own observation builder, and emits ONE reviewable, idempotent SQL transaction (a run of kind `extract`, the observation as the worker stores it, the run's completion, an audit line); `--apply` needs a backup from the last 12 hours; `ops/image_metadata_backfill/rollback.sql` withdraws a case's backfilled observations with migration 046's restore mark. Rehearsed end to end on a throwaway database with a made-up spool (good, stripped, tampered, missing, unverified, already-read, other case): plan, apply, idempotent re-apply, second plan, rollback and restore pass; mutations that drop the hash check or the verified check are rejected. 28 + 6 Python tests pass.
**Plan runs on the live system (nothing written to the database; 0 metadata observations exist):** 146 pictures in 7 cases, every one found, verified and readable, none skipped: Orion 98 (56 with metadata; 2 malformed XMP reported; the 32 GPS stubs are now silent), multimodal acceptance 23 (10 with metadata), media wave 1 8 (0), OCR end-to-end test 8 (0), plates demo 4 (4), hostile suite 3 (1 not a picture, 2 problems reported, 0 metadata), breadth acceptance 2 (2): 72 pictures with metadata in all. Two things the plan runs found and fixed: the spool is owned by the worker's uid (mode 750) so the tool runs as that user, and a GPS version-only stub is not a problem (A3).
**Not applied.** The live worker still runs reader 1.0.1 without the NUL-character guard of the packet module; a worker overlay with the current modules should be built and switched before or with the backfill, so that new uploads and backfilled pictures carry the same reader version.
