# decompile.ps1 — Decompile APK/XAPK/JAR/AAR using jadx, fernflower, or both
param(
    [Alias('o')]
    [string]$Output,
    [Alias('c')]
    [string]$Class,
    [switch]$Deobf,
    [switch]$NoRes,
    [string]$Engine = 'jadx',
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

Decompile an Android APK, XAPK, JAR, or AAR file.

Arguments:
  <file>            Path to the .apk, .xapk, .jar, or .aar file

Options:
  -Output DIR       Output directory (default: <filename>-decompiled)
  -Class CLASS      Decompile only this class (requires -Engine asc)
  -Deobf            Enable deobfuscation of names
  -NoRes            Skip resource decoding (faster, code-only)
  -Engine ENGINE    Decompiler engine: jadx, fernflower, asc, or both (default: jadx)
  -Help             Show this help message

Engines:
  jadx        Use jadx (default). Handles APK/JAR/AAR natively, decodes resources.
  fernflower  Use Fernflower/Vineflower. Better on complex Java, lambdas, generics.
              For APK files, requires dex2jar as intermediate step.
  asc         Single-class mode only: decompile one class with ASC (droidasc)
              without unpacking the APK. Requires -Class and an .apk input.
              Writes <output>\sources\<package path>\<Class>.java. It does not
              produce a full source tree: use jadx for that, and asc-query.ps1
              for on-demand queries (manifest, class list, cross-references).
  both        Run both decompilers side by side for comparison.
              jadx output  -> <output>/jadx/
              fernflower   -> <output>/fernflower/

Environment:
  FERNFLOWER_JAR_PATH   Path to fernflower.jar or vineflower.jar

Examples:
  .\decompile.ps1 app-release.apk
  .\decompile.ps1 -Engine asc -Class com.example.MainActivity app-release.apk
  .\decompile.ps1 app-bundle.xapk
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
if ($extLower -notin @('apk', 'xapk', 'jar', 'aar')) {
    Write-Host "Error: Unsupported file type '.$extLower'. Expected .apk, .xapk, .jar, or .aar" -ForegroundColor Red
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

# --- XAPK handling ---
$xapkExtractedDir = $null
$xapkApkFiles = @()

if ($extLower -eq 'xapk') {
    $xapkExtractedDir = Join-Path $env:TEMP "xapk-extract-$(Get-Random)"
    Write-Host "=== Extracting XAPK archive ==="
    New-Item -ItemType Directory -Path $xapkExtractedDir -Force | Out-Null
    Expand-Archive -Path $inputFileAbs -DestinationPath $xapkExtractedDir -Force

    # Show manifest.json if present
    $manifestPath = Join-Path $xapkExtractedDir 'manifest.json'
    if (Test-Path $manifestPath) {
        Write-Host "XAPK manifest found:"
        Get-Content $manifestPath
        Write-Host ""
    }

    # Find all APK files inside
    $xapkApkFiles = Get-ChildItem -Path $xapkExtractedDir -Recurse -Filter '*.apk' | Sort-Object Name

    if ($xapkApkFiles.Count -eq 0) {
        Write-Host "Error: No APK files found inside XAPK archive." -ForegroundColor Red
        Remove-Item $xapkExtractedDir -Recurse -Force
        exit 1
    }

    Write-Host "Found $($xapkApkFiles.Count) APK(s) inside XAPK:"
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
function Invoke-Jadx {
    param([string]$OutDir, [string]$FileAbs, [string]$FileExt)

    if (-not (Get-Command jadx -ErrorAction SilentlyContinue)) {
        Write-Host "Error: jadx is not installed or not in PATH." -ForegroundColor Red
        return $false
    }

    $jadxArgs = @('-d', $OutDir)
    if ($Deobf) { $jadxArgs += '--deobf' }
    if ($NoRes) { $jadxArgs += '--no-res' }
    $jadxArgs += '--show-bad-code'
    $jadxArgs += $FileAbs

    Write-Host "Running: jadx $($jadxArgs -join ' ')"
    & jadx @jadxArgs

    $sourcesDir = Join-Path $OutDir 'sources'
    if (Test-Path $sourcesDir) {
        $count = (Get-ChildItem -Path $sourcesDir -Recurse -Filter '*.java').Count
        Write-Host "jadx output: $sourcesDir\"
        Write-Host "Java files decompiled by jadx: $count"
    }
    return $true
}

# --- Fernflower decompilation ---
function Invoke-Fernflower {
    param([string]$OutDir, [string]$FileAbs, [string]$FileExt)

    $ffJar = Find-FernflowerJar
    if (-not $ffJar) {
        Write-Host "Error: Fernflower/Vineflower JAR not found." -ForegroundColor Red
        Write-Host "Set FERNFLOWER_JAR_PATH or see references/setup-guide.md"
        return $false
    }

    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

    $jarToDecompile = $FileAbs
    $convertedJar = $null

    # For APK/AAR, we need dex2jar first
    if ($FileExt -in @('apk', 'aar')) {
        $d2j = Find-Dex2Jar
        if (-not $d2j) {
            Write-Host "Error: dex2jar is required to use Fernflower on .$FileExt files." -ForegroundColor Red
            Write-Host "Install dex2jar - see references/setup-guide.md"
            return $false
        }

        Write-Host "Converting $FileExt to JAR with dex2jar..."
        $convertedJar = Join-Path $OutDir "$baseName-dex2jar.jar"
        & $d2j -f -o $convertedJar $FileAbs 2>&1 | Write-Host
        if (-not (Test-Path $convertedJar)) {
            Write-Host "Error: dex2jar conversion failed." -ForegroundColor Red
            return $false
        }
        $jarToDecompile = $convertedJar
    }

    # Build fernflower args
    $ffArgs = @('-dgs=1', '-mpm=60')
    if ($Deobf) { $ffArgs += '-ren=1' }
    $ffArgs += $jarToDecompile
    $ffArgs += $OutDir

    Write-Host "Running: java -jar $ffJar $($ffArgs -join ' ')"
    & java -jar $ffJar @ffArgs

    # Fernflower outputs a JAR containing .java files — extract it
    $resultJar = Join-Path $OutDir ([IO.Path]::GetFileName($jarToDecompile))
    if (Test-Path $resultJar) {
        $sourcesDir = Join-Path $OutDir 'sources'
        New-Item -ItemType Directory -Path $sourcesDir -Force | Out-Null
        Expand-Archive -Path $resultJar -DestinationPath $sourcesDir -Force
        Remove-Item $resultJar -Force
        $count = (Get-ChildItem -Path $sourcesDir -Recurse -Filter '*.java').Count
        Write-Host "Fernflower output: $sourcesDir\"
        Write-Host "Java files decompiled by Fernflower: $count"
    }

    # Clean up intermediate dex2jar output
    if ($convertedJar -and (Test-Path $convertedJar -ErrorAction SilentlyContinue)) {
        Remove-Item $convertedJar -Force
    }
    return $true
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
        Write-Host ""
        Write-Host "Top-level packages ($Label):"
        Get-ChildItem -Path $SrcDir -Directory -Recurse -Depth 2 |
            Select-Object -First 20 |
            ForEach-Object { $_.FullName.Replace("$SrcDir\", '') } |
            Sort-Object
    }
}

# --- Decompile a single file ---
function Invoke-DecompileSingle {
    param([string]$FileAbs, [string]$OutDir, [string]$Label)

    $fileExt = [IO.Path]::GetExtension($FileAbs).TrimStart('.').ToLower()

    if ($Label) {
        Write-Host "=== Decompiling $Label (engine: $Engine) ==="
    }

    switch ($Engine) {
        'jadx' {
            Invoke-Jadx -OutDir $OutDir -FileAbs $FileAbs -FileExt $fileExt
            Show-Structure (Join-Path $OutDir 'sources') 'jadx'
        }
        'fernflower' {
            Invoke-Fernflower -OutDir $OutDir -FileAbs $FileAbs -FileExt $fileExt
            Show-Structure (Join-Path $OutDir 'sources') 'fernflower'
        }
        'asc' {
            if (-not (Invoke-Asc -OutDir $OutDir -FileAbs $FileAbs)) {
                exit 1
            }
        }
        'both' {
            Write-Host "--- Pass 1: jadx ---"
            Invoke-Jadx -OutDir (Join-Path $OutDir 'jadx') -FileAbs $FileAbs -FileExt $fileExt
            Write-Host ""
            Write-Host "--- Pass 2: Fernflower ---"
            Invoke-Fernflower -OutDir (Join-Path $OutDir 'fernflower') -FileAbs $FileAbs -FileExt $fileExt

            Show-Structure (Join-Path $OutDir 'jadx\sources') 'jadx'
            Show-Structure (Join-Path $OutDir 'fernflower\sources') 'fernflower'

            Write-Host ""
            Write-Host "=== Comparison ==="
            $jadxCount = 0; $ffCount = 0
            $jadxSources = Join-Path $OutDir 'jadx\sources'
            $ffSources   = Join-Path $OutDir 'fernflower\sources'
            if (Test-Path $jadxSources) {
                $jadxCount = (Get-ChildItem -Path $jadxSources -Recurse -Filter '*.java').Count
            }
            if (Test-Path $ffSources) {
                $ffCount = (Get-ChildItem -Path $ffSources -Recurse -Filter '*.java').Count
            }
            Write-Host "jadx:        $jadxCount Java files"
            Write-Host "Fernflower:  $ffCount Java files"

            if (Test-Path $jadxSources) {
                $jadxErrors = (Get-ChildItem -Path $jadxSources -Recurse -Filter '*.java' -File |
                    Select-String -Pattern 'JADX WARNING|JADX WARN|JADX ERROR|Code decompiled incorrectly' -SimpleMatch -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty Path -Unique).Count
                Write-Host "jadx files with warnings/errors: $jadxErrors"
            }
            Write-Host ""
            Write-Host "Tip: compare specific classes between jadx/ and fernflower/ to pick the better output."
        }
    }
}

# --- Run ---
Write-Host "=== Decompiling $InputFile (engine: $Engine) ==="
Write-Host "Output directory: $Output"
Write-Host ""

if ($extLower -eq 'xapk') {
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

    foreach ($apkFile in $xapkApkFiles) {
        $apkName = [IO.Path]::GetFileNameWithoutExtension($apkFile.Name)
        Write-Host ""
        Write-Host "======================================================"
        Invoke-DecompileSingle -FileAbs $apkFile.FullName -OutDir (Join-Path $Output $apkName) -Label "$($apkFile.Name)"
    }

    # Cleanup extracted XAPK
    Remove-Item $xapkExtractedDir -Recurse -Force

    Write-Host ""
    Write-Host "=== XAPK decompilation complete ==="
    Write-Host "Subdirectories in ${Output}\"
    Get-ChildItem -Path $Output -Directory | ForEach-Object { Write-Host $_.Name }
} else {
    Invoke-DecompileSingle -FileAbs $inputFileAbs -OutDir $Output -Label ''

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
            Invoke-DecompileSingle -FileAbs $baseApk.FullName -OutDir $baseOutput -Label 'base.apk'

            # Decompile any split APKs that aren't just config splits
            $splitApks = $innerApks | Where-Object { $_.Name -ne 'base.apk' -and $_.Name -notmatch 'split_config\.' }
            foreach ($split in $splitApks) {
                $splitName = [IO.Path]::GetFileNameWithoutExtension($split.Name)
                Write-Host ""
                Write-Host "Decompiling $($split.Name)..."
                Invoke-DecompileSingle -FileAbs $split.FullName -OutDir (Join-Path $Output $splitName) -Label $split.Name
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
