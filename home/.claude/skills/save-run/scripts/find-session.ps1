# Prints the transcript (JSONL) of one session and checks the name of the new skill.
# Usage: & find-session.ps1 [-SessionId <id>] [-SkillName <name>]
# Without -SessionId the variable CLAUDE_CODE_SESSION_ID is used. It never guesses a session.
param(
    [string]$SessionId = $env:CLAUDE_CODE_SESSION_ID,
    [string]$SkillName,
    [string]$ProjectsRoot = (Join-Path {{HOME_ENV}} '.claude\projects'),
    [string]$SkillsRoot = (Join-Path {{HOME_ENV}} '.claude\skills')
)
$ErrorActionPreference = 'Stop'

function Stop-WithMessage([string]$Message) { Write-Output "find-session: $Message"; exit 1 }

if ($PSBoundParameters.ContainsKey('SkillName')) {
    if ($SkillName.Length -gt 64 -or $SkillName -cnotmatch '^[a-z0-9]+(-[a-z0-9]+)*$') {
        Stop-WithMessage 'invalid skill name: use lower-case letters, digits and single hyphens (at most 64)'
    }
    if (Test-Path -LiteralPath (Join-Path $SkillsRoot $SkillName)) {
        Stop-WithMessage "the skill folder already exists: $SkillName (never overwrite it)"
    }
}
if ($SessionId -cnotmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') {
    Stop-WithMessage 'no valid session id; pass -SessionId (not guessing by date)'
}
if (-not (Test-Path -LiteralPath $ProjectsRoot)) { Stop-WithMessage "no such folder: $ProjectsRoot" }

# The same id can lie in several project folders (a session resumed elsewhere): newest wins.
$found = @(Get-ChildItem -LiteralPath $ProjectsRoot -Directory | ForEach-Object {
        $file = Join-Path $_.FullName "$SessionId.jsonl"
        if (Test-Path -LiteralPath $file) { Get-Item -LiteralPath $file }
    } | Sort-Object LastWriteTime -Descending)
if ($found.Count -eq 0) { Stop-WithMessage "no transcript for session $SessionId" }
Write-Output $found[0].FullName
exit 0
