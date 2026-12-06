#Requires -Version 7.0
<#
Collects the answers of the given AI Studio tabs into <WorkDir>\K01..Knn\full.json

Prefer -Manifest: the send step prints "Using targets: [...]" with the
immutable CDP targetId of every tab. ONE run-code call then resolves every page
through its targetId and extracts the answers, without tab-select and without
tab switching. A closed or missing tab fails that chapter only; the other
chapters are still saved. Duplicate targetId, promptId or answer text is
quarantined. A batch-report.json is written, and the script exits 1 if any
chapter failed.

-TabIndices stays as the legacy path (tab positions) and now fails loudly when
tab-select cannot find a tab.

Usage:
  pwsh -File collect.ps1 -Manifest '[{"n":1,"targetId":"..."}]' [-WorkDir <dir>]
  pwsh -File collect.ps1 -TabIndices "25,12,19" [-WorkDir <dir>]

Chapter numbers follow the manifest order (first entry -> K01).
#>
param(
    [string]$Manifest = "",
    [string[]]$TabIndices = @(),
    [string]$WorkDir = (Join-Path {{TEMP_ENV}} "aistudio-batch")
)

$ErrorActionPreference = "Stop"
# playwright-cli writes UTF-8; PowerShell would otherwise decode it with the
# console code page (850 on this PC) and umlauts become mojibake.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$chromeDir = Join-Path $HOME ".playwright-chrome"
$session = "chrome"
$extractJs = Join-Path $PSScriptRoot "extract_tab.js"
$manifestJs = Join-Path $PSScriptRoot "collect_manifest.js"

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

function Get-Utf8Sha256 {
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
}

function Get-PromptKey {
    param([string]$Url)
    if ($Url -match '/prompts/([^/?#]+)') { return $Matches[1] }
    return $Url
}

function Write-AtomicText {
    param([string]$Path, [string]$Text)
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllText($tmp, $Text, (New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

New-Item -ItemType Directory -Force $WorkDir | Out-Null

if ($Manifest) {
    $entries = $Manifest | ConvertFrom-Json
    if ($entries -is [string]) { $entries = $entries | ConvertFrom-Json }
    $specs = @($entries | ForEach-Object {
        [pscustomobject]@{ n = [int]$_.n; targetId = [string]$_.targetId }
    })
    $specsJson = '[' + ((@($specs) | ForEach-Object { ConvertTo-Json $_ -Compress -Depth 5 }) -join ',') + ']'
    $js = [IO.File]::ReadAllText($manifestJs).Replace('__SPECS__', $specsJson)
    $jsPath = Join-Path $WorkDir "collect_manifest.run.js"
    [IO.File]::WriteAllText($jsPath, $js, (New-Object Text.UTF8Encoding($false)))

    $raw = Invoke-Pw @("run-code", "--filename=$jsPath")
    try {
        $obj = $raw | ConvertFrom-Json
        if ($obj -is [string]) { $obj = $obj | ConvertFrom-Json }
    } catch {
        $snippet = $raw
        if ($snippet.Length -gt 400) { $snippet = $snippet.Substring(0, 400) }
        throw "collect call returned no JSON: $snippet"
    }

    $failed = 0
    $report = @()
    $seenTarget = @{}
    $seenPrompt = @{}
    $seenText = @{}

    foreach ($r in @($obj.results)) {
        $n = [int]$r.n
        $dir = Join-Path $WorkDir ("K{0:D2}" -f $n)
        New-Item -ItemType Directory -Force $dir | Out-Null
        $entry = [pscustomobject]@{
            chapter = $n; targetId = $r.targetId; status = 'ok'; url = $null;
            title = $null; chars = 0; sources = 0; sha256 = $null; error = $null
        }
        if (-not $r.ok) {
            $entry.status = 'failed'
            $entry.error = [string]$r.error
            $failed++
            Write-Host ("K{0:D2}: FAILED {1}" -f $n, $r.error)
            $report += $entry
            continue
        }
        $d = $r.data
        $text = [string]$d.text
        if (-not $text.Trim()) {
            $entry.status = 'empty'
            $entry.error = 'answer text is empty'
            $failed++
            Write-Host ("K{0:D2}: FAILED empty answer" -f $n)
            $report += $entry
            continue
        }
        $url = [string]$d.url
        $promptKey = Get-PromptKey $url
        # An unsaved chat keeps the URL .../prompts/new_chat; that value is not
        # unique and must never be used as an identity.
        if ($promptKey -eq 'new_chat' -or -not $promptKey) { $promptKey = $null }
        $label = if ($promptKey) { $promptKey } else { 'unsaved chat' }
        $sha = Get-Utf8Sha256 $text
        $dup = $null
        if ($seenTarget.ContainsKey([string]$r.targetId)) { $dup = 'duplicate targetId' }
        elseif ($promptKey -and $seenPrompt.ContainsKey($promptKey)) { $dup = 'duplicate promptId' }
        elseif ($seenText.ContainsKey($sha)) { $dup = 'duplicate answer text' }
        if ($dup) {
            $entry.status = 'duplicate'
            $entry.error = $dup
            $entry.url = $url
            $entry.sha256 = $sha
            $failed++
            Write-Host ("K{0:D2}: FAILED {1} ({2})" -f $n, $dup, $url)
            $report += $entry
            continue
        }
        $seenTarget[[string]$r.targetId] = $n
        if ($promptKey) { $seenPrompt[$promptKey] = $n }
        $seenText[$sha] = $n

        $srcCount = 0
        $srcList = @()
        if ($d.sources) { $srcList = @($d.sources); $srcCount = $srcList.Count }
        $entry.url = $url
        $entry.title = [string]$d.title
        $entry.chars = $text.Length
        $entry.sources = $srcCount
        $entry.sha256 = $sha
        $inner = [pscustomobject]@{
            url = $url
            title = [string]$d.title
            text = $text
            sources = $srcList
            html = [string]$d.html
        }
        $json = ConvertTo-Json -InputObject $inner -Compress -Depth 10
        Write-AtomicText (Join-Path $dir "full.json") $json
        Write-Host ("K{0:D2}: {1} chars, {2} sources ({3})" -f $n, $text.Length, $srcCount, $label)
        $report += $entry
    }

    $reportObj = [pscustomobject]@{
        generatedAt = (Get-Date).ToString("o")
        workDir = $WorkDir
        chapters = @($report)
        failed = $failed
    }
    Write-AtomicText (Join-Path $WorkDir "batch-report.json") (ConvertTo-Json -InputObject $reportObj -Depth 10)
    $okCount = @($report | Where-Object { $_.status -eq 'ok' }).Count
    Write-Host ("Collected {0} chapters into {1} ({2} failed, report: batch-report.json)" -f $okCount, $WorkDir, $failed)
    if ($failed -gt 0) { exit 1 }
    exit 0
}

if ($TabIndices.Count -gt 0) {
    # Legacy path: positions from tab-list. It must fail loudly, never extract
    # the currently active tab three times because tab-select did not switch.
    $targets = @(($TabIndices -join ',') -split ',' | ForEach-Object { [int]$_.Trim() })
    $n = 0
    $seenUrl = @{}
    $seenText = @{}
    foreach ($tab in $targets) {
        $n++
        $dir = Join-Path $WorkDir ("K{0:D2}" -f $n)
        New-Item -ItemType Directory -Force $dir | Out-Null
        $outFile = Join-Path $dir "full.json"
        $sel = Invoke-Pw @("tab-select", "$tab")
        if ($LASTEXITCODE -ne 0) {
            throw "tab-select $tab failed: $sel"
        }
        $raw = Invoke-Pw @("run-code", "--filename=$extractJs")
        $obj = $raw | ConvertFrom-Json
        if ($obj -is [string]) { $obj = $obj | ConvertFrom-Json }
        $text = [string]$obj.text
        if (-not $text.Trim()) { throw "tab $tab returned an empty answer" }
        $url = [string]$obj.url
        $sha = Get-Utf8Sha256 $text
        if ($seenUrl.ContainsKey($url)) { throw "tab $tab returned the same URL as an earlier tab: $url" }
        if ($seenText.ContainsKey($sha)) { throw "tab $tab returned the same answer text as an earlier tab: $url" }
        $seenUrl[$url] = $n
        $seenText[$sha] = $n
        Write-AtomicText $outFile $raw
        $src = 0
        if ($obj.sources) { $src = @($obj.sources).Count }
        Write-Host ("tab {0} -> K{1:D2}: {2} chars, {3} sources" -f $tab, $n, $text.Length, $src)
    }
    Write-Host "Collected $n chapters into $WorkDir"
    exit 0
}

throw "Give either -Manifest or -TabIndices."
