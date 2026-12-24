param([switch]$Preview, [string]$UpdateFrom)

$ErrorActionPreference = 'Stop'
Push-Location (Split-Path -Parent $PSScriptRoot)
$oldPreview = $env:ORG_GRADLE_PROJECT_READER_PREVIEW
try {
  $flutter = 'flutter'
  if (!(Get-Command flutter -ErrorAction SilentlyContinue) -and (Test-Path android/local.properties)) {
    $sdk = Get-Content android/local.properties | Where-Object { $_ -like 'flutter.sdk=*' } | Select-Object -First 1
    if ($sdk) {
      $flutter = Join-Path ($sdk.Substring(12).Replace('\\', '\')) 'bin\flutter.bat'
    }
  }
  $env:ORG_GRADLE_PROJECT_READER_PREVIEW = if ($Preview) { 'true' } else { 'false' }
  & $flutter pub get
  if ($LASTEXITCODE -ne 0) { throw 'Dependency resolution failed.' }
  & $flutter build apk --no-pub --release --target-platform android-arm64,android-x64
  if ($LASTEXITCODE -ne 0) { throw 'Android build failed.' }
  $version = ([regex]::Match((Get-Content pubspec.yaml -Raw), '(?m)^version:\s*(\d+\.\d+\.\d+)')).Groups[1].Value
  $label = if ($Preview) { 'DoBooks-Preview' } else { 'DoBooks' }
  $output = "dist/$version/$label-$version-android-arm64-x86_64.apk"
  New-Item -ItemType Directory -Force -Path "dist/$version" | Out-Null
  $apk = 'build/app/outputs/flutter-apk/app-release.apk'
  if ($UpdateFrom) {
    $sdkPath = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else {
      ((Get-Content android/local.properties | Where-Object { $_ -like 'sdk.dir=*' }) -replace '^sdk.dir=', '').Replace('\\', '\')
    }
    $tools = Get-ChildItem -LiteralPath "$sdkPath/build-tools" -Directory |
      Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    function Get-ReaderApkIdentity([string]$FilePath) {
      $cert = & "$($tools.FullName)/apksigner.bat" verify --print-certs $FilePath
      $hash = [regex]::Match(($cert -join ' '), 'Signer #1 certificate SHA-256 digest: ([a-fA-F0-9]{64})')
      if ($LASTEXITCODE -or !$hash.Success) { throw 'Cannot verify Android signer.' }
      $manifest = & "$($tools.FullName)/aapt2.exe" dump badging $FilePath
      if ($LASTEXITCODE -or $manifest[0] -notmatch "package: name='([^']+)' versionCode='(\d+)'") { throw 'Cannot read Android package identity.' }
      [pscustomobject]@{ Id=$Matches[1]; Code=[long]$Matches[2]; Cert=$hash.Groups[1].Value }
    }
    $prior = Get-ReaderApkIdentity $UpdateFrom
    $next = Get-ReaderApkIdentity $apk
    if ($prior.Id -ne $next.Id -or $prior.Cert -ne $next.Cert -or $next.Code -le $prior.Code) {
      throw 'Cannot update that APK in place. Check the variant, signing key and version code.'
    }
  }
  Copy-Item -LiteralPath $apk -Destination $output
  Write-Host "Player-only APK: $output"
  if ($Preview -or !(Test-Path android/key.properties)) { Write-Host 'Local development signer.' }
} finally {
  $env:ORG_GRADLE_PROJECT_READER_PREVIEW = $oldPreview
  Pop-Location
}
