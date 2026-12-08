#Requires -Version 7.0
$ErrorActionPreference = 'Stop'

$failures = New-Object System.Collections.Generic.List[string]
$base = Join-Path ([System.IO.Path]::GetTempPath()) ('new-project-test-' + [guid]::NewGuid().ToString('N'))

function Add-Failure {
    param([string]$Message)
    $script:failures.Add($Message)
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { Add-Failure $Message }
}

function Invoke-NewProject {
    param([string[]]$Arguments)
    $text = & pwsh -NoProfile -File $scriptPath @Arguments 2>&1 | Out-String
    $code = $LASTEXITCODE
    [pscustomobject]@{ ExitCode = $code; Output = $text }
}

function Invoke-Check {
    param([string]$ProjectDir)
    $text = & pwsh -NoProfile -File (Join-Path $ProjectDir 'tools/check.ps1') 2>&1 | Out-String
    $code = $LASTEXITCODE
    [pscustomobject]@{ ExitCode = $code; Output = $text }
}

function Invoke-Git {
    param([string]$Repo, [string[]]$Arguments)
    $text = & git -C $Repo @Arguments 2>$null | Out-String
    $code = $LASTEXITCODE
    [pscustomobject]@{ ExitCode = $code; Output = $text.Trim() }
}

function Get-Snapshot {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $prefix = (Resolve-Path -LiteralPath $Path).Path
    return @(Get-ChildItem -LiteralPath $prefix -Recurse -Force | ForEach-Object {
        $_.FullName.Substring($prefix.Length)
    } | Sort-Object)
}

try {
    New-Item -ItemType Directory -Path $base -Force | Out-Null
    $scriptPath = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\scripts\new-project.ps1')).Path

    $env:GIT_AUTHOR_NAME = 'new-project-test'
    $env:GIT_AUTHOR_EMAIL = 'new-project-test@example.com'
    $env:GIT_COMMITTER_NAME = 'new-project-test'
    $env:GIT_COMMITTER_EMAIL = 'new-project-test@example.com'

    # A fake gh earlier in PATH proves that the script never calls gh without -GitHub.
    $shimDir = Join-Path $base 'shim'
    New-Item -ItemType Directory -Path $shimDir -Force | Out-Null
    $ghMarker = Join-Path $base 'gh-was-called.txt'
    $shim = "@echo off`r`necho called> `"$ghMarker`"`r`nexit /b 99`r`n"
    [System.IO.File]::WriteAllText((Join-Path $shimDir 'gh.cmd'), $shim, [System.Text.Encoding]::ASCII)
    $env:PATH = $shimDir + ';' + $env:PATH

    $root = Join-Path $base 'projects'
    $hub = Join-Path $base 'hub'
    New-Item -ItemType Directory -Path $hub -Force | Out-Null
    $today = Get-Date -Format 'yyyy-MM-dd'

    $expectedFiles = @(
        'AGENTS.md'
        'CLAUDE.md'
        'README.md'
        'PROGRESS.md'
        'BACKLOG.md'
        '.gitignore'
        '.gitattributes'
        'tools/check.ps1'
        '.claude/settings.json'
        'docs/research/.gitkeep'
        'docs/lessons.md'
    )

    # --- private project ---
    $privateName = 'sample-private'
    $privatePurpose = 'A private sample project for the test.'
    $r = Invoke-NewProject @('-Name', $privateName, '-Purpose', $privatePurpose, '-Visibility', 'private', '-Root', $root, '-HubDir', $hub)
    Assert-True ($r.ExitCode -eq 0) "private: script exit code $($r.ExitCode): $($r.Output.Trim())"

    $privateDir = Join-Path $root $privateName
    foreach ($rel in $expectedFiles) {
        Assert-True (Test-Path -LiteralPath (Join-Path $privateDir $rel) -PathType Leaf) "private: missing $rel"
    }
    Assert-True ($r.Output.Contains('NEW-PROJECT: OK')) 'private: output has no NEW-PROJECT: OK'
    Assert-True ($r.Output.Contains($privateDir)) 'private: output does not name the project folder'

    Assert-True (Test-Path -LiteralPath (Join-Path $privateDir '.git') -PathType Container) 'private: .git is missing'
    $branch = Invoke-Git $privateDir @('rev-parse', '--abbrev-ref', 'HEAD')
    Assert-True ($branch.Output -eq 'main') "private: branch is '$($branch.Output)', expected main"
    $commitCount = Invoke-Git $privateDir @('rev-list', '--count', 'HEAD')
    Assert-True ($commitCount.Output -eq '1') "private: expected 1 commit, got '$($commitCount.Output)'"
    $log = Invoke-Git $privateDir @('log', '--format=%s')
    Assert-True ($log.Output -eq 'chore: start project') "private: commit subject is '$($log.Output)'"
    $remotes = Invoke-Git $privateDir @('remote')
    Assert-True (-not $remotes.Output) "private: unexpected remote '$($remotes.Output)'"

    $agents = Get-Content -LiteralPath (Join-Path $privateDir 'AGENTS.md') -Raw
    Assert-True ($agents.Contains($privatePurpose)) 'private: AGENTS.md does not contain the purpose'
    Assert-True ($agents.Contains('pwsh -NoProfile -File tools/check.ps1')) 'private: AGENTS.md does not name the check command'
    Assert-True ($agents -match '(?i)replace or extend') 'private: AGENTS.md does not say to extend the check once there is code'
    foreach ($section in @('## Stack', '## Layout', '## Commands', '## Conventions', '## Troubleshooting')) {
        Assert-True ($agents.Contains($section)) "private: AGENTS.md misses $section"
    }

    $claudeLines = @(Get-Content -LiteralPath (Join-Path $privateDir 'CLAUDE.md'))
    Assert-True ($claudeLines.Count -gt 0 -and $claudeLines[0] -eq '@AGENTS.md') "private: CLAUDE.md first line is not @AGENTS.md"
    Assert-True (($claudeLines -join "`n").Contains('## Claude Code specifics')) 'private: CLAUDE.md misses Claude Code specifics'

    $progress = Get-Content -LiteralPath (Join-Path $privateDir 'PROGRESS.md') -Raw
    foreach ($section in @('## Current state', '## Next step', '## Open questions', '## Active files', '## Milestones and failed attempts')) {
        Assert-True ($progress.Contains($section)) "private: PROGRESS.md misses $section"
    }
    Assert-True ($progress.Contains($today)) "private: PROGRESS.md does not contain today's date"
    Assert-True ($progress -match '(?m)^---\s*$') 'private: PROGRESS.md has no --- separator line'

    $attributes = (Get-Content -LiteralPath (Join-Path $privateDir '.gitattributes') -Raw).Trim()
    Assert-True ($attributes -eq '* text=auto') "private: .gitattributes is '$attributes'"

    $settingsPath = Join-Path $privateDir '.claude/settings.json'
    $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
    Assert-True ($settings.'$schema' -eq 'https://json.schemastore.org/claude-code-settings.json') 'private: settings.json has the wrong $schema'
    $allow = @($settings.permissions.allow)
    Assert-True ($allow -contains 'Bash(pwsh -NoProfile -File tools/check.ps1)') 'private: settings.json misses the Bash check permission'
    Assert-True ($allow -contains 'PowerShell(pwsh -NoProfile -File tools/check.ps1)') 'private: settings.json misses the PowerShell check permission'

    $settingsBytes = [System.IO.File]::ReadAllBytes($settingsPath)
    $hasBom = $settingsBytes.Length -ge 3 -and $settingsBytes[0] -eq 0xEF -and $settingsBytes[1] -eq 0xBB -and $settingsBytes[2] -eq 0xBF
    Assert-True (-not $hasBom) 'private: settings.json starts with a UTF-8 BOM'

    $privateGitignorePath = Join-Path $privateDir '.gitignore'
    $privateGitignoreLines = @(Get-Content -LiteralPath $privateGitignorePath)

    $check = Invoke-Check $privateDir
    Assert-True ($check.ExitCode -eq 0) "private: check.ps1 exit code $($check.ExitCode) on the fresh project: $($check.Output.Trim())"
    Assert-True ($check.Output.Trim() -eq 'check: OK') "private: check.ps1 prints more than its summary line: $($check.Output.Trim())"

    # Red test: make x.key visible to git, then the check must fail.
    $withoutKeyRule = @($privateGitignoreLines | Where-Object { $_ -ne '*.key' })
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($privateGitignorePath, [string[]]$withoutKeyRule, $utf8)
    [System.IO.File]::WriteAllText((Join-Path $privateDir 'x.key'), 'placeholder', $utf8)
    $check = Invoke-Check $privateDir
    Assert-True ($check.ExitCode -eq 1) "private: check.ps1 exit code $($check.ExitCode) with a visible x.key, expected 1"
    Assert-True ($check.Output.Contains('x.key')) 'private: check.ps1 does not name x.key'
    $checkLines = @($check.Output -split "\r?\n" | Where-Object { $_.Trim() })
    Assert-True ($checkLines.Count -eq 2) "private: check.ps1 prints $($checkLines.Count) lines, expected one failure and one summary"
    Assert-True ($checkLines[-1] -like 'check: FAILED*') "private: check.ps1 summary is '$($checkLines[-1])'"

    # Red test: a missing scaffold file must fail too.
    Move-Item -LiteralPath (Join-Path $privateDir 'PROGRESS.md') -Destination (Join-Path $privateDir 'PROGRESS.md.bak')
    $check = Invoke-Check $privateDir
    Assert-True ($check.ExitCode -eq 1) "private: check.ps1 exit code $($check.ExitCode) with PROGRESS.md missing, expected 1"
    Assert-True ($check.Output.Contains('PROGRESS.md is missing')) 'private: check.ps1 does not report the missing PROGRESS.md'
    Move-Item -LiteralPath (Join-Path $privateDir 'PROGRESS.md.bak') -Destination (Join-Path $privateDir 'PROGRESS.md')

    Remove-Item -LiteralPath (Join-Path $privateDir 'x.key') -Force
    [System.IO.File]::WriteAllLines($privateGitignorePath, [string[]]$privateGitignoreLines, $utf8)
    $check = Invoke-Check $privateDir
    Assert-True ($check.ExitCode -eq 0) "private: check.ps1 exit code $($check.ExitCode) after restoring the .gitignore, expected 0"

    # --- public project ---
    $publicName = 'sample-public'
    $r = Invoke-NewProject @('-Name', $publicName, '-Purpose', 'A public sample project for the test.', '-Visibility', 'public', '-Root', $root, '-HubDir', $hub)
    Assert-True ($r.ExitCode -eq 0) "public: script exit code $($r.ExitCode): $($r.Output.Trim())"
    $publicDir = Join-Path $root $publicName
    foreach ($rel in $expectedFiles) {
        Assert-True (Test-Path -LiteralPath (Join-Path $publicDir $rel) -PathType Leaf) "public: missing $rel"
    }

    $publicGitignoreLines = @(Get-Content -LiteralPath (Join-Path $publicDir '.gitignore'))
    $expectedExtra = @('PROGRESS.md', 'SPEC.md', 'DECISIONS.md', 'BACKLOG.md', 'docs/research/')
    $extra = @($publicGitignoreLines | Where-Object { $privateGitignoreLines -notcontains $_ })
    $missing = @($privateGitignoreLines | Where-Object { $publicGitignoreLines -notcontains $_ })
    Assert-True ($extra.Count -eq $expectedExtra.Count) "public: .gitignore has $($extra.Count) extra lines, expected $($expectedExtra.Count)"
    foreach ($line in $expectedExtra) {
        Assert-True ($extra -contains $line) "public: .gitignore misses the public line '$line'"
    }
    Assert-True ($missing.Count -eq 0) "public: .gitignore drops base lines: $($missing -join ', ')"
    Assert-True ($publicGitignoreLines.Count -eq $privateGitignoreLines.Count + $expectedExtra.Count) 'public: .gitignore differs by more than the public lines'

    $trackedOutput = (Invoke-Git $publicDir @('ls-files')).Output
    $tracked = @($trackedOutput -split "\r?\n" | Where-Object { $_ })
    Assert-True ($tracked -contains 'AGENTS.md') 'public: AGENTS.md is not tracked'
    Assert-True ($tracked -notcontains 'PROGRESS.md') 'public: PROGRESS.md should be gitignored'
    Assert-True ($tracked -notcontains 'BACKLOG.md') 'public: BACKLOG.md should be gitignored'
    Assert-True ($tracked -notcontains 'docs/research/.gitkeep') 'public: docs/research/.gitkeep should be gitignored'

    # --- vault hub ---
    $hubFile = Join-Path $hub "$privateName.md"
    Assert-True (Test-Path -LiteralPath $hubFile -PathType Leaf) 'hub: note is missing'
    $hubText = Get-Content -LiteralPath $hubFile -Raw
    foreach ($section in @('## Goal', '## Status', '## Next step', '## Links', '## Timeline')) {
        Assert-True ($hubText.Contains($section)) "hub: misses $section"
    }
    foreach ($field in @('type: project', 'status: active', 'kind: tool', 'hub_written: ')) {
        Assert-True ($hubText.Contains($field)) "hub: misses the field '$field'"
    }
    Assert-True ($hubText.Contains("date: $today")) "hub: misses today's date"
    Assert-True ($hubText.Contains("repo: $privateDir")) 'hub: misses the repository path'
    Assert-True ($hubText.Contains('file:///')) 'hub: misses the file link'
    Assert-True ($hubText.Contains([string][char]0x2014)) 'hub: misses the em dash'
    Assert-True ($hubText.Contains('project created')) 'hub: misses the timeline line'
    $hubLines = @($hubText -split "\r?\n")
    Assert-True ($hubLines -contains 'github:') 'hub: misses the empty github field'

    # --- refusals write nothing ---
    $existingDir = Join-Path $root 'existing-folder'
    New-Item -ItemType Directory -Path $existingDir -Force | Out-Null
    $sentinel = Join-Path $existingDir 'keep.txt'
    [System.IO.File]::WriteAllText($sentinel, 'keep', $utf8)
    $takenHub = Join-Path $hub 'hub-taken.md'
    [System.IO.File]::WriteAllText($takenHub, 'existing', $utf8)

    $rootBefore = Get-Snapshot $root
    $hubBefore = Get-Snapshot $hub

    $r = Invoke-NewProject @('-Name', 'Bad_Name', '-Purpose', 'x', '-Root', $root, '-HubDir', $hub)
    Assert-True ($r.ExitCode -eq 1) "bad name: exit code $($r.ExitCode), expected 1"
    Assert-True ($r.Output -match 'ERROR') 'bad name: no clear error message'

    $r = Invoke-NewProject @('-Name', 'UPPER', '-Purpose', 'x', '-Root', $root, '-HubDir', $hub)
    Assert-True ($r.ExitCode -eq 1) "uppercase name: exit code $($r.ExitCode), expected 1"

    $r = Invoke-NewProject @('-Name', 'existing-folder', '-Purpose', 'x', '-Root', $root, '-HubDir', $hub)
    Assert-True ($r.ExitCode -eq 1) "non-empty folder: exit code $($r.ExitCode), expected 1"
    Assert-True ($r.Output -match 'not empty') 'non-empty folder: the error does not say the folder is not empty'

    $r = Invoke-NewProject @('-Name', 'hub-taken', '-Purpose', 'x', '-Root', $root, '-HubDir', $hub)
    Assert-True ($r.ExitCode -eq 1) "existing hub: exit code $($r.ExitCode), expected 1"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'hub-taken'))) 'existing hub: the project folder was created'

    $rootAfter = Get-Snapshot $root
    $hubAfter = Get-Snapshot $hub
    Assert-True (@(Compare-Object $rootBefore $rootAfter).Count -eq 0) 'refusals: the project root changed'
    Assert-True (@(Compare-Object $hubBefore $hubAfter).Count -eq 0) 'refusals: the hub folder changed'
    Assert-True ((Get-Content -LiteralPath $sentinel -Raw) -eq 'keep') 'refusals: the sentinel file changed'
    Assert-True ((Get-Content -LiteralPath $takenHub -Raw) -eq 'existing') 'refusals: the existing hub note changed'

    # --- missing hub directory: create the project, warn, write no hub ---
    $missingHubDir = Join-Path $base 'no-such-hub'
    $r = Invoke-NewProject @('-Name', 'without-hub', '-Purpose', 'x', '-Root', $root, '-HubDir', $missingHubDir)
    Assert-True ($r.ExitCode -eq 0) "missing hub dir: exit code $($r.ExitCode), expected 0: $($r.Output.Trim())"
    Assert-True ($r.Output.Contains('WARNING')) 'missing hub dir: no warning'
    Assert-True (-not (Test-Path -LiteralPath $missingHubDir)) 'missing hub dir: the script created the hub folder'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'without-hub') -PathType Container) 'missing hub dir: the project was not created'

    # --- -NoCommit ---
    $r = Invoke-NewProject @('-Name', 'no-commit', '-Purpose', 'x', '-Root', $root, '-HubDir', $hub, '-NoCommit')
    Assert-True ($r.ExitCode -eq 0) "no-commit: exit code $($r.ExitCode): $($r.Output.Trim())"
    $noCommitDir = Join-Path $root 'no-commit'
    Assert-True (Test-Path -LiteralPath (Join-Path $noCommitDir '.git') -PathType Container) 'no-commit: no git repository'
    $head = Invoke-Git $noCommitDir @('rev-parse', 'HEAD')
    Assert-True ($head.ExitCode -ne 0) 'no-commit: the repository has a commit'
    Assert-True (Test-Path -LiteralPath (Join-Path $hub 'no-commit.md') -PathType Leaf) 'no-commit: the hub note is missing'

    Assert-True (-not (Test-Path -LiteralPath $ghMarker)) 'the script called gh without -GitHub'
}
catch {
    Add-Failure ("unexpected error: " + $_.Exception.Message)
}
finally {
    Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Output "FAIL: $failure" }
    Write-Output ("new-project tests: FAILED ({0} failure(s))" -f $failures.Count)
    exit 1
}

Write-Output 'new-project tests: OK'
exit 0
