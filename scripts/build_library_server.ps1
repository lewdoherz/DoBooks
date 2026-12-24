param(
  [string]$Dart = 'dart',
  [switch]$SkipPubGet
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location (Join-Path $root 'server')
try {
  # A separate pure-Dart dependency graph avoids Flutter platform packages'
  # unrelated native build hooks. The server source and model stay shared.
  if (-not $SkipPubGet) {
    & $Dart pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { throw 'Pinned server dependency resolution failed.' }
  }
  $output = Join-Path $root 'build/library_server'
  New-Item -ItemType Directory -Force -Path $output | Out-Null
  & $Dart compile exe bin/library_server.dart -o "$output/library_server.exe"
  if ($LASTEXITCODE -ne 0) { throw 'Standalone library server compilation failed.' }
  Write-Host 'Built DoBooks library server at build/library_server/library_server.exe. Run it with --help.'
  Write-Host 'No server has been started. Keep configuration, pairing files and TLS keys private.'
} finally { Pop-Location }
