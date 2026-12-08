#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.9.1' }
# CI runs only by hand (docs/decisions/0024): verify-all check W judges the workflow files with
# setup/lib/ci-triggers.ps1, and checks 7, N, O and V judge only a release run (ci-runs.ps1).

BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Repo 'setup/lib/ci-triggers.ps1')
    . (Join-Path $script:Repo 'setup/lib/ci-runs.ps1')
    $script:Work = Join-Path ([IO.Path]::GetTempPath()) ('ci-triggers-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $script:Good = @('name: ci', 'on:', '  workflow_dispatch:', 'jobs:', '  a:', '    runs-on: ubuntu-latest', '    environment: release', '    steps:', '      - run: echo x')

    function Get-Findings([string[]]$lines) {
        $dir = Join-Path $script:Work ([guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir 'ci.yml'), (($lines -join "`n") + "`n"))
        return , @(Get-WorkflowTriggerFindings -Path $dir)
    }
}

AfterAll {
    if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'workflow triggers' {
    It 'passes the workflows of this repository' {
        @(Get-WorkflowTriggerFindings -Path (Join-Path $script:Repo '.github/workflows')) | Should -BeNullOrEmpty
    }
    It 'passes a manual workflow whose job waits for the release environment' {
        (Get-Findings $script:Good).Count | Should -Be 0
    }
    It 'reports a <_> trigger' -ForEach @('push', 'pull_request', 'pull_request_target', 'schedule') {
        $broken = @($script:Good[0..1]) + @("  ${_}:") + @($script:Good[2..8])
        (Get-Findings $broken) -join ';' | Should -Match ('trigger ' + $_)
    }
    It 'reports the short forms of a push trigger: <_>' -ForEach @('on: push', 'on: [workflow_dispatch, push]') {
        $broken = @('name: ci', $_) + @($script:Good[3..8])
        (Get-Findings $broken) -join ';' | Should -Match 'trigger push'
    }
    It 'reports a job without the release environment' {
        $broken = @($script:Good | Where-Object { $_ -notmatch 'environment' })
        (Get-Findings $broken) -join ';' | Should -Match 'job a .*environment release'
    }
    It 'reports a folder without any workflow' {
        $dir = Join-Path $script:Work 'empty'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        @(Get-WorkflowTriggerFindings -Path $dir).Count | Should -Be 1
    }
}

Describe 'release runs' {
    It 'finds none among push and schedule runs' {
        $runs = @([pscustomobject]@{ databaseId = 2; event = 'push'; status = 'completed'; conclusion = 'success' },
                  [pscustomobject]@{ databaseId = 1; event = 'schedule'; status = 'completed'; conclusion = 'failure' })
        @(Select-ReleaseRuns -Runs $runs).Count | Should -Be 0
    }
    It 'ignores a manual run that still waits for approval' {
        $runs = @([pscustomobject]@{ databaseId = 1; event = 'workflow_dispatch'; status = 'waiting'; conclusion = '' })
        @(Select-ReleaseRuns -Runs $runs).Count | Should -Be 0
    }
    It 'keeps a failed release run, so it stays red' {
        $runs = @([pscustomobject]@{ databaseId = 1; event = 'workflow_dispatch'; status = 'completed'; conclusion = 'failure' })
        @(Select-ReleaseRuns -Runs $runs)[0].conclusion | Should -Be 'failure'
    }
}
