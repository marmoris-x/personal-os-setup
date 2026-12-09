<#
compare-fingerprint.ps1 - baseline vs current fingerprint of the live system (check 9 of verify-all).

Both files come from make-fingerprint.ps1. A live file that differs from the baseline, appeared
or vanished is reported as a DEVIATION and the script exits 1, unless one of the exemptions below
covers it. A deliberate live change is made official by renewing the baseline (see
make-fingerprint.ps1). Exemptions are decisions of the owner, each with its date.
#>
param(
    [string]$Baseline = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'setup\config\fingerprint-baseline.json'),
    [Parameter(Mandatory)][string]$Current,
    # the folder that holds the project repositories; a project hub is a vault note whose name is
    # a folder in here. Default: dev_root of ~/.personal-os/personal.yaml
    [string]$DevRoot
)
$ErrorActionPreference = 'Stop'
if (-not $DevRoot) {
    Import-Module powershell-yaml -ErrorAction Stop
    $DevRoot = [string](ConvertFrom-Yaml (Get-Content (Join-Path $env:USERPROFILE '.personal-os\personal.yaml') -Raw))['dev_root']
}
$before = Get-Content -LiteralPath $Baseline -Raw | ConvertFrom-Json
$after = Get-Content -LiteralPath $Current -Raw | ConvertFrom-Json

function Get-Files($doc) { $h = @{}; foreach ($p in $doc.files.PSObject.Properties) { $h[$p.Name.Replace('/', '\')] = $p.Value }; return $h }
$bf = Get-Files $before; $af = Get-Files $after

$changed = @(); $added = @(); $gone = @()
foreach ($p in $af.Keys) {
    if (-not $bf.ContainsKey($p)) { $added += $p }
    elseif ($bf[$p] -ne $af[$p]) { $changed += $p }
}
foreach ($p in $bf.Keys) { if (-not $af.ContainsKey($p)) { $gone += $p } }

# Owner decision 2026-12-07: project hub notes are written after every task and by the morning run.
# A hub is {VAULT}\200-projects\<repo>.md with a repository folder of the same name.
function Test-ProjectHub([string]$path) {
    if ((Split-Path $path -Parent) -ne '{VAULT}\200-projects' -or $path -notlike '*.md') { return $false }
    return Test-Path -LiteralPath (Join-Path $DevRoot ([IO.Path]::GetFileNameWithoutExtension($path))) -PathType Container
}
# Owner decision 2026-12-08: skills\synced is written by the app's own skill sync, not by a task.
# Owner decision 2026-12-09: Python bytecode caches are generated, and vault content notes are
# normal work that git versions anyway. In the vault only .claude, .obsidian and script files
# (by extension) still count; everything else there is exempt.
$scriptExt = @('.ps1', '.psm1', '.psd1', '.py', '.sh', '.bat', '.cmd', '.js', '.mjs', '.ts', '.vbs')
function Test-Exempt([string]$path) {
    if ($path.StartsWith('{HOME}\.claude\skills\synced\', [StringComparison]::OrdinalIgnoreCase)) { return 'synced skills' }
    if (Test-ProjectHub $path) { return 'project hub' }
    if ($path -like '*\__pycache__\*' -or $path.EndsWith('.pyc', [StringComparison]::OrdinalIgnoreCase)) { return 'python cache' }
    if ($path.StartsWith('{VAULT}\', [StringComparison]::OrdinalIgnoreCase)) {
        $top = ($path.Substring('{VAULT}\'.Length) -split '\\')[0]
        if ($top -in '.claude', '.obsidian') { return '' }
        if ($scriptExt -contains [IO.Path]::GetExtension($path).ToLowerInvariant()) { return '' }
        return 'vault content note'
    }
    return ''
}

$bad = 0
'== File changes =='
foreach ($p in ($changed | Sort-Object)) { $why = Test-Exempt $p; $tag = if ($why) { "EXEMPT ($why)" } else { $bad++; 'DEVIATION!' }; "  changed  $p   [$tag]" }
foreach ($p in ($added | Sort-Object)) { $why = Test-Exempt $p; $tag = if ($why) { "EXEMPT ($why)" } else { $bad++; 'DEVIATION!' }; "  new      $p   [$tag]" }
foreach ($p in ($gone | Sort-Object)) { $why = Test-Exempt $p; $tag = if ($why) { "EXEMPT ($why)" } else { $bad++; 'DEVIATION!' }; "  gone     $p   [$tag]" }
'== System values =='
$pc = '  powercfg AC {0} -> {1}' -f $before.powercfg.standbyAc, $after.powercfg.standbyAc
if ($before.powercfg.standbyAc -eq $after.powercfg.standbyAc) { "$pc   [unchanged]" } else { "$pc   [DEVIATION!]"; $bad++ }
$pc = '  powercfg DC {0} -> {1}' -f $before.powercfg.standbyDc, $after.powercfg.standbyDc
if ($before.powercfg.standbyDc -eq $after.powercfg.standbyDc) { "$pc   [unchanged]" } else { "$pc   [DEVIATION!]"; $bad++ }
$t1 = '  Task "Life OS Morning": before={0} after={1}' -f $before.task.existsNew, $after.task.existsNew
if ($before.task.existsNew -eq $after.task.existsNew) { "$t1   [unchanged]" } else { "$t1   [DEVIATION!]"; $bad++ }
$t2 = '  Task "Life OS Morgen": before={0} after={1}' -f $before.task.existsOld, $after.task.existsOld
if ($before.task.existsOld -eq $after.task.existsOld) { "$t2   [unchanged]" } else { "$t2   [DEVIATION!]"; $bad++ }
$gk = @($before.git.PSObject.Properties.Name) + @($after.git.PSObject.Properties.Name) | Sort-Object -Unique
$gitBad = $false
foreach ($k in $gk) { if ($before.git.$k -ne $after.git.$k) { $gitBad = $true; "  git $k : value changed  [DEVIATION!]"; $bad++ } }
if (-not $gitBad) { '  git-config: all keys unchanged' }
'== Result =='
# the file count is printed with the verdict: "all 0 deviations are logged" would otherwise read
# like a pass although nothing was compared at all
$seen = $bf.Count
if ($seen -lt 100) { "COMPARE: only $seen file(s) in the fingerprints - the baseline is not the real one"; exit 1 }
if ($bad -eq 0) { 'COMPARE: all {0} deviations are logged live changes, none unexpected ({1} files compared).' -f ($changed.Count + $added.Count + $gone.Count), $seen; exit 0 }
"COMPARE: $bad unexpected deviation(s)!"; exit 1
