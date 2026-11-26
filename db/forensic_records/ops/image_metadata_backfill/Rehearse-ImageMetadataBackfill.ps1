<#
.SYNOPSIS
  Rehearses the metadata-only picture backfill (tools/dev/live-window/17-backfill-image-metadata.sh) end to end on a THROWAWAY PostgreSQL container. It never touches the NexusAI stack.

.DESCRIPTION
  Starts a disposable container from an image already on this machine (it never pulls), applies migrations 001 to 011, the runtime-role grants, 012 to 015, 016 and 017 (the analyst schema and role) as a fresh database
  would see them, then 046 and 044 (both live already), a made-up spool with eleven registered pictures, the real wrapper script in plan and apply mode against it, a second apply of the same SQL, a second plan, and the rollback and the restore.
  The container has no published port and a random password that is never printed; it is removed with its data volume at the end.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\db\forensic_records\ops\image_metadata_backfill\Rehearse-ImageMetadataBackfill.ps1
#>
[CmdletBinding()]
param(
  [string]$Image = 'timescale/timescaledb:latest-pg16',
  [int]$MemoryMB = 1536
)

$ErrorActionPreference = 'Stop'
$MigrationDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Container = 'nx-bf-' + ([guid]::NewGuid().ToString('N').Substring(0, 8))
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

  # the backfill needs migration 046 (restore mark, membership) and 044 (the view and the allow-list kind), both live already
  $RepoRoot = Split-Path -Parent (Split-Path -Parent $MigrationDir)
  $Fixture = 'C:/tmp/mf2-bf'
  $OutDir = 'C:/tmp/mf2-bf-out'
  function Psql-Scalar { param([string]$Sql) $r = Invoke-Docker @('exec', $Container, 'psql', '-U', 'localrecall', '-d', 'localrecall', '-tA', '-c', $Sql); return $r.Output.Trim() }
  function Check { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "check failed: $Message" } }
  function Same { param($Actual, $Expected, [string]$Message) if ("$Actual" -ne "$Expected") { throw "check failed: $Message (got '$Actual', expected '$Expected')" } }
  function Psql-Last { param([string]$Sql) return ((Psql-Scalar $Sql) -split "`r?`n" | Where-Object { $_ -ne '' } | Select-Object -Last 1) }
  function View-Rows { return Psql-Last "SELECT set_config('app.tenant_id', 'bf-smoke', true), set_config('app.collection_id', 'c1', true); SELECT count(*) FROM analyst.v_image_files" }
  Step '046 and 044 applied' {
    [void](Invoke-Psql '046_supersede_replaced_readings.sql')
    [void](Invoke-Psql '044_image_files_view.sql')
  }
  Step 'fixture: a made-up spool and eleven registered pictures (good, stripped, tampered, missing, unverified, with an observation, another case, a copy of good.jpg in another case)' {
    if (Test-Path $Fixture) { Remove-Item -Recurse -Force $Fixture }
    New-Item -ItemType Directory -Path $Fixture | Out-Null
    $r = Invoke-Docker @('run', '--rm', '--memory', '1g', '--entrypoint', 'python', '-v', "${RepoRoot}:/repo:ro", '-v', "${Fixture}:/out", '-w', '/repo', '-e', 'PYTHONDONTWRITEBYTECODE=1', 'nexusai-media-eval:latest', 'tools/showcase/build_backfill_rehearsal.py', '/out')
    if ($r.Exit -ne 0) { throw "fixture failed: $($r.Output)" }
    $cp = Invoke-Docker @('cp', "$Fixture/seed.sql", "${Container}:/tmp/seed.sql")
    if ($cp.Exit -ne 0) { throw 'could not copy the seed' }
    $s = Invoke-Docker @('exec', $Container, 'psql', '-v', 'ON_ERROR_STOP=1', '-U', 'localrecall', '-d', 'localrecall', '-q', '-f', '/tmp/seed.sql')
    if ($s.Exit -ne 0) { throw "seed failed: $($s.Output)" }
    Same (Psql-Scalar "SELECT count(*) FROM forensic.evidence_items WHERE tenant_id = 'bf-smoke' AND modality = 'image'") '11' 'pictures registered'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1'") '1' 'observations before the backfill'
  }
  $expect = Get-Content -Raw -Encoding utf8 "$Fixture/expect.json" | ConvertFrom-Json
  $env:PG_CONTAINER = $Container; $env:SPOOL_BIND = "$Fixture/spool"; $env:WORKER_IMAGE = 'nexusai-media-eval:latest'; $env:TOOL_PYTHONPATH = '/repo'; $env:EXTRA_DOCKER_ARGS = "-v ${RepoRoot}:/repo:ro"; $env:OUT_DIR = $OutDir; $env:BACKUP_CHECK = '0'
  $wrapper = Join-Path $RepoRoot 'tools/dev/live-window/17-backfill-image-metadata.sh'
  $Bash = if (Test-Path 'C:\Program Files\Git\bin\bash.exe') { 'C:\Program Files\Git\bin\bash.exe' } else { 'bash' }
  Step 'the PLAN lists eight pictures, writes five, skips three with their reasons, and writes nothing to the database' {
    if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
    $plan = & $Bash $wrapper --tenant bf-smoke --collection c1 2>&1 | Out-String
    Check ($plan -match '8 picture\(s\) without a metadata observation') "the plan did not list eight pictures: $plan"
    Check ($plan -match 'plan only') 'the plan did not say it was a plan'
    $summary = Get-Content -Raw -Encoding utf8 "$OutDir/image-metadata-backfill-bf-smoke-c1.summary.json" | ConvertFrom-Json
    Same $summary.emitted 5 'pictures to write'
    Same $summary.skipped.Count 3 'pictures skipped'
    foreach ($name in $expect.skipped.PSObject.Properties.Name) {
      $hit = @($summary.skipped | Where-Object { $_.file -eq $name })
      Check ($hit.Count -eq 1 -and $hit[0].reason -like ('*' + $expect.skipped.$name + '*')) "skip reason of $name"
    }
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1'") '1' 'a plan wrote to the database'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.processing_runs WHERE pipeline_id = 'image-metadata-backfill'") '0' 'a plan created a run'
  }
  Step 'APPLY writes five observations, five runs and five audit lines; the skipped pictures and the other case stay untouched' {
    $apply = & $Bash $wrapper --tenant bf-smoke --collection c1 --apply 2>&1 | Out-String
    Check ($apply -match 'applied: metadata observations of the case 1 -> 6') "apply output: $apply"
    Same (Psql-Scalar "SELECT count(*) FROM forensic.processing_runs WHERE pipeline_id = 'image-metadata-backfill' AND status = 'succeeded' AND run_kind = 'extract'") '5' 'backfill runs'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.records_audit_log WHERE action = 'media.backfill.image_metadata'") '5' 'audit lines'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.run_artifacts ra JOIN forensic.processing_runs r ON r.run_id = ra.run_id WHERE r.pipeline_id = 'image-metadata-backfill'") '5' 'membership recorded by migration 046 for the backfill runs'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1' AND collection_id = 'c2'") '0' 'the other case was touched'
    foreach ($name in $expect.skipped.PSObject.Properties.Name) {
      Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts d JOIN forensic.evidence_items e ON e.evidence_id = d.evidence_id WHERE d.artifact_type = 'forensics.image-metadata/v1' AND e.original_filename = '$name'") '0' "a skipped picture ($name) was stored"
    }
    Same (View-Rows) '6' 'rows of analyst.v_image_files for the case'
    foreach ($p in $expect.emitted) {
      $row = Psql-Last "SELECT set_config('app.tenant_id', 'bf-smoke', true), set_config('app.collection_id', 'c1', true); SELECT coalesce(camera_make, '') || '|' || coalesce(camera_model, '') || '|' || width_pixels || '|' || metadata_found || '|' || tier FROM analyst.v_image_files WHERE original_filename = '$($p.file)'"
      $want = "$($p.make)|$($p.model)|$($p.width)|$(([string]$p.metadata_found).ToLower())|UNMEASURED"
      Same $row $want "view row of $($p.file)"
    }
  }
  Step 'applying the same SQL file again changes nothing (idempotent)' {
    $r = Invoke-Docker @('cp', "$OutDir/image-metadata-backfill-bf-smoke-c1.sql", "${Container}:/tmp/backfill.sql")
    if ($r.Exit -ne 0) { throw 'could not copy the SQL' }
    $a = Invoke-Docker @('exec', $Container, 'psql', '-v', 'ON_ERROR_STOP=1', '-U', 'localrecall', '-d', 'localrecall', '-q', '-f', '/tmp/backfill.sql')
    if ($a.Exit -ne 0) { throw "second apply failed: $($a.Output)" }
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1'") '6' 'observations after the second apply'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.processing_runs WHERE pipeline_id = 'image-metadata-backfill'") '5' 'runs after the second apply'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.records_audit_log WHERE action = 'media.backfill.image_metadata'") '5' 'audit lines after the second apply'
  }
  Step 'a second plan finds only the three pictures that could not be read, and writes nothing' {
    $plan = & $Bash $wrapper --tenant bf-smoke --collection c1 2>&1 | Out-String
    Check ($plan -match '3 picture\(s\) without a metadata observation') "second plan: $plan"
    $summary = Get-Content -Raw -Encoding utf8 "$OutDir/image-metadata-backfill-bf-smoke-c1.summary.json" | ConvertFrom-Json
    Same $summary.emitted 0 'pictures to write the second time'
  }
  Step 'the rollback withdraws the five observations without deleting anything, and the restore brings them back' {
    $rb = Invoke-Docker @('cp', (Join-Path $PSScriptRoot 'rollback.sql'), "${Container}:/tmp/rollback.sql")
    if ($rb.Exit -ne 0) { throw 'could not copy the rollback' }
    $x = Invoke-Docker @('exec', $Container, 'psql', '-v', 'ON_ERROR_STOP=1', '-v', 'tenant=bf-smoke', '-v', 'collection=c1', '-U', 'localrecall', '-d', 'localrecall', '-q', '-f', '/tmp/rollback.sql')
    if ($x.Exit -ne 0) { throw "rollback failed: $($x.Output)" }
    Same (View-Rows) '1' 'view rows after the rollback (only the earlier observation is left)'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1' AND processing_status = 'superseded'") '5' 'withdrawn observations'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1'") '6' 'nothing was deleted'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.records_audit_log WHERE action = 'media.backfill.image_metadata.rollback'") '1' 'rollback audit line'
    Same (Psql-Scalar "SELECT coalesce(sum(forensic.restore_superseded_artifacts(run_id)), 0) FROM forensic.processing_runs WHERE pipeline_id = 'image-metadata-backfill'") '5' 'restored by the 046 mark'
    Same (View-Rows) '6' 'view rows after the restore'
  }
  Step 'a copy of good.jpg in the other case: the case is backfilled and BOTH its pictures are stored, the copy under an id of its own' {
    $apply = & $Bash $wrapper --tenant bf-smoke --collection c2 --apply 2>&1 | Out-String
    Check ($apply -match 'applied: metadata observations of the case 0 -> 2') "backfill of c2: $apply"
    Same (Psql-Scalar "SELECT count(*) FROM forensic.derived_artifacts WHERE artifact_type = 'forensics.image-metadata/v1' AND collection_id = 'c2' AND processing_status = 'completed'") '2' 'observations of c2 (the copy must not be dropped by an id collision)'
    $copy = $expect.copy_of_good.evidence_id
    $good = $expect.emitted[0].evidence_id
    Same (Psql-Scalar "SELECT (d.artifact_id::text <> d.metadata->>'observation_id') FROM forensic.derived_artifacts d WHERE d.evidence_id = '$copy' AND d.artifact_type = 'forensics.image-metadata/v1'") 't' 'the copy is stored under a scoped id, different from the content id it carries'
    Same (Psql-Scalar "SELECT (d.artifact_id::text = d.metadata->>'observation_id') FROM forensic.derived_artifacts d WHERE d.evidence_id = '$good' AND d.artifact_type = 'forensics.image-metadata/v1' AND d.processing_status = 'completed'") 't' 'the first picture keeps the content id'
    Same (Psql-Scalar "SELECT (a.details ->> 'stored_artifact_id') = d.artifact_id::text FROM forensic.records_audit_log a JOIN forensic.derived_artifacts d ON d.run_id::text = a.details ->> 'run_id' WHERE a.action = 'media.backfill.image_metadata' AND d.evidence_id = '$copy'") 't' 'the audit line names the artifact that was actually stored'
    Same (Psql-Last "SELECT set_config('app.tenant_id', 'bf-smoke', true), set_config('app.collection_id', 'c2', true); SELECT count(*) FROM analyst.v_image_files") '2' 'rows of analyst.v_image_files for c2'
    Same (Psql-Scalar "SELECT count(*) FROM forensic.processing_runs r WHERE r.pipeline_id = 'image-metadata-backfill' AND r.collection_id = 'c2' AND NOT EXISTS (SELECT 1 FROM forensic.derived_artifacts d WHERE d.run_id = r.run_id)") '0' 'a backfill run without an observation'
  }
  Remove-Item Env:\PG_CONTAINER, Env:\SPOOL_BIND, Env:\WORKER_IMAGE, Env:\TOOL_PYTHONPATH, Env:\EXTRA_DOCKER_ARGS, Env:\OUT_DIR, Env:\BACKUP_CHECK -ErrorAction SilentlyContinue
  Write-Host 'image metadata backfill rehearsal passed'
} finally {
  [void](Invoke-Docker @('rm', '-f', '-v', $Container))
}
