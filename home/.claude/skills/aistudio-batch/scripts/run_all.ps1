#Requires -Version 7.0
<#
One command for the whole batch:
  send -> wait (event-driven) -> collect (immediately after the last tab is
  done) -> fix -> build one Markdown document with resolved sources.

The collect step runs right after generation finishes, so tabs can be closed
safely afterwards; nothing is lost.

Usage:
  pwsh -File run_all.ps1 -PromptFile <file.txt> [options]

Options:
  -TabIndices "25,12,19"   explicit tabs (default: empty AI Studio tabs / new ones)
  -WorkDir <dir>           chapter data (default: %TEMP%\aistudio-batch)
  -OutFile <path>          final Markdown (default: <WorkDir>\Fazit.md)
  -Title <text>            document title
  -MaxMinutes 240          wait limit for generation
  -SkipFix                 only send + collect, skip document build
#>
param(
    [Parameter(Mandatory = $true)][string]$PromptFile,
    [string[]]$TabIndices = @(),
    [switch]$NewWindow,
    [string]$WorkDir = (Join-Path {{TEMP_ENV}} "aistudio-batch"),
    [string]$OutFile = "",
    [string]$Title = "Fazit - vollstaendige Recherche",
    [int]$MaxMinutes = 240,
    [switch]$SkipFix
)

$ErrorActionPreference = "Stop"
$TabIndices = @($TabIndices) -join ","
$scripts = $PSScriptRoot

if (-not $OutFile) { $OutFile = Join-Path $WorkDir "Fazit.md" }

Write-Host "=== 1/4 send ==="
$sendParams = @{ PromptFile = $PromptFile; WorkDir = $WorkDir; NewWindow = $NewWindow }
if ($TabIndices) { $sendParams.TabIndices = $TabIndices }
$sendOut = & (Join-Path $scripts "send_prompts.ps1") @sendParams
$tabsLine = @($sendOut | Where-Object { $_ -match 'Using tabs:\s*(.+)$' }) | Select-Object -Last 1
if (-not $tabsLine -or $tabsLine -notmatch 'Using tabs:\s*(.+)$') { throw "Could not read the tab list from send_prompts.ps1" }
$tabs = $Matches[1].Trim()
Write-Host "tabs: $tabs"
$targetsLine = @($sendOut | Where-Object { $_ -match 'Using targets:\s*(.+)$' }) | Select-Object -Last 1
$manifest = ""
if ($targetsLine -and $targetsLine -match 'Using targets:\s*(.+)$') {
    $manifest = $Matches[1].Trim()
    Write-Host "targets: manifest received"
}

Write-Host "=== 2/4 wait ==="
if ($manifest) {
    & (Join-Path $scripts "wait_done.ps1") -Manifest $manifest -MaxMinutes $MaxMinutes
} else {
    Write-Host "No target manifest; falling back to tab positions."
    & (Join-Path $scripts "wait_done.ps1") -TabIndices $tabs -MaxMinutes $MaxMinutes
}
$waitExit = $LASTEXITCODE
if ($waitExit -ne 0) { Write-Host "wait ended with exit $waitExit; collecting what is there" }

Write-Host "=== 3/4 collect ==="
if ($manifest) {
    & (Join-Path $scripts "collect.ps1") -Manifest $manifest -WorkDir $WorkDir
} else {
    & (Join-Path $scripts "collect.ps1") -TabIndices $tabs -WorkDir $WorkDir
}
$collectExit = $LASTEXITCODE

if ($SkipFix) { Write-Host "SkipFix set: stopping after collect."; exit $collectExit }

Write-Host "=== 4/4 fix + build ==="
python -I (Join-Path $scripts "fix_chapters.py") $WorkDir
$fixExit = $LASTEXITCODE
python -I (Join-Path $scripts "build_document.py") $WorkDir --out $OutFile --title $Title
$buildExit = $LASTEXITCODE
Write-Host "collect exit: $collectExit, fix exit: $fixExit, build exit: $buildExit, document: $OutFile"
if ($collectExit -ne 0 -or $fixExit -ne 0 -or $buildExit -ne 0) { exit 1 }
exit 0
