# A reprocess replaces the earlier machine reading (migration 046)

Status 2026-11-26: built and rehearsed on a throwaway database. NOT applied to the live database (needs the owner's word). Commit: see git log of `db/forensic_records/046_supersede_replaced_readings.sql`.

## 1. The problem, measured on the owner's five Orion clips

A reading of a video (a plate read, a group of plate reads, an overview observation) is stored under a content id (SHA-256 of the file plus the reading's position) with `ON CONFLICT (artifact_id) DO NOTHING`
(`ingestion/forensic_records/media_artifact_scope.py`). A reprocess of the same version therefore keeps every reading it reproduces under the OLD run, adds the new ones, and leaves every old reading it no longer
finds as `completed`. Every view, route and engine query reads `completed` rows, so plate groups, sightings and overview cuts are counted twice.

| clip | groups the reader states | group rows `completed` | groups under the latest run | observations stated | observation rows `completed` |
|---|---|---|---|---|---|
| highway-4k | 5 | 8 | 5 | 65 | 107 |
| highway-overpass-hd | 10 | 19 | 10 | 197 | 287 |
| street-junction-hd | 1 | 1 | 0 | 48 | 83 |
| street-night-hd | 6 | 10 | 5 | 473 | 624 |
| traffic-control-cctv-4k | 28 | 53 | 24 | 1075 | 1527 |

Two things follow. The counts are inflated (up to about 2x). And "keep only the rows of the latest run" is wrong: the junction clip's one stated group sits entirely under the old run (0 rows under the latest),
the traffic-control clip has 4 groups the new reading reproduced that live under the old run. The fix has to know which readings the latest run REPLACED, not which run stored a row.

## 2. What migration 046 does

- `forensic.run_artifacts` (run, artifact): every reading of an allow-listed kind that a run stored OR re-produced. A `BEFORE INSERT` trigger on `forensic.derived_artifacts` records it; a `BEFORE` row trigger fires before
  `ON CONFLICT` is decided, so a reading that is ignored because it already exists is still recorded for the run (checked on PostgreSQL 16).
- When a run's status becomes `succeeded` (the existing trigger chain job -> run), `forensic.supersede_replaced_artifacts(run)` flags as `superseded` (a status the table already allows) the `completed` readings of the SAME
  evidence version and kind that an EARLIER run stored and this run neither stored nor reproduced, unless a LATER succeeded run reproduced them (a run that completes out of order). Nothing is deleted; no original is touched.
- Allow-list (extend by a later migration): `forensics.anpr-observation/v1`, `forensics.video-anpr-plate-group/v1`, `forensics.video-overview/v1`. A kind the run did not produce at all is left alone.
- `forensic.artifact_supersessions` is the audit; `forensic.restore_superseded_artifacts(run)` puts a run's replaced readings back (operator, as table owner); `rollback.sql` restores everything first, then removes the objects.
- The trigger on `processing_runs` can never block an ingest: a failure is a WARNING and the run still completes (the earlier readings then stay `completed`).
- The runtime role (the worker and the API) has no access to the two bookkeeping tables and cannot call the functions; the definer trigger writes for it. The worker and the API need NO change.

## 3. Rehearsal (throwaway PostgreSQL 16, `ops/046_supersede_replaced_readings/Rehearse-046.ps1`, 21 s)

Preflight, apply, verify, smoke (synthetic, rolled back), second apply, a check that no existing row changed, rollback, re-apply, verify and smoke again: all pass. The smoke covers a first run (nothing superseded), a replay that
reproduces two readings (kept, still under the old run), adds three and drops eight (exactly those eight superseded, 4 group rows still stored, 2 completed), a kind outside the allow-list, another video, another tenant,
a run still running or failed, a run that stored none of the kinds, restore and audit, an out-of-order run, and the runtime role (stores a reading and gets it recorded; cannot read the tables or call the function).
Mutation checks: with the trigger changed to `AFTER INSERT` the verify fails; with the "reproduced readings stay" condition removed the smoke fails at "group 2 was reproduced and stays".

## 4. What it does not do (stated)

- Runs that finished before the migration have no membership rows, so data already stored is corrected the next time its video is reprocessed, not at apply time. For the five Orion clips that is one more reprocess each
  (about 40 minutes in all, one clip at a time): membership of the new run is then exact and the older readings it did not reproduce become `superseded`.
- The typed plate rows the worker also writes into `forensic.records` (`record_type = 'anpr'`, `derived_from_media`) keep one row per reading and are not flagged; the plate-image search listing and the governed SQL zone
  still see the earlier readings there (they join the artifact table with a LEFT JOIN or not at all). A follow-up would filter them by the status of their artifact.
- Audio segments and other kinds are not on the allow-list yet; they double the same way (the overpass clip has 17 speech-segment rows). Adding a kind is one line in `supersedable_artifact_types()` plus a rehearsal.
- A run that now finds nothing of a kind it found before does not retire the old readings of that kind (nothing says the kind was covered). The video plate reader always stores its groups, so this matters for a clip that
  newly reads zero plates.

## 5. Apply plan (each step needs the owner's word)

1. `ops/046_supersede_replaced_readings/preflight.sql`, take the usual backup, apply `046_supersede_replaced_readings.sql`, `verify.sql`. Nothing in the stored data changes at this point.
2. Reprocess the five Orion clips one at a time (governed `POST /evidence/{id}/reprocess`, the reason recording the approval; about 40 minutes; the queue runs one job at a time).
3. Check per clip: rows `completed` of plate groups equal the reader's stated `group_count` and observations equal `raw_observation_count`; the overview panel lists the merged cuts only once.
4. Rollback at any time: `ops/046_supersede_replaced_readings/rollback.sql`.

## 6. Live result (2026-11-26)

Migration 046 was applied on the live database at 05:12 UTC (backup window 20261126T051026Z; nothing stored changed). The five Orion clips were then reprocessed once, one at a time, on the owner's word.
After that run every clip's `completed` rows equal what its own reading states:

| clip | plate groups stated / completed / superseded | observations stated / completed / superseded |
|---|---|---|
| highway-4k | 5 / 5 / 3 | 65 / 65 / 42 |
| highway-overpass-hd | 10 / 10 / 9 | 197 / 197 / 90 |
| street-junction-hd | 1 / 1 / 0 | 48 / 48 / 35 |
| street-night-hd | 6 / 6 / 4 | 473 / 473 / 151 |
| traffic-control-cctv-4k | 28 / 28 / 25 | 1075 / 1075 / 452 |

Nothing was deleted (`derived_artifacts` still holds every row; 850 readings are `superseded` and listed in `forensic.artifact_supersessions`). The junction clip is the case that "rows of the latest run" would have got wrong: its one
stated group lives under the earlier run and is correctly still `completed`.

One flaw found on the way and fixed (overview 1.1.1, commit 8bdf0c3): a replayed merged shot cut got the id of the old single detection, so the insert was ignored and the old row, without `run_detections`, stayed
completed. The cut id now carries the run. The worker was switched to 1.1.1 (image video-overview-20261126b, 4bc9ab3072d6; rollback tag before-video-overview-20261126b = 9bbfb830650f) and the three clips with cut runs
(junction, overpass, night) were reprocessed a second time: plate counts did not change (the reading is deterministic), and the stored cuts are now the merged events only (overpass 7, night 4, junction 1), each with its
`run_detections` and `run_end_seconds`, which the route returns and the panel uses.
