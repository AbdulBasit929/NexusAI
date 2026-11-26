#!/usr/bin/env bash
# LIVE WINDOW, migration 044 (docs/data/image-metadata-results-20261126.md): the analyst view over what a picture file states (analyst.v_image_files) and one reading kind added to migration 046's allow-list
# of replaced readings. Preflight, apply, verify on the LIVE database, then the checks that nothing stored changed and that 046 still verifies. STOPS at the first failed check. The migration is one transaction;
# the rollback is db/forensic_records/ops/044_image_files_view/rollback.sql (it drops the view and puts 046's allow-list back).
# Needs the OWNER'S WORD. Run from Git Bash after step 1 (1-backup.sh, which writes the baseline and the dump and remembers the stamp):
#   bash tools/dev/live-window/16-migration-044.sh
# No restart of the API or the worker is needed: the migration adds one view and redefines one small function.
export MSYS_NO_PATHCONV=1
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
MAIN="$(cd "$REPO/../NexusAI" && pwd)"
B="$MAIN/.phase2-backups"
C=nexusai-forensic-postgres-1
STAMP=$(cat "$B/.live-window-stamp") || { echo "run step 1 (1-backup.sh) first"; exit 1; }
LOG="$B/live-$STAMP.044.log"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
q() { docker exec -i $C psql -v ON_ERROR_STOP=1 -U localrecall -d localrecall "$@"; }
stop() { say "STOP: $1"; exit 1; }
cd "$REPO" || exit 1
[ -s "$B/live-$STAMP.dump" ] || stop "no dump for window $STAMP; run 1-backup.sh first"
say "== window $STAMP, migration 044 from $(git log --oneline -1 -- db/forensic_records/044_image_files_view.sql | cut -c1-70), start $(date -u +%H:%M:%S) UTC"
before_status=$(q -At -c "select string_agg(processing_status || '=' || n, ',' order by processing_status) from (select processing_status, count(*) n from forensic.derived_artifacts group by 1) s") || stop "status baseline"
before_types=$(q -At -c "select array_to_string(forensic.supersedable_artifact_types(), ',')") || stop "allow-list baseline (is migration 046 applied?)"
say "derived_artifacts by status before: $before_status"
say "allow-list before: $before_types"
docker exec $C rm -rf /tmp/nx-mig044 && docker exec $C mkdir -p /tmp/nx-mig044 && docker cp db/forensic_records/. $C:/tmp/nx-mig044 || stop "could not copy the reviewed folder"
out=$(q -f /tmp/nx-mig044/ops/044_image_files_view/preflight.sql 2>&1) || { say "$out"; stop "preflight"; }
say "$(date -u +%H:%M:%S) preflight passed"
out=$(q -f /tmp/nx-mig044/044_image_files_view.sql 2>&1) || { say "$out"; stop "apply"; }
say "$(date -u +%H:%M:%S) applied"
out=$(q -f /tmp/nx-mig044/ops/044_image_files_view/verify.sql 2>&1) || { say "$out"; stop "verify"; }
say "$(date -u +%H:%M:%S) verify passed ($(echo "$out" | grep -o 'migration_044_verified' | head -1))"
out=$(q -f /tmp/nx-mig044/ops/046_supersede_replaced_readings/verify.sql 2>&1) || { say "$out"; stop "046 verify after 044"; }
say "$(date -u +%H:%M:%S) 046 still verifies ($(echo "$out" | grep -o 'migration_046_verified' | head -1))"
after_status=$(q -At -c "select string_agg(processing_status || '=' || n, ',' order by processing_status) from (select processing_status, count(*) n from forensic.derived_artifacts group by 1) s") || stop "status after"
say "derived_artifacts by status after:  $after_status"
[ "$before_status" = "$after_status" ] || stop "the stored readings changed (before $before_status, after $after_status)"
say "allow-list after: $(q -At -c "select array_to_string(forensic.supersedable_artifact_types(), ',')")"
say "the view exists, columns: $(q -At -c "select count(*) from information_schema.columns where table_schema = 'analyst' and table_name = 'v_image_files'"); rows visible to the owner role in no scope: $(q -At -c "select count(*) from analyst.v_image_files")"
q -At -f - < db/forensic_records/ops/evidence/exact_counts.sql > "$B/live-$STAMP.exact-counts-after-044.txt" || stop "counts after"
say "-- row counts, before vs after (expected: no difference, a view holds no rows):"
diff "$B/live-$STAMP.exact-counts-before.txt" "$B/live-$STAMP.exact-counts-after-044.txt" | tee -a "$LOG"
docker exec $C rm -rf /tmp/nx-mig044
say "done $(date -u +%H:%M:%S) UTC. Rollback: db/forensic_records/ops/044_image_files_view/rollback.sql"
