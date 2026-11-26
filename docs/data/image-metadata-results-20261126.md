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

## 4. Not yet measured (registered, still open)

MF2-M6 (the analyst view `analyst.v_image_files`: one row per picture, no cross-tenant row; migration 044, throwaway rehearsal) and MF2-M7 (no pixel or thumbnail bytes stored, checked on stored rows) need the migration and the pipeline hook, which come next. Parts 2b to 2e are not started.
