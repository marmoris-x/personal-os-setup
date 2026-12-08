<#
setup/lib/ci-runs.ps1 - which CI runs verify-all checks 7, N, O and V judge.

Source of the job names: gh run view <id> --json jobs on the runs of 2026-10-26 (the macOS job
is named "macos"; the full-setup job of the same system is "full-setup (macos-latest)").

ASCII-only on purpose (Windows PowerShell 5.1 reads a BOM-less file in the ANSI code page).
#>

function Select-ReleaseRuns {
    # The runs checks 7, N, O and V can judge, newest first: started by hand, finished, on one of
    # $Shas (the newest code commit and the documentation commits above it - a run started by hand
    # sits on the branch head). A run rejected or cancelled before it tested anything says nothing.
    # None means "needs release run" (skipped); a failed one is returned and stays red.
    # $GetJobs: scriptblock, takes a databaseId and returns that run's job objects.
    param([object[]]$Runs, [string[]]$Shas, [scriptblock]$GetJobs)
    $candidates = $Runs | Where-Object { $_ -and $_.event -eq 'workflow_dispatch' -and $_.status -eq 'completed' -and $Shas -contains $_.headSha } |
        Sort-Object { [int64]$_.databaseId } -Descending
    foreach ($run in $candidates) {
        $jobs = @(& $GetJobs $run.databaseId)
        if (@($jobs | Where-Object { @($_.steps | Where-Object { $_ }).Count -gt 0 }).Count -eq 0) { continue }
        if ($run.conclusion -eq 'cancelled' -and @($jobs | Where-Object { $_.conclusion -eq 'failure' }).Count -eq 0) { continue }
        $run
    }
}

function Select-CiRunWithMacOs {
    # $Runs: the objects of `gh run list --json databaseId,...` for ONE commit.
    # $GetJobs: scriptblock, takes a databaseId and returns that run's job objects (name, conclusion).
    param([object[]]$Runs, [scriptblock]$GetJobs)
    # Newest first by databaseId: ids only grow, while two runs that start in the same second have
    # the same time and gh lists them in no promised order. The job name decides, not the clock.
    $ordered = @($Runs | Where-Object { $_ } | Sort-Object { [int64]$_.databaseId } -Descending)
    if ($ordered.Count -eq 0) { return $null }
    $newest = $null
    foreach ($run in $ordered) {
        $jobs = @(& $GetJobs $run.databaseId)
        if (-not $newest) { $newest = [pscustomobject]@{ Run = $run; Jobs = $jobs; HasMacOs = $false } }
        if (@($jobs | Where-Object { $_.name -like 'macos*' }).Count -gt 0) {
            return [pscustomobject]@{ Run = $run; Jobs = $jobs; HasMacOs = $true }
        }
    }
    # no run of this commit has the macOS job: the newest one is judged, and says so
    return $newest
}
