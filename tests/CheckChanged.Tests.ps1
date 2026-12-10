# Pester 5.9.1 (pinned). check.ps1 -Changed (the partial check behind verify-all -Quick).
#
# Regression: when the only changed .ps1 file was DELETED, the analyzer got an empty file list
# and `@($files.FullName)` turned it into one $null path, so Invoke-ScriptAnalyzer died with
# "Path is NULL" and check 5 of verify-all -Quick failed. The run below uses a throwaway git
# repo that holds a copy of setup/ and one tracked .ps1 file, which is then deleted.
BeforeAll {
    $script:repoRoot = Split-Path -Parent $PSScriptRoot
    $script:work = Join-Path $TestDrive 'repo'
    New-Item -ItemType Directory -Force -Path $script:work | Out-Null
    Copy-Item -LiteralPath (Join-Path $script:repoRoot 'setup') -Destination (Join-Path $script:work 'setup') -Recurse
    # The check-9 baseline (a list of file hashes) is not needed here, and this repo has no
    # .gitleaks.toml that allows it: a global secret-scan hook would block the seed commit.
    Remove-Item -LiteralPath (Join-Path $script:work 'setup/config/fingerprint-baseline.json') -Force
    # check.ps1 also reads docs/ (the generated components page) and lists tests/
    Copy-Item -LiteralPath (Join-Path $script:repoRoot 'docs') -Destination (Join-Path $script:work 'docs') -Recurse
    New-Item -ItemType Directory -Force -Path (Join-Path $script:work 'tests') | Out-Null
    Set-Content -LiteralPath (Join-Path $script:work 'tests/keep.txt') -Value 'x'
    Set-Content -LiteralPath (Join-Path $script:work 'gone.ps1') -Value 'Write-Output 1'
    & git -C $script:work init -q 2>&1 | Out-Null
    & git -C $script:work config user.email 'none'
    & git -C $script:work config user.name 'test'
    & git -C $script:work add -A 2>&1 | Out-Null
    & git -C $script:work commit -q -m 'seed' 2>&1 | Out-Null
}

AfterAll {
    # git writes read-only object files; Pester's own TestDrive cleanup fails on them
    if ($script:work -and (Test-Path -LiteralPath $script:work)) {
        Get-ChildItem -LiteralPath $script:work -Recurse -Force | ForEach-Object { $_.Attributes = 'Normal' }
        Remove-Item -LiteralPath $script:work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'check.ps1 -Changed' {
    It 'does not crash when the only changed .ps1 file was deleted' {
        Remove-Item -LiteralPath (Join-Path $script:work 'gone.ps1')
        $log = Join-Path $TestDrive 'check.log'
        $out = (& pwsh -NoProfile -File (Join-Path $script:work 'setup/tools/check.ps1') -Changed -SkipPester -SkipHooks -WorkDir (Join-Path $TestDrive 'w') -LogPath $log 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0
        $out | Should -Not -Match 'NULL|Argument ist NULL'
        $out | Should -Match 'ANALYZER-OK'
    }
}
