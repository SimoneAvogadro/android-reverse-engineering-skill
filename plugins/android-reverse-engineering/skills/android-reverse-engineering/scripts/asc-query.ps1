# asc-query.ps1 - On-demand queries on an APK using ASC (droidasc)
# Decompile one class, decode the manifest, list classes or search
# cross-references without unpacking or decompiling the whole APK.
# ASC is an optional dependency: install it with install-dep.ps1 asc.
#
# There is deliberately no param() block: droidasc options such as -o or
# --class must reach droidasc untouched, and PowerShell would otherwise try to
# bind them to this script's own (or common) parameters and fail.

$ErrorActionPreference = 'Stop'

$ApkFile = $null
$Subcommand = $null
$RemainingArgs = @()
if ($args.Count -ge 1) { $ApkFile = [string]$args[0] }
if ($args.Count -ge 2) { $Subcommand = [string]$args[1] }
if ($args.Count -ge 3) { $RemainingArgs = @($args[2..($args.Count - 1)] | ForEach-Object { [string]$_ }) }

function Show-Usage {
    Write-Host @"
Usage: asc-query.ps1 <apk_file> <subcommand> [args...]

Subcommands (arguments after the subcommand are passed to droidasc):
  getclass <class_name> [-o output.java]
      Decompile a single class and print it.
      Example: .\asc-query.ps1 app.apk getclass com.example.MainActivity

  findrefs <string|type|method|field|extends|impl> <target> [-o output.txt]
      Find cross-references across all DEX entries.
      Example: .\asc-query.ps1 app.apk findrefs string "https://api"
      Example: .\asc-query.ps1 app.apk findrefs method --class com.example.Api login
      Example: .\asc-query.ps1 app.apk findrefs extends androidx.lifecycle.ViewModel

  listclass [--prefix <prefix>] [-o output.txt]
      List class descriptors across all DEX entries.
      Example: .\asc-query.ps1 app.apk listclass --prefix com.example

  getmanifest [-o AndroidManifest.xml]
      Decode AndroidManifest.xml straight from the APK.
      Example: .\asc-query.ps1 app.apk getmanifest

Requires the droidasc command (optional dependency): install-dep.ps1 asc
"@
}

if ($ApkFile -in @('-h', '--help', '-Help', '-?')) {
    Show-Usage
    exit 0
}

if (-not $ApkFile -or -not $Subcommand) {
    Show-Usage
    exit 1
}

if (-not (Test-Path -LiteralPath $ApkFile -PathType Leaf)) {
    Write-Host "Error: File not found: $ApkFile" -ForegroundColor Red
    exit 1
}

$validSubs = @('getclass', 'listclass', 'getmanifest', 'findrefs')
if ($Subcommand -cnotin $validSubs) {
    Write-Host "Error: Unknown subcommand '$Subcommand'." -ForegroundColor Red
    Show-Usage
    exit 1
}

# droidasc switches to its GUI (a detached "python -m droidasc" process) as
# soon as --gui appears anywhere on the command line. Never from this helper.
foreach ($arg in $RemainingArgs) {
    if ($arg -ceq '--gui' -or $arg -ceq '--gui-foreground') {
        Write-Host "Error: '$arg' is not allowed here (it would launch the droidasc GUI)." -ForegroundColor Red
        exit 1
    }
}

# Only the installed droidasc console script is accepted. "python -m droidasc"
# is deliberately not used: with -m Python puts the current directory first on
# sys.path, so a droidasc\ folder planted in the working directory would run.
$ascCmd = Get-Command droidasc -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $ascCmd) {
    Write-Host "Error: ASC (droidasc) is not installed or not in PATH." -ForegroundColor Red
    Write-Host "Run: install-dep.ps1 asc" -ForegroundColor Yellow
    exit 1
}

# Absolute path, so a file name starting with '-' is never read as an option.
$apkAbs = (Resolve-Path -LiteralPath $ApkFile).Path

$fullArgs = @($Subcommand, $apkAbs) + $RemainingArgs

& $ascCmd.Path @fullArgs
exit $LASTEXITCODE
