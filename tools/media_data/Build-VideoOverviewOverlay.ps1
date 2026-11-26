<#
.SYNOPSIS
  Builds the worker image with the video overview (programme step MF-1) as a NEW TAG on top of the running worker image. It does not touch `:latest`, the running container or any switch.

.DESCRIPTION
  ingestion/forensic_records/video_overview.py is copied into the image and the image's own media_pipeline.py is patched by patch_image_media_pipeline_video_overview.py (two edits; it refuses unless every anchor
  occurs exactly once and the file is not already patched, and it keeps the image's line endings). The overview stays OFF until the switch FORENSIC_VIDEO_OVERVIEW=true is given to the worker; with it off
  the image behaves as before. After the build the image is smoke-tested without network: the patched pipeline must parse and the overview module must import.

  Going live is a separate, deliberate step that needs the owner's word: the switch (a compose setting) and tools/dev/live-window/ (a recreate script of the same family as 12-recreate-worker-video-v41.ps1).

.EXAMPLE
  .\tools\media_data\Build-VideoOverviewOverlay.ps1 -Tag video-overview-20261125
#>
param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [string]$BaseTag = 'latest',
  # The base image already carries the patched media_pipeline.py (a later change of video_overview.py only): copy just the module and patch nothing.
  [switch]$ModuleOnly
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$source = Join-Path $repo 'ingestion\forensic_records'
$image = 'nexusai-forensic-records-worker'
$output = "$($image):$Tag"
$base = "$($image):$BaseTag"
if (-not (& docker images -q $base 2>$null)) { throw "base image $base does not exist" }
if (& docker images -q $output 2>$null) { throw "$output already exists; pick a new tag or remove it on purpose" }

function Invoke-Docker { param([string[]]$Arguments)
  $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  & docker @Arguments 2>&1 | Out-Host
  $code = $LASTEXITCODE; $ErrorActionPreference = $previous
  if ($code -ne 0) { throw "docker $($Arguments -join ' ') failed with exit code $code" }
}

$context = Join-Path ([System.IO.Path]::GetTempPath()) ("video-overview-overlay-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $context | Out-Null
try {
  $module = Join-Path $source 'video_overview.py'
  if (-not (Test-Path -LiteralPath $module)) { throw "missing source file: $module" }
  Copy-Item -LiteralPath $module -Destination (Join-Path $context 'video_overview.py')
  if (-not $ModuleOnly) {
    $extracted = Join-Path $context 'image_media_pipeline.py'
    $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $container = (& docker create $base 2>$null | Out-String).Trim()
    & docker cp "$($container):/app/media_pipeline.py" $extracted 2>&1 | Out-Null
    & docker rm $container 2>&1 | Out-Null
    $ErrorActionPreference = $previous
    if (-not (Test-Path -LiteralPath $extracted)) { throw 'could not extract media_pipeline.py from the image' }
    & python -X utf-8 (Join-Path $PSScriptRoot 'patch_image_media_pipeline_video_overview.py') $extracted (Join-Path $context 'media_pipeline.py')
    if ($LASTEXITCODE -ne 0) { throw 'the image media_pipeline.py did not match the expected text (or is already patched); nothing was built' }
    Remove-Item -LiteralPath $extracted
  }
  $files = if ($ModuleOnly) { @('video_overview.py') } else { @('media_pipeline.py', 'video_overview.py') }
  $lines = @("FROM $base") + ($files | ForEach-Object { "COPY $_ /app/$_" })
  Set-Content -LiteralPath (Join-Path $context 'Dockerfile') -Value $lines -Encoding ascii
  Invoke-Docker @('build', '-t', $output, $context)
  Write-Host "built $output on top of $base ($($files -join ', ')); :latest and the running worker are unchanged"
  # no quotes inside the -c string (Windows PowerShell 5.1 strips them); no py_compile (the worker runs as user nobody and /app is not writable for a .pyc): importing compiles the modules
  Invoke-Docker @('run', '--rm', '--network', 'none', '--entrypoint', 'python', $output, '-c', 'import media_pipeline,video_overview;print(video_overview.OVERVIEW_VERSION,video_overview.overview_enabled())')
} finally {
  Remove-Item -LiteralPath $context -Recurse -Force -ErrorAction SilentlyContinue
}
