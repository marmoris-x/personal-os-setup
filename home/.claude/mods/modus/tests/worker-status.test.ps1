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
Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ("worker-status test: {0} of {1} failed" -f $fail, ($cases.Count + $checks))
exit ([int]($fail -gt 0))
