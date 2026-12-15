# decompile.ps1 - Decompile APK, XAPK/APKS/APKM bundles, JAR or AAR using jadx, fernflower, or both
param(
    [Alias('o')]
    [string]$Output,
    [Alias('c')]
    [string]$Class,
    [switch]$Deobf,
    [switch]$NoRes,
    [string]$Engine = 'jadx',
    [int]$Timeout = -1,
    [int]$Threads = 0,
    [string]$Heap,
    [Parameter(Position=0)]
    [string]$InputFile,
    [Alias('h')]
    [switch]$Help
)

$ErrorActionPreference = 'Stop'

# Refresh PATH from user environment so we pick up tools installed in the same session
$userPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
if ($userPath) {
    foreach ($dir in $userPath -split ';') {
        if ($dir -and $env:PATH -notlike "*$dir*") {
            $env:PATH = "$dir;$env:PATH"
        }
    }
}

function Show-Usage {
    Write-Host @"
Usage: decompile.ps1 [OPTIONS] <file>

Decompile an Android APK, XAPK/APKS/APKM bundle, JAR, or AAR file.

Arguments:
  <file>            Path to the .apk, .xapk, .apks, .apkm, .jar, or .aar file

Options:
  -Output DIR       Output directory (default: <filename>-decompiled)
  -Class CLASS      Decompile only this class (requires -Engine asc)
  -Deobf            Enable deobfuscation of names
  -NoRes            Skip resource decoding (faster, code-only)
  -Engine ENGINE    Decompiler engine: jadx, fernflower, asc, or both (default: jadx)
  -Timeout SECS     Stop each decompiler run after SECS seconds (0 = no timeout).
                    Default: no timeout for jadx; 900 for Fernflower/Vineflower
                    (or FERNFLOWER_TIMEOUT_SECONDS).
  -Threads N        Number of decompiler threads (passed as -j N to jadx)
  -Heap SIZE        JVM max heap, e.g. 4g or 8g (-Xmx). Default: 4g for inputs over
                    30 MB and 6g over 100 MB, the decompiler's own default otherwise;
                    never changed when JADX_OPTS / JAVA_OPTS already set a heap size.
  -Help             Show this help message

Engines:
  jadx        Use jadx (default). Handles APK/JAR/AAR natively, decodes resources.
  fernflower  Use Fernflower/Vineflower. Better on complex Java, lambdas, generics.
              For APK files, requires dex2jar as intermediate step.
              For AAR files, extracts classes.jar directly (no dex2jar needed).
  asc         Single-class mode only: decompile one class with ASC (droidasc)
              without unpacking the APK. Requires -Class and an .apk input.
              Writes <output>\sources\<package path>\<Class>.java. It does not
              produce a full source tree: use jadx for that, and asc-query.ps1
              for on-demand queries (manifest, class list, cross-references).
  both        Run both decompilers side by side for comparison.
              jadx output  -> <output>/jadx/
              fernflower   -> <output>/fernflower/

Environment:
  FERNFLOWER_JAR_PATH         Path to fernflower.jar or vineflower.jar
  FERNFLOWER_TIMEOUT_SECONDS  Fernflower/Vineflower timeout when -Timeout is not
                              given (default: 900; 0 = no timeout)
  JADX_OPTS, JAVA_OPTS        Passed on to jadx unchanged (-Heap is appended to JADX_OPTS)

Examples:
  .\decompile.ps1 app-release.apk
  .\decompile.ps1 -Engine asc -Class com.example.MainActivity app-release.apk
  .\decompile.ps1 app-bundle.xapk
  .\decompile.ps1 app-bundle.apks
  .\decompile.ps1 app-bundle.apkm
  .\decompile.ps1 -Engine both -Deobf app-release.apk
  .\decompile.ps1 -Engine fernflower library.jar
"@
    exit 0
}

if ($Help) { Show-Usage }

# --- Validate input ---
if (-not $InputFile) {
    Write-Host "Error: No input file specified." -ForegroundColor Red
    Show-Usage
}

if (-not (Test-Path $InputFile)) {
    Write-Host "Error: File not found: $InputFile" -ForegroundColor Red
    exit 1
}

$extLower = [IO.Path]::GetExtension($InputFile).TrimStart('.').ToLower()
if ($extLower -notin @('apk', 'xapk', 'apks', 'apkm', 'jar', 'aar')) {
    Write-Host "Error: Unsupported file type '.$extLower'. Expected .apk, .xapk, .apks, .apkm, .jar, or .aar" -ForegroundColor Red
    exit 1
}

if ($Timeout -lt -1) {
    Write-Host "Error: -Timeout expects a whole number of seconds (0 = no timeout), got '$Timeout'." -ForegroundColor Red
    exit 1
}
if ($Threads -lt 0) {
    Write-Host "Error: -Threads expects a positive whole number, got '$Threads'." -ForegroundColor Red
    exit 1
}
if ($Heap -and $Heap -notmatch '^[1-9][0-9]*[kKmMgG]$') {
    Write-Host "Error: -Heap expects a JVM size such as 4g or 2048m, got '$Heap'." -ForegroundColor Red
    exit 1
}

if ($Engine -notin @('jadx', 'fernflower', 'asc', 'both')) {
    Write-Host "Error: Unknown engine '$Engine'. Use jadx, fernflower, asc, or both." -ForegroundColor Red
    exit 1
}

# --- Normalize and validate a class name for ASC single-class mode ---
# Accepts dotted (com.example.Foo), slashed (com/example/Foo) or descriptor
# (Lcom/example/Foo;) form and returns the slash form (com/example/Foo), or
# $null when the name is not acceptable.
# The name becomes a file path under sources\ and an argument to droidasc, and
# it may be copied from APK-controlled data (class lists), so it is checked
# against a whitelist: no empty or ".." segments, no absolute paths.
function ConvertTo-AscClassPath {
    param([string]$Name)
    if (-not $Name) { return $null }
    # Strip the descriptor wrapper only when the name really is a descriptor:
    # "Login" must stay "Login", "LLib/Foo;" must become "Lib/Foo".
    if ($Name.Length -ge 2 -and $Name.StartsWith('L') -and $Name.EndsWith(';')) {
        $Name = $Name.Substring(1, $Name.Length - 2)
    }
    $Name = $Name.Replace('.', '/')
    if ($Name -cnotmatch '\A[A-Za-z0-9_$-]+(/[A-Za-z0-9_$-]+)*\z') { return $null }
    # Windows device names cannot be used as file or directory names.
    foreach ($seg in $Name.Split('/')) {
        if ($seg -match '\A(con|prn|aux|nul|com[1-9]|lpt[1-9])\z') { return $null }
    }
    return $Name
}

if ($Engine -eq 'asc') {
    if (-not $Class) {
        Write-Host "Error: -Engine asc only supports single-class mode: add -Class <ClassName>." -ForegroundColor Red
        Write-Host "       For a full decompile use -Engine jadx (the default)." -ForegroundColor Red
        Write-Host "       For on-demand queries (manifest, class list, cross-references) use asc-query.ps1." -ForegroundColor Red
        exit 1
    }
    if ($extLower -ne 'apk') {
        Write-Host "Error: -Engine asc works on .apk files only (got .$extLower)." -ForegroundColor Red
        exit 1
    }
    if (-not (ConvertTo-AscClassPath $Class)) {
        Write-Host "Error: Invalid class name '$Class'." -ForegroundColor Red
        Write-Host "       Use com.example.Foo, com/example/Foo or Lcom/example/Foo; (letters, digits, _ `$ - only)." -ForegroundColor Red
        exit 1
    }
    if ($Deobf) {
        Write-Host "Warning: -Deobf has no effect with -Engine asc." -ForegroundColor Yellow
    }
    if ($NoRes) {
        Write-Host "Warning: -NoRes has no effect with -Engine asc (resources are never decoded)." -ForegroundColor Yellow
    }
} elseif ($Class) {
    Write-Host "Error: -Class is only supported with -Engine asc (engine is '$Engine')." -ForegroundColor Red
    exit 1
}

$baseName = [IO.Path]::GetFileNameWithoutExtension($InputFile)
$inputFileAbs = (Resolve-Path $InputFile).Path

if (-not $Output) {
    $Output = "$baseName-decompiled"
}

# --- JVM heap ---
# -Heap always wins. Without it the heap is raised only for large inputs, and
# never when the user already chose one through the environment. Small inputs
# keep the decompiler's own default, which can be higher than a fixed value.
$heapSize = $Heap
$heapExplicit = [bool]$Heap
if (-not $heapExplicit) {
    $envOpts = "$env:JADX_OPTS $env:JAVA_OPTS $env:JAVA_TOOL_OPTIONS $env:JDK_JAVA_OPTIONS"
    if ($envOpts -match '-Xmx|MaxRAMPercentage') {
        Write-Host "JVM heap: taken from the environment (no auto-sizing)"
    } else {
        $fileSizeMb = [int][Math]::Floor((Get-Item -LiteralPath $inputFileAbs).Length / 1MB)
        if ($fileSizeMb -gt 100) { $heapSize = '6g' }
        elseif ($fileSizeMb -gt 30) { $heapSize = '4g' }
        if ($heapSize) {
            Write-Host "Auto-sized JVM heap: -Xmx$heapSize (input: ${fileSizeMb}MB, override with -Heap)"
        }
    }
}

# --- Timeouts ---
# jadx runs without a timeout unless -Timeout is given. Fernflower/Vineflower
# keeps its own default (FERNFLOWER_TIMEOUT_SECONDS, 900s).
$jadxTimeout = if ($Timeout -gt 0) { $Timeout } else { 0 }
if ($Timeout -ge 0) {
    $ffTimeout = $Timeout
} else {
    $ffTimeout = 900
    if ($null -ne $env:FERNFLOWER_TIMEOUT_SECONDS) {
        if ($env:FERNFLOWER_TIMEOUT_SECONDS -match '^[0-9]+$') { $ffTimeout = [int]$env:FERNFLOWER_TIMEOUT_SECONDS }
        else { $ffTimeout = 0 }
    }
}

# Quote one argument for a Windows command line.
function ConvertTo-NativeArg {
    param([string]$Value)
    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

# Run a native tool and return its exit code; tool output goes to the host.
# With $Seconds > 0 the tool and its child processes are stopped at the
# deadline and the result is 124 (the exit code of the Unix `timeout` command).
function Invoke-Tool {
    param([string]$Name, [string[]]$ToolArgs, [int]$Seconds = 0)

    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($Seconds -le 0 -or -not $cmd) {
        if ($Seconds -gt 0) {
            Write-Host "Warning: timeout ignored: '$Name' is not an executable file." -ForegroundColor Yellow
        }
        & $Name @ToolArgs | Out-Host
        return $LASTEXITCODE
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cmd.Source
    $psi.Arguments = (($ToolArgs | ForEach-Object { ConvertTo-NativeArg $_ }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = (Get-Location).ProviderPath
    $proc = [System.Diagnostics.Process]::Start($psi)
    $waitMs = [int][Math]::Min([long]$Seconds * 1000, [int]::MaxValue)
    if (-not $proc.WaitForExit($waitMs)) {
        # jadx.bat starts java through cmd.exe: stop the whole process tree.
        & taskkill.exe /PID $proc.Id /T /F 2>&1 | Out-Null
        $proc.WaitForExit(10000) | Out-Null
        return 124
    }
    $proc.WaitForExit()
    return $proc.ExitCode
}

# --- ZIP helpers ---
# Expand-Archive only accepts the .zip extension in Windows PowerShell 5.1, so
# bundles, AARs and result JARs are read with System.IO.Compression instead.
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Extract a ZIP archive (any extension) into $Dest, overwriting existing files.
# Entry names come from untrusted archives: an entry whose path would land
# outside $Dest is skipped. Throws when the file is not a readable ZIP.
function Expand-Zip {
    param([string]$Path, [string]$Dest)
    New-Item -ItemType Directory -Path $Dest -Force | Out-Null
    $destFull = [IO.Path]::GetFullPath($Dest).TrimEnd('\') + '\'
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        foreach ($entry in $zip.Entries) {
            $target = $null
            try {
                $target = [IO.Path]::GetFullPath([IO.Path]::Combine($destFull, $entry.FullName.Replace('/', '\')))
            } catch {}
            if (-not $target -or -not $target.StartsWith($destFull, [StringComparison]::OrdinalIgnoreCase)) {
                Write-Host "Warning: skipping archive entry outside the output directory: $($entry.FullName)" -ForegroundColor Yellow
                continue
            }
            if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) {
                New-Item -ItemType Directory -Path $target -Force | Out-Null
                continue
            }
            $parent = [IO.Path]::GetDirectoryName($target)
            if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        }
    } finally {
        $zip.Dispose()
    }
}

# Extract one entry of a ZIP archive to $Dest. Returns $false when the archive
# cannot be read or has no such entry.
function Export-ZipEntry {
    param([string]$Path, [string]$EntryName, [string]$Dest)
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    } catch {
        return $false
    }
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -ceq $EntryName } | Select-Object -First 1
        if (-not $entry) { return $false }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $Dest, $true)
        return $true
    } catch {
        return $false
    } finally {
        $zip.Dispose()
    }
}

# $true when the APK contains DEX code (classes.dex, classes2.dex, ...).
function Test-ApkHasDex {
    param([string]$Path)
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    } catch {
        return $false
    }
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -cmatch '\Aclasses[0-9]*\.dex\z') { return $true }
        }
        return $false
    } finally {
        $zip.Dispose()
    }
}

# Number of decompiled source files under $Dir: .java, plus .kt with -Kotlin
# (Vineflower can emit Kotlin sources).
function Get-SourceFileCount {
    param([string]$Dir, [switch]$Kotlin)
    if (-not (Test-Path -LiteralPath $Dir)) { return 0 }
    $files = @(Get-ChildItem -LiteralPath $Dir -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -eq '.java' -or ($Kotlin -and $_.Extension -eq '.kt') })
    return $files.Count
}

# --- APK bundle handling ---
# XAPK/APKS/APKM are ZIPs containing APKs and optional metadata or OBB files.
# We extract it, find all APKs inside, and decompile each one.
$xapkExtractedDir = $null
$xapkApkFiles = @()
$isApkBundle = $extLower -in @('xapk', 'apks', 'apkm')
$bundleFormat = $extLower.ToUpper()

if ($isApkBundle) {
    $xapkExtractedDir = Join-Path $env:TEMP "xapk-extract-$(Get-Random)"
    Write-Host "=== Extracting $bundleFormat archive ==="
    try {
        Expand-Zip -Path $inputFileAbs -Dest $xapkExtractedDir
    } catch {
        Write-Host "Error: Could not extract $bundleFormat archive: $($_.Exception.Message)" -ForegroundColor Red
        Remove-Item -LiteralPath $xapkExtractedDir -Recurse -Force -ErrorAction SilentlyContinue
        exit 1
    }

    # Show manifest.json if present
    $manifestPath = Join-Path $xapkExtractedDir 'manifest.json'
    if (Test-Path $manifestPath) {
        Write-Host "$bundleFormat manifest found:"
        # Untrusted text: strip control characters (terminal escape sequences).
        Get-Content -LiteralPath $manifestPath | ForEach-Object { Write-Host ($_ -replace '[\x00-\x08\x0B-\x1F\x7F]', '') }
        Write-Host ""
    }

    # Find all APK files inside
    $xapkApkFiles = @(Get-ChildItem -Path $xapkExtractedDir -Recurse -Filter '*.apk' -File | Sort-Object Name)

    if ($xapkApkFiles.Count -eq 0) {
        Write-Host "Error: No APK files found inside $bundleFormat archive." -ForegroundColor Red
        Remove-Item $xapkExtractedDir -Recurse -Force
        exit 1
    }

    Write-Host "Found $($xapkApkFiles.Count) APK(s) inside ${bundleFormat}:"
    foreach ($f in $xapkApkFiles) {
        Write-Host "  - $($f.Name)"
    }
    Write-Host ""
}

# --- Locate fernflower JAR ---
function Find-FernflowerJar {
    if ($env:FERNFLOWER_JAR_PATH -and (Test-Path $env:FERNFLOWER_JAR_PATH -ErrorAction SilentlyContinue)) {
        return $env:FERNFLOWER_JAR_PATH
    }
    $candidates = @(
        "$env:USERPROFILE\.local\share\vineflower\vineflower.jar",
        "$env:USERPROFILE\fernflower\build\libs\fernflower.jar",
        "$env:USERPROFILE\vineflower\build\libs\vineflower.jar",
        "$env:USERPROFILE\fernflower\fernflower.jar",
        "$env:USERPROFILE\vineflower\vineflower.jar"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c -ErrorAction SilentlyContinue) { return $c }
    }
    return $null
}

# --- Locate dex2jar ---
function Find-Dex2Jar {
    $cmd = Get-Command d2j-dex2jar -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $cmd = Get-Command d2j-dex2jar.bat -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

# --- jadx decompilation ---
# Returns 0 (ok), 2 (jadx failed but wrote usable sources) or 1 (failure).
# Tool output goes to the host so the status is the only pipeline output.
function Invoke-Jadx {
    param([string]$OutDir, [string]$FileAbs, [string]$FileExt)

    if (-not (Get-Command jadx -ErrorAction SilentlyContinue)) {
        Write-Host "Error: jadx is not installed or not in PATH." -ForegroundColor Red
        return 1
    }

    $jadxArgs = @('-d', $OutDir)
    if ($Deobf) { $jadxArgs += '--deobf' }
    if ($NoRes) { $jadxArgs += '--no-res' }
    $jadxArgs += '--show-bad-code'
    if ($Threads -gt 0) { $jadxArgs += @('-j', "$Threads") }
    $jadxArgs += $FileAbs

    # -Heap is appended to JADX_OPTS (jadx.bat puts it after its own defaults and
    # after JAVA_OPTS, so it wins). An auto-sized heap is skipped when the launcher
    # sizes the heap from the machine's RAM, which is usually higher.
    $prevJadxOpts = $env:JADX_OPTS
    if ($heapSize) {
        $launcher = (Get-Command jadx -ErrorAction SilentlyContinue | Select-Object -First 1).Source
        $ramSized = $launcher -and (Test-Path -LiteralPath $launcher -PathType Leaf) -and
            [bool](Select-String -LiteralPath $launcher -Pattern 'MaxRAMPercentage' -Quiet -ErrorAction SilentlyContinue)
        if ($heapExplicit -or -not $ramSized) {
            $env:JADX_OPTS = ("$prevJadxOpts -Xmx$heapSize").Trim()
        }
    }

    Write-Host "Running: jadx $($jadxArgs -join ' ')"
    if ($jadxTimeout -gt 0) { Write-Host "jadx timeout: ${jadxTimeout}s" }
    try {
        $jadxStatus = Invoke-Tool -Name 'jadx' -ToolArgs $jadxArgs -Seconds $jadxTimeout
    } finally {
        $env:JADX_OPTS = $prevJadxOpts
    }
    if ($jadxStatus -eq 124 -and $jadxTimeout -gt 0) {
        Write-Host "WARNING: jadx timed out after ${jadxTimeout}s. Partial output may be available." -ForegroundColor Yellow
    }

    $sourcesDir = Join-Path $OutDir 'sources'
    $count = Get-SourceFileCount $sourcesDir
    Write-Host "jadx output: $sourcesDir\"
    if (Test-Path $sourcesDir) {
        Write-Host "Java files decompiled by jadx: $count"
    }

    if ($jadxStatus -eq 0) { return 0 }
    if ($count -gt 0) {
        Write-Host "Warning: jadx exited with status $jadxStatus after writing $count Java files; treating this as partial success." -ForegroundColor Yellow
        return 2
    }
    Write-Host "Error: jadx failed with status $jadxStatus and produced no Java output." -ForegroundColor Red
    return 1
}

# --- Fernflower decompilation ---
# Returns 0 (ok), 2 (decompiler failed but wrote usable sources) or 1 (failure).
function Invoke-Fernflower {
    param([string]$OutDir, [string]$FileAbs, [string]$FileExt)

    $ffJar = Find-FernflowerJar
    if (-not $ffJar) {
        Write-Host "Error: Fernflower/Vineflower JAR not found." -ForegroundColor Red
        Write-Host "Set FERNFLOWER_JAR_PATH or see references/setup-guide.md"
        return 1
    }

    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

    $intermediateDir = Join-Path $OutDir 'intermediate'
    $jarToDecompile = $FileAbs
    $convertedJar = $null
    $extractedJar = $null

    # An AAR contains JVM bytecode in classes.jar; only APKs need DEX conversion.
    if ($FileExt -eq 'aar') {
        New-Item -ItemType Directory -Path $intermediateDir -Force | Out-Null
        $extractedJar = Join-Path $intermediateDir 'classes.jar'
        if (-not (Export-ZipEntry -Path $FileAbs -EntryName 'classes.jar' -Dest $extractedJar)) {
            Remove-Item -LiteralPath $extractedJar -Force -ErrorAction SilentlyContinue
            if (-not (Get-ChildItem -LiteralPath $intermediateDir -Force)) { Remove-Item -LiteralPath $intermediateDir -Force }
            Write-Host "Error: Could not extract classes.jar from AAR $FileAbs; this engine requires its primary classes.jar." -ForegroundColor Red
            return 1
        }
        $jarToDecompile = $extractedJar
    } elseif ($FileExt -eq 'apk') {
        $d2j = Find-Dex2Jar
        if (-not $d2j) {
            Write-Host "Error: dex2jar is required to use Fernflower on .$FileExt files." -ForegroundColor Red
            Write-Host "Install dex2jar - see references/setup-guide.md"
            return 1
        }

        Write-Host "Converting $FileExt to JAR with dex2jar..."
        New-Item -ItemType Directory -Path $intermediateDir -Force | Out-Null
        $convertedJar = Join-Path $intermediateDir "$baseName-dex2jar.jar"
        & $d2j -f -o $convertedJar $FileAbs | Out-Host
        $d2jStatus = $LASTEXITCODE
        if (-not (Test-Path -LiteralPath $convertedJar)) {
            Write-Host "Error: dex2jar conversion failed with status $d2jStatus." -ForegroundColor Red
            return 1
        }
        if ($d2jStatus -ne 0) {
            Write-Host "Warning: dex2jar exited with status $d2jStatus but produced $convertedJar; continuing." -ForegroundColor Yellow
        }
        $jarToDecompile = $convertedJar
    }

    # Build fernflower args
    $ffArgs = @('-dgs=1', '-mpm=60')
    if ($Deobf) { $ffArgs += '-ren=1' }
    $ffArgs += $jarToDecompile
    $ffArgs += $OutDir

    $javaArgs = @()
    if ($heapSize) { $javaArgs += "-Xmx$heapSize" }
    $javaArgs += @('-jar', $ffJar)
    $javaArgs += $ffArgs

    Write-Host "Running: java $($javaArgs -join ' ')"
    if ($ffTimeout -gt 0) {
        Write-Host "Fernflower timeout: ${ffTimeout}s (override with -Timeout or FERNFLOWER_TIMEOUT_SECONDS)"
    }
    $ffStatus = Invoke-Tool -Name 'java' -ToolArgs $javaArgs -Seconds $ffTimeout
    if ($ffStatus -eq 124 -and $ffTimeout -gt 0) {
        Write-Host "WARNING: Fernflower timed out after ${ffTimeout}s. Partial output may be available." -ForegroundColor Yellow
    }

    $sourcesDir = Join-Path $OutDir 'sources'
    New-Item -ItemType Directory -Path $sourcesDir -Force | Out-Null

    # Fernflower/Vineflower can output a JAR containing Java or Kotlin sources.
    $resultJar = Join-Path $OutDir ([IO.Path]::GetFileName($jarToDecompile))
    if (Test-Path -LiteralPath $resultJar -PathType Leaf) {
        try {
            Expand-Zip -Path $resultJar -Dest $sourcesDir
            Remove-Item -LiteralPath $resultJar -Force
        } catch {
            Write-Host "Warning: could not extract the decompiler result archive $resultJar" -ForegroundColor Yellow
        }
    }

    $count = Get-SourceFileCount $sourcesDir -Kotlin

    # Vineflower may write sources directly into the destination folder tree instead of a result jar.
    if ($count -eq 0) {
        $direct = @(Get-ChildItem -LiteralPath $OutDir -Force | Where-Object { $_.Name -notin @('sources', 'intermediate') })
        $directCount = 0
        foreach ($entry in $direct) {
            if ($entry.PSIsContainer) {
                $directCount += Get-SourceFileCount $entry.FullName -Kotlin
            } elseif ($entry.Extension -in @('.java', '.kt')) {
                $directCount++
            }
        }
        if ($directCount -gt 0) {
            foreach ($entry in $direct) {
                Move-Item -LiteralPath $entry.FullName -Destination $sourcesDir -Force
            }
            $count = Get-SourceFileCount $sourcesDir -Kotlin
        }
    }

    # Clean up intermediate bytecode once usable sources are available.
    if ($count -gt 0) {
        Write-Host "Fernflower output: $sourcesDir\"
        Write-Host "Java/Kotlin files decompiled by Fernflower: $count"
        foreach ($tmpJar in @($convertedJar, $extractedJar)) {
            if ($tmpJar -and (Test-Path -LiteralPath $tmpJar)) { Remove-Item -LiteralPath $tmpJar -Force }
        }
        if ((Test-Path -LiteralPath $intermediateDir) -and -not (Get-ChildItem -LiteralPath $intermediateDir -Force)) {
            Remove-Item -LiteralPath $intermediateDir -Force
        }
        if ($ffStatus -ne 0) {
            Write-Host "Warning: Fernflower/Vineflower exited with status $ffStatus after writing $count Java/Kotlin files; treating this as partial success." -ForegroundColor Yellow
            return 2
        }
        return 0
    }

    if ($extractedJar -and (Test-Path -LiteralPath $extractedJar)) {
        Write-Host "Extracted AAR classes.jar kept at $extractedJar for diagnosis." -ForegroundColor Yellow
    }
    if ($convertedJar -and (Test-Path -LiteralPath $convertedJar)) {
        Write-Host "Error: Fernflower/Vineflower produced no Java/Kotlin output. Intermediate dex2jar artifact kept at $convertedJar" -ForegroundColor Red
    } else {
        Write-Host "Error: Fernflower/Vineflower produced no Java/Kotlin output." -ForegroundColor Red
    }
    if ($ffStatus -ne 0) {
        Write-Host "Error: Fernflower/Vineflower exited with status $ffStatus." -ForegroundColor Red
    }
    return 1
}

# --- Locate ASC ---
# Only the installed droidasc console script is accepted. "python -m droidasc"
# is deliberately not probed: with -m Python puts the current directory first
# on sys.path, so a droidasc\ folder planted in the working directory (often
# untrusted material in a reverse-engineering session) would be executed.
function Find-Asc {
    $cmd = Get-Command droidasc -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Path }
    return $null
}

# --- ASC single-class decompilation ---
# Returns $true on success. Everything else is written to the host, so the
# return value is the only pipeline output.
function Invoke-Asc {
    param([string]$OutDir, [string]$FileAbs)

    $ascBin = Find-Asc
    if (-not $ascBin) {
        Write-Host "Error: ASC (droidasc) is not installed or not in PATH." -ForegroundColor Red
        Write-Host "Run: install-dep.ps1 asc" -ForegroundColor Yellow
        return $false
    }

    $classPath = ConvertTo-AscClassPath $Class
    if (-not $classPath) {
        Write-Host "Error: Invalid class name '$Class'." -ForegroundColor Red
        return $false
    }

    $srcDir = Join-Path $OutDir 'sources'
    New-Item -ItemType Directory -Path $srcDir -Force | Out-Null
    $srcFull = (Resolve-Path -LiteralPath $srcDir).Path.TrimEnd('\')
    $outFile = [IO.Path]::GetFullPath((Join-Path $srcFull ($classPath.Replace('/', '\') + '.java')))

    # The whitelist already rules out traversal; this also covers a pre-existing
    # output tree with links pointing outside sources\.
    $inside = $outFile.StartsWith($srcFull + '\', [StringComparison]::OrdinalIgnoreCase)
    if ($inside) {
        $parent = Split-Path -Parent $outFile
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
        $dir = Get-Item -LiteralPath $parent -Force
        while ($dir -and $dir.FullName.Length -gt $srcFull.Length) {
            if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { $inside = $false; break }
            $dir = $dir.Parent
        }
        if ($inside -and (Test-Path -LiteralPath $outFile)) {
            if ((Get-Item -LiteralPath $outFile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { $inside = $false }
        }
    }
    if (-not $inside) {
        Write-Host "Error: Refusing to write outside ${srcDir}: $outFile" -ForegroundColor Red
        return $false
    }

    Write-Host "Running: droidasc getclass L$classPath; on $FileAbs"
    # The class is always passed in descriptor form, so it can never be read as
    # an option. droidasc also prints the source to stdout: keep only the file.
    & $ascBin getclass -o $outFile '--' $FileAbs "L$classPath;" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Error: ASC failed to decompile class '$Class'." -ForegroundColor Red
        return $false
    }
    if (-not (Test-Path -LiteralPath $outFile) -or (Get-Item -LiteralPath $outFile).Length -eq 0) {
        Write-Host "Error: ASC produced no output for class '$Class'." -ForegroundColor Red
        return $false
    }

    Write-Host "Class decompiled to: $outFile"
    Write-Host "Note: this is a single class, not a full source tree."
    return $true
}

# --- Summary helper ---
function Show-Structure {
    param([string]$SrcDir, [string]$Label)
    if (Test-Path $SrcDir) {
        $srcFull = (Resolve-Path -LiteralPath $SrcDir).Path.TrimEnd('\')
        Write-Host ""
        Write-Host "Top-level packages ($Label):"
        Get-ChildItem -Path $srcFull -Directory -Recurse -Depth 2 |
            Select-Object -First 20 |
            ForEach-Object { $_.FullName.Substring($srcFull.Length + 1) } |
            Sort-Object |
            ForEach-Object { Write-Host $_ }
    }
}

# --- Decompile a single file ---
# Returns $true on success (including partial success), $false on failure.
function Invoke-DecompileSingle {
    param([string]$FileAbs, [string]$OutDir, [string]$Label)

    $fileExt = [IO.Path]::GetExtension($FileAbs).TrimStart('.').ToLower()

    if ($Label) {
        Write-Host "=== Decompiling $Label (engine: $Engine) ==="
    }

    switch ($Engine) {
        'jadx' {
            $jadxStatus = Invoke-Jadx -OutDir $OutDir -FileAbs $FileAbs -FileExt $fileExt
            Show-Structure (Join-Path $OutDir 'sources') 'jadx'
            if ($jadxStatus -eq 1) { return $false }
            if ($jadxStatus -eq 2) {
                Write-Host "jadx completed with warnings but produced usable output."
            }
        }
        'fernflower' {
            $ffStatus = Invoke-Fernflower -OutDir $OutDir -FileAbs $FileAbs -FileExt $fileExt
            Show-Structure (Join-Path $OutDir 'sources') 'fernflower'
            if ($ffStatus -eq 1) { return $false }
            if ($ffStatus -eq 2) {
                Write-Host "Fernflower completed with warnings but produced usable output."
            }
        }
        'asc' {
            if (-not (Invoke-Asc -OutDir $OutDir -FileAbs $FileAbs)) {
                return $false
            }
        }
        'both' {
            Write-Host "--- Pass 1: jadx ---"
            $jadxStatus = Invoke-Jadx -OutDir (Join-Path $OutDir 'jadx') -FileAbs $FileAbs -FileExt $fileExt
            if ($jadxStatus -eq 1) { return $false }
            if ($jadxStatus -eq 2) {
                Write-Host "Continuing to Fernflower because jadx produced usable output despite warnings."
            }
            Write-Host ""
            Write-Host "--- Pass 2: Fernflower ---"
            $ffStatus = Invoke-Fernflower -OutDir (Join-Path $OutDir 'fernflower') -FileAbs $FileAbs -FileExt $fileExt
            if ($ffStatus -eq 1) { return $false }
            if ($ffStatus -eq 2) {
                Write-Host "Continuing with Fernflower output because it produced usable sources despite warnings."
            }

            Show-Structure (Join-Path $OutDir 'jadx\sources') 'jadx'
            Show-Structure (Join-Path $OutDir 'fernflower\sources') 'fernflower'

            Write-Host ""
            Write-Host "=== Comparison ==="
            $jadxSources = Join-Path $OutDir 'jadx\sources'
            $ffSources   = Join-Path $OutDir 'fernflower\sources'
            $jadxCount = Get-SourceFileCount $jadxSources
            $ffCount = Get-SourceFileCount $ffSources -Kotlin
            Write-Host "jadx:        $jadxCount Java files"
            Write-Host "Fernflower:  $ffCount Java/Kotlin files"

            if (Test-Path $jadxSources) {
                $jadxErrors = @(Get-ChildItem -Path $jadxSources -Recurse -Filter '*.java' -File |
                    Select-String -Pattern 'JADX WARNING|JADX WARN|JADX ERROR|Code decompiled incorrectly' -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty Path -Unique).Count
                Write-Host "jadx files with warnings/errors: $jadxErrors"
            }
            Write-Host ""
            Write-Host "Tip: compare specific classes between jadx/ and fernflower/ to pick the better output."
        }
    }
    return $true
}

# --- Run ---
Write-Host "=== Decompiling $InputFile (engine: $Engine) ==="
Write-Host "Output directory: $Output"
Write-Host ""

if ($isApkBundle) {
    # Decompile each APK found inside the bundle.
    New-Item -ItemType Directory -Path $Output -Force | Out-Null

    # Copy XAPK manifest for reference
    $manifestSrc = Join-Path $xapkExtractedDir 'manifest.json'
    if (Test-Path $manifestSrc) {
        Copy-Item $manifestSrc (Join-Path $Output 'xapk-manifest.json')
    }

    # List OBB files
    $obbFiles = Get-ChildItem -Path $xapkExtractedDir -Recurse -Filter '*.obb' -ErrorAction SilentlyContinue
    if ($obbFiles) {
        Write-Host "OBB files found (not decompiled, data-only):"
        foreach ($obb in $obbFiles) {
            $size = '{0:N1} MB' -f ($obb.Length / 1MB)
            Write-Host "  - $($obb.Name) ($size)"
        }
        Write-Host ""
    }

    $skippedSplits = @()
    $failedApks = @()
    foreach ($apkFile in $xapkApkFiles) {
        $apkName = [IO.Path]::GetFileNameWithoutExtension($apkFile.Name)
        # Config splits (ABI / density / language) carry no DEX; jadx fails on
        # them with "No classes for decompile!", which would abort the run.
        if (-not (Test-ApkHasDex $apkFile.FullName)) {
            $skippedSplits += $apkFile.Name
            continue
        }
        Write-Host ""
        Write-Host "======================================================"
        if (-not (Invoke-DecompileSingle -FileAbs $apkFile.FullName -OutDir (Join-Path $Output $apkName) -Label "$($apkFile.Name)")) {
            Write-Host "WARNING: Failed to decompile $($apkFile.Name), continuing with remaining APKs..." -ForegroundColor Yellow
            $failedApks += $apkFile.Name
        }
    }

    if ($skippedSplits.Count -gt 0) {
        Write-Host ""
        Write-Host "Skipped split APKs without DEX code (resource/ABI only - native .so files, if any, live here):"
        foreach ($s in $skippedSplits) { Write-Host "  - $s" }
    }

    # Cleanup extracted bundle
    Remove-Item $xapkExtractedDir -Recurse -Force

    Write-Host ""
    if ($failedApks.Count -gt 0) {
        Write-Host "=== $bundleFormat decompilation finished with errors ==="
    } else {
        Write-Host "=== $bundleFormat decompilation complete ==="
    }
    Write-Host "Subdirectories in ${Output}\"
    Get-ChildItem -Path $Output -Directory | ForEach-Object { Write-Host $_.Name }

    # One failed APK does not stop the others, but the run is not a success.
    if ($failedApks.Count -gt 0) {
        Write-Host "Error: $($failedApks.Count) APK(s) of the bundle could not be decompiled:" -ForegroundColor Red
        foreach ($f in $failedApks) { Write-Host "  - $f" -ForegroundColor Red }
        exit 1
    }
} else {
    if (-not (Invoke-DecompileSingle -FileAbs $inputFileAbs -OutDir $Output -Label '')) {
        exit 1
    }

    # --- Split/bundled APK detection ---
    # Some APKs are bundles: the outer APK contains
    # base.apk + split_config.*.apk inside the resources directory. jadx will
    # decompile the thin outer wrapper and produce very few Java files.
    # Detect this and automatically decompile the inner base.apk.
    $sourcesDir = Join-Path $Output 'sources'
    $resourcesDir = Join-Path $Output 'resources'
    if ((Test-Path $sourcesDir) -and (Test-Path $resourcesDir)) {
        $javaCount = (Get-ChildItem -Path $sourcesDir -Recurse -Filter '*.java' -File -ErrorAction SilentlyContinue).Count
        $innerApks = Get-ChildItem -Path $resourcesDir -Filter '*.apk' -File -ErrorAction SilentlyContinue
        $baseApk = $innerApks | Where-Object { $_.Name -eq 'base.apk' }

        if ($javaCount -le 10 -and $baseApk) {
            Write-Host ""
            Write-Host "=== Split/bundled APK detected ==="
            Write-Host "Outer APK produced only $javaCount Java file(s) but contains $($innerApks.Count) inner APK(s):"
            foreach ($inner in $innerApks) {
                Write-Host "  - $($inner.Name)"
            }
            Write-Host ""
            Write-Host "Decompiling base.apk (contains the actual app code)..."
            $baseOutput = Join-Path $Output 'base'
            if (-not (Invoke-DecompileSingle -FileAbs $baseApk.FullName -OutDir $baseOutput -Label 'base.apk')) {
                exit 1
            }

            # Decompile any split APKs that aren't just config splits
            $splitApks = $innerApks | Where-Object { $_.Name -ne 'base.apk' -and $_.Name -notmatch 'split_config\.' }
            foreach ($split in $splitApks) {
                $splitName = [IO.Path]::GetFileNameWithoutExtension($split.Name)
                Write-Host ""
                Write-Host "Decompiling $($split.Name)..."
                if (-not (Invoke-DecompileSingle -FileAbs $split.FullName -OutDir (Join-Path $Output $splitName) -Label $split.Name)) {
                    exit 1
                }
            }

            if ($innerApks | Where-Object { $_.Name -match 'split_config\.' }) {
                Write-Host ""
                Write-Host "Skipped config splits (resource/ABI only):"
                $innerApks | Where-Object { $_.Name -match 'split_config\.' } | ForEach-Object { Write-Host "  - $($_.Name)" }
            }

            Write-Host ""
            Write-Host "NOTE: The main decompiled source is in: $(Join-Path $Output 'base\sources')"
        }
    }

    Write-Host ""
    Write-Host "=== Decompilation complete ==="
}
