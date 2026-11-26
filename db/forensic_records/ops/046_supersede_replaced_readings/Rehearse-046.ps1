<#
.SYNOPSIS
  Rehearses migration 046 (a reprocess replaces the earlier machine reading) on a THROWAWAY PostgreSQL container. It never touches the NexusAI stack.

.DESCRIPTION
  Starts a disposable container from an image already on this machine (it never pulls), applies migrations 001 to 011, the runtime-role grants, 012 to 015, 016 and 017 (the analyst schema and role) as a fresh database
  would see them, then for 046: preflight, apply, verify, smoke (synthetic, rolled back), a second apply (idempotency), a check that no existing row changed, the rollback (it restores what was superseded and drops the objects), re-application, verify and smoke again.
  The container has no published port and a random password that is never printed; it is removed with its data volume at the end.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\db\forensic_records\ops\046_supersede_replaced_readings\Rehearse-046.ps1
#>
[CmdletBinding()]
param(
  [string]$Image = 'timescale/timescaledb:latest-pg16',
  [int]$MemoryMB = 1536
)

$ErrorActionPreference = 'Stop'
$MigrationDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Container = 'nx-mig046-' + ([guid]::NewGuid().ToString('N').Substring(0, 8))
$Password = [guid]::NewGuid().ToString('N')
$Remote = '/tmp/mig'
$Base = @('001_phase1_records.sql', '002_job_row_counters.sql', '003_phase2_kb_assets_and_entities.sql', '004_dynamic_records.sql', '005_backfill_canonical_records.sql',
  '006_canonical_normalized_fields.sql', '007_evidence_items.sql', '008_phase3_evidence_control_plane.sql', '009_phase3_queue_lifecycle.sql', '010_runtime_rls_policies.sql',
  '011_r5_custody_chain_tail.sql')
$Typed = @('012_typed_families.sql', '013_reference_tables.sql', '014_entity_relationship_layer.sql', '015_vectors_and_earth.sql')
$Analyst = @('016_effective_records.sql', '017_analyst_views.sql')

function Invoke-Docker {
  param([Parameter(Mandatory = $true)][string[]]$DockerArgs)
  $saved = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    $lines = @(& docker @DockerArgs 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } })
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Output = ($lines -join "`n") }
  } finally { $ErrorActionPreference = $saved }
}

function Invoke-Psql {
  param([Parameter(Mandatory = $true)][string]$File, [switch]$AllowFailure)
  $psqlArgs = @('exec', $Container, 'psql', '-v', 'ON_ERROR_STOP=1', '-U', 'localrecall', '-d', 'localrecall', '-f', "$Remote/$File")
  $result = Invoke-Docker $psqlArgs
  if ($result.Exit -ne 0 -and -not $AllowFailure) {
    ($result.Output -split "`n") | Select-Object -Last 25 | ForEach-Object { Write-Host "  psql> $_" }
    throw "$File failed (psql exit $($result.Exit))"
  }
  return $result
}

function Step {
  param([string]$Label, [scriptblock]$Body)
  $watch = [System.Diagnostics.Stopwatch]::StartNew()
  & $Body
  $watch.Stop()
  Write-Host ("  ok  {0,-64} {1,6:N1}s" -f $Label, $watch.Elapsed.TotalSeconds)
}

try {
  Write-Host "starting $Container from $Image"
  $run = Invoke-Docker @('run', '-d', '--name', $Container, '--memory', "${MemoryMB}m", '-e', 'POSTGRES_USER=localrecall', '-e', "POSTGRES_PASSWORD=$Password", '-e', 'POSTGRES_DB=localrecall', $Image)
  if ($run.Exit -ne 0) { throw "could not start the container: $($run.Output)" }
  $deadline = (Get-Date).AddSeconds(120)
  do {
    Start-Sleep -Seconds 2
    $ready = Invoke-Docker @('exec', $Container, 'pg_isready', '-h', '127.0.0.1', '-U', 'localrecall', '-d', 'localrecall')
    $log = (Invoke-Docker @('logs', $Container)).Output
  } while (-not ($ready.Exit -eq 0 -and $log -match 'init process complete; ready for start up') -and (Get-Date) -lt $deadline)
  if ($ready.Exit -ne 0) { throw 'the database did not become ready' }

  $copy = Invoke-Docker @('cp', $MigrationDir, "${Container}:$Remote")
  if ($copy.Exit -ne 0) { throw "could not copy the migrations: $($copy.Output)" }

  Step 'migrations 001 to 011' { foreach ($f in $Base) { [void](Invoke-Psql $f) } }
  Step 'runtime-role grants (before the typed migrations)' { [void](Invoke-Psql 'runtime_role.grants.sql') }
  Step 'migrations 012 to 015' { foreach ($f in $Typed) { [void](Invoke-Psql $f) } }
  Step 'migrations 016 and 017 (the analyst schema and role)' { foreach ($f in $Analyst) { [void](Invoke-Psql $f) } }

  # 046 needs only migration 008 (runs and artifacts) and the runtime role; 043 and the analyst views are not applied here.
  $ops = 'ops/046_supersede_replaced_readings'
  function Psql-Scalar { param([string]$Sql) $r = Invoke-Docker @('exec', $Container, 'psql', '-U', 'localrecall', '-d', 'localrecall', '-tA', '-c', $Sql); return $r.Output.Trim() }
  Step '046 preflight' { $r = Invoke-Psql "$ops/preflight.sql"; if ($r.Output -notmatch 'preflight passed') { throw 'preflight did not report success' } }
  Step '046 apply' { [void](Invoke-Psql '046_supersede_replaced_readings.sql') }
  Step '046 verify' { $r = Invoke-Psql "$ops/verify.sql"; if ($r.Output -notmatch 'migration_046_verified') { throw 'verify did not report success' } }
  Step '046 smoke (synthetic, rolled back)' { $r = Invoke-Psql "$ops/smoke.sql"; if ($r.Output -notmatch 'migration_046_smoke_passed') { throw 'smoke did not report success' } }
  Step '046 apply again (idempotency)' { [void](Invoke-Psql '046_supersede_replaced_readings.sql') }
  Step '046 verify after the second apply' { $r = Invoke-Psql "$ops/verify.sql"; if ($r.Output -notmatch 'migration_046_verified') { throw 'verify failed after reapply' } }
  Step 'no existing row changed: nothing is superseded and no membership exists after apply and smoke' {
    if ((Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE processing_status <> 'completed'") -ne '0') { throw 'a reading was changed' }
    if ((Psql-Scalar 'SELECT count(*) FROM forensic.run_artifacts') -ne '0') { throw 'the smoke left membership rows behind' }
    if ((Psql-Scalar 'SELECT count(*) FROM forensic.artifact_supersessions') -ne '0') { throw 'the smoke left supersession rows behind' }
  }
  Step 'rollback restores what was superseded, removes the objects and keeps the evidence and artifact tables' {
    [void](Invoke-Psql "$ops/rollback.sql")
    foreach ($n in @('forensic.run_artifacts', 'forensic.artifact_supersessions')) { if ((Psql-Scalar "SELECT to_regclass('$n') IS NULL") -ne 't') { throw "$n is still there after the rollback" } }
    if ((Psql-Scalar "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'forensic' AND p.proname IN ('supersedable_artifact_types','record_run_artifact','supersede_replaced_artifacts','restore_superseded_artifacts','on_run_succeeded')") -ne '0') { throw 'a function is left after the rollback' }
    if ((Psql-Scalar "SELECT count(*) FROM pg_trigger WHERE tgname IN ('derived_artifacts_record_run_artifact','processing_runs_supersede_replaced')") -ne '0') { throw 'a trigger is left after the rollback' }
    if ((Psql-Scalar "SELECT to_regclass('forensic.derived_artifacts') IS NOT NULL AND to_regclass('forensic.evidence_items') IS NOT NULL AND to_regclass('forensic.processing_runs') IS NOT NULL") -ne 't') { throw 'the rollback touched the evidence, artifact or run tables' }
  }
  Step 'apply after rollback, verify, smoke once more' {
    [void](Invoke-Psql '046_supersede_replaced_readings.sql')
    $r = Invoke-Psql "$ops/verify.sql"
    if ($r.Output -notmatch 'migration_046_verified') { throw 'verify failed after re-application' }
    $r = Invoke-Psql "$ops/smoke.sql"
    if ($r.Output -notmatch 'migration_046_smoke_passed') { throw 'smoke failed after re-application' }
  }
  Write-Host 'migration 046 rehearsal passed'
} finally {
  [void](Invoke-Docker @('rm', '-f', '-v', $Container))
}
