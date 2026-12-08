# The fetch command (home/.claude/scripts/fetch.py): its Python tests (fake fetchers, no network,
# standard library only) and its three starters.

BeforeDiscovery {
    . (Join-Path $PSScriptRoot '../setup/lib/platform.ps1')
    $script:onWindows = ((Get-PlatformId) -eq 'windows')
}

BeforeAll {
    $script:repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:python = Get-Command python, python3 -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notlike '*WindowsApps*' } | Select-Object -First 1
}

Describe 'fetch' {
    It 'passes its Python tests' {
        $script:python | Should -Not -BeNullOrEmpty -Because 'these tests need a Python 3 on PATH'
        $out = (& $script:python.Source -B (Join-Path $script:repo 'tests/fetch/test_fetch.py') 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0 -Because $out
    }

    # An address with & is cut apart by cmd.exe, so PowerShell and Git Bash need their own starter.
    It 'ships a starter <_> that calls fetch.py' -ForEach @('fetch.cmd', 'fetch.ps1', 'fetch') {
        $path = Join-Path $script:repo ('home/.local/bin/' + $_)
        $path | Should -Exist
        Get-Content -LiteralPath $path -Raw | Should -Match 'fetch\.py'
    }

    It 'passes an address with & through the PowerShell starter in one piece' -Skip:(-not $script:onWindows) {
        # a fake home: an empty venv, and a stand-in fetch.py that prints its arguments
        $fake = Join-Path $TestDrive 'home'
        New-Item -ItemType Directory -Force (Join-Path $fake '.claude/scripts') | Out-Null
        & $script:python.Source -m venv --without-pip (Join-Path $fake '.local/share/fetch/venv')
        Set-Content -LiteralPath (Join-Path $fake '.claude/scripts/fetch.py') -Value 'import sys; print(sys.argv[1:]); sys.exit(7)'
        # the repo copy carries the export's placeholder; put in what install.ps1 puts in
        $starter = Join-Path $TestDrive 'fetch.ps1'
        $text = Get-Content -LiteralPath (Join-Path $script:repo 'home/.local/bin/fetch.ps1') -Raw
        Set-Content -LiteralPath $starter -Value $text.Replace('{{HOME_ENV}}', '$env:USERPROFILE')
        $old = $env:USERPROFILE
        try {
            $env:USERPROFILE = $fake
            $out = (& $starter 'https://x.test/?a=1&b=2' '--out' 'a b' 2>&1 | Out-String)
            $code = $LASTEXITCODE
        }
        finally { $env:USERPROFILE = $old }
        $out.Trim() | Should -Be "['https://x.test/?a=1&b=2', '--out', 'a b']"
        $code | Should -Be 7
    }
}
