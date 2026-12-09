<#
make-fingerprint.ps1 - fingerprint of the live system (paths and SHA256 only), for check 9 of
verify-all.

Writes JSON to -Out. Covers: every manifest source file (copy/template, recursive), a few extra
live files (settings, the config changelog and lessons, the git hook chain), the vault core
files, the git global config (SHA256 of each value, never the value), powercfg AC/DC and the
existence of both scheduled tasks. No file contents, only hashes.

Paths are written with a placeholder for their root ({HOME}, {DOCUMENTS}, {DEV}, {VAULT}), so
the file carries no user name and no folder choice of the person. The roots come from
~/.personal-os/personal.yaml.

The committed baseline is setup/config/fingerprint-baseline.json. Renew it after a live change
that is meant to stay:
    pwsh setup/tools/make-fingerprint.ps1 -Out setup/config/fingerprint-baseline.json
#>
param([Parameter(Mandatory)][string]$Out)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module powershell-yaml -ErrorAction Stop
. (Join-Path $repoRoot 'setup\lib\manifest.ps1')

$cfg = @{}
$loaded = ConvertFrom-Yaml (Get-Content (Join-Path $env:USERPROFILE '.personal-os\personal.yaml') -Raw)
if ($loaded -is [System.Collections.IDictionary]) { foreach ($k in $loaded.Keys) { $cfg[[string]$k] = $loaded[$k] } }
else { foreach ($p in $loaded.PSObject.Properties) { $cfg[$p.Name] = $p.Value } }
$roots = @{
    HOME      = $env:USERPROFILE
    DOCUMENTS = [Environment]::GetFolderPath('MyDocuments')
    VAULT     = [string]$cfg['vault_path']
    DEV       = [string]$cfg['dev_root']
}
# longest-prefix first: DOCUMENTS lies below HOME, so HOME must come last
$placeholderOrder = @('VAULT', 'DEV', 'DOCUMENTS', 'HOME')
function ConvertTo-PlaceholderPath([string]$path) {
    $path = $path.Replace('/', '\')
    foreach ($k in $placeholderOrder) {
        $r = $roots[$k].TrimEnd('\', '/')
        if ($r -and $path.StartsWith($r + '\', [StringComparison]::OrdinalIgnoreCase)) { return '{' + $k + '}' + $path.Substring($r.Length) }
    }
    return $path
}
function Get-TextHash([string]$text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))) -replace '-', '') }
    finally { $sha.Dispose() }
}
$manifest = Get-Manifest -Path (Join-Path $repoRoot 'setup\manifest.yaml')

$files = @{}
function Add-FileHash([string]$path) {
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $files[(ConvertTo-PlaceholderPath $path)] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    }
}
foreach ($e in @($manifest.components)) {
    $type = [string](Get-ManifestField $e 'type')
    if ($type -notin @('copy', 'template')) { continue }
    $src = [string](Get-ManifestField $e 'source')
    foreach ($k in $roots.Keys) { $src = $src.Replace('{' + $k + '}', $roots[$k]) }
    if (Get-ManifestField $e 'recursive') {
        if (Test-Path -LiteralPath $src -PathType Container) {
            # skills\.trash holds the app's discarded skill copies under random folder names
            foreach ($f in (Get-ChildItem -LiteralPath $src -Recurse -File -Force | Where-Object { $_.FullName -notlike '*\.trash\*' })) { Add-FileHash $f.FullName }
        }
    }
    else { Add-FileHash $src }
}
# files that no manifest entry covers but that a task may touch
foreach ($extra in @(
    "$env:USERPROFILE\.claude\life-os\morning.ps1",
    "$env:USERPROFILE\.claude\life-os\cleanup.ps1",
    "$env:USERPROFILE\.claude\life-os\requirements.txt",
    "$env:USERPROFILE\.claude\skills\life-os-morning\SKILL.md",
    "$env:USERPROFILE\.claude\settings.json",
    "$env:USERPROFILE\.claude\docs\CHANGELOG.md",
    "$env:USERPROFILE\.claude\docs\lessons.md",
    "$env:USERPROFILE\.gitconfig",
    "$env:USERPROFILE\.githooks\pre-commit",
    "$env:USERPROFILE\.config\gitleaks\gitleaks.toml"
)) { Add-FileHash $extra }
$vault = [string]$cfg['vault_path']
foreach ($vm in @('000-meta\index.md', '000-meta\todo.md', '000-meta\log.md', '000-meta\backup.md', 'AGENTS.md', 'README.md')) {
    Add-FileHash (Join-Path $vault $vm)
}

$pcOut = powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE | Out-String
$powercfgAc = if ($pcOut -match '(?:Current AC Power Setting Index|Index der aktuellen Wechselstromeinstellung)\s*:\s*(0x[0-9a-fA-F]+)') { $Matches[1] } else { 'unknown' }
$powercfgDc = if ($pcOut -match '(?:Current DC Power Setting Index|Index der aktuellen Gleichstromeinstellung)\s*:\s*(0x[0-9a-fA-F]+)') { $Matches[1] } else { 'unknown' }
$taskOld = Get-ScheduledTask -TaskName 'Life OS Morgen' -ErrorAction SilentlyContinue
$taskNew = Get-ScheduledTask -TaskName 'Life OS Morning' -ErrorAction SilentlyContinue
# the values (a name, a mail address, a folder) are personal: only their hash is stored
$gitConfig = @{}
foreach ($key in @('core.hooksPath', 'core.longpaths', 'init.defaultBranch', 'user.name', 'user.email')) {
    $v = & git config --global --get $key 2>$null
    if ($v) { $gitConfig[$key] = Get-TextHash ([string]$v) }
}

$doc = [ordered]@{
    files    = $files
    powercfg = @{ standbyAc = $powercfgAc; standbyDc = $powercfgDc }
    task     = @{ existsOld = [bool]$taskOld; existsNew = [bool]$taskNew }
    git      = $gitConfig
}
[IO.File]::WriteAllText($Out, ($doc | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
"written: $Out (" + $files.Count + " files)"
