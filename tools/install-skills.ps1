# install-skills.ps1: Install the plugin's skills for another coding agent on
# Windows. Do not run this file directly: use the entry point of the agent.
#
#   .\opencode\install.ps1 [-Project | -Dest DIR]     # opencode
#   .\cursor\install.ps1   [-Project | -Dest DIR]     # Cursor
#
# Same behaviour as tools/install-skills.sh (see its header): every directory
# of plugins\android-reverse-engineering\skills with a SKILL.md is copied, side
# by side, ${CLAUDE_PLUGIN_ROOT}/skills/<skill>/ references are rewritten to
# relative paths (own skill: scripts/...; another skill: ../<skill>/...), and
# for opencode the commands of opencode\command\*.md are copied too.
#
#   target     global base                 project base   commands   permission rules
#   opencode   ~/.config/opencode          .\.opencode    yes        printed (optional)
#   cursor     ~/.cursor                   .\.cursor      no         none (set in the UI)
#
# Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file ASCII-only:
# PowerShell 5.1 reads a script without a BOM in the system code page.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Target,
    [switch]$Project,
    [string]$Dest,
    [Alias('h')]
    [switch]$Help,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'

function Show-Usage {
    Write-Host @"
Usage: install.ps1 [-Project | -Dest DIR]

  (no option)   global install, for all projects
                  opencode: ~/.config/opencode      Cursor: ~/.cursor
  -Project      install into the current directory only
                  opencode: .\.opencode             Cursor: .\.cursor
  -Dest DIR     install into DIR instead (skills go to DIR\skills)
"@
}

function Stop-WithError {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
    exit 1
}

if ($Help) { Show-Usage; exit 0 }
# The bash spellings are accepted too.
$i = 0
while ($Rest -and $i -lt $Rest.Count) {
    $arg = $Rest[$i]
    if ($arg -eq '--project') { $Project = $true }
    elseif ($arg -eq '--help') { Show-Usage; exit 0 }
    elseif ($arg -eq '--dest') {
        $i++
        if ($i -ge $Rest.Count) { Stop-WithError 'ERROR: --dest needs a directory' }
        $Dest = $Rest[$i]
    }
    else { Stop-WithError "Unknown option: $arg (supported: -Project, -Dest DIR)" }
    $i++
}

$repoRoot  = Split-Path -Parent $PSScriptRoot
$skillsSrc = Join-Path $repoRoot 'plugins\android-reverse-engineering\skills'

switch ($Target) {
    'opencode' {
        $cfg = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }
        $globalBase  = Join-Path $cfg 'opencode'
        $projectBase = '.opencode'
        $commandsSrc = Join-Path $repoRoot 'opencode\command'
    }
    'cursor' {
        $globalBase  = Join-Path $HOME '.cursor'
        $projectBase = '.cursor'
        $commandsSrc = $null
    }
    default {
        Stop-WithError "ERROR: run opencode\install.ps1 or cursor\install.ps1 (unknown target: '$Target')"
    }
}
if ($Dest) {
    $destBase = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Dest)
} elseif ($Project) {
    $destBase = Join-Path (Get-Location).Path $projectBase
} else {
    $destBase = $globalBase
}
$destSkills = Join-Path $destBase 'skills'
$destCmdDir = Join-Path $destBase 'commands'

# Ordinal sort: the same order as install-skills.sh in the C locale.
$skillIds = New-Object System.Collections.Generic.List[string]
if (Test-Path -LiteralPath $skillsSrc -PathType Container) {
    foreach ($dir in (Get-ChildItem -LiteralPath $skillsSrc -Directory)) {
        if (Test-Path -LiteralPath (Join-Path $dir.FullName 'SKILL.md') -PathType Leaf) {
            $skillIds.Add($dir.Name)
        }
    }
}
$skillIds.Sort([System.StringComparer]::Ordinal)
if ($skillIds.Count -eq 0) { Stop-WithError "ERROR: no skill (SKILL.md) found under $skillsSrc" }

$commandNames = New-Object System.Collections.Generic.List[string]
if ($commandsSrc) {
    if (Test-Path -LiteralPath $commandsSrc -PathType Container) {
        foreach ($file in (Get-ChildItem -LiteralPath $commandsSrc -File -Filter '*.md')) {
            $commandNames.Add($file.Name)
        }
    }
    $commandNames.Sort([System.StringComparer]::Ordinal)
    if ($commandNames.Count -eq 0) { Stop-WithError "ERROR: no command template found under $commandsSrc" }
}

# Read and write UTF-8 without a BOM: a BOM before the first '---' would break
# the YAML frontmatter, and Set-Content -Encoding UTF8 adds one on 5.1.
$utf8 = New-Object System.Text.UTF8Encoding($false)

# Make the relative-path convention explicit for the agent, right after the
# YAML frontmatter. Same text as install-skills.sh.
$note = '> **Paths in this document are relative to the directory containing this SKILL.md.** Resolve `scripts/...` and `references/...` against the skill base directory before running them. A path that starts with `../<skill>/` points to another skill of the same set, installed next to this one.'

New-Item -ItemType Directory -Path $destSkills -Force | Out-Null

foreach ($id in $skillIds) {
    $dest = Join-Path $destSkills $id
    # Clean reinstall so files removed upstream do not linger.
    if (Test-Path -LiteralPath $dest) {
        Remove-Item -LiteralPath $dest -Recurse -Force
    }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    Copy-Item -Path (Join-Path (Join-Path $skillsSrc $id) '*') -Destination $dest -Recurse -Force
    # Python caches of a development checkout are not part of the skill.
    Get-ChildItem -LiteralPath $dest -Recurse -Directory -Filter '__pycache__' |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force }

    # ${CLAUDE_PLUGIN_ROOT}/skills/<this skill>/<rest>  ->  <rest>
    # ${CLAUDE_PLUGIN_ROOT}/skills/<other skill>/<rest> ->  ../<other skill>/<rest>
    # The same for the <plugin-root>\skills\... form of the Windows examples.
    Get-ChildItem -LiteralPath $dest -Recurse -File -Filter '*.md' | ForEach-Object {
        $text = [System.IO.File]::ReadAllText($_.FullName, $utf8)
        $new = $text.Replace('${CLAUDE_PLUGIN_ROOT}/skills/' + $id + '/', '')
        $new = $new.Replace('${CLAUDE_PLUGIN_ROOT}/skills/', '../')
        $new = $new.Replace('<plugin-root>\skills\' + $id + '\', '')
        $new = $new.Replace('<plugin-root>\skills\', '..\')
        if ($new -cne $text) {
            [System.IO.File]::WriteAllText($_.FullName, $new, $utf8)
        }
    }

    $noteText = $note
    if ($Target -eq 'cursor') {
        # Cursor's documentation does not say that the agent is told where a
        # skill is installed, so the note carries the directory.
        $noteText = $note + ' This skill is installed in `' + $dest + '`.'
    }
    $skillMd = Join-Path $dest 'SKILL.md'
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
                $out.Add($noteText + $cr)
                $out.Add($cr)
            }
        }
    }
    [System.IO.File]::WriteAllText($skillMd, ($out -join "`n"), $utf8)

    $leftover = Get-ChildItem -LiteralPath $dest -Recurse -File |
        Select-String -SimpleMatch 'CLAUDE_PLUGIN_ROOT'
    if ($leftover) {
        [Console]::Error.WriteLine('ERROR: some CLAUDE_PLUGIN_ROOT references were not rewritten:')
        foreach ($hit in $leftover) {
            [Console]::Error.WriteLine("$($hit.Path):$($hit.LineNumber):$($hit.Line)")
        }
        exit 1
    }
    Write-Host "Skill   installed -> $dest"

    if ($Target -eq 'cursor') {
        # Cursor requires the frontmatter `name` to match the folder name.
        $name = ''
        $fences = 0
        foreach ($line in $out) {
            if ($line -match '^---\s*$') { $fences++; if ($fences -ge 2) { break }; continue }
            if ($fences -eq 1 -and $line -match '^name:\s*(.*?)\s*$') { $name = $Matches[1]; break }
        }
        if ($name -cne $id) {
            [Console]::Error.WriteLine("WARNING: skill '$id' has name '$name' in its frontmatter: Cursor needs the two to match")
        }
    }
}

if ($commandNames.Count -gt 0) {
    New-Item -ItemType Directory -Path $destCmdDir -Force | Out-Null
    foreach ($name in $commandNames) {
        Copy-Item -LiteralPath (Join-Path $commandsSrc $name) -Destination (Join-Path $destCmdDir $name) -Force
        Write-Host "Command installed -> $(Join-Path $destCmdDir $name)"
    }
}

Write-Host ''
Write-Host 'Verification:'
if ($Target -eq 'opencode') {
    Write-Host '  1. Start opencode in any project directory'
    Write-Host '  2. Run /decompile <path-to.apk> - or just ask to decompile an APK'
    Write-Host '     (the skills are auto-advertised via their descriptions)'
} else {
    Write-Host '  1. Restart Cursor (or reload the window) and open any project'
    Write-Host '  2. Ask to decompile an APK, or type / in the agent chat and pick'
    Write-Host '     android-reverse-engineering (the skills are advertised via their descriptions)'
    Write-Host ''
    Write-Host 'Permissions: Cursor has no allow-list file for shell commands. It asks'
    Write-Host 'before running each script; what runs without asking is set in'
    Write-Host 'Settings > Agents > Approvals & Execution. This installer changes no setting.'
}

if ($Target -ne 'opencode') { exit 0 }
Write-Host ''

# Optional permission rules. One rule per script, with its full path: no
# wildcard in the command or in the path, so a rule cannot match any other
# command. Only scripts that read their input and write reports or a new
# output directory are listed. Left out on purpose, so opencode keeps asking:
#   install-dep.ps1    downloads and installs software
#   rebuild-apk.ps1    builds and signs an APK
# A script of a skill that is not in this checkout is skipped.
$allowScripts = @(
    'android-reverse-engineering\check-deps.ps1',
    'android-reverse-engineering\decompile.ps1',
    'android-reverse-engineering\find-api-calls.ps1',
    'android-reverse-engineering\asc-query.ps1',
    'tracker-analysis\find-trackers.ps1',
    'ad-analysis\find-ads.ps1',
    'sdk-neutralizer\check-neutralize-deps.ps1',
    'sdk-neutralizer\decode-apk.ps1',
    'sdk-neutralizer\detect-protection.ps1',
    'sdk-neutralizer\detect-adwrapper.ps1',
    'sdk-neutralizer\registry-query.ps1'
)

function ConvertTo-JsonText {
    param([string]$Value)
    return $Value.Replace('\', '\\').Replace('"', '\"')
}

Write-Host "Optional: to let opencode run the skills' read-only scripts without a"
Write-Host 'confirmation prompt, add these rules to your opencode.json/c (see'
Write-Host 'opencode/README.md). Each rule names one script by its full path, in the'
Write-Host 'form the skills use to call it: & "<path>". A rule only applies when the'
Write-Host 'command opencode runs has exactly that form.'
Write-Host 'Not listed, so they keep asking: install-dep.ps1 (installs software) and'
Write-Host 'any script that builds or re-signs an app.'
Write-Host '{'
Write-Host '  "$schema": "https://opencode.ai/config.json",'
Write-Host '  "permissions": ['
foreach ($id in $skillIds) {
    Write-Host "    { `"action`": `"skill`", `"resource`": `"$id`", `"effect`": `"allow`" },"
}
foreach ($entry in $allowScripts) {
    $parts = $entry.Split('\')
    $full = Join-Path (Join-Path (Join-Path $destSkills $parts[0]) 'scripts') $parts[1]
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    $cmd = '& "' + $full + '"'
    # check-deps.ps1 takes no arguments; the others take the files to work on.
    if ($parts[1] -ne 'check-deps.ps1') { $cmd = "$cmd *" }
    Write-Host "    { `"action`": `"shell`", `"resource`": `"$(ConvertTo-JsonText $cmd)`", `"effect`": `"allow`" },"
}
for ($i = 0; $i -lt $skillIds.Count; $i++) {
    $sep = if ($i -eq $skillIds.Count - 1) { '' } else { ',' }
    $readRes = ConvertTo-JsonText (Join-Path (Join-Path $destSkills $skillIds[$i]) '*')
    Write-Host "    { `"action`": `"read`", `"resource`": `"$readRes`", `"effect`": `"allow`" }$sep"
}
Write-Host '  ]'
Write-Host '}'
