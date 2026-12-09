<#
test-compare-fingerprint.ps1 - cases for compare-fingerprint.ps1 (check 9 of verify-all runs it).

What the comparison exempts (project hubs, synced skills, Python caches, vault content notes) and
what it still reports (vault .claude/.obsidian/scripts, anything else live). The fingerprints are
synthetic, so the test needs nothing from the live machine except pwsh.
Prints only failures plus one summary line; exit 1 when a case fails.
#>
$ErrorActionPreference = 'Stop'
$compare = Join-Path $PSScriptRoot 'compare-fingerprint.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('test-compare-fp-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$dev = Join-Path $tmp 'dev'
New-Item -ItemType Directory -Force (Join-Path $dev 'some-repo') | Out-Null

$hub = '{VAULT}\200-projects\some-repo.md'
$notRepo = '{VAULT}\200-projects\no-such-repository.md'
$nested = '{VAULT}\200-projects\sub\some-repo.md'
$index = '{VAULT}\000-meta\index.md'
$synced = '{HOME}\.claude\skills\synced\fixture\SKILL.md'
$lookalike = '{HOME}\.claude\skills\synced-other\SKILL.md'
$pyc1 = '{HOME}\.claude\skills\x\scripts\__pycache__\a.cpython-313.pyc'
$pyc2 = '{HOME}\.claude\somewhere\b.pyc'
$notPyc = '{HOME}\.claude\somewhere\pycache-notes.md'
$note = '{VAULT}\400-knowledge\some-note.md'
$vClaude = '{VAULT}\.claude\skills\vault-lint\SKILL.md'
$vObs = '{VAULT}\.obsidian\app.json'
$vScript = '{VAULT}\scripts\tool.ps1'
$vPy = '{VAULT}\000-meta\tool.py'

$base = [ordered]@{
    files    = [ordered]@{}
    powercfg = @{ standbyAc = '0x1'; standbyDc = '0x2' }
    task     = @{ existsOld = $false; existsNew = $true }
    git      = @{ 'user.name' = 'AAAA' }
}
1..120 | ForEach-Object { $base.files['{HOME}\.claude\file' + $_ + '.md'] = 'H' + $_ }
foreach ($p in @($hub, $index, $synced, $lookalike, $notRepo, $nested)) { $base.files[$p] = 'A' }

$cases = @(
    @{ Name = 'hub changed';                        Touch = @($hub);              Exit = 0 }
    @{ Name = 'vault index note changed';           Touch = @($index);            Exit = 0 }
    @{ Name = 'hub and vault note changed';         Touch = @($hub, $index);      Exit = 0 }
    @{ Name = 'vault note without a repository';    Touch = @($notRepo);          Exit = 0 }
    @{ Name = 'vault note below a subfolder';       Touch = @($nested);           Exit = 0 }
    @{ Name = 'vault content note (new)';           Touch = @($note);             Exit = 0 }
    @{ Name = 'synced skill changed';               Touch = @($synced);           Exit = 0 }
    @{ Name = 'folder that only looks like synced'; Touch = @($lookalike);        Exit = 1 }
    @{ Name = 'pycache file';                       Touch = @($pyc1);             Exit = 0 }
    @{ Name = 'pyc file elsewhere';                 Touch = @($pyc2);             Exit = 0 }
    @{ Name = 'name that only mentions pyc';        Touch = @($notPyc);           Exit = 1 }
    @{ Name = 'vault .claude file';                 Touch = @($vClaude);          Exit = 1 }
    @{ Name = 'vault .obsidian file';               Touch = @($vObs);             Exit = 1 }
    @{ Name = 'vault ps1 script';                   Touch = @($vScript);          Exit = 1 }
    @{ Name = 'vault py script';                    Touch = @($vPy);              Exit = 1 }
    @{ Name = 'pyc next to a real deviation';       Touch = @($pyc1, $vScript);   Exit = 1 }
    @{ Name = 'a live file changed';                Touch = @('{HOME}\.claude\file7.md'); Exit = 1 }
    @{ Name = 'git value changed';                  Git = 'BBBB';                 Exit = 1 }
    @{ Name = 'nothing changed';                    Exit = 0 }
)
$failed = 0
try {
    $base | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $tmp 'before.json') -Encoding utf8NoBOM
    foreach ($c in $cases) {
        $after = $base | ConvertTo-Json -Depth 6 | ConvertFrom-Json -AsHashtable
        foreach ($p in @($c.Touch)) { if ($p) { $after.files[$p] = 'CHANGED' } }
        if ($c.Git) { $after.git['user.name'] = $c.Git }
        $after | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $tmp 'after.json') -Encoding utf8NoBOM
        $null = & pwsh -NoProfile -File $compare -Baseline (Join-Path $tmp 'before.json') -Current (Join-Path $tmp 'after.json') -DevRoot $dev 2>&1 | Out-String
        if ($LASTEXITCODE -ne $c.Exit) { $failed++; 'FAIL {0}: exit {1}, wanted {2}' -f $c.Name, $LASTEXITCODE, $c.Exit }
    }
}
finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
'TEST: {0} of {1} cases passed' -f ($cases.Count - $failed), $cases.Count
exit ([int]($failed -gt 0))
