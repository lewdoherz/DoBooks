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
if (!$Zig) {
    $Zig = @("$worker\build\compilers\ziglang\zig.exe", "$worker\build\zig-tools\ziglang\zig.exe", (Get-Command zig.exe -ErrorAction SilentlyContinue).Source) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}
if ($Zig) {
    & $Zig cc -shared -O3 '-msse4.1' -I "$jdk\include" -I "$jdk\include\win32" "$source\libri\bead_rows.c" -o "$cache\beads.dll"
    if ($LASTEXITCODE) { throw 'Fast native rows compilation failed.' }
    Copy-Item "$cache\beads.dll" $out
} else { Write-Host 'Using portable Kotlin matching. Install Zig for native acceleration.' }
Write-Host "Fast preparation built in $out"
