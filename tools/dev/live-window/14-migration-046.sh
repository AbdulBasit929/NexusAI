#!/usr/bin/env bash
# LIVE WINDOW, migration 046 (docs/data/reprocess-replaces-readings-20261126.md): a reprocess replaces the earlier machine reading. Preflight, apply, verify on the LIVE database, then the checks that nothing stored
# changed. STOPS at the first failed check. The migration is one transaction; the rollback is db/forensic_records/ops/046_supersede_replaced_readings/rollback.sql (it restores every superseded reading first).
# Needs the OWNER'S WORD. Run from Git Bash after step 1 (1-backup.sh, which writes the baseline and the dump and remembers the stamp):
#   bash tools/dev/live-window/14-migration-046.sh
# No restart of the API or the worker is needed: the migration adds two bookkeeping tables, functions and two triggers and changes no existing row.
export MSYS_NO_PATHCONV=1
REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
MAIN="$(cd "$REPO/../NexusAI" && pwd)"
B="$MAIN/.phase2-backups"
C=nexusai-forensic-postgres-1
STAMP=$(cat "$B/.live-window-stamp") || { echo "run step 1 (1-backup.sh) first"; exit 1; }
LOG="$B/live-$STAMP.046.log"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
q() { docker exec -i $C psql -v ON_ERROR_STOP=1 -U localrecall -d localrecall "$@"; }
stop() { say "STOP: $1"; exit 1; }
cd "$REPO" || exit 1
[ -s "$B/live-$STAMP.dump" ] || stop "no dump for window $STAMP; run 1-backup.sh first"
say "== window $STAMP, migration 046 from $(git log --oneline -1 -- db/forensic_records/046_supersede_replaced_readings.sql | cut -c1-70), start $(date -u +%H:%M:%S) UTC"
busy=$(q -At -c "select count(*) from forensic.records_ingest_jobs where status::text in ('queued','running')") || stop "could not read the queue"
[ "$busy" = "0" ] || stop "$busy ingest job(s) queued or running; apply when the queue is empty"
before_status=$(q -At -c "select string_agg(processing_status || '=' || n, ',' order by processing_status) from (select processing_status, count(*) n from forensic.derived_artifacts group by 1) s") || stop "status baseline"
say "derived_artifacts by status before: $before_status"
docker exec $C rm -rf /tmp/nx-mig046 && docker exec $C mkdir -p /tmp/nx-mig046 && docker cp db/forensic_records/. $C:/tmp/nx-mig046 || stop "could not copy the reviewed folder"
out=$(q -f /tmp/nx-mig046/ops/046_supersede_replaced_readings/preflight.sql 2>&1) || { say "$out"; stop "preflight"; }
say "$(date -u +%H:%M:%S) preflight passed"
out=$(q -f /tmp/nx-mig046/046_supersede_replaced_readings.sql 2>&1) || { say "$out"; stop "apply"; }
say "$(date -u +%H:%M:%S) applied"
out=$(q -f /tmp/nx-mig046/ops/046_supersede_replaced_readings/verify.sql 2>&1) || { say "$out"; stop "verify"; }
say "$(date -u +%H:%M:%S) verify passed ($(echo "$out" | grep -o 'migration_046_verified' | head -1))"
after_status=$(q -At -c "select string_agg(processing_status || '=' || n, ',' order by processing_status) from (select processing_status, count(*) n from forensic.derived_artifacts group by 1) s") || stop "status after"
say "derived_artifacts by status after:  $after_status"
[ "$before_status" = "$after_status" ] || stop "the stored readings changed (before $before_status, after $after_status)"
say "bookkeeping rows now: run_artifacts=$(q -At -c 'select count(*) from forensic.run_artifacts'), artifact_supersessions=$(q -At -c 'select count(*) from forensic.artifact_supersessions') (expected 0 and 0 unless a job finished in the last seconds)"
q -At -f - < db/forensic_records/ops/evidence/exact_counts.sql > "$B/live-$STAMP.exact-counts-after-046.txt" || stop "counts after"
say "-- row counts, before vs after (expected: only the two new tables, empty):"
diff "$B/live-$STAMP.exact-counts-before.txt" "$B/live-$STAMP.exact-counts-after-046.txt" | tee -a "$LOG"
docker exec $C rm -rf /tmp/nx-mig046
say "done $(date -u +%H:%M:%S) UTC. Rollback: db/forensic_records/ops/046_supersede_replaced_readings/rollback.sql"
