<#
setup/lib/ci-triggers.ps1 - what verify-all check W demands of every workflow file
(docs/decisions/0024): the only trigger is workflow_dispatch, and every job names the GitHub
environment "release" (without a required reviewer since 2026-12-08). Needs powershell-yaml.

ASCII-only on purpose (Windows PowerShell 5.1 reads a BOM-less file in the ANSI code page).
#>

function Get-WorkflowTriggerFindings {
    # $Path: the workflows folder. Returns one line per problem, nothing when all is well.
    param([string]$Path)
    Import-Module powershell-yaml -ErrorAction Stop
    $files = @(Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.yml', '.yaml' })
    if ($files.Count -eq 0) { return ('no workflow file in ' + $Path) }
    foreach ($file in $files) {
        $wf = ConvertFrom-Yaml ([IO.File]::ReadAllText($file.FullName))
        # YAML 1.1 readers turn the bare key `on` into the boolean true
        $on = $null
        foreach ($key in @($wf.Keys)) { if (([string]$key) -in 'on', 'True') { $on = $wf[$key] } }
        $triggers = if ($on -is [System.Collections.IDictionary]) { @($on.Keys) } else { @($on) }
        $triggers = @($triggers | Where-Object { $_ })
        if ($triggers.Count -eq 0) { $file.Name + ': no trigger could be read' }
        foreach ($t in $triggers) {
            if (([string]$t) -cne 'workflow_dispatch') { $file.Name + ': trigger ' + $t + ' (only workflow_dispatch is allowed)' }
        }
        $jobs = $wf['jobs']
        if (-not $jobs) { $file.Name + ': no job could be read'; continue }
        foreach ($name in @($jobs.Keys)) {
            $environment = $jobs[$name]['environment']
            if ($environment -is [System.Collections.IDictionary]) { $environment = $environment['name'] }
            if (([string]$environment) -cne 'release') { $file.Name + ': job ' + $name + ' does not wait in the environment release' }
        }
    }
}
