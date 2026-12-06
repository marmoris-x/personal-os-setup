#Requires -Version 7.0
<#
Waits until every given AI Studio tab has finished generating.

Event-driven: one run-code call installs a MutationObserver per tab and waits
on all of them at once. The page pushes state changes to Node; Node runs the
800 ms stability timer and re-reads once before a tab counts as done. No tab
switching, no foreground window, no interval polling.

Prefer -Manifest: the send step prints one line "Using targets: [...]" with the
immutable CDP targetId of every tab. The watcher resolves pages through that
targetId, so a shifted tab-list or a closed neighbouring tab cannot point it at
the wrong page. -TabIndices stays as the legacy path and uses tab positions.

A tab counts as done when its Stop button is gone and a non-empty answer chunk
(ms-cmark-node or div.very-large-text-container) is stable. Tabs that already
hold a complete answer are reported immediately.

Usage:
  pwsh -File wait_done.ps1 -Manifest '[{"n":1,"targetId":"..."}]' [-MaxMinutes 240]
  pwsh -File wait_done.ps1 -TabIndices "25,12,19" [-MaxMinutes 240]
#>
param(
    [string]$Manifest = "",
    [string[]]$TabIndices = @(),
    [int]$MaxMinutes = 240
)

$ErrorActionPreference = "Stop"
# playwright-cli writes UTF-8; keep captured text intact.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$chromeDir = Join-Path $HOME ".playwright-chrome"
$session = "chrome"
$watchTemplate = Join-Path $PSScriptRoot "watch_tabs.js"
$workDir = Join-Path {{TEMP_ENV}} "aistudio-batch-wait"

function Invoke-Pw {
    param([string[]]$PwArgs)
    Push-Location $chromeDir
    try {
        $out = & playwright-cli --raw "-s=$session" @PwArgs 2>&1
        return ($out -join "`n")
    } finally {
        Pop-Location
    }
}

if ($Manifest) {
    $entries = $Manifest | ConvertFrom-Json
    if ($entries -is [string]) { $entries = $entries | ConvertFrom-Json }
    $specs = @($entries | ForEach-Object {
        [pscustomobject]@{ key = ('K{0:D2}' -f [int]$_.n); targetId = [string]$_.targetId }
    })
} elseif ($TabIndices.Count -gt 0) {
    $targets = @(($TabIndices -join ',') -split ',' | ForEach-Object { [int]$_.Trim() })
    $specs = @($targets | ForEach-Object {
        [pscustomobject]@{ key = "tab $_"; idx = [int]$_ }
    })
} else {
    throw "Give either -Manifest or -TabIndices."
}

# Build the array explicitly: ConvertTo-Json -InputObject wraps a one-element
# array a second time, and the JS expects a plain array.
$specsJson = '[' + ((@($specs) | ForEach-Object { ConvertTo-Json $_ -Compress -Depth 5 }) -join ',') + ']'
$js = [IO.File]::ReadAllText($watchTemplate)
$js = $js.Replace('__TARGETS__', $specsJson).Replace('__TIMEOUT_MS__', "$($MaxMinutes * 60000)")
New-Item -ItemType Directory -Force $workDir | Out-Null
$jsPath = Join-Path $workDir "watch_tabs.run.js"
[IO.File]::WriteAllText($jsPath, $js, (New-Object Text.UTF8Encoding($false)))

$raw = Invoke-Pw @("run-code", "--filename=$jsPath")
try {
    $obj = $raw | ConvertFrom-Json
    if ($obj -is [string]) { $obj = $obj | ConvertFrom-Json }
} catch {
    $snippet = $raw
    if ($snippet.Length -gt 400) { $snippet = $snippet.Substring(0, 400) }
    Write-Host "watch call returned no JSON: $snippet"
    exit 1
}

$bad = 0
foreach ($r in @($obj.results)) {
    if ($r.ok) {
        Write-Host ("{0}: done ({1} chars, after {2:N1} s)" -f $r.key, $r.chars, ($r.ms / 1000))
    } else {
        $bad++
        Write-Host ("{0}: FAILED {1}" -f $r.key, $r.error)
    }
}
if ($obj.missing) {
    foreach ($m in @($obj.missing)) {
        $bad++
        Write-Host ("{0}: FAILED {1} ({2})" -f $m.key, $m.error, $m.targetId)
    }
}
if ($bad -eq 0) {
    Write-Host "All tabs done."
    exit 0
}
Write-Host ("{0} tab(s) not finished." -f $bad)
exit 1
