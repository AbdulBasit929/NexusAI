#!/bin/bash
# LIVE WINDOW: the metadata-only backfill (17-backfill-image-metadata.sh) for every case that holds pictures: PLAN, an automated review of the SQL file (only processing_runs, derived_artifacts and records_audit_log; no destructive
# statement; one transaction; the statement counts equal the pictures), APPLY, and a check that the file applied is byte-identical to the file reviewed. Stops at the first problem. Needs the owner's word and a backup from the last 12 hours.
# Used on 2026-11-26 ("Yes, do both"); CASES="a b" limits it to some cases (the repair of the six copies used that).
REPO=/c/Users/sheik/Workspace/Office/Projects/NexusAI-localwork
MAIN=/c/Users/sheik/Workspace/Office/Projects/NexusAI
B="$MAIN/.phase2-backups"
APPROVAL='owner, chat 2026-11-26: "Yes, do both" (worker to reader 1.0.2, then backfill of the stored pictures)'
CASES=${CASES:-"orion-lahore-reference-20261030 nexusai-multimodal-product-acceptance nexusai-media-wave1-20261021 ocr-easyocr-e2e-test-20261119 plates-demo-20261110 nexusai-hostile-suite-20261021 nexusai-breadth-acceptance-20260820"}
cd "$REPO" || exit 1
for c in $CASES; do
  echo "================ $c"
  F="$B/image-metadata-backfill-default-$c.sql"
  S="$B/image-metadata-backfill-default-$c.summary.json"
  bash tools/dev/live-window/17-backfill-image-metadata.sh --tenant default --collection "$c" --approval "$APPROVAL" > /tmp/plan-$c.txt 2>&1 || { cat /tmp/plan-$c.txt; echo "STOP: the plan failed for $c"; exit 1; }
  grep -E "picture\(s\)|^reader|SKIPPED" /tmp/plan-$c.txt | cut -c1-220
  EMITTED=$(python -I -c "import json,sys; print(json.load(open(sys.argv[1]))['emitted'])" "$(cygpath -m "$S")")
  READER=$(python -I -c "import json,sys; print(json.load(open(sys.argv[1]))['reader_version'])" "$(cygpath -m "$S")")
  [ "$READER" = "image-metadata-1.0.2-development" ] || { echo "STOP: reader $READER is not 1.0.2"; exit 1; }
  # automated review of the SQL file
  ARTS=$(grep -c '^INSERT INTO forensic.derived_artifacts' "$F")
  RUNS=$(grep -c '^INSERT INTO forensic.processing_runs' "$F")
  AUDIT=$(grep -c '^INSERT INTO forensic.records_audit_log' "$F")
  [ "$ARTS" = "$EMITTED" ] && [ "$RUNS" = "$EMITTED" ] && [ "$AUDIT" = "$EMITTED" ] || { echo "STOP: statement counts differ from the $EMITTED pictures ($RUNS runs, $ARTS artifacts, $AUDIT audit)"; exit 1; }
  BAD=$(grep -n -i -E '^\s*(DELETE|DROP|TRUNCATE|ALTER|GRANT|REVOKE|CREATE)\b' "$F" | head -n 3)
  [ -z "$BAD" ] || { echo "STOP: a statement that must not be there: $BAD"; exit 1; }
  OTHER=$(grep -E '^(INSERT INTO|UPDATE) ' "$F" | grep -v -E '^(INSERT INTO forensic\.(processing_runs|derived_artifacts|records_audit_log)|UPDATE forensic\.processing_runs SET status = .succeeded.)' | head -n 3)
  [ -z "$OTHER" ] || { echo "STOP: a statement on another table: $OTHER"; exit 1; }
  grep -q '^BEGIN;' "$F" && tail -n 2 "$F" | grep -q '^COMMIT;' || { echo "STOP: the file is not one transaction"; exit 1; }
  HASH=$(sha256sum "$F" | cut -d' ' -f1)
  echo "review ok: $EMITTED pictures, $RUNS runs, $ARTS observations, $AUDIT audit lines; only processing_runs, derived_artifacts, records_audit_log; no destructive statement; sha256 ${HASH:0:16}"
  [ "$EMITTED" -gt 0 ] || { echo "nothing to write for $c"; continue; }
  bash tools/dev/live-window/17-backfill-image-metadata.sh --tenant default --collection "$c" --approval "$APPROVAL" --apply > /tmp/apply-$c.txt 2>&1 || { tail -n 12 /tmp/apply-$c.txt; echo "STOP: the apply failed for $c"; exit 1; }
  grep -E "backup in force|^applied|nothing to write" /tmp/apply-$c.txt | cut -c1-200
  HASH2=$(sha256sum "$F" | cut -d' ' -f1)
  [ "$HASH" = "$HASH2" ] && echo "applied file is byte-identical to the reviewed file" || { echo "STOP: the applied file differs from the reviewed file"; exit 1; }
done
echo "ALL CASES DONE"
