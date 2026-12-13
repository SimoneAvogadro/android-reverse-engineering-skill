# Install the android-reverse-engineering skills for Cursor on Windows.
#
#   .\cursor\install.ps1              # global install, for all projects
#   .\cursor\install.ps1 -Project     # current project only
#   .\cursor\install.ps1 -Dest DIR    # into DIR (skills go to DIR\skills)
#
# See cursor/README.md. The work is done by tools\install-skills.ps1, shared by
# every supported agent. Linux and macOS: cursor/install.sh.
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch]$Project,
    [string]$Dest,
    [Alias('h')]
    [switch]$Help,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Stop'
$forward = @{ Target = 'cursor' }
if ($Project) { $forward.Project = $true }
if ($Dest)    { $forward.Dest = $Dest }
if ($Help)    { $forward.Help = $true }
if ($Rest)    { $forward.Rest = $Rest }
& (Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\install-skills.ps1') @forward
exit $LASTEXITCODE
