# Writes the OpenCode Go provider profile (~/.claude/profiles/opencode-go.json).
# The API key is asked for interactively, so it never appears in scripts or logs.
# Afterwards the script tests the Go Anthropic endpoint; the key is never printed.
# ASCII only (Windows PowerShell 5.1).
param(
    [string]$ProfilePath = (Join-Path {{HOME_ENV}} '.claude\profiles\opencode-go.json'),
    [string]$LogPath = (Join-Path {{TEMP_ENV}} 'opencode-go-test.txt')
)
$ErrorActionPreference = 'Stop'
$baseUrl = 'https://opencode.ai/inference/go/anthropic'
$model = 'minimax-m3'
$haikuModel = 'claude-haiku-5-5'

Write-Host ''
Write-Host 'OpenCode Go - Claude Code profile setup'
Write-Host '---------------------------------------'
Write-Host 'The key stays hidden while you type. Right-click pastes into this console.' -ForegroundColor DarkGray
$sec = Read-Host -AsSecureString 'Paste the OpenCode Go API key (oc_sk_...) and press Enter'
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
try { $key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
$key = $key.Trim()
if (-not $key) { Write-Host 'No key entered - nothing written.' -ForegroundColor Red; exit 1 }
if (-not $key.StartsWith('oc_sk_')) { Write-Host 'Note: the key does not start with oc_sk_ - writing it anyway.' -ForegroundColor Yellow }

$envBlock = [ordered]@{
    ANTHROPIC_BASE_URL = $baseUrl
    ANTHROPIC_AUTH_TOKEN = $key
    ANTHROPIC_MODEL = $model
    ANTHROPIC_DEFAULT_OPUS_MODEL = $model
    ANTHROPIC_DEFAULT_SONNET_MODEL = $model
    ANTHROPIC_DEFAULT_HAIKU_MODEL = $haikuModel
    CLAUDE_CODE_SUBAGENT_MODEL = $model
}
$doc = [ordered]@{ model = $model; env = $envBlock }
$json = $doc | ConvertTo-Json -Depth 4
[IO.File]::WriteAllText($ProfilePath, $json, (New-Object Text.UTF8Encoding($false)))
Write-Host ('Profile written: ' + $ProfilePath) -ForegroundColor Green
Write-Host 'Start Claude Code with it via: claude-go' -ForegroundColor Green

# Connection test against the Go Anthropic endpoint.
$payloadPath = Join-Path {{TEMP_ENV}} 'opencode-go-payload.json'
$bodyPath = Join-Path {{TEMP_ENV}} 'opencode-go-body.json'
$payload = '{"model":"' + $model + '","max_tokens":16,"messages":[{"role":"user","content":"Reply OK"}]}'
[IO.File]::WriteAllText($payloadPath, $payload, (New-Object Text.UTF8Encoding($false)))
$ErrorActionPreference = 'Continue'
$status = (& curl.exe -sS --max-time 60 -o $bodyPath -w '%{http_code}' -X POST ($baseUrl + '/v1/messages') -H ('Authorization: Bearer ' + $key) -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' -H ('x-opencode-session: ' + [guid]::NewGuid().ToString()) --data-binary ('@' + $payloadPath) 2>$null | Out-String).Trim()
$curlExit = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
$body = ''
if (Test-Path $bodyPath) { $body = [IO.File]::ReadAllText($bodyPath) }
$line = 'test ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' base=' + $baseUrl + ' model=' + $model + ' http=' + $status + ' curlExit=' + $curlExit
[IO.File]::AppendAllText($LogPath, $line + "`r`n" + $body + "`r`n---`r`n", (New-Object Text.UTF8Encoding($false)))

if ($curlExit -ne 0) {
    Write-Host ('Connection test: transport error (curl exit ' + $curlExit + ').') -ForegroundColor Red
} elseif ($status -eq '200') {
    Write-Host 'Connection test: HTTP 200 - the Go endpoint answered.' -ForegroundColor Green
} elseif ($status -eq '401') {
    Write-Host 'Connection test: HTTP 401 - the key was rejected.' -ForegroundColor Red
} elseif ($status -eq '403') {
    Write-Host 'Connection test: HTTP 403 - no Go subscription on this workspace, or the model is region-blocked.' -ForegroundColor Yellow
} else {
    Write-Host ('Connection test: HTTP ' + $status + ' - see the response below.') -ForegroundColor Yellow
}
Write-Host ('Response (first 400 characters): ' + $body.Substring(0, [Math]::Min(400, $body.Length)))
Write-Host ('Log: ' + $LogPath) -ForegroundColor DarkGray
