#Requires -Version 5.1
[CmdletBinding()]
param([switch]$BundleJava, [string]$Zig)
$ErrorActionPreference = 'Stop'
$worker = Join-Path (Split-Path -Parent $PSScriptRoot) 'worker'
$source = Join-Path $worker fast
$out = Join-Path $worker 'build\fast'
$cache = Join-Path $worker 'build\kotlin'
$jdk = Split-Path -Parent (Split-Path -Parent (Get-Command javac.exe).Source)
if ((Get-FileHash "$source\libri\hearing.bin").Hash -ne '554B893BE7888C5A1228B60E568157ECB2B8E0016988B0F781A218394F599EB1') {
    throw 'Libri hearing model missing or changed.'
}
$gradle = if ($env:GRADLE_USER_HOME) { $env:GRADLE_USER_HOME } else { Join-Path $HOME .gradle }
New-Item -ItemType Directory -Force $cache, $out | Out-Null
$jars = foreach ($dependency in Get-Content "$PSScriptRoot\kotlin-deps.txt") {
    $key, $hash = $dependency.Split(' ')
    $group, $name, $version = $key.Split('\')
    $filename = "$name-$version.jar"
    $jar = Join-Path $cache $filename
    if (!(Test-Path -LiteralPath $jar)) {
        $local = Get-ChildItem "$gradle\caches\modules-2\files-2.1\$key" -Filter $filename -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($local) { Copy-Item -LiteralPath $local.FullName -Destination $jar }
        else { Invoke-WebRequest -UseBasicParsing -Uri "https://repo.maven.apache.org/maven2/$($group.Replace('.','/'))/$name/$version/$filename" -OutFile $jar }
    }
    if ((Get-FileHash -LiteralPath $jar).Hash -ne $hash) { throw "Unexpected checksum for $filename" }
    $jar
}
$files = (Get-ChildItem -Path $source -Recurse -Filter '*.kt').FullName
& "$jdk\bin\java.exe" -Xmx1g -cp ($jars -join ';') org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -jvm-target 17 -classpath $jars[0] -d "$out\align.jar" @files
if ($LASTEXITCODE) { throw 'Fast matcher compilation failed.' }
Copy-Item -LiteralPath $jars[0] -Destination "$out\kotlin-stdlib.jar"
New-Item -ItemType Directory -Force "$cache\libri\core\sync" | Out-Null
Copy-Item "$source\libri\hearing.bin" "$cache\libri\core\sync"
& "$jdk\bin\jar.exe" uf "$out\align.jar" -C $cache libri/core/sync/hearing.bin
if ($LASTEXITCODE) { throw 'Fast model packaging failed.' }
Copy-Item "$source\libri\LICENSE" "$out\Libri-MIT.txt"
Copy-Item -Path "$source\Apache-2.0.txt","$source\NOTICE.txt" -Destination $out
if ($BundleJava -and !(Test-Path "$out\java\bin\java.exe")) {
    & "$jdk\bin\jlink.exe" --add-modules java.base --strip-debug --no-man-pages --no-header-files --output "$out\java"
    if ($LASTEXITCODE) { throw 'Fast Java runtime creation failed.' }
}
if ($BundleJava) {
    $metadata = "$out\java\TEMURIN-BUILD.txt"
    $versionFile = "$jdk\release"
    $jdkInfo = Get-Content -Raw -LiteralPath $versionFile
    if ($jdkInfo -match '(?m)^IMPLEMENTOR_VERSION="Temurin-21\.0\.13\.1\+2"\r?$') {
        # The jlink release file contains only the Java version and modules.
        # Check the actual runtime before advertising a specific source build.
        $runtimeVersion = & "$out\java\bin\java.exe" --version
        if ($LASTEXITCODE -or ($runtimeVersion -join ' ') -notmatch 'Temurin-21\.0\.13\.1\+2\b') {
            throw 'The cached Fast runtime differs from the JDK. Rebuild worker/build/fast/java.'
        }
        Copy-Item -LiteralPath $versionFile -Destination $metadata -Force
        $version = ([regex]::Match((Get-Content (Join-Path (Split-Path -Parent $worker) 'pubspec.yaml') -Raw), '(?m)^version:\s*(\d+\.\d+\.\d+)')).Groups[1].Value
        @"
DoBooks Fast includes a reduced Eclipse Temurin Java runtime.
Eclipse Adoptium, Windows x64, 21.0.13.1+2-LTS
OpenJDK sources for the bundled runtime
https://github.com/lewdoherz/DoBooks/releases/download/v$version/OpenJDK21U-jdk-sources_21.0.13.1_2.tar.gz
SHA-256 427e3eaec042f61c93258b5a42c86f3ddbad45a2ba95132dd4a3e3c07414bc8c
The upstream build metadata is in java/TEMURIN-BUILD.txt.
See java/legal/java.base for licence texts.
The DoBooks runtime is generated from that JDK using
jlink --add-modules java.base --strip-debug --no-man-pages --no-header-files --output java
"@ | Set-Content -LiteralPath "$out\TEMURIN-SOURCE.txt" -Encoding ascii
    } else {
        Write-Warning 'For redistribution, supply the corresponding source of your Java runtime.'
    }
}
if (!$Zig) {
    $Zig = @("$worker\build\compilers\ziglang\zig.exe", "$worker\build\zig-tools\ziglang\zig.exe", (Get-Command zig.exe -ErrorAction SilentlyContinue).Source) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}
if ($Zig) {
    & $Zig cc -shared -O3 '-msse4.1' -I "$jdk\include" -I "$jdk\include\win32" "$source\libri\bead_rows.c" -o "$cache\beads.dll"
    if ($LASTEXITCODE) { throw 'Fast native rows compilation failed.' }
    Copy-Item "$cache\beads.dll" $out
} else { Write-Host 'Using portable Kotlin matching. Install Zig for native acceleration.' }
Write-Host "Fast preparation built in $out"
