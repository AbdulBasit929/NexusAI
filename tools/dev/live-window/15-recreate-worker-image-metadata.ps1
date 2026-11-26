# LIVE WINDOW, the image metadata (docs/data/image-metadata-preregistration-20261126.md and image-metadata-results-20261126.md; image built by tools/media_data/Build-ImageMetadataOverlay.ps1): recreates ONLY the
# forensic-records worker on the overlay image (the running image plus image_metadata.py, image_metadata_packet.py and a three-edit patch of media_pipeline.py) with the metadata read switched on
# (FORENSIC_IMAGE_METADATA=true, a new setting of docker-compose.forensic-records.video.yaml, default false). Every other switch is kept as the running container has it (the video overview stays on).
# Default is a DRY RUN: the nine compose files WITHOUT that one setting must reproduce the running container's configuration (so the switch is the only change); nothing is changed.
#   -Apply     tags the running :latest as :before-<Tag>, tags :<Tag> as :latest and recreates the worker with the metadata read on
#   -Rollback  tags :before-<Tag> as :latest and recreates the worker with the metadata read off (the other switches unchanged)
# Run from PowerShell:  .\tools\dev\live-window\15-recreate-worker-image-metadata.ps1 [-Apply|-Rollback] [-Tag image-metadata-20261126]
# The owner's word is needed before -Apply. Queued jobs wait; the script refuses while a job is running unless -IgnoreInFlight is given.
param([switch]$Apply, [switch]$Rollback, [string]$Tag = 'image-metadata-20261126', [switch]$IgnoreInFlight)
$ErrorActionPreference = 'Stop'
$main = 'C:\Users\sheik\Workspace\Office\Projects\NexusAI'
$lw = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$image = 'nexusai-forensic-records-worker'
$secretsFile = "$main\.env.forensic-runtime.local"
$env:NEXUSAI_MEDIA_MODEL_DIR = "$lw\models\media"
$keyLine = @(Get-Content -LiteralPath $secretsFile | Where-Object { $_ -match '^FORENSIC_IMAGE_SEARCH_SERVICE_KEY=.+' } | Select-Object -First 1)
if ($keyLine.Count -gt 0) { $env:FORENSIC_IMAGE_SEARCH_SERVICE_KEY = $keyLine[0].Substring('FORENSIC_IMAGE_SEARCH_SERVICE_KEY='.Length).Trim() }   # read from the secrets file, never printed
$four = @('-f', "$main\docker-compose.forensic-records.yaml", '-f', "$lw\docker-compose.forensic-records.ingest-v2.yaml", '-f', "$lw\docker-compose.forensic-records.media.yaml", '-f', "$lw\docker-compose.forensic-records.families.yaml")
$nine = $four + @('-f', "$lw\docker-compose.forensic-records.plates.yaml", '-f', "$lw\docker-compose.forensic-records.video.yaml", '-f', "$lw\docker-compose.forensic-records.speech-routes.yaml", '-f', "$lw\docker-compose.forensic-records.easyocr.yaml", '-f', "$lw\docker-compose.forensic-records.image-search.yaml")
$base = @('compose', '--project-name', 'nexusai', '--project-directory', $main, '--env-file', $secretsFile)
$container = 'nexusai-forensic-records-worker-1'
$info = @(docker inspect $container | ConvertFrom-Json)[0]
# the compose files interpolate the image-search and EasyOCR switches, the video overview switch and the service image tag, which their deployments set in their own environments: take them from the running containers
foreach ($e in $info.Config.Env) { if ($e -match '^(FORENSIC_IMAGE_SEARCH_(ENABLED|ASK|TILES|TIMEOUT_SECONDS)|FORENSIC_EASYOCR_[A-Z_]+|FORENSIC_OCR_EASYOCR_ENABLED|FORENSIC_VIDEO_OVERVIEW)=(.*)$') { Set-Item -Path ("Env:\" + $Matches[1]) -Value $Matches[3] } }
$svc = @(docker inspect nexusai-forensic-image-search-1 | ConvertFrom-Json)[0]
if ($svc) { $env:FORENSIC_IMAGE_SEARCH_SERVICE_IMAGE = $svc.Config.Image }
$label = $info.Config.Labels.'com.docker.compose.config-hash'
$videoFile = "$lw\docker-compose.forensic-records.video.yaml"
$without = Join-Path ([System.IO.Path]::GetTempPath()) 'video-without-image-metadata.yaml'
(Get-Content -LiteralPath $videoFile | Where-Object { $_ -notmatch 'FORENSIC_IMAGE_METADATA' }) | Set-Content -LiteralPath $without -Encoding utf8
$nineWithout = @($nine | ForEach-Object { if ($_ -eq $videoFile) { $without } else { $_ } })
$hash = (docker @base @nineWithout config --hash forensic-records-worker) -replace '^\S+\s+', ''
Remove-Item -LiteralPath $without -ErrorAction SilentlyContinue
$alreadyOn = [bool]($info.Config.Env | Where-Object { $_ -eq 'FORENSIC_IMAGE_METADATA=true' })
Write-Host ("running image {0}; label {1}; the nine files without the image metadata setting: {2} -> {3}" -f $info.Image.Substring(7, 12), $label.Substring(0, 12), $hash.Substring(0, 12), $(if ($label -eq $hash) { 'the configuration is reproduced' } elseif ($alreadyOn) { 'the metadata read is already on (not checked)' } else { 'NOT reproduced' }))
if ($label -ne $hash -and -not $Rollback -and -not $alreadyOn) { throw 'compose does not reproduce the running worker; stop' }
if (-not $Apply -and -not $Rollback) { Write-Host 'dry run only; nothing changed.'; Remove-Item Env:\NEXUSAI_MEDIA_MODEL_DIR, Env:\FORENSIC_IMAGE_SEARCH_SERVICE_KEY -ErrorAction SilentlyContinue; return }
$inflight = docker exec nexusai-forensic-postgres-1 psql -U localrecall -d localrecall -At -c "select count(*) from forensic.records_ingest_jobs where status::text in ('queued','running')"
if ([int]$inflight -ne 0 -and -not $IgnoreInFlight) { throw "jobs are in flight ($inflight); wait for the worker to be idle" }
$rollbackTag = "before-$Tag"
if ($Apply) {
  if (-not (docker images -q "${image}:${Tag}")) { throw "image ${image}:${Tag} does not exist (tools\media_data\Build-ImageMetadataOverlay.ps1)" }
  if (docker images -q "${image}:${rollbackTag}") { throw "${image}:${rollbackTag} already exists; the rollback must not be overwritten" }
  docker tag "${image}:latest" "${image}:${rollbackTag}"
  docker tag "${image}:${Tag}" "${image}:latest"
  $env:FORENSIC_IMAGE_METADATA = 'true'
} else {
  if (-not (docker images -q "${image}:${rollbackTag}")) { throw "no rollback image ${image}:${rollbackTag}" }
  docker tag "${image}:${rollbackTag}" "${image}:latest"
  $env:FORENSIC_IMAGE_METADATA = 'false'
}
Write-Host ("{0}: {1}:latest is now {2}" -f $(if ($Apply) { 'APPLY' } else { 'ROLLBACK' }), $image, ((@(docker image inspect "${image}:latest" | ConvertFrom-Json)[0]).Id.Substring(7, 12)))
$ErrorActionPreference = 'Continue'   # compose prints a harmless warning about an orphan container on stderr; the exit code is what counts
docker @base @nine up -d --no-deps --no-build --force-recreate forensic-records-worker 2>&1 | Out-Host
$rc = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($rc -ne 0) { throw "compose up failed (exit $rc)" }
for ($i = 0; $i -lt 40; $i++) {
  $s = (@(docker inspect $container | ConvertFrom-Json)[0]).State
  if ($s.Health.Status -eq 'healthy') { break }
  Start-Sleep -Seconds 3
}
$now = @(docker inspect $container | ConvertFrom-Json)[0]
$sw = @($now.Config.Env | Where-Object { $_ -match '^FORENSIC_(ANPR_(ENABLED|ENGINE)|VIDEO_ANPR_V4_[A-Z_]+|VIDEO_OVERVIEW|IMAGE_METADATA|WORKER_LEASE_SECONDS)=' })
Write-Host ("after: image {0}, health {1}, {2}" -f $now.Image.Substring(7, 12), $now.State.Health.Status, ($sw -join ' '))
Remove-Item Env:\NEXUSAI_MEDIA_MODEL_DIR, Env:\FORENSIC_IMAGE_SEARCH_SERVICE_KEY, Env:\FORENSIC_IMAGE_METADATA, Env:\FORENSIC_VIDEO_OVERVIEW -ErrorAction SilentlyContinue
