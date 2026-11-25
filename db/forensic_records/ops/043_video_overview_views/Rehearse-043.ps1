<#
.SYNOPSIS
  Rehearses migration 043 (analyst views over the video overview) on a THROWAWAY PostgreSQL container. It never touches the NexusAI stack.

.DESCRIPTION
  Starts a disposable container from an image already on this machine (it never pulls), applies migrations 001 to 011, the runtime-role grants, 012 to 015, 016 and 017 (the analyst schema and role) as a fresh database
  would see them, then for 043: preflight, apply, verify, smoke (synthetic, rolled back), a second apply (idempotency), the rollback (it only drops the four views), re-application and verify again.
  The container has no published port and a random password that is never printed; it is removed with its data volume at the end.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\db\forensic_records\ops\043_video_overview_views\Rehearse-043.ps1
#>
[CmdletBinding()]
param(
  [string]$Image = 'timescale/timescaledb:latest-pg16',
  [int]$MemoryMB = 1536
)

$ErrorActionPreference = 'Stop'
$MigrationDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Container = 'nx-mig043-' + ([guid]::NewGuid().ToString('N').Substring(0, 8))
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

  Step '043 preflight' { $r = Invoke-Psql 'ops/043_video_overview_views/preflight.sql'; if ($r.Output -notmatch 'preflight passed') { throw 'preflight did not report success' } }
  Step '043 apply' { [void](Invoke-Psql '043_video_overview_views.sql') }
  Step '043 verify' { $r = Invoke-Psql 'ops/043_video_overview_views/verify.sql'; if ($r.Output -notmatch 'migration_043_verified') { throw 'verify did not report success' } }
  Step '043 smoke (synthetic, rolled back)' { $r = Invoke-Psql 'ops/043_video_overview_views/smoke.sql'; if ($r.Output -notmatch 'migration_043_smoke_passed') { throw 'smoke did not report success' } }
  Step '043 apply again (idempotency)' { [void](Invoke-Psql '043_video_overview_views.sql') }
  Step '043 verify after the second apply' { $r = Invoke-Psql 'ops/043_video_overview_views/verify.sql'; if ($r.Output -notmatch 'migration_043_verified') { throw 'verify failed after reapply' } }
  Step 'rollback drops the four views and nothing else' {
    [void](Invoke-Psql 'ops/043_video_overview_views/rollback.sql')
    $left = Invoke-Docker @('exec', $Container, 'psql', '-U', 'localrecall', '-d', 'localrecall', '-tA', '-c', "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'analyst' AND c.relname IN ('v_video_overview','v_video_motion_intervals','v_video_shot_cuts','v_video_plate_coverage')")
    if ($left.Output.Trim() -ne '0') { throw 'the rollback left views behind' }
    $kept = Invoke-Docker @('exec', $Container, 'psql', '-U', 'localrecall', '-d', 'localrecall', '-tA', '-c', "SELECT to_regclass('forensic.derived_artifacts') IS NOT NULL AND to_regclass('forensic.evidence_items') IS NOT NULL")
    if ($kept.Output.Trim() -ne 't') { throw 'the rollback touched the evidence or artifact tables' }
  }
  Step 'apply after rollback, verify' {
    [void](Invoke-Psql '043_video_overview_views.sql')
    $r = Invoke-Psql 'ops/043_video_overview_views/verify.sql'
    if ($r.Output -notmatch 'migration_043_verified') { throw 'verify failed after re-application' }
  }
  Write-Host 'migration 043 rehearsal passed'
} finally {
  [void](Invoke-Docker @('rm', '-f', '-v', $Container))
}
