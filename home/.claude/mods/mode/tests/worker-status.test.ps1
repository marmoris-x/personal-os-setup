# Status test of scripts/deepseek-worker.ps1 (no API call): a fake "claude" prints canned stream-json and the
# worker's RESULT line must say the right status. Run:  pwsh -NoProfile -File worker-status.test.ps1 [-Script <path>]
# Prints only failures plus one summary line; exit 1 on any failure. ASCII only.
param([string]$Script = (Join-Path $HOME '.claude\scripts\deepseek-worker.ps1'))
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("ds-status-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $root, (Join-Path $root 'proj\.git'), (Join-Path $root 'logs'), (Join-Path $root 'wt') | Out-Null
$utf8 = New-Object Text.UTF8Encoding $false
# The worker prints UTF-8; read it as UTF-8 (the status text "keine Aenderung" has an umlaut).
try { [Console]::OutputEncoding = $utf8 } catch { }

# A fake profile: only the shape the worker checks (long token, DeepSeek URL). Not a real key.
$prof = Join-Path $root 'profile.json'
[IO.File]::WriteAllText($prof, '{"env":{"ANTHROPIC_AUTH_TOKEN":"fake-token-for-the-status-test-0000","ANTHROPIC_BASE_URL":"https://api.deepseek.com/anthropic"}}', $utf8)

function J($o) { $o | ConvertTo-Json -Compress -Depth 8 }
$init = J @{ type = 'system'; subtype = 'init'; model = 'fake'; tools = @('Read', 'Glob', 'Grep'); plugins = @() }
$grep = J @{ type = 'assistant'; message = @{ content = @(@{ type = 'tool_use'; name = 'Grep'; input = @{ pattern = 'x' } }) } }
$res = { param($text, $err) J @{ type = 'result'; subtype = 'success'; is_error = $err; result = $text; num_turns = 1; permission_denials = @() } }

$cases = @(
  @{ name = 'ok';         lines = @($init, $grep, (& $res 'found it in a.txt' $false));                          want = 'RESULT: ok '; code = 0 },
  @{ name = 'notool';     lines = @($init, (& $res 'I did not search' $false));                                  want = 'RESULT: partial (no read/search tool ran)'; code = 1 },
  @{ name = 'empty';      lines = @($init, $grep, (& $res '' $false));                                           want = 'RESULT: partial (empty answer)'; code = 1 },
  @{ name = 'err402';     lines = @($init, (& $res 'API Error: 402 Insufficient Balance (request_id: abc-1)' $true)); want = 'RESULT: error: 402 Insufficient Balance |'; code = 1 },
  @{ name = 'err401flag'; lines = @($init, $grep, (& $res 'API Error: 401 Authentication Fails' $false));       want = 'RESULT: error: 401 Authentication Fails |'; code = 1 }
)

# Write jobs (Teil D): a real throwaway repo; the fake claude changes a file in its working folder (the worktree) or not.
$projw = Join-Path $root 'projw'
New-Item -ItemType Directory -Force -Path $projw | Out-Null
& git -C $projw init -q 2>&1 | Out-Null
& git -C $projw config user.email 't@example.invalid'; & git -C $projw config user.name 'status test'
[IO.File]::WriteAllText((Join-Path $projw 'a.txt'), "one`n", $utf8)
& git -C $projw add -A 2>&1 | Out-Null
& git -C $projw commit -q -m init 2>&1 | Out-Null
$noChange = 'keine ' + [char]0xC4 + 'nderung'
$cases += @(
  @{ name = 'wchange';   write = $true; touch = $true;  lines = @($init, $grep, (& $res 'edited a.txt' $false));         want = 'RESULT: ok |'; code = 0 },
  @{ name = 'wnochange'; write = $true; touch = $false; lines = @($init, $grep, (& $res 'looked, changed nothing' $false)); want = ('RESULT: partial (' + $noChange + ')'); code = 1 }
)

$fail = 0
foreach ($c in $cases) {
  $dir = Join-Path $root $c.name
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  [IO.File]::WriteAllText((Join-Path $dir 'fixture.jsonl'), (($c.lines -join "`r`n") + "`r`n"), $utf8)
  # `more` drains stdin so the worker's write never hits a closed pipe.
  $touchLine = if ($c.touch) { "echo changed>a.txt`r`n" } else { '' }
  [IO.File]::WriteAllText((Join-Path $dir 'fake-claude.cmd'), "@echo off`r`nmore >nul`r`n$touchLine" + "type `"%~dp0fixture.jsonl`"`r`n", [Text.Encoding]::ASCII)
  if ($c.write) {
    $out = & pwsh -NoProfile -File $Script -Project $projw -TestCommand 'true' -Task 'edit' -Name ("t-" + $c.name) `
      -LogRoot (Join-Path $root 'logs') -WorktreeRoot (Join-Path $root 'wt') -ProfilePath $prof -ClaudeExe (Join-Path $dir 'fake-claude.cmd') 2>&1 | Out-String
  } else {
    $out = & pwsh -NoProfile -File $Script -Project (Join-Path $root 'proj') -ReadOnly -Task 'search' -Name ("t-" + $c.name) `
      -LogRoot (Join-Path $root 'logs') -WorktreeRoot (Join-Path $root 'wt') -ProfilePath $prof -ClaudeExe (Join-Path $dir 'fake-claude.cmd') 2>&1 | Out-String
  }
  $code = $LASTEXITCODE
  $line = ($out -split "`r?`n" | Where-Object { $_ -like 'RESULT:*' } | Select-Object -Last 1)
  if (-not $line -or -not $line.StartsWith($c.want) -or $code -ne $c.code) {
    $fail++
    Write-Host ("FAIL {0}: want '{1}' exit {2}; got '{3}' exit {4}" -f $c.name, $c.want, $c.code, $line, $code)
  }
}
# Effort isolation (Teil D, point 5): what a claude-ds session leaves behind (CLAUDE_CODE_EFFORT_LEVEL, the user's config
# folder with the /effort setting "modelSettings") must not reach the worker. The fake claude dumps what it was started with.
$eDir = Join-Path $root 'effort'
New-Item -ItemType Directory -Force -Path $eDir | Out-Null
[IO.File]::WriteAllText((Join-Path $eDir 'fixture.jsonl'), (($init, $grep, (& $res 'found it' $false)) -join "`r`n") + "`r`n", $utf8)
$cmd = "@echo off`r`nmore >nul`r`necho effort=%CLAUDE_CODE_EFFORT_LEVEL%> `"%~dp0dump.txt`"`r`necho cfg=%CLAUDE_CONFIG_DIR%>> `"%~dp0dump.txt`"`r`necho args=%*>> `"%~dp0dump.txt`"`r`ntype `"%~dp0fixture.jsonl`"`r`n"
[IO.File]::WriteAllText((Join-Path $eDir 'fake-claude.cmd'), $cmd, [Text.Encoding]::ASCII)
$userCfg = Join-Path $HOME '.claude'
$savedE = $env:CLAUDE_CODE_EFFORT_LEVEL; $savedC = $env:CLAUDE_CONFIG_DIR
try {
  $env:CLAUDE_CODE_EFFORT_LEVEL = 'max'      # as a claude-ds session leaves it
  $env:CLAUDE_CONFIG_DIR = $userCfg          # the folder where /effort writes modelSettings
  $null = & pwsh -NoProfile -File $Script -Project (Join-Path $root 'proj') -ReadOnly -Task 'search' -Name 't-effort' -Effort low `
    -LogRoot (Join-Path $root 'logs') -WorktreeRoot (Join-Path $root 'wt') -ProfilePath $prof -ClaudeExe (Join-Path $eDir 'fake-claude.cmd') 2>&1
} finally { $env:CLAUDE_CODE_EFFORT_LEVEL = $savedE; $env:CLAUDE_CONFIG_DIR = $savedC }
$dump = if (Test-Path -LiteralPath (Join-Path $eDir 'dump.txt')) { Get-Content -LiteralPath (Join-Path $eDir 'dump.txt') -Raw } else { '' }
$checks = 0
$checks++; if ($dump -notmatch '(?m)^effort=low\s*$') { $fail++; Write-Host "FAIL effort isolation: the worker's CLAUDE_CODE_EFFORT_LEVEL is not the job's own level: $dump" }
$checks++; if ($dump -match [regex]::Escape("cfg=$userCfg") -and $dump -notmatch [regex]::Escape("cfg=$userCfg\\")) { $fail++; Write-Host 'FAIL effort isolation: the worker runs in the user config folder (its /effort setting would apply)' }
$sm = [regex]::Match($dump, '--settings\s+"?([^"\r\n]+?worker-profile\.json)"?')
$checks++
if (-not $sm.Success) { $fail++; Write-Host 'FAIL effort isolation: the --settings file of the worker was not found in the dump' }
else {
  $sf = $sm.Groups[1].Value
  # the settings copy is deleted when the job ends; the dump proves where it was, its content is derived from the profile only
  if ($sf -like "$userCfg*") { $fail++; Write-Host 'FAIL effort isolation: the worker settings file lies in the user config folder' }
}
# Fix round (SPEC F): the first write run keeps its session, a -Resume run continues it in the SAME worktree
# path and its patch is cumulative against the first run's base commit. The fake claude dumps args and cwd.
$projr = Join-Path $root 'projr'
New-Item -ItemType Directory -Force -Path $projr, (Join-Path $root 'fix1'), (Join-Path $root 'fix2'), (Join-Path $root 'roargs') | Out-Null
& git -C $projr init -q 2>&1 | Out-Null
& git -C $projr config user.email 't@example.com'; & git -C $projr config user.name 'status test'
& git -C $projr config core.autocrlf false
[IO.File]::WriteAllText((Join-Path $projr 'a.txt'), "one`n", $utf8)
& git -C $projr add -A 2>&1 | Out-Null
& git -C $projr commit -q -m init 2>&1 | Out-Null
$fixInit = J @{ type = 'system'; subtype = 'init'; model = 'fake'; session_id = 'sess-fix-1'; tools = @('Read', 'Glob', 'Grep'); plugins = @() }
[IO.File]::WriteAllText((Join-Path $root 'fix1\fixture.jsonl'), ((@($fixInit, $grep, (& $res 'edited a.txt' $false))) -join "`r`n") + "`r`n", $utf8)
[IO.File]::WriteAllText((Join-Path $root 'fix2\fixture.jsonl'), ((@($fixInit, $grep, (& $res 'edited a.txt again' $false))) -join "`r`n") + "`r`n", $utf8)
$cmd1 = "@echo off`r`nmore >nul`r`necho args=%*>> `"%~dp0dump.txt`"`r`necho cwd=%CD%>> `"%~dp0dump.txt`"`r`nif not exist `"%CLAUDE_CONFIG_DIR%\projects`" mkdir `"%CLAUDE_CONFIG_DIR%\projects`"`r`necho session> `"%CLAUDE_CONFIG_DIR%\projects\sess-fix-1.jsonl`"`r`necho first>>a.txt`r`ntype `"%~dp0fixture.jsonl`"`r`n"
$cmd2 = "@echo off`r`nmore >nul`r`necho args=%*>> `"%~dp0dump.txt`"`r`necho cwd=%CD%>> `"%~dp0dump.txt`"`r`nif exist `"%CLAUDE_CONFIG_DIR%\projects\sess-fix-1.jsonl`" echo session=present>> `"%~dp0dump.txt`"`r`necho second>>a.txt`r`ntype `"%~dp0fixture.jsonl`"`r`n"
[IO.File]::WriteAllText((Join-Path $root 'fix1\fake-claude.cmd'), $cmd1, [Text.Encoding]::ASCII)
[IO.File]::WriteAllText((Join-Path $root 'fix2\fake-claude.cmd'), $cmd2, [Text.Encoding]::ASCII)
$logs = Join-Path $root 'logs'; $wtr = Join-Path $root 'wt'
$outF1 = & pwsh -NoProfile -File $Script -Project $projr -TestCommand 'true' -Task 'edit a.txt' -Name 't-firstfix' `
  -LogRoot $logs -WorktreeRoot $wtr -ProfilePath $prof -ClaudeExe (Join-Path $root 'fix1\fake-claude.cmd') 2>&1 | Out-String
$codeF1 = $LASTEXITCODE
$run1 = Get-ChildItem -LiteralPath $logs -Directory | Where-Object { $_.Name -like '*-t-firstfix' } | Select-Object -Last 1
$d1 = if (Test-Path -LiteralPath (Join-Path $root 'fix1\dump.txt')) { Get-Content -LiteralPath (Join-Path $root 'fix1\dump.txt') -Raw } else { '' }
$checks++
if ($codeF1 -ne 0 -or -not $run1) { $fail++; Write-Host "FAIL fix round: the first write run failed (exit $codeF1)" }
else {
  $sum1 = Get-Content -LiteralPath (Join-Path $run1.FullName 'summary.json') -Raw | ConvertFrom-Json
  $checks++; if ($d1 -match '--no-session-persistence') { $fail++; Write-Host 'FAIL fix round: the write run still carries --no-session-persistence' }
  $checks++; if ($sum1.session_id -ne 'sess-fix-1') { $fail++; Write-Host "FAIL fix round: summary.json session_id is '$($sum1.session_id)'" }
  $checks++; if (-not $sum1.base_commit) { $fail++; Write-Host 'FAIL fix round: summary.json has no base_commit' }
  $checks++; if ([int]$sum1.round -ne 1) { $fail++; Write-Host "FAIL fix round: the first run is round $($sum1.round), want 1" }
  $checks++; if ($outF1 -notmatch [regex]::Escape('[ds] resume: -Resume "' + $run1.FullName + '"')) { $fail++; Write-Host 'FAIL fix round: the resume line is missing from the first run' }
}
$outF2 = if ($run1) { & pwsh -NoProfile -File $Script -Resume $run1.FullName -Task 'add the second line' -Name 't-fix2' `
    -LogRoot $logs -WorktreeRoot $wtr -ProfilePath $prof -ClaudeExe (Join-Path $root 'fix2\fake-claude.cmd') 2>&1 | Out-String } else { '' }
$codeF2 = $LASTEXITCODE
$run2 = Get-ChildItem -LiteralPath $logs -Directory | Where-Object { $_.Name -like '*-t-fix2' } | Select-Object -Last 1
$d2 = if (Test-Path -LiteralPath (Join-Path $root 'fix2\dump.txt')) { Get-Content -LiteralPath (Join-Path $root 'fix2\dump.txt') -Raw } else { '' }
$checks++
if (-not $run1 -or $codeF2 -ne 0 -or -not $run2) { $fail++; Write-Host "FAIL fix round: the resume run failed (exit $codeF2)" }
else {
  $checks++; if ($d2 -notmatch '--resume\s+sess-fix-1') { $fail++; Write-Host "FAIL fix round: no --resume sess-fix-1 in the resumed run's args" }
  $c1 = [regex]::Match($d1, '(?m)^cwd=(.+)$').Groups[1].Value.Trim()
  $c2 = [regex]::Match($d2, '(?m)^cwd=(.+)$').Groups[1].Value.Trim()
  $checks++; if (-not $c1 -or $c1 -ne $c2) { $fail++; Write-Host "FAIL fix round: the worktree path changed ('$c1' then '$c2')" }
  $checks++; if ($d2 -notmatch '(?m)^session=present\s*$') { $fail++; Write-Host 'FAIL fix round: the saved session file was not in the resumed config folder' }
  $pt = if (Test-Path -LiteralPath (Join-Path $run2.FullName 'patch.diff')) { Get-Content -LiteralPath (Join-Path $run2.FullName 'patch.diff') -Raw } else { '' }
  $checks++; if ($pt -notmatch '(?m)^\+first' -or $pt -notmatch '(?m)^\+second') { $fail++; Write-Host 'FAIL fix round: the new patch.diff is not cumulative (first and second are not both in it)' }
  $sum2 = Get-Content -LiteralPath (Join-Path $run2.FullName 'summary.json') -Raw | ConvertFrom-Json
  $checks++; if ([int]$sum2.round -ne 2) { $fail++; Write-Host "FAIL fix round: the resumed run is round $($sum2.round), want 2" }
}
# A fix round that changed nothing is partial: its patch equals the previous one.
New-Item -ItemType Directory -Force -Path (Join-Path $root 'fix3') | Out-Null
[IO.File]::WriteAllText((Join-Path $root 'fix3\fixture.jsonl'), ((@($fixInit, $grep, (& $res 'looked, changed nothing' $false))) -join "`r`n") + "`r`n", $utf8)
[IO.File]::WriteAllText((Join-Path $root 'fix3\fake-claude.cmd'), "@echo off`r`nmore >nul`r`ntype `"%~dp0fixture.jsonl`"`r`n", [Text.Encoding]::ASCII)
$outF3 = if ($run2) { & pwsh -NoProfile -File $Script -Resume $run2.FullName -Task 'nothing to change' -Name 't-fix3' `
    -LogRoot $logs -WorktreeRoot $wtr -ProfilePath $prof -ClaudeExe (Join-Path $root 'fix3\fake-claude.cmd') 2>&1 | Out-String } else { '' }
$codeF3 = $LASTEXITCODE
$checks++; if ($codeF3 -ne 1 -or $outF3 -notmatch [regex]::Escape('RESULT: partial (' + $noChange + ')')) { $fail++; Write-Host "FAIL fix round: an unchanged fix round is not partial (exit $codeF3)" }
# A read-only job keeps --no-session-persistence.
[IO.File]::WriteAllText((Join-Path $root 'roargs\fixture.jsonl'), ((@($init, $grep, (& $res 'found it' $false))) -join "`r`n") + "`r`n", $utf8)
[IO.File]::WriteAllText((Join-Path $root 'roargs\fake-claude.cmd'), "@echo off`r`nmore >nul`r`necho args=%*>> `"%~dp0dump.txt`"`r`ntype `"%~dp0fixture.jsonl`"`r`n", [Text.Encoding]::ASCII)
$null = & pwsh -NoProfile -File $Script -Project (Join-Path $root 'proj') -ReadOnly -Task 'search' -Name 't-roargs' `
  -LogRoot $logs -WorktreeRoot $wtr -ProfilePath $prof -ClaudeExe (Join-Path $root 'roargs\fake-claude.cmd') 2>&1
$dRo = if (Test-Path -LiteralPath (Join-Path $root 'roargs\dump.txt')) { Get-Content -LiteralPath (Join-Path $root 'roargs\dump.txt') -Raw } else { '' }
$checks++; if ($dRo -notmatch '--no-session-persistence') { $fail++; Write-Host 'FAIL fix round: a read-only run lost --no-session-persistence' }
# -Resume refuses a missing run folder and a run at round 3 with exit 3.
$outM = & pwsh -NoProfile -File $Script -Resume (Join-Path $logs 'no-such-run') -Task 'more' -LogRoot $logs 2>&1 | Out-String
$codeM = $LASTEXITCODE
$checks++; if ($codeM -ne 3 -or $outM -notmatch 'summary\.json') { $fail++; Write-Host "FAIL fix round: -Resume with a missing run folder did not exit 3 (exit $codeM)" }
$r3 = Join-Path $logs 'round3'
New-Item -ItemType Directory -Force -Path $r3, (Join-Path $r3 'session') | Out-Null
[IO.File]::WriteAllText((Join-Path $r3 'summary.json'), (J @{ session_id = 'sess-r3'; base_commit = 'deadbeef'; worktree = (Join-Path $wtr 'projr-r3'); branch = ''; round = 3; project = $projr; test_command = 'true' }), $utf8)
$outR3 = & pwsh -NoProfile -File $Script -Resume $r3 -Task 'more' -LogRoot $logs 2>&1 | Out-String
$codeR3 = $LASTEXITCODE
$checks++; if ($codeR3 -ne 3 -or $outR3 -notmatch 'round 3') { $fail++; Write-Host "FAIL fix round: -Resume at round 3 was not refused (exit $codeR3)" }
Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ("worker-status test: {0} of {1} failed" -f $fail, ($cases.Count + $checks))
exit ([int]($fail -gt 0))
