# Install the android-reverse-engineering skills for opencode on Windows.
#
#   .\opencode\install.ps1              # global install, for all projects
#   .\opencode\install.ps1 -Project     # current project only
#   .\opencode\install.ps1 -Dest DIR    # into DIR (skills go to DIR\skills)
#
# See opencode/README.md. The work is done by tools\install-skills.ps1, shared by
# every supported agent. Linux and macOS: opencode/install.sh.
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
$forward = @{ Target = 'opencode' }
if ($Project) { $forward.Project = $true }
if ($Dest)    { $forward.Dest = $Dest }
if ($Help)    { $forward.Help = $true }
if ($Rest)    { $forward.Rest = $Rest }
& (Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\install-skills.ps1') @forward
exit $LASTEXITCODE
