# install.ps1: Install the android-reverse-engineering skill and /decompile
# command for opencode on Windows. Same behaviour as opencode/install.sh.
#
# opencode discovers skills in:
#   ~/.config/opencode/skills/<id>/   (global)   or   .opencode/skills/<id>/   (project)
# and commands in:
#   ~/.config/opencode/commands/      (global)   or   .opencode/commands/     (project)
#
# The Claude Code plugin references its files through the ${CLAUDE_PLUGIN_ROOT}
# variable, which only exists inside Claude Code plugins. opencode resolves
# paths written in a SKILL.md relative to the directory containing that
# SKILL.md, so this script copies the skill and rewrites those references to
# relative paths. The source skill in this repository is never modified.
#
# Usage:
#   .\opencode\install.ps1              # global install (~/.config/opencode)
#   .\opencode\install.ps1 -Project     # install into .\.opencode of the cwd
#
# Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file ASCII-only:
# PowerShell 5.1 reads a script without a BOM in the system code page.
param(
    [switch]$Project,
    [Alias('h')]
    [switch]$Help,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'

function Show-Usage {
    Write-Host @"
Usage: install.ps1 [-Project]

  (no option)   global install into ~/.config/opencode (all projects)
  -Project      install into .\.opencode of the current directory
"@
}

if ($Help) { Show-Usage; exit 0 }
foreach ($arg in $Rest) {
    if ($arg -eq '--project') { $Project = $true }
    elseif ($arg -eq '--help') { Show-Usage; exit 0 }
    else {
        [Console]::Error.WriteLine("Unknown option: $arg (supported: -Project)")
        exit 1
    }
}

$scriptDir  = $PSScriptRoot
$repoRoot   = Split-Path -Parent $scriptDir
$skillId    = 'android-reverse-engineering'
$skillSrc   = Join-Path $repoRoot "plugins\android-reverse-engineering\skills\$skillId"
$commandSrc = Join-Path $scriptDir 'command\decompile.md'

if ($Project) {
    $destBase = Join-Path (Get-Location).Path '.opencode'
} elseif ($env:XDG_CONFIG_HOME) {
    $destBase = Join-Path $env:XDG_CONFIG_HOME 'opencode'
} else {
    $destBase = Join-Path $HOME '.config\opencode'
}
$destSkill  = Join-Path $destBase "skills\$skillId"
$destCmdDir = Join-Path $destBase 'commands'
$destCmd    = Join-Path $destCmdDir 'decompile.md'

if (-not (Test-Path -LiteralPath (Join-Path $skillSrc 'SKILL.md') -PathType Leaf)) {
    [Console]::Error.WriteLine("ERROR: SKILL.md not found at $skillSrc")
    exit 1
}
if (-not (Test-Path -LiteralPath $commandSrc -PathType Leaf)) {
    [Console]::Error.WriteLine("ERROR: command template not found at $commandSrc")
    exit 1
}

# Clean reinstall so files removed upstream do not linger.
if (Test-Path -LiteralPath $destSkill) {
    Remove-Item -LiteralPath $destSkill -Recurse -Force
}
New-Item -ItemType Directory -Path $destSkill -Force | Out-Null
New-Item -ItemType Directory -Path $destCmdDir -Force | Out-Null
Copy-Item -Path (Join-Path $skillSrc '*') -Destination $destSkill -Recurse -Force
Copy-Item -LiteralPath $commandSrc -Destination $destCmd -Force

# Read and write UTF-8 without a BOM: a BOM before the first '---' would break
# the YAML frontmatter, and Set-Content -Encoding UTF8 adds one on 5.1.
$utf8 = New-Object System.Text.UTF8Encoding($false)

# Rewrite ${CLAUDE_PLUGIN_ROOT}/skills/android-reverse-engineering/<rest>
# to the relative path <rest> (resolved against the SKILL.md directory by opencode).
$prefix = '${CLAUDE_PLUGIN_ROOT}/skills/android-reverse-engineering/'
Get-ChildItem -LiteralPath $destSkill -Recurse -File -Filter '*.md' | ForEach-Object {
    $text = [System.IO.File]::ReadAllText($_.FullName, $utf8)
    $new = $text.Replace($prefix, '')
    if ($new -cne $text) {
        [System.IO.File]::WriteAllText($_.FullName, $new, $utf8)
    }
}

# Make the relative-path convention explicit for the agent, right after the
# YAML frontmatter. Same text as install.sh.
$note = '> **Paths in this document are relative to the directory containing this SKILL.md.** Resolve `scripts/...` and `references/...` against the skill base directory before running them.'
$skillMd = Join-Path $destSkill 'SKILL.md'
$lines = [System.IO.File]::ReadAllText($skillMd, $utf8) -split "`n"
$out = New-Object System.Collections.Generic.List[string]
$fences = 0
foreach ($line in $lines) {
    $out.Add($line)
    if ($line -match '^---\s*$') {
        $fences++
        if ($fences -eq 2) {
            # Keep the line ending of the file (LF or CRLF).
            $cr = if ($line.EndsWith("`r")) { "`r" } else { '' }
            $out.Add($cr)
            $out.Add($note + $cr)
            $out.Add($cr)
        }
    }
}
[System.IO.File]::WriteAllText($skillMd, ($out -join "`n"), $utf8)

$leftover = Get-ChildItem -LiteralPath $destSkill -Recurse -File |
    Select-String -SimpleMatch 'CLAUDE_PLUGIN_ROOT'
if ($leftover) {
    [Console]::Error.WriteLine('ERROR: some CLAUDE_PLUGIN_ROOT references were not rewritten:')
    foreach ($hit in $leftover) {
        [Console]::Error.WriteLine("$($hit.Path):$($hit.LineNumber):$($hit.Line)")
    }
    exit 1
}

Write-Host "Skill   installed -> $destSkill"
Write-Host "Command installed -> $destCmd"
Write-Host ''
Write-Host 'Verification:'
Write-Host '  1. Start opencode in any project directory'
Write-Host '  2. Run /decompile <path-to.apk> - or just ask to decompile an APK'
Write-Host '     (the skill is auto-advertised via its description)'
Write-Host ''

# Optional permission rules. One rule per script, with its full path: no
# wildcard in the command or in the path, so a rule cannot match any other
# command. install-dep.ps1 is left out on purpose: it downloads and installs
# software, so opencode keeps asking before it runs.
$allowScripts = @(
    'check-deps.ps1',
    'decompile.ps1',
    'find-api-calls.ps1',
    'asc-query.ps1'
)
$scriptsAbs = Join-Path $destSkill 'scripts'

function ConvertTo-JsonText {
    param([string]$Value)
    return $Value.Replace('\', '\\').Replace('"', '\"')
}

Write-Host "Optional: to let opencode run the skill's read-only scripts without a"
Write-Host 'confirmation prompt, add these rules to your opencode.json/c (see'
Write-Host 'opencode/README.md). Each rule names one script by its full path, in the'
Write-Host 'form the skill uses to call it: & "<path>". A rule only applies when the'
Write-Host 'command opencode runs has exactly that form.'
Write-Host 'install-dep.ps1 is not listed: installing software keeps asking.'
Write-Host '{'
Write-Host '  "$schema": "https://opencode.ai/config.json",'
Write-Host '  "permissions": ['
Write-Host "    { `"action`": `"skill`", `"resource`": `"$skillId`", `"effect`": `"allow`" },"
foreach ($name in $allowScripts) {
    $full = Join-Path $scriptsAbs $name
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    $cmd = '& "' + $full + '"'
    # check-deps.ps1 takes no arguments; the others take the files to work on.
    if ($name -ne 'check-deps.ps1') { $cmd = "$cmd *" }
    Write-Host "    { `"action`": `"shell`", `"resource`": `"$(ConvertTo-JsonText $cmd)`", `"effect`": `"allow`" },"
}
$readRes = ConvertTo-JsonText ((Join-Path $destSkill '*'))
Write-Host "    { `"action`": `"read`", `"resource`": `"$readRes`", `"effect`": `"allow`" }"
Write-Host '  ]'
Write-Host '}'
