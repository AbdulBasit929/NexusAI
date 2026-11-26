<#
.SYNOPSIS
  Builds the worker image with the image metadata (programme step MF-2a) as a NEW TAG on top of the running worker image. It does not touch `:latest`, the running container or any switch.

.DESCRIPTION
  ingestion/forensic_records/image_metadata.py and image_metadata_packet.py are copied into the image and the image's own media_pipeline.py is patched by patch_image_media_pipeline_image_metadata.py (three edits;
  it refuses unless every anchor occurs exactly once and the file is not already patched, and it keeps the image's line endings). The metadata read stays OFF until the switch FORENSIC_IMAGE_METADATA=true is
  given to the worker; with it off the image behaves as before. After the build the image is smoke-tested without network: the patched pipeline must parse and the two modules must import and read a small
  generated picture.

  Going live is a separate, deliberate step that needs the owner's word: the switch (a compose setting) and tools/dev/live-window/ (a recreate script of the same family as 13-recreate-worker-video-overview.ps1).

.EXAMPLE
  .\tools\media_data\Build-ImageMetadataOverlay.ps1 -Tag image-metadata-20261126
#>
param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [string]$BaseTag = 'latest',
  # The base image already carries the patched media_pipeline.py (a later change of image_metadata.py or image_metadata_packet.py only): copy just the two modules and patch nothing.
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

$context = Join-Path ([System.IO.Path]::GetTempPath()) ("image-metadata-overlay-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $context | Out-Null
try {
  foreach ($name in @('image_metadata.py', 'image_metadata_packet.py')) {
    $module = Join-Path $source $name
    if (-not (Test-Path -LiteralPath $module)) { throw "missing source file: $module" }
    Copy-Item -LiteralPath $module -Destination (Join-Path $context $name)
  }
  if (-not $ModuleOnly) {
    $extracted = Join-Path $context 'image_media_pipeline.py'
    $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $container = (& docker create $base 2>$null | Out-String).Trim()
    & docker cp "$($container):/app/media_pipeline.py" $extracted 2>&1 | Out-Null
    & docker rm $container 2>&1 | Out-Null
    $ErrorActionPreference = $previous
    if (-not (Test-Path -LiteralPath $extracted)) { throw 'could not extract media_pipeline.py from the image' }
    & python -X utf-8 (Join-Path $PSScriptRoot 'patch_image_media_pipeline_image_metadata.py') $extracted (Join-Path $context 'media_pipeline.py')
    if ($LASTEXITCODE -ne 0) { throw 'the image media_pipeline.py did not match the expected text (or is already patched); nothing was built (use -ModuleOnly when only the two modules changed)' }
    Remove-Item -LiteralPath $extracted
  }
  $files = if ($ModuleOnly) { @('image_metadata.py', 'image_metadata_packet.py') } else { @('media_pipeline.py', 'image_metadata.py', 'image_metadata_packet.py') }
  $lines = @("FROM $base") + ($files | ForEach-Object { "COPY $_ /app/$_" })
  Set-Content -LiteralPath (Join-Path $context 'Dockerfile') -Value $lines -Encoding ascii
  Invoke-Docker @('build', '-t', $output, $context)
  Write-Host "built $output on top of $base ($($files -join ', ')); :latest and the running worker are unchanged"
  # no quotes inside the -c string (Windows PowerShell 5.1 strips them); importing compiles the modules (the worker runs as user nobody and /app is not writable for a .pyc)
  Invoke-Docker @('run', '--rm', '--network', 'none', '--entrypoint', 'python', $output, '-c', 'import media_pipeline,image_metadata,image_metadata_packet;print(image_metadata.IMAGE_METADATA_VERSION,image_metadata_packet.metadata_enabled())')
} finally {
  Remove-Item -LiteralPath $context -Recurse -Force -ErrorAction SilentlyContinue
}
