<#
Starts the tile cache (tools/tilecache) in the background, so that the map of the interface has its basemap: the organisation's offline tile service, reached only through
this cache (docs/data/offline-basemap-usage.md). The interface asks its own origin for /tiles/..., the dev server forwards that to the cache on 127.0.0.1:8099 (vite.config.js),
and the interface setting public/basemap.local.json (git-ignored) names the tile URLs.

The address of the shared tile server is infrastructure and never lives in the repository. It is read, in this order, from
  1. the environment variable TILE_UPSTREAM,
  2. tools/visual_spike/tiles.local.json   ("upstream", "sets"; git-ignored),
  3. $env:LOCALAPPDATA\NexusAI\tiles.local.json.
It is passed to the cache on its command line and is never printed.

The cache keeps every tile it has fetched on disk ($env:LOCALAPPDATA\NexusAI\tilecache-data) and serves an old tile again when the shared server cannot be reached, so a map of an area that was
looked at before still draws away from the office network. A new area needs the shared server (the office network or VPN).

Usage:  powershell -ExecutionPolicy Bypass -File tools\dev\Start-TileCache.ps1 [-Stop]
A process started from the app's shell ends when the app quits: run this again after a restart.
#>
param(
  [string]$Listen = '127.0.0.1:8099',
  [switch]$Stop
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$home_ = Join-Path $env:LOCALAPPDATA 'NexusAI'
$exe = Join-Path $home_ 'tilecache.exe'

if ($Stop) {
  Get-Process -Name tilecache -ErrorAction SilentlyContinue | Stop-Process -Force
  'tile cache stopped'
  return
}

function Test-Cache {
  try { return (Invoke-WebRequest -UseBasicParsing -Uri "http://$Listen/healthz" -TimeoutSec 3).StatusCode -eq 200 } catch { return $false }
}
if (Test-Cache) { "A tile cache already answers on $Listen."; return }

$upstream = $env:TILE_UPSTREAM
$sets = 'pakistan'
foreach ($file in @((Join-Path $repo 'tools\visual_spike\tiles.local.json'), (Join-Path $home_ 'tiles.local.json'))) {
  if ($upstream -or -not (Test-Path -LiteralPath $file)) { continue }
  $cfg = Get-Content -Raw -Encoding UTF8 -LiteralPath $file | ConvertFrom-Json
  if ($cfg.upstream) { $upstream = $cfg.upstream; if ($cfg.sets) { $sets = $cfg.sets } }
}
if (-not $upstream) { throw 'No tile server address: set TILE_UPSTREAM, or "upstream" in tools\visual_spike\tiles.local.json (git-ignored).' }

New-Item -ItemType Directory -Force -Path $home_ | Out-Null
$sources = Get-ChildItem -LiteralPath (Join-Path $repo 'tools\tilecache') -Filter *.go | Where-Object { $_.Name -notlike '*_test.go' }
if (-not (Test-Path -LiteralPath $exe) -or ($sources | Where-Object { $_.LastWriteTime -gt (Get-Item -LiteralPath $exe).LastWriteTime })) {
  Push-Location $repo
  try { & go build -o $exe ./tools/tilecache; if ($LASTEXITCODE -ne 0) { throw 'go build of tools/tilecache failed' } } finally { Pop-Location }
}

$cacheDir = Join-Path $home_ 'tilecache-data'
New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
$null = Start-Process -FilePath $exe -ArgumentList @('-upstream', $upstream, '-sets', $sets, '-cache-dir', $cacheDir, '-listen', $Listen, '-user-agent', 'NexusAI-tilecache/1.0') -WindowStyle Hidden
for ($i = 0; $i -lt 20 -and -not (Test-Cache); $i++) { Start-Sleep -Milliseconds 500 }
if (-not (Test-Cache)) { throw "The tile cache did not answer on $Listen." }
$stats = (Invoke-WebRequest -UseBasicParsing -Uri "http://$Listen/stats" -TimeoutSec 5).Content | ConvertFrom-Json
"Tile cache ready on $Listen (sets: $sets; $([math]::Round($stats.cache_bytes / 1MB, 1)) MB on disk). The upstream address is not printed."
