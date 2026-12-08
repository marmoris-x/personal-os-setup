# Starter for ~/.claude/scripts/fetch.py in PowerShell, which prefers this file over fetch.cmd.
# The arguments go straight to python.exe, so an address with & stays in one piece.
$python = Join-Path {{HOME_ENV}} '.local\share\fetch\venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $python)) {
    Write-Output ('fetch is not installed: ' + $python + ' is missing - run install.ps1 -Components fetch-env')
    exit 6
}
& $python -I -X utf8 (Join-Path {{HOME_ENV}} '.claude\scripts\fetch.py') @args
exit $LASTEXITCODE
