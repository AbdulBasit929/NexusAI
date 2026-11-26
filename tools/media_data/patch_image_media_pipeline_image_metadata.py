#!/usr/bin/env python3
"""Patch of the production worker image's own media_pipeline.py for the image metadata (docs/data/image-metadata-preregistration-20261126.md, programme step MF-2a).

    python patch_image_media_pipeline_image_metadata.py <image media_pipeline.py> <output>

The image's file is an older build than the repository's, so the repository's file is never copied over it. This patch makes three edits, each anchored on text that must occur EXACTLY ONCE, else nothing is
written and the exit code is 1:
 1. after the technical and fingerprint observations of a picture, the metadata observation (contract forensics.image-metadata/v1) is added when the switch FORENSIC_IMAGE_METADATA is on (default off);
    a failed read never loses what was read before it and is stated in the limitations;
 2. the result of a picture with no image processor carries the metadata state;
 3. the result of a picture with an image processor carries it in result_states.
With the switch off the behaviour of the image is unchanged except for the extra result state.
"""
import ast
import sys

path_in, path_out = sys.argv[1], sys.argv[2]
text = open(path_in, "rb").read().decode("utf-8")
if "\r\n" in text:
    raise SystemExit("the image file has CRLF line endings; this patch expects LF")
if "image_metadata" in text:
    raise SystemExit("the image file already mentions image_metadata; nothing was written")


def replace(old: str, new: str) -> None:
    global text
    if text.count(old) != 1:
        raise SystemExit(f"anchor found {text.count(old)} times, expected once: {old[:80]!r}")
    text = text.replace(old, new)


replace('''        observations = (base, fingerprint)
        if self.image_processor is None:
''', '''        observations = (base, fingerprint)
        # What the file states about itself (EXIF, XMP, IPTC, ICC, PNG text), behind FORENSIC_IMAGE_METADATA (default off): a failed read never loses what was read before it
        image_metadata_state = "NOT_RUN"
        try:
            try:
                from image_metadata_packet import image_metadata_packets, metadata_enabled
            except ImportError:
                from ingestion.forensic_records.image_metadata_packet import image_metadata_packets, metadata_enabled
            if metadata_enabled():
                metadata_items, metadata_summary = image_metadata_packets(path, context)
                observations = (*observations, *(MediaObservation(**item) for item in metadata_items))
                image_metadata_state = "COMPLETE_RESULTS" if metadata_summary.get("readable") else "COMPLETE_ZERO_RESULTS"
        except Exception:
            image_metadata_state = "FAILED"
        if self.image_processor is None:
''')

replace('''                    *(("near-duplicate fingerprint unavailable",) if perceptual_hash is None else ()),
                ),
            )
        result = self.image_processor.process_image(path, **context)
        return MediaProcessResult(
            modality="image",
            readiness=result.readiness,
            processor_id=result.processor_id,
            processor_revision=result.processor_revision,
            observations=(*observations, *result.observations),
            limitations=result.limitations,
            metadata=result.metadata,
        )
''', '''                    *(("near-duplicate fingerprint unavailable",) if perceptual_hash is None else ()),
                    *(("the image metadata read failed; the other readings are unaffected",) if image_metadata_state == "FAILED" else ()),
                ),
                metadata={"result_states": {"image_metadata": image_metadata_state}},
            )
        result = self.image_processor.process_image(path, **context)
        result_states = dict(result.metadata.get("result_states") or {})
        result_states["image_metadata"] = image_metadata_state
        return MediaProcessResult(
            modality="image",
            readiness=result.readiness,
            processor_id=result.processor_id,
            processor_revision=result.processor_revision,
            observations=(*observations, *result.observations),
            limitations=(*result.limitations, *(("the image metadata read failed; the other readings are unaffected",) if image_metadata_state == "FAILED" else ())),
            metadata={**result.metadata, "result_states": result_states},
        )
''')

ast.parse(text)
open(path_out, "wb").write(text.encode("utf-8"))
print("patched:", path_out)
