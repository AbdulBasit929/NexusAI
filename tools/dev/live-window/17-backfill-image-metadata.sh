#!/usr/bin/env bash
# LIVE WINDOW, metadata-only backfill of pictures that are already stored (docs/data/image-metadata-results-20261126.md section 5; tool ingestion/forensic_records/image_metadata_backfill.py).
# For ONE case (tenant and collection) it lists the pictures that have no completed image metadata observation, reads ONLY their metadata from the retained originals (verified by hash, read-only, offline),
# writes ONE reviewable SQL file and, only with --apply, applies it with psql as the table owner in one transaction. The default is a PLAN: nothing is written to the database.
#   bash tools/dev/live-window/17-backfill-image-metadata.sh --tenant default --collection orion-lahore-reference-20261030                 plan: lists, reads, writes the SQL file, prints the summary
#   bash tools/dev/live-window/17-backfill-image-metadata.sh --tenant default --collection orion-lahore-reference-20261030 --apply         applies the file just written (needs the owner's word)
# Options: --limit N (first N pictures), --approval "text" (recorded in every run and audit line; default names this script and the date).
# --apply needs a validated backup from 1-backup.sh made in the last 12 hours. Rollback: db/forensic_records/ops/image_metadata_backfill/rollback.sql (psql -v tenant=.. -v collection=..): it withdraws the backfilled
# observations of the case with the restore mark of migration 046 (forensic.restore_superseded_artifacts brings them back).
# Overrides for the rehearsal on a throwaway database: PG_CONTAINER, SPOOL_VOLUME or SPOOL_BIND (a host folder), WORKER_IMAGE, TOOL_PYTHONPATH, EXTRA_DOCKER_ARGS, OUT_DIR, BACKUP_CHECK=0.
export MSYS_NO_PATHCONV=1
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
MAIN="$(cd "$REPO/../NexusAI" 2>/dev/null && pwd)"
PG="${PG_CONTAINER:-nexusai-forensic-postgres-1}"
IMAGE="${WORKER_IMAGE:-nexusai-forensic-records-worker:latest}"
OUT="${OUT_DIR:-$MAIN/.phase2-backups}"
TENANT=""; COLLECTION=""; APPLY=0; LIMIT=""; APPROVAL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tenant) TENANT="$2"; shift 2 ;;
    --collection) COLLECTION="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --limit) LIMIT="$2"; shift 2 ;;
    --approval) APPROVAL="$2"; shift 2 ;;
    *) echo "unknown option $1"; exit 2 ;;
  esac
done
[ -n "$TENANT" ] && [ -n "$COLLECTION" ] || { echo "--tenant and --collection are required (one case at a time)"; exit 2; }
[ -n "$APPROVAL" ] || APPROVAL="operator script 17-backfill-image-metadata.sh, $(date -u +%Y-%m-%d)"
mkdir -p "$OUT"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
SAFE="$(printf '%s' "$TENANT-$COLLECTION" | tr -c 'A-Za-z0-9._-' '_')"
SQLFILE="$OUT/image-metadata-backfill-$SAFE.sql"
SUMMARY="$OUT/image-metadata-backfill-$SAFE.summary.json"
TARGETS="$OUT/image-metadata-backfill-$SAFE.targets.jsonl"
say() { echo "$@"; }
stop() { say "STOP: $1"; exit 1; }
q() { docker exec -i "$PG" psql -v ON_ERROR_STOP=1 -U localrecall -d localrecall "$@"; }

# 1. the pictures of the case that have no completed metadata observation (psql quotes the two values)
q -At -v tenant="$TENANT" -v collection="$COLLECTION" -f - > "$TARGETS" <<'SQL' || stop "could not list the pictures"
SELECT row_to_json(t) FROM (
  SELECT e.tenant_id, e.collection_id, e.evidence_id::text AS evidence_id, e.current_version_id::text AS version_id, e.sha256, e.size_bytes, e.original_filename,
         so.storage_uri, so.immutability_state, so.write_once
  FROM forensic.evidence_items e
  JOIN forensic.evidence_versions v ON v.tenant_id = e.tenant_id AND v.collection_id = e.collection_id AND v.evidence_id = e.evidence_id AND v.version_id = e.current_version_id
  JOIN forensic.evidence_storage_objects so ON so.tenant_id = v.tenant_id AND so.collection_id = v.collection_id AND so.storage_object_id = v.storage_object_id
  WHERE e.modality = 'image' AND e.tenant_id = :'tenant' AND e.collection_id = :'collection'
    AND NOT EXISTS (SELECT 1 FROM forensic.derived_artifacts d WHERE d.tenant_id = e.tenant_id AND d.collection_id = e.collection_id AND d.evidence_id = e.evidence_id
                      AND d.version_id = e.current_version_id AND d.artifact_type = 'forensics.image-metadata/v1' AND d.processing_status = 'completed')
  ORDER BY e.created_at, e.evidence_id
) t;
SQL
say "case $TENANT / $COLLECTION: $(wc -l < "$TARGETS") picture(s) without a metadata observation"

# 2. read the metadata offline, with the spool mounted read-only; the tool prints the SQL, the summary goes to a file
if [ -n "${SPOOL_BIND:-}" ]; then SPOOL_MOUNT="$SPOOL_BIND:/data/forensic/spool:ro"; else SPOOL_MOUNT="${SPOOL_VOLUME:-nexusai_forensic_spool}:/data/forensic/spool:ro"; fi
TOOL="$(cygpath -m "$REPO/ingestion/forensic_records/image_metadata_backfill.py")"
LIMIT_ARG=(); [ -n "$LIMIT" ] && LIMIT_ARG=(--limit "$LIMIT")
# the spool belongs to the worker's user (mode 750): run as that user, as the worker does (found on the first live plan run)
if [ -z "${WORKER_USER+x}" ]; then WORKER_USER="$(docker inspect nexusai-forensic-records-worker-1 --format '{{.Config.User}}' 2>/dev/null)"; fi
USER_ARG=(); [ -n "$WORKER_USER" ] && USER_ARG=(--user "$WORKER_USER")
# shellcheck disable=SC2086
docker run --rm -i --network none "${USER_ARG[@]}" -v "$SPOOL_MOUNT" -v "$TOOL:/tool/image_metadata_backfill.py:ro" -e "PYTHONPATH=${TOOL_PYTHONPATH:-/app}" -e PYTHONDONTWRITEBYTECODE=1 ${EXTRA_DOCKER_ARGS:-} \
  --entrypoint python "$IMAGE" /tool/image_metadata_backfill.py --spool-root /data/forensic/spool --operator "operator:media-session" --approval "$APPROVAL" "${LIMIT_ARG[@]}" \
  < "$TARGETS" > "$SQLFILE" 2> "$SUMMARY" || { cat "$SUMMARY"; stop "the tool failed"; }
python -I -c "
import json,sys
s=json.load(open(sys.argv[1]))
print('reader', s['reader_version'], '| listed', s['pictures_in_list'], '| to write', s['emitted'], '| with metadata', s['metadata_found'], '| with problems', s['with_problems'], '| formats', s['formats'])
for k in s['skipped']: print('   SKIPPED', k['file'], '-', k['reason'])
" "$(cygpath -m "$SUMMARY")"
say "SQL written to $SQLFILE ($(wc -c < "$SQLFILE") bytes); review it before applying"

if [ "$APPLY" -ne 1 ]; then say "plan only: nothing was written to the database. Add --apply to apply this file."; exit 0; fi

# 3. apply: a validated backup of the last 12 hours, then one transaction
if [ "${BACKUP_CHECK:-1}" != "0" ]; then
  B="$MAIN/.phase2-backups"; BS=$(cat "$B/.live-window-stamp" 2>/dev/null) || stop "no backup stamp; run 1-backup.sh first"
  DUMP="$B/live-$BS.dump"
  [ -s "$DUMP" ] || stop "no dump for window $BS; run 1-backup.sh first"
  [ -n "$(find "$DUMP" -mmin -720 2>/dev/null)" ] || stop "the newest backup ($BS) is older than 12 hours; run 1-backup.sh first"
  say "backup in force: window $BS"
fi
EMITTED=$(python -I -c "import json,sys; print(json.load(open(sys.argv[1]))['emitted'])" "$(cygpath -m "$SUMMARY")")
[ "$EMITTED" -gt 0 ] || { say "nothing to write"; exit 0; }
before=$(q -At -c "select count(*) from forensic.derived_artifacts where artifact_type = 'forensics.image-metadata/v1' and tenant_id = '$TENANT' and collection_id = '$COLLECTION'") || stop "count before"
out=$(q -f - < "$SQLFILE" 2>&1) || { echo "$out" | tail -n 8; stop "the SQL failed; the transaction was rolled back, nothing changed"; }
after=$(q -At -c "select count(*) from forensic.derived_artifacts where artifact_type = 'forensics.image-metadata/v1' and tenant_id = '$TENANT' and collection_id = '$COLLECTION'") || stop "count after"
say "applied: metadata observations of the case $before -> $after; runs by this tool: $(q -At -c "select count(*) from forensic.processing_runs where pipeline_id = 'image-metadata-backfill' and tenant_id = '$TENANT' and collection_id = '$COLLECTION' and status = 'succeeded'")"
