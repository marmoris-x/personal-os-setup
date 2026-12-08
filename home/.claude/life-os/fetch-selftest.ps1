# fetch-selftest.ps1 - token-free self-test of the fetch command. Prints exactly one line and exits 0 or 1:
#   fetch=ok
#   fetch=fail: <reason>
#
# It reads one small, stable page through ~/.claude/scripts/fetch.py with --browser, in the fetch
# environment (~/.local/share/fetch), with a hard time limit. Why it exists: on 2026-10-25 the
# browser of the previous page reader was found missing after two silent days. Caller: morning.ps1
# (daily). It repairs nothing: the repair is `install.ps1 -Components fetch-env` in the setup folder.
# It starts no language model. It deletes only the scratch folder it created itself, and the only
# process it may kill is the one it started, when that runs past the limit.
# ASCII only (Windows PowerShell 5.1 reads a BOM-less .ps1 in the ANSI code page).

param(
    [string]$Url = 'https://example.com/',
    [int]$TimeoutSeconds = 90,
    [string]$Python = '',
    [string]$FetchScript = ''
)

$ErrorActionPreference = 'Stop'

function Write-Result([bool]$ok, [string]$reason) {
    if ($ok) { Write-Output 'fetch=ok'; exit 0 }
    # one line, at most 200 characters
    $line = (($reason -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1))
    if (-not $line) { $line = 'no reason given' }
    $line = $line.Trim()
    if ($line.Length -gt 200) { $line = $line.Substring(0, 200) }
    Write-Output ('fetch=fail: ' + $line)
    exit 1
}

try {
    # FETCH_SELFTEST_PYTHON replaces the default; a path that does not exist simulates a broken
    # install without touching anything real.
    if (-not $Python -and $env:FETCH_SELFTEST_PYTHON) { $Python = $env:FETCH_SELFTEST_PYTHON }
    if (-not $Python) { $Python = Join-Path {{HOME_ENV}} '.local\share\fetch\venv\Scripts\python.exe' }
    if (-not (Test-Path -LiteralPath $Python -PathType Leaf)) {
        Write-Result $false ('the fetch environment is missing: ' + $Python)
    }
    if (-not $FetchScript) { $FetchScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\fetch.py' }
    if (-not (Test-Path -LiteralPath $FetchScript -PathType Leaf)) {
        Write-Result $false ('fetch.py was not found at ' + $FetchScript)
    }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('fetch-selftest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        $stdoutFile = Join-Path $tmp 'stdout.txt'
        $stderrFile = Join-Path $tmp 'stderr.txt'
        $arguments = '-I -X utf8 "' + $FetchScript + '" "' + $Url + '" --out "' + (Join-Path $tmp 'out') + '" --browser'
        $proc = Start-Process -FilePath $Python -ArgumentList $arguments -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
        # Windows PowerShell 5.1 loses ExitCode of a redirected process unless its handle is held
        $null = $proc.Handle
        $null = Wait-Process -Id $proc.Id -Timeout $TimeoutSeconds -ErrorAction SilentlyContinue
        $proc.Refresh()
        if (-not $proc.HasExited) {
            # our own child only; /T takes the browser it started along
            & taskkill.exe /PID $proc.Id /T /F 2>&1 | Out-Null
            Write-Result $false ('timeout after ' + $TimeoutSeconds + ' s')
        }
        $exit = $proc.ExitCode
        # exit 5 = under 80 words, file saved: the expected answer for the small test page
        if ($exit -eq 0 -or $exit -eq 5) { Write-Result $true '' }

        $detail = Get-Content -LiteralPath $stdoutFile -Encoding UTF8 | Where-Object { $_.Trim() } | Select-Object -First 1
        if (-not $detail) {
            $detail = Get-Content -LiteralPath $stderrFile -Encoding UTF8 | Where-Object { $_.Trim() } | Select-Object -Last 1
        }
        $reason = 'exit ' + $exit
        if ($detail) { $reason += ': ' + $detail }
        Write-Result $false $reason
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
} catch {
    Write-Result $false ('self-test crashed: ' + $_.Exception.Message)
}
