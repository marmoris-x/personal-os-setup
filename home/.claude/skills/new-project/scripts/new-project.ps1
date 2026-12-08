#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Name,

    [Parameter(Mandatory = $true)]
    [string]$Purpose,

    [ValidateSet('private', 'public')]
    [string]$Visibility = 'private',

    [string]$Root = '{{DEV}}\Projects',

    [string]$HubDir = '{{VAULT}}\200-projects',

    [switch]$GitHub,

    [switch]$NoCommit
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$checkCommand = 'pwsh -NoProfile -File tools/check.ps1'
$namePattern = '^[a-z0-9]+(-[a-z0-9]+)*$'

function Stop-WithError {
    param([string]$Message)
    [Console]::Error.WriteLine("ERROR: $Message")
    exit 1
}

function Write-Utf8File {
    param([string]$Path, [string]$Text)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Format-Template {
    param([string]$Template, [hashtable]$Values)
    foreach ($key in $Values.Keys) {
        $Template = $Template.Replace("__$($key)__", [string]$Values[$key])
    }
    return $Template
}

if ($Name -cnotmatch $namePattern) {
    Stop-WithError "Invalid name '$Name'. Use lowercase letters and digits, words joined by single hyphens, for example 'ledger-cli'."
}

if ($GitHub -and -not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Stop-WithError "The gh CLI was not found, but -GitHub needs it. Install gh or run without -GitHub."
}

$oneLinePurpose = ($Purpose -replace '\s+', ' ').Trim()
$date = Get-Date -Format 'yyyy-MM-dd'
$timestamp = Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'
$emDash = [string][char]0x2014

$rootFull = [System.IO.Path]::GetFullPath($Root)
$hubDirFull = [System.IO.Path]::GetFullPath($HubDir)
$target = Join-Path $rootFull $Name
$hubFile = Join-Path $hubDirFull ($Name + '.md')

if (Test-Path -LiteralPath $target) {
    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        Stop-WithError "Target path exists and is not a folder: $target"
    }
    if (@(Get-ChildItem -LiteralPath $target -Force).Count -gt 0) {
        Stop-WithError "Target folder exists and is not empty: $target"
    }
}

if (Test-Path -LiteralPath $hubFile) {
    Stop-WithError "Hub note already exists: $hubFile"
}

$agentsTemplate = @'
# __NAME__

__PURPOSE__

## Stack

Not chosen yet. Record the language and the main tools here once the first code exists.

## Layout

| Path | Purpose |
| --- | --- |
| `AGENTS.md` | Project rules for every agent. |
| `CLAUDE.md` | Claude Code specifics; starts with `@AGENTS.md`. |
| `README.md` | Short description for humans. |
| `PROGRESS.md` | Working memory: current state, next step, open questions. |
| `BACKLOG.md` | Ideas for later, one line with a date each. |
| `docs/` | Lessons and research for this project. |
| `tools/check.ps1` | The check command. |
| `.claude/settings.json` | Allowed commands for Claude Code. |

## Commands

| Purpose | Command |
| --- | --- |
| Check | `__CHECK_COMMAND__` |

## Conventions

- English in files, code and commits.
- Conventional Commits: `<type>(<scope>): <description>`.
- One commit per finished step, then push.
- Keep changes small and in the existing style.
- Keep the top block of `PROGRESS.md` current.

## Troubleshooting

- The check exits 1 on a missing scaffold file or on a secret-like file that git can see.
  Read the `FAIL` lines, fix the cause, run the check again.
- `tools/check.ps1` covers only the scaffold. Replace or extend it once there is code.
'@

$claudeTemplate = @'
@AGENTS.md

## Claude Code specifics

- Start a task by reading `PROGRESS.md` and comparing it with `git log` and the real files.
- Run the check command from `AGENTS.md` before you report a change as done.
- Keep the top block of `PROGRESS.md` current before a pause or the final report.
- Put scratch work outside the repository. Commit only files that belong to the project.
'@

$readmeTemplate = @'
# __NAME__

__PURPOSE__

Check: `__CHECK_COMMAND__`
'@

$progressTemplate = @'
# Progress

## Current state

__DATE__: Project created. Only the scaffold exists; there is no code yet.

## Next step

Describe the first concrete step and then replace this line.

## Open questions

- None yet.

## Active files

- `AGENTS.md`, `CLAUDE.md`, `PROGRESS.md`

---

## Milestones and failed attempts

- __DATE__: Project scaffold created.
'@

$backlogTemplate = @'
# Backlog

Ideas for later, one line with a date each. Append only; an idea is not an order.
'@

$lessonsTemplate = @'
# Lessons

Traps of this project: symptom, cause, counter-rule. Search this file when a problem looks
familiar; do not read it whole at the start.
'@

$settingsTemplate = @'
{
  "$schema": "https://json.schemastore.org/claude-code-settings.json",
  "permissions": {
    "allow": [
      "Bash(__CHECK_COMMAND__)",
      "PowerShell(__CHECK_COMMAND__)"
    ]
  }
}
'@

$checkTemplate = @'
# Checks the project scaffold: required files exist and no secret-like file is visible to git.
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$problems = New-Object System.Collections.Generic.List[string]

foreach ($required in @('AGENTS.md', 'CLAUDE.md', 'PROGRESS.md', '.gitignore')) {
    if (-not (Test-Path -LiteralPath (Join-Path $root $required) -PathType Leaf)) {
        $problems.Add("FAIL: $required is missing")
    }
}

$files = @()
if (Get-Command git -ErrorAction SilentlyContinue) {
    $files += @(& git -C $root ls-files 2>$null)
    $files += @(& git -C $root ls-files --others --exclude-standard 2>$null)
}

foreach ($file in $files) {
    if (-not $file) { continue }
    $leaf = Split-Path -Leaf $file
    if ($leaf -eq '.env' -or $leaf -like '*.key' -or $leaf -like '*.pem') {
        $problems.Add("FAIL: secret-like file visible to git: $file")
    }
}

if ($problems.Count -gt 0) {
    foreach ($problem in $problems) { Write-Output $problem }
    Write-Output ("check: FAILED ({0} problem(s))" -f $problems.Count)
    exit 1
}

Write-Output 'check: OK'
exit 0
'@

$templateValues = @{
    NAME = $Name
    PURPOSE = $oneLinePurpose
    DATE = $date
    CHECK_COMMAND = $checkCommand
}

$gitignoreLines = @(
    '.env'
    '.env.*'
    '!.env.example'
    '*.pem'
    '*.key'
    '*token*.json'
    '.claude/settings.local.json'
    'node_modules/'
    '__pycache__/'
    'scratch/'
    'Thumbs.db'
    'Desktop.ini'
    '.DS_Store'
)
if ($Visibility -eq 'public') {
    $gitignoreLines += @(
        'PROGRESS.md'
        'SPEC.md'
        'DECISIONS.md'
        'BACKLOG.md'
        'docs/research/'
    )
}

$created = New-Object System.Collections.Generic.List[string]

function Save-ProjectFile {
    param([string]$RelativePath, [string]$Content)
    if ($Content -and -not $Content.EndsWith("`n")) { $Content += "`n" }
    $full = Join-Path $target $RelativePath
    Write-Utf8File -Path $full -Text $Content
    $created.Add($full)
}

if (-not (Test-Path -LiteralPath $target -PathType Container)) {
    New-Item -ItemType Directory -Path $target -Force | Out-Null
}

Save-ProjectFile 'AGENTS.md' (Format-Template $agentsTemplate $templateValues)
Save-ProjectFile 'CLAUDE.md' $claudeTemplate
Save-ProjectFile 'README.md' (Format-Template $readmeTemplate $templateValues)
Save-ProjectFile 'PROGRESS.md' (Format-Template $progressTemplate $templateValues)
Save-ProjectFile 'BACKLOG.md' $backlogTemplate
Save-ProjectFile '.gitignore' (($gitignoreLines -join "`n") + "`n")
Save-ProjectFile '.gitattributes' "* text=auto`n"
Save-ProjectFile 'tools/check.ps1' $checkTemplate
Save-ProjectFile '.claude/settings.json' (Format-Template $settingsTemplate $templateValues)
Save-ProjectFile 'docs/research/.gitkeep' ''
Save-ProjectFile 'docs/lessons.md' $lessonsTemplate

& git -C $target init -q -b main
if ($LASTEXITCODE -ne 0) {
    Stop-WithError "git init failed in $target"
}

if (-not $NoCommit) {
    & git -C $target add -A
    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "git add failed in $target"
    }
    & git -C $target commit -q -m 'chore: start project'
    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "git commit failed in $target. Set a git identity (user.name, user.email) or run with -NoCommit."
    }
}

$githubUrl = ''
if ($GitHub) {
    $visibilityFlag = if ($Visibility -eq 'public') { '--public' } else { '--private' }
    $ghOutput = & gh repo create "{{GITHUB_ACCOUNT}}/$Name" $visibilityFlag --source $target --remote origin --push 2>&1
    if ($LASTEXITCODE -ne 0) {
        [Console]::Error.WriteLine((($ghOutput | Out-String).Trim()))
        Stop-WithError "gh repo create failed for {{GITHUB_ACCOUNT}}/$Name"
    }
    $githubUrl = "https://github.com/{{GITHUB_ACCOUNT}}/$Name"
}

$hubWritten = $null
if (Test-Path -LiteralPath $hubDirFull -PathType Container) {
    $githubField = if ($githubUrl) { "github: $githubUrl" } else { 'github:' }
    $hubLines = @(
        '---'
        'type: project'
        'status: active'
        "date: $date"
        "repo: $target"
        $githubField
        'kind: tool'
        "hub_written: $timestamp"
        '---'
        ''
        "# $Name"
        ''
        '## Goal'
        ''
        $oneLinePurpose
        ''
        '## Status'
        ''
        'Project created; the scaffold exists and there is no code yet.'
        ''
        '## Next step'
        ''
        'Define the first concrete step.'
        ''
        '## Links'
        ''
        "- Code: file:///$($target -replace '\\', '/')"
    )
    if ($githubUrl) {
        $hubLines += "- GitHub: $githubUrl"
    }
    $hubLines += @(
        ''
        '## Timeline'
        ''
        "- $date $emDash project created"
    )
    Write-Utf8File -Path $hubFile -Text (($hubLines -join "`n") + "`n")
    $hubWritten = $hubFile
} else {
    Write-Output "WARNING: Hub directory not found, hub note skipped: $hubDirFull"
}

Write-Output $target
foreach ($path in $created) {
    Write-Output $path
}
if ($hubWritten) {
    Write-Output $hubWritten
}
Write-Output 'NEW-PROJECT: OK'
exit 0
