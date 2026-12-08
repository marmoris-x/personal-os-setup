<#
setup/tools/run-test-file.ps1 - one Pester file in its own process, result as JSON.
check.ps1 starts several of these at once. ASCII-only on purpose.
#>
param(
    [Parameter(Mandatory)][string]$TestFile,
    [Parameter(Mandatory)][string]$ResultPath,
    [Parameter(Mandatory)][string]$WorkDir
)
$ErrorActionPreference = 'Stop'
$env:PERSONAL_OS_CHECK_WORKDIR = $WorkDir
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
Import-Module Pester -RequiredVersion 5.9.1
$watch = [Diagnostics.Stopwatch]::StartNew()
# 6>&1: several test files print with Write-Host; those lines belong in the log
$items = @(Invoke-Pester $TestFile -Output None -PassThru 6>&1)
$r = @($items | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] })[-1]
# Pester catches its own crashes and then returns no run: write no result, check.ps1 calls that failed
if ($r -isnot [Pester.Run]) { Write-Output 'Pester returned no run object'; $items | ForEach-Object { [string]$_ }; exit 1 }
$result = @{
    passed   = [int]$r.PassedCount
    failed   = [int]$r.FailedCount
    skipped  = [int]$r.SkippedCount
    # a file that does not load, or a BeforeAll that throws, has no failed test of its own
    broken   = [int]$r.FailedContainersCount + [int]$r.FailedBlocksCount
    seconds  = [math]::Round($watch.Elapsed.TotalSeconds, 1)
    info     = @($items | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
    tests    = @($r.Tests | ForEach-Object { $(if ($_.Result -eq 'Passed') { 'PASS' } else { 'FAIL' }) + '  ' + [string]$_.ExpandedPath })
    failures = @(
        @($r.Failed) | ForEach-Object { [string]$_.ExpandedPath + ': ' + ([string]@($_.ErrorRecord)[0] -split "`r?`n")[0] }
        @($r.FailedContainers) + @($r.FailedBlocks) | Where-Object { $_ } | ForEach-Object { [string]$_ + ': ' + ([string]@($_.ErrorRecord)[0] -split "`r?`n")[0] }
    )
}
[IO.File]::WriteAllText($ResultPath, ($result | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
