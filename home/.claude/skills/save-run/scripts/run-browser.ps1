# Runs one browser script of a saved skill in an own tab of the shared session and closes the tab.
# Usage: & run-browser.ps1 -Script <absolute run.js> -Url <start address> [-Parameters @{ name = 'value' }]
# The script file holds one expression: async (page, input) => { ...; return { ok: true, ... }; }
# Exit 0 only when it returned ok = true and the tab was closed. -CheckOnly only checks the file.
# -DryRun is on unless -DryRun:$false is given; the script reads it as input.dryRun. A script that
# sends, publishes, buys, pays or deletes marks that step with a line '// FINAL ACTION' and returns
# before it with: if (input.dryRun !== false) return { ok: true, dryRun: true, ready: true, ... }
# A button whose name says send, submit, buy, pay, delete or publish needs that marker too.
# -KeepTab leaves the tab (and popups) open, so a prepared draft can be looked at.
param(
    [Parameter(Mandatory = $true)][string]$Script,
    [string]$Url,
    [hashtable]$Parameters = @{},
    [string]$Session = 'chrome',
    [switch]$DryRun = $true,
    [switch]$KeepTab,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding($false)

function Stop-WithMessage([string]$Message) { Write-Output "run-browser: $Message"; exit 1 }

if (-not [IO.Path]::IsPathRooted($Script) -or -not (Test-Path -LiteralPath $Script -PathType Leaf)) {
    Stop-WithMessage '-Script must be the absolute path of an existing file'
}
$code = [IO.File]::ReadAllText($Script, $utf8)

# Locators: only getByRole, getByLabel and getByText.
# It is a lint against mistakes, not a sandbox.
$forbidden = '\.\s*(locator|frameLocator|getByTestId|getByPlaceholder|getByAltText|getByTitle|querySelector(All)?|evaluate\w*|waitForSelector|waitForFunction|context|pages|browser|newPage|newCDPSession|opener)\s*\(|\.\$\$?(eval)?\s*\(|\bpage\s*\.\s*(click|dblclick|tap|fill|type|press|check|uncheck|setChecked|hover|focus|selectOption|setInputFiles|dispatchEvent|dragAndDrop|textContent|innerText|innerHTML|getAttribute|inputValue|isVisible|isHidden|isChecked|isEnabled|isDisabled|isEditable)\s*\(|[\w)\]]\s*\[\s*[''"`]'
$hit = [regex]::Match($code, $forbidden)
if ($hit.Success) { Stop-WithMessage "not allowed in a saved script: $($hit.Value.Trim()) (use getByRole, getByLabel or getByText)" }
if ($code -cnotmatch '^\s*(//[^\n]*\n\s*)*async\s*(\(\s*page\s*(,\s*input\s*)?\)|page)\s*=>') {
    Stop-WithMessage 'not allowed in a saved script: it must start with async (page, input) =>'
}
if ($Parameters.ContainsKey('dryRun')) { Stop-WithMessage 'dryRun is set with -DryRun, not with -Parameters' }
$final = [regex]::Match($code, '(?m)^\s*//\s*FINAL ACTION')
if ($final.Success -and $code.Substring(0, $final.Index) -cnotmatch 'if\s*\(\s*input\.dryRun\s*!==\s*false\s*\)\s*\{?\s*return\b') {
    Stop-WithMessage 'before // FINAL ACTION the script needs: if (input.dryRun !== false) return ...'
}
# A button that looks like a final action needs the marker, so a dry run can stop before it.
if (-not $final.Success) {
    $buttons = [regex]::Matches($code, '(?s)getByRole\s*\(\s*[''"`]button[''"`]\s*,\s*\{[^}]*?\bname\s*:\s*[''"`]([^''"`]*)[''"`]')
    foreach ($button in $buttons) {
        if ($button.Groups[1].Value -imatch '(Senden|Send|Absenden|Submit|Kaufen|Buy|Bezahlen|Pay|L\u00F6schen|Delete|Ver\u00F6ffentlichen|Publish|Posten|Post)') {
            Stop-WithMessage 'Possible final action without FINAL ACTION marker'
        }
    }
}
if ($CheckOnly) { Write-Output 'run-browser: script check passed'; exit 0 }
if (-not $Url) { Stop-WithMessage '-Url is required' }

$tabId = Join-Path $HOME '.claude\scripts\playwright-chrome\tab-id.ps1'
$workFolder = Join-Path $HOME '.playwright-chrome'
$stamp = [guid]::NewGuid().ToString('N')
$idFile = Join-Path ([IO.Path]::GetTempPath()) "run-browser-$stamp.txt"
$wrapperFile = Join-Path $workFolder "run-browser-$stamp.js"
$problem = $null
$answer = $null
$kept = $null
try {
    $opened = & $tabId -New $Url -IdFile $idFile -Session $Session
    if ($LASTEXITCODE -ne 0) { $problem = "$opened" }
    else {
        $id = ([IO.File]::ReadAllLines($idFile)[0] -split "`t")[0]
        $sent = $Parameters.Clone()
        $sent['dryRun'] = [bool]$DryRun
        $json = ConvertTo-Json -InputObject $sent -Compress -Depth 5
        $closePopups = if ($KeepTab) { 'false' } else { 'true' }
        $body = $code.Trim().TrimEnd(';')
        # The check and the script run in one call, so no other client can swap the tab between them.
        $wrapper = "async page => {`n" +
            "const s = await page.context().newCDPSession(page);`n" +
            "const { targetInfo } = await s.send('Target.getTargetInfo');`n" +
            "await s.detach();`n" +
            "if (targetInfo.targetId !== '$id') throw new Error('the current tab is not the own tab');`n" +
            "const run = (`n" + $body + "`n);`n" +
            "const popups = [];`n" +
            "const watch = p => p.on('popup', q => { popups.push(q); watch(q); });`n" +
            "watch(page);`n" +
            "let result;`n" +
            "try { result = await run(page, " + $json + "); }`n" +
            "finally { await page.waitForTimeout(1000); if ($closePopups) for (const q of popups) if (!q.isClosed()) await q.close(); }`n" +
            "return { ...result, popupsClosed: popups.length };`n}"
        [IO.File]::WriteAllText($wrapperFile, $wrapper, $utf8)
        $oldEncoding = [Console]::OutputEncoding
        Push-Location -LiteralPath $workFolder
        try {
            [Console]::OutputEncoding = $utf8
            $answer = (& playwright-cli --raw "-s=$Session" run-code "--filename=$wrapperFile") -join "`n"
            $exitCode = $LASTEXITCODE
        } finally {
            [Console]::OutputEncoding = $oldEncoding
            Pop-Location
        }
        $result = $null
        if ($exitCode -eq 0 -and $answer.TrimStart().StartsWith('{')) { $result = $answer | ConvertFrom-Json }
        if (-not $result -or $result.ok -isnot [bool] -or -not $result.ok) {
            $problem = "the script did not return ok = true (exit $exitCode): $answer"
        } elseif ($final.Success -and $DryRun -and -not ($result.dryRun -eq $true -and $result.ready -eq $true)) {
            $problem = "the dry run did not return dryRun = true and ready = true: $answer"
        }
    }
} finally {
    if (Test-Path -LiteralPath $wrapperFile) { Remove-Item -LiteralPath $wrapperFile }
    $hasTab = (Test-Path -LiteralPath $idFile) -and (Get-Item -LiteralPath $idFile).Length -gt 0
    if ($hasTab -and $KeepTab) {
        $kept = "tab kept; close it with: & `"$tabId`" -Close `"$idFile`""
    } elseif ($hasTab) {
        $closed = & $tabId -Close $idFile -Session $Session
        if ($LASTEXITCODE -ne 0) { $problem = "$problem; tab not closed ($closed), ids in $idFile" }
        else { Remove-Item -LiteralPath $idFile }
    } elseif (Test-Path -LiteralPath $idFile) { Remove-Item -LiteralPath $idFile }
}
if ($kept) { Write-Output "run-browser: $kept" }
if ($problem) {
    if (-not $DryRun -and $final.Success) { $problem = "$problem`nThe final action may already have happened. Check before any new run." }
    Stop-WithMessage $problem
}
$mode = if ($DryRun) { 'dry run' } else { 'real run' }
$tabState = if ($kept) { 'tab open' } else { 'tab closed' }
Write-Output "run-browser: ok, $mode, $tabState"
Write-Output $answer
exit 0
