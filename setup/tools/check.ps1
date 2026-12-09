<#
setup/tools/check.ps1 - the repo's own check command. CI runs exactly this.

Parts:
  1. PSScriptAnalyzer (severity ParseError and Error) over the repo-authored PowerShell:
     setup/**, install.ps1, tests/**.
     The mirror folders (home/, vault/, dev/) are EXCLUDED: they hold exported live content,
     and "fixing" style there would change the live system - the hook suites check that
     content instead.
     ParseError is asked for explicitly: it is a severity of its own and "-Severity Error"
     alone leaves a file that does not parse unreported (measured 2026-10-14).
  2. Pester (pinned 5.9.1) over tests/.
  3. The guard test suites from the rendered tree: the mirror folders are rendered into
     tests/_tmp with fixed DUMMY values (no personal data in the repo; HOME and the documents
     parent come from the RUNNING user at check time, because the onedrive guard computes its
     exemption list from the real user profile - a static dummy would fail one case).
     Every suite then runs against the rendered hook copies.
     test-add-to-archive.ps1 is NOT run here: it needs the real archive machine and runs
     in the acceptance run (verify-all) against the live system.

  pwsh setup/tools/check.ps1
  switches for debugging: -SkipAnalyzer -SkipPester -SkipHooks

Output: one line per part on the console, plus the detail of anything that failed; the full
output (every Pester test, every guard suite case) goes to -LogPath, by default
<WorkDir>\check.log. -Verbose restores the long output. Last line CHECK-OK or CHECK: ERRORS.
Exit 0/1.
ASCII-only on purpose (same reason as install.ps1).
#>
[CmdletBinding()]
param(
    [switch]$SkipAnalyzer,
    [switch]$SkipPester,
    [switch]$SkipHooks,
    # only these test files (names like Fetch.Tests.ps1) - the partial check while working
    [string[]]$TestFile = @(),
    # how many test files and guard suites run at the same time
    [int]$Jobs = [Math]::Max(2, [Environment]::ProcessorCount - 4),
    # only what the uncommitted changes touch: analyzer on the changed scripts, the test files that
    # changed or name a changed file, the guard suites only when a hook or suite changed
    [switch]$Changed,
    [string]$WorkDir,
    # where the full output goes; the default sits in the same per-run folder as the render, and
    # the acceptance run points it at the task folder so a report can find it
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'
$setupDir = Split-Path -Parent $PSScriptRoot          # setup/
$repoRoot = Split-Path -Parent $setupDir              # the repo
if (-not $WorkDir) { $WorkDir = Join-Path $repoRoot 'tests\_tmp\check' }
if (-not $LogPath) { $LogPath = Join-Path $WorkDir 'check.log' }
$errorCount = 0

# --- output: one summary line per part on the console, everything in the log ------------------
# Owner's order (agent-upgrade-task.md, Part 4.1), the same rule as verify-all.ps1: a green run
# prints one line per part and the detail of what failed; the full output - every part, every
# Pester test, every guard suite - goes to -LogPath. `-Verbose` restores the old output, and with
# it Pester's own per-test listing.
$verboseOutput = ($VerbosePreference -ne 'SilentlyContinue')
$log = $null
try {
    # the folder may not exist yet: -WorkDir is created by the first check that needs it, and a
    # StreamWriter on a missing folder throws (measured: the first run of this version wrote no
    # log at all, and only the "full output:" line said where one was expected)
    $logDir = Split-Path -Parent $LogPath
    if ($logDir -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    $log = New-Object System.IO.StreamWriter($LogPath, $false, (New-Object System.Text.UTF8Encoding($false)))
    $log.AutoFlush = $true
} catch { $log = $null }
function Write-Log([string]$line) { if ($null -ne $script:log) { try { $script:log.WriteLine($line) } catch { } } }
function Write-Both([string]$line) { Write-Log $line; Write-Host $line }
function Close-Log { if ($null -ne $script:log) { try { $script:log.Flush(); $script:log.Close() } catch { }; $script:log = $null } }

. (Join-Path $setupDir 'lib/manifest.ps1')
. (Join-Path $setupDir 'lib/platform.ps1')
. (Join-Path $setupDir 'lib/placeholders.ps1')
$checkOs = Get-PlatformId

$changedFiles = @()
if ($Changed) {
    $changedFiles = @(& git -C $repoRoot -c core.quotePath=false diff --name-only HEAD) +
        @(& git -C $repoRoot -c core.quotePath=false ls-files --others --exclude-standard)
    # a file is known to a test by its name; SKILL.md and README.md by their folder
    $keys = @($changedFiles | ForEach-Object {
        $leaf = Split-Path $_ -Leaf
        if ($leaf -in 'SKILL.md', 'README.md') { Split-Path (Split-Path $_ -Parent) -Leaf } else { $leaf }
    } | Where-Object { $_ } | Sort-Object -Unique)
    $TestFile = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'tests') -Filter '*.Tests.ps1' -File | Where-Object {
        $text = [IO.File]::ReadAllText($_.FullName)
        ($changedFiles -contains ('tests/' + $_.Name)) -or @($keys | Where-Object { $text.Contains($_) }).Count -gt 0
    } | ForEach-Object Name)
    if ($TestFile.Count -eq 0) { $SkipPester = $true }
    if (-not @($changedFiles -match '^home/\.claude/(hooks|setup)/')) { $SkipHooks = $true }
    if (-not @($changedFiles -match '\.ps1$')) { $SkipAnalyzer = $true }
    Write-Both ('== changed: ' + $changedFiles.Count + ' file(s), test files: ' + $(if ($TestFile.Count) { $TestFile -join ', ' } else { 'none' }) + ' ==')
}

# --- 1. PSScriptAnalyzer -----------------------------------------------------
if (-not $SkipAnalyzer) {
    Write-Both '== PSScriptAnalyzer (severity ParseError and Error) =='
    if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) { Install-Module PSScriptAnalyzer -Scope CurrentUser -Force -Repository PSGallery }
    Import-Module PSScriptAnalyzer -ErrorAction Stop
    # the mirror folders hold exported live content, not repo-authored code (see the header)
    $mirrorDirs = @(Get-MirrorFolder | ForEach-Object { (Join-Path $repoRoot ($_.RepoRel -replace '/', '\')) })
    $files = Get-ChildItem -LiteralPath $repoRoot -Recurse -File -Filter '*.ps1' |
        Where-Object { $f = $_; -not ($mirrorDirs | Where-Object { $f.FullName -like ($_ + '\*') }) } |
        Where-Object { $_.FullName -notlike (Join-Path $repoRoot 'tests\_tmp\*') } |
        Where-Object { $_.FullName -notlike '*\.git\*' }
    if ($Changed) { $files = @($files | Where-Object { $changedFiles -contains ($_.FullName.Substring($repoRoot.Length + 1) -replace '\\', '/') }) }
    $issues = @()
    # ParseError is a severity of its own, and "-Severity Error" alone does NOT include it.
    # Measured 2026-10-14: a hash literal missing its "=" in setup/platform/linux.ps1 stayed
    # invisible to this step (severity ParseError) and only CI on Linux noticed, because only
    # Linux loads that file. Parse errors belong in the list a check calls an error.
    # runs beside the tests; its result is judged further down
    $analyzerJob = Start-ThreadJob -ArgumentList (, @($files | ForEach-Object { $_.FullName })) -ScriptBlock {
        param($paths)
        # a file the analyzer chokes on must not read as "no findings"
        $ErrorActionPreference = 'Stop'
        Import-Module PSScriptAnalyzer -ErrorAction Stop
        foreach ($p in $paths) { Invoke-ScriptAnalyzer -Path $p -Severity ParseError, Error }
    }
}

# --- 2. Pester ---------------------------------------------------------------
# defined here, run (dot-sourced) once the guard suites are on their way, so both overlap
$pesterPart = {
    Write-Both '== Pester (tests/) =='
    if (-not (Get-Module -ListAvailable Pester | Where-Object { $_.Version -eq '5.9.1' })) {
        Install-Module Pester -RequiredVersion 5.9.1 -Scope CurrentUser -Force -Repository PSGallery -SkipPublisherCheck
    }
    # Each test file runs in a process of its own, several at once, with its own scratch folder
    # below $WorkDir (two files, or two runs at the same time, must not share an install target).
    # The log gets one line per test, the console the count and the failures.
    # the slowest files start first, otherwise one of them starts last and the run waits for it
    $slow = @('Video', 'Image', 'LifeOsMorning', 'Look', 'HubReminder', 'Install', 'VerifyAllRoot')
    $testFiles = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'tests') -Filter '*.Tests.ps1' -File |
        Sort-Object @{ Expression = { $i = $slow.IndexOf(($_.Name -replace '\.Tests\.ps1$', '')); if ($i -lt 0) { 99 } else { $i } } }, Name)
    # `pwsh -File ... -TestFile a,b` arrives as one string
    $TestFile = @($TestFile | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
    foreach ($name in @($TestFile | Where-Object { $testFiles.Name -notcontains $_ })) {
        Write-Both ('  FAILED  no such test file: ' + $name); $errorCount++
    }
    if ($TestFile.Count -gt 0) { $testFiles = @($testFiles | Where-Object { $TestFile -contains $_.Name }) }
    $resultDir = Join-Path $WorkDir 'pester'
    if (Test-Path -LiteralPath $resultDir) { Remove-Item -LiteralPath $resultDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $resultDir | Out-Null
    $runner = Join-Path $PSScriptRoot 'run-test-file.ps1'
    $ran = @($testFiles | ForEach-Object -ThrottleLimit $Jobs -Parallel {
        $json = Join-Path $using:resultDir ($_.BaseName + '.json')
        $own = Join-Path $using:WorkDir ('t\' + $_.BaseName.Replace('.Tests', ''))
        $out = (& pwsh -NoProfile -File $using:runner -TestFile $_.FullName -ResultPath $json -WorkDir $own 2>&1 | Out-String)
        [pscustomobject]@{ Name = $_.Name; Json = $json; Out = $out }
    })
    $passed = 0; $failed = 0; $skipped = 0
    foreach ($t in @($ran | Sort-Object Name)) {
        if (-not (Test-Path -LiteralPath $t.Json)) {
            Write-Both ('  FAILED  ' + $t.Name + ': no result - ' + $t.Out.Trim()); $failed++; continue
        }
        $r = [IO.File]::ReadAllText($t.Json) | ConvertFrom-Json
        Write-Log ('  == ' + $t.Name + '  ' + $r.seconds + ' s')
        foreach ($l in @($r.info) + @($r.tests)) { Write-Log ('  ' + $l) }
        foreach ($l in @($r.failures)) { Write-Both ('  FAILED  ' + $l) }
        if (($r.passed + $r.failed + $r.skipped + $r.broken) -eq 0) { Write-Both ('  FAILED  ' + $t.Name + ': no test ran'); $failed++ }
        $passed += $r.passed; $skipped += $r.skipped
        $failed += $(if ($r.failed -eq 0 -and $r.broken -gt 0) { $r.broken } else { $r.failed })
    }
    $count = 'PESTER: ' + $passed + ' passed, ' + $failed + ' failed, ' + $skipped + ' skipped'
    Write-Host ('  ' + $count) -ForegroundColor $(if ($failed -gt 0) { 'Red' } else { 'Green' })
    Write-Log ('  ' + $count)
    $errorCount += $failed
    if ($passed -eq 0) { Write-Host '  PESTER: no test ran - that counts as an error' -ForegroundColor Red; $errorCount++ }
}

# --- 3. docs freshness --------------------------------------------------------
Write-Both '== docs current (components.md from the manifest) =='
$null = & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'generate-docs.ps1') -Check
if ($LASTEXITCODE -ne 0) { Write-Both '  docs/components.md is outdated - run setup/tools/generate-docs.ps1'; $errorCount++ }
else { Write-Both '  COMPONENTS-OK' }

# --- 4. guard suites from the rendered tree ----------------------------------
if (-not $SkipHooks) {
    Write-Both '== guard suites (from the rendered tree, dummy values) =='
    $renderDir = Join-Path $WorkDir 'render'
    if (Test-Path -LiteralPath $renderDir) { Remove-Item -LiteralPath $renderDir -Recurse -Force }
    # folder names only, joined at runtime - never a literal path in the repo
    $syncDirName = 'OneDrive'
    $docsDirName = 'Dokumente'
    # HOME is the RUNNING user, not a literal: the onedrive guard computes its exemption list
    # from the real profile, and a static dummy would fail one of its cases.
    # VAULT and DEV keep a fixed, drive-root shape because the guards under test carry path
    # patterns written for it (onedrive-guard.ps1 matches "<drive>:/PersonalOS/outbox"). They
    # are strings the render is fed with, not an assumption of this script - the platform
    # rules live in setup/lib/platform.ps1 and the mirror folders.
    $dummyRoots = @{
        HOME      = Get-PlatformHome
        DOCUMENTS = Join-Path (Get-PlatformHome) (Join-Path $syncDirName $docsDirName)
        VAULT     = 'C:\PersonalOS'
        DEV       = 'C:\Dev'
    }
    $dummyCfg = @{
        user_name        = 'Vera Beispiel'
        user_given       = 'Vera'
        user_family      = 'Beispiel'
        github_account   = 'example-user'
        b2_bucket        = 'example-kopia-backup'
        archive_dir_name = 'Dokumentenarchiv'
        morning_time     = '07:00'
        backup_time      = '12:30'
    }
    # the placeholder map of the system this check runs on: the rendered tree must be what
    # install.ps1 would write here, so {{PWSH_HOST}} is pwsh on macOS/Linux
    $map = Get-PlaceholderMap -Roots $dummyRoots -ConfigValues $dummyCfg -Os $checkOs
    $map['{{INSTALL_DATE}}'] = '2026-01-01'
    $map['{{USER_SID}}'] = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
    $map['{{START_BOUNDARY}}'] = '2026-01-01T07:00:00+01:00'
    $binExt = @('.png', '.jpg', '.jpeg', '.gif', '.ico', '.pdf', '.zip', '.pyc')
    # every mirror folder is rendered into a tree shaped like the TARGET (HOME/, DOCUMENTS/,
    # VAULT/, DEV/) - that is what the guard suites expect next to themselves.
    foreach ($mirror in (Get-MirrorFolder)) {
        $src = Join-Path $repoRoot ($mirror.RepoRel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $src)) { continue }
        foreach ($f in (Get-ChildItem -LiteralPath $src -Recurse -File -Force)) {
            $rel = $f.FullName.Substring($src.Length).TrimStart('\', '/')
            if ($mirror.Skip.Count -gt 0) {
                $top = ($rel -split '\\')[0]
                if ($mirror.Skip -contains $top) { continue }
            }
            $dest = Join-Path (Join-Path $renderDir $mirror.Target) $rel
            New-Item -ItemType Directory -Force -Path (Split-Path $dest -Parent) | Out-Null
            if ($binExt -contains $f.Extension.ToLowerInvariant()) { Copy-Item -LiteralPath $f.FullName -Destination $dest -Force; continue }
            $text = Expand-Placeholders ([IO.File]::ReadAllText($f.FullName)) $map
            [IO.File]::WriteAllText($dest, $text, (New-Object Text.UTF8Encoding($false)))
        }
    }
    Write-Host ('  rendered to ' + $renderDir)
    # Which suites can run on which system (task decision D10: "Windows-specific cases are
    # tagged and skipped elsewhere with a reason"). The reason is printed, so a skipped suite
    # is visible in the output instead of quietly missing.
    $suites = @(
        [pscustomobject]@{ Name = 'test-block-dangerous.ps1';    Os = @('windows'); Why = 'its cases are Windows command lines (cmd /c, %TEMP%, C:\...\Temp) and the guard under test is the live Windows text - measured 2026-10-14 in CI: 9 of 120 cases cannot hold on Linux' }
        [pscustomobject]@{ Name = 'test-block-dangerous-51.ps1'; Os = @('windows'); Why = 'it starts Windows PowerShell 5.1, which exists on Windows only' }
        [pscustomobject]@{ Name = 'test-downloads-guard.ps1';    Os = @('windows'); Why = 'its cases build <home>\Downloads\... paths, which are Windows text; the guard under test is the live Windows file (measured 2026-10-14 in CI: 27 cases cannot hold on Linux)' }
        [pscustomobject]@{ Name = 'test-archive-guard.ps1';      Os = @('windows', 'macos', 'linux'); Why = '' }
        [pscustomobject]@{ Name = 'test-onedrive-guard.ps1';     Os = @('windows'); Why = 'the guard recognizes the wide globs of a Windows profile; on macOS/Linux its detection is stricter and blocks cases its suite expects to pass (measured 2026-10-14 in CI: 40 of 191 cases)' }
        [pscustomobject]@{ Name = 'test-trifecta-guard.ps1';     Os = @('windows', 'macos', 'linux'); Why = '' }
        [pscustomobject]@{ Name = 'test-session-check.ps1';      Os = @('windows', 'macos', 'linux'); Why = '' }
        [pscustomobject]@{ Name = 'test-no-license-files.ps1';   Os = @('windows', 'macos', 'linux'); Why = '' }
        [pscustomobject]@{ Name = 'test-batch-run.ps1';          Os = @('windows', 'macos', 'linux'); Why = '' }
        [pscustomobject]@{ Name = 'test-skill-usage.ps1';        Os = @('windows', 'macos', 'linux'); Why = '' }
    )
    # the suites run side by side; their results are judged afterwards, in the order of the list
    $testDir = Join-Path $renderDir 'HOME/.claude/setup/tests'
    $suiteJob = $suites | Where-Object { $_.Os -contains $checkOs -and (Test-Path -LiteralPath (Join-Path $testDir $_.Name)) } |
        ForEach-Object -AsJob -ThrottleLimit $Jobs -Parallel {
            $out = (& pwsh -NoProfile -File (Join-Path $using:testDir $_.Name) 2>&1 | Out-String)
            [pscustomobject]@{ Name = $_.Name; Out = $out; Exit = $LASTEXITCODE }
        }
}

if (-not $SkipPester) { . $pesterPart }

if (-not $SkipAnalyzer) {
    Write-Both '== PSScriptAnalyzer result =='
    $issues = @(Receive-Job -Job $analyzerJob -Wait -AutoRemoveJob -ErrorAction Stop)
    foreach ($i in $issues) { Write-Both ('  ' + $i.ScriptName + ':' + $i.Line + '  ' + $i.RuleName + '  ' + $i.Message) }
    if ($issues.Count -eq 0) { Write-Host '  ANALYZER-OK (0 errors)' -ForegroundColor Green; Write-Log '  ANALYZER-OK (0 errors)' }
    else { Write-Host ('  ANALYZER: ' + $issues.Count + ' errors') -ForegroundColor Red; Write-Log ('  ANALYZER: ' + $issues.Count + ' errors'); $errorCount += $issues.Count }
}

if (-not $SkipHooks) {
    $suiteRuns = @{}
    Receive-Job -Job $suiteJob -Wait -AutoRemoveJob | ForEach-Object { $suiteRuns[$_.Name] = $_ }
    foreach ($suite in $suites) {
        if ($suite.Os -notcontains $checkOs) {
            Write-Host ('  SKIP  ' + $suite.Name + '  (not for ' + $checkOs + ': ' + $suite.Why + ')') -ForegroundColor DarkGray
            continue
        }
        if (-not $suiteRuns.ContainsKey($suite.Name)) { Write-Host ('  ' + $suite.Name + ': MISSING') -ForegroundColor Red; $errorCount++; continue }
        $out = $suiteRuns[$suite.Name].Out
        # measured formats: "Errors: 0 of 120" / "0 errors" / "0 failed" - exit code decides too.
        # The number and its word stay on ONE line: with \s+ a case name ending in a digit ("...UTF-8")
        # plus the blank line before the summary read as "8 ... errors", so a suite that passed was
        # reported as an error (measured 2026-10-16 against the umlaut case in test-block-dangerous).
        $ok = ($suiteRuns[$suite.Name].Exit -eq 0) -and ($out -match '(?m)(Errors:[^\S\r\n]*0\b|\b0 (failed|errors)\b)') -and ($out -notmatch '(?m)(Errors:[^\S\r\n]*[1-9]\d*\b|[1-9]\d*[^\S\r\n]+(failed|errors)\b)')
        # The suite prints one line per case. The log keeps all of them; the console keeps the
        # suite's own count line, and for a failure the failing cases.
        Write-Log ('  == ' + $suite.Name)
        foreach ($l in ($out -split "`r?`n")) { if ($l.Trim() -ne '') { Write-Log ('     ' + $l) } }
        if ($ok) {
            $line = ($out -split "`n" | Where-Object { $_ -match '(errors|failed)' } | Select-Object -Last 1).Trim()
            Write-Host ('  OK    ' + $suite.Name + '  ' + $line) -ForegroundColor Green
            Write-Log ('  OK    ' + $suite.Name + '  ' + $line)
        }
        else {
            Write-Host ('  ERROR ' + $suite.Name) -ForegroundColor Red
            Write-Host ($out -split "`n" | Where-Object { $_ -match 'FAIL' } | Select-Object -First 8 | ForEach-Object { '    ' + $_ }) -ForegroundColor Red
            Write-Host ($out -split "`n" | Select-Object -Last 4 | ForEach-Object { '    ' + $_ }) -ForegroundColor Red
            Write-Log ('  ERROR ' + $suite.Name)
            $errorCount++
        }
    }
}

Write-Host ''
Write-Both ('full output: ' + $LogPath)
# The verdict stays the LAST line, so a reader (and verify-all's check 5) can take the tail.
if ($errorCount -gt 0) { Write-Host ('CHECK: ' + $errorCount + ' errors') -ForegroundColor Red; Write-Log ('CHECK: ' + $errorCount + ' errors'); Close-Log; exit 1 }
Write-Host 'CHECK-OK' -ForegroundColor Green
Write-Log 'CHECK-OK'
Close-Log
exit 0
