#Requires -Version 7.0
<#
Sends one prompt per Google AI Studio tab, fast: ONE playwright call for all
tabs, all in parallel, with no tab switching at all. Playwright drives each
page directly through the browser context, so the 2 process starts per tab
(tab-select + run-code) are gone.

The prompt file uses the same format as the original batch:
    #### Prompt 1
    ```markdown
    ...
    ```
Any fence language works (markdown, text, md). Each message is assembled as:
templates\header.txt + prompt + templates\footer.txt

For every tab the script verifies (and if needed sets):
  - Thinking level = Extra High
  - System instructions preset = Deep research
  - URL context = on
  - Grounding with Google Search = on

Usage:
  pwsh -File send_prompts.ps1 -PromptFile <file.txt> [options]

Options:
  -TabIndices "25,12,19"   explicit playwright tab indexes (default: all
                           empty AI Studio tabs, in tab order)
  -NewWindow               open a fresh Chrome window in the Default profile
                           with one empty AI Studio tab per prompt
  -SkipSettingsCheck       do not verify/adjust the run settings
  -WorkDir <dir>           where the per-tab script is written
                           (default: %TEMP%\aistudio-batch)
#>
param(
    [Parameter(Mandatory = $true)][string]$PromptFile,
    [string[]]$TabIndices = @(),
    [switch]$NewWindow,
    [switch]$SkipSettingsCheck,
    [string]$WorkDir = (Join-Path {{TEMP_ENV}} "aistudio-batch")
)

$ErrorActionPreference = "Stop"
# playwright-cli writes UTF-8; keep captured tab titles intact.
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$TabIndices = @($TabIndices) -join ","
$skillDir = Split-Path -Parent $PSScriptRoot
$headerFile = Join-Path $skillDir "templates\header.txt"
$footerFile = Join-Path $skillDir "templates\footer.txt"
$chromeDir = Join-Path $HOME ".playwright-chrome"
$session = "chrome"

function Invoke-Pw {
    param([string[]]$PwArgs)
    Push-Location $chromeDir
    try {
        $out = & playwright-cli --raw "-s=$session" @PwArgs 2>&1
        return ($out -join "`n")
    } finally {
        Pop-Location
    }
}

function ConvertFrom-PwJson {
    param([string]$Text)
    try {
        $obj = $Text | ConvertFrom-Json
        if ($obj -is [string]) { $obj = $obj | ConvertFrom-Json }
        return $obj
    } catch {
        $snippet = $Text
        if ($snippet.Length -gt 200) { $snippet = $snippet.Substring(0, 200) }
        throw "playwright-cli returned no JSON: $snippet"
    }
}

function Get-Prompts {
    param([string]$Path)
    $raw = [IO.File]::ReadAllText($Path)
    $blockMatches = [regex]::Matches($raw, '(?s)####\s*(?:Prompt|Anfrage)\s*(\d+)[^\r\n]*\r?\n\s*```[a-zA-Z]*\r?\n(.*?)\r?\n```')
    if ($blockMatches.Count -eq 0) { throw "No '#### Prompt N' / '#### Anfrage N' blocks with code fences found in $Path" }
    $list = @()
    foreach ($m in $blockMatches) {
        $list += [pscustomobject]@{ N = [int]$m.Groups[1].Value; Text = $m.Groups[2].Value }
    }
    return $list | Sort-Object N
}

function Get-Tabs {
    $out = Invoke-Pw @("tab-list")
    $tabs = @()
    foreach ($line in ($out -split "`n")) {
        if ($line -match '^\s*-\s*(\d+):\s*(\(current\)\s*)?\[(.*?)\]\((.*?)\)\s*$') {
            $tabs += [pscustomobject]@{
                Idx     = [int]$Matches[1]
                Title   = $Matches[3]
                Url     = $Matches[4]
                Current = [bool]$Matches[2]
            }
        }
    }
    return $tabs
}

function Test-EmptyStudioTab {
    param($Tab)
    if ($Tab.Url -notmatch 'aistudio\.google\.com/u/\d+/prompts/') { return $false }
    if ($Tab.Title -match 'Untitled prompt|Playground|New prompt|^Google AI Studio$') { return $true }
    return $false
}

$SEND_ALL_JS = @'
async page => {
  const items = __ITEMS__;
  const idxs = __IDX__;
  const skip = __SKIP__;
  const pages = page.context().pages();
  const sleep = (p, ms) => p.waitForTimeout(ms);
  const probe = async p => {
    try {
      return await p.evaluate(() => {
        const ta = document.querySelector('textarea');
        return {
          ta: ta ? ta.value.length : -1,
          chunks: document.querySelectorAll('ms-prompt-chunk').length
        };
      });
    } catch (e) { return { ta: -1, chunks: 0 }; }
  };
  let pairs;
  if (idxs.length) {
    pairs = idxs.map(i => ({ p: pages[i], idx: i })).filter(x => x.p);
    if (pairs.length < items.length) {
      throw new Error('only ' + pairs.length + ' of ' + idxs.length + ' tab indexes exist');
    }
  } else {
    pairs = [];
    for (let i = 0; i < pages.length; i++) {
      const p = pages[i];
      if (!/aistudio\.google\.com\/u\/0\/prompts\//.test(p.url())) continue;
      const s = await probe(p);
      if (s.chunks === 0) pairs.push({ p: p, idx: i });
    }
    if (pairs.length < items.length) {
      throw new Error('only ' + pairs.length + ' empty AI Studio tabs for ' + items.length + ' prompts');
    }
  }
  const sendOne = async (p, item, idx) => {
    const t0 = Date.now();
    const fixed = [];
    const readState = () => p.evaluate(() => {
      const t = document.body.innerText;
      function sw(label) {
        for (const s of document.querySelectorAll('[role=switch]')) {
          let n = s;
          for (let k = 0; k < 4 && n.parentElement; k++) n = n.parentElement;
          const ctx = (n.textContent || '').replace(/\s+/g, ' ').trim();
          if (ctx.includes(label) && ctx.length < 100) return s.getAttribute('aria-checked') === 'true';
        }
        return null;
      }
      return {
        think: /Extra High/.test(t),
        sys: !/Optional tone and style instructions/.test(t),
        url: sw('URL context'),
        ground: sw('Grounding with Google Search')
      };
    });
    let st = await readState();
    // Hidden tabs: Playwright's stability checks wait on rAF and never finish.
    // Click through the DOM instead; Angular handles a plain click event.
    const clickDom = sel => p.evaluate(s => {
      const el = document.querySelector(s);
      if (!el) return false;
      el.click();
      return true;
    }, sel);
    const clickOption = t => p.evaluate(x => {
      const el = [...document.querySelectorAll('mat-option')]
        .find(o => (o.textContent || '').trim().toLowerCase() === x.toLowerCase());
      if (!el) return false;
      el.click();
      return true;
    }, t);
    if (!skip) {
      if (!st.think) {
        if (!(await clickDom('mat-select[aria-label="Thinking Level"]'))) throw new Error('Thinking Level not found');
        await p.waitForTimeout(150);
        if (!(await clickOption('Extra High'))) throw new Error('Extra High option not found');
        await p.waitForTimeout(100);
        fixed.push('thinking');
      }
      if (!st.url) {
        if (!(await clickDom('button[role=switch][aria-label="Browse the url context"]'))) throw new Error('URL context switch not found');
        fixed.push('url-context');
      }
      if (!st.ground) {
        if (!(await clickDom('button[role=switch][aria-label="Grounding with Google Search"]'))) throw new Error('Grounding switch not found');
        fixed.push('grounding');
      }
      if (!st.sys) {
        const sysClicked = await p.evaluate(() => {
          const b = [...document.querySelectorAll('button')].find(x =>
            (x.getAttribute('aria-label') || x.textContent || '').trim() === 'System instructions');
          if (!b) return false;
          b.click();
          return true;
        });
        if (!sysClicked) throw new Error('System instructions button not found');
        await p.waitForTimeout(250);
        const comboClicked = await p.evaluate(() => {
          const d = document.querySelector('mat-dialog-container');
          const c = d && d.querySelector('[role=combobox]');
          if (!c) return false;
          c.click();
          return true;
        });
        if (!comboClicked) throw new Error('preset combobox not found');
        await p.waitForTimeout(250);
        if (!(await clickOption('Deep research'))) throw new Error('Deep research option not found');
        await p.waitForTimeout(100);
        const closed = await p.evaluate(() => {
          const d = document.querySelector('mat-dialog-container');
          const b = d && [...d.querySelectorAll('button')].find(x =>
            /schlie|close/i.test(x.getAttribute('aria-label') || x.textContent || ''));
          if (!b) return false;
          b.click();
          return true;
        });
        if (!closed) await p.keyboard.press('Escape');
        fixed.push('system-instructions');
      }
      const tSettle = Date.now();
      st = await readState();
      while (!(st.think && st.sys && st.url && st.ground) && Date.now() - tSettle < 5000) {
        await sleep(p, 25);
        st = await readState();
      }
      if (!(st.think && st.sys && st.url && st.ground)) {
        throw new Error('settings incomplete ' + JSON.stringify(st));
      }
    }
    const ta = p.locator('textarea').first();
    await ta.waitFor({ state: 'visible', timeout: 30000 });
    await ta.fill(item.text);
    let v = await ta.inputValue();
    if (v.length < item.text.length) {
      // fill() can miss the last characters on a busy Angular input; set the
      // value through the native setter and fire input as a fallback.
      await p.evaluate((value) => {
        const el = document.querySelector('textarea');
        const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
        setter.call(el, value);
        el.dispatchEvent(new Event('input', { bubbles: true }));
      }, item.text);
    }
    const v2 = await ta.inputValue();
    if (v2.length < item.text.length) throw new Error('insert incomplete ' + v2.length + '/' + item.text.length);
    // A locator click (even with force) does not start generation in a hidden
    // tab; a plain DOM click on the Run button does.
    const runClicked = await p.evaluate(() => {
      const b = [...document.querySelectorAll('button')].find(x =>
        /^(Run|Ausf)/i.test(((x.getAttribute('aria-label') || '') + ' ' + (x.textContent || '')).trim()));
      if (!b || b.disabled) return false;
      b.click();
      return true;
    });
    if (!runClicked) throw new Error('Run button not found or disabled');
    let stop = false;
    const tStart = Date.now();
    while (!stop && Date.now() - tStart < 10000) {
      stop = await p.evaluate(() => [...document.querySelectorAll('button')].some(b => /stop/i.test(b.textContent)));
      if (!stop) await p.waitForTimeout(25);
    }
    if (!stop) throw new Error('generation did not start');
    // Immutable CDP targetId: the manifest key for wait/collect. It survives
    // the new_chat -> <id> URL change and any tab-list shift.
    let targetId = null;
    try {
      const cdp = await p.context().newCDPSession(p);
      try {
        const info = await cdp.send('Target.getTargetInfo');
        targetId = info.targetInfo.targetId;
      } finally {
        try { await cdp.detach(); } catch (e) {}
      }
    } catch (e) {
      targetId = null;
    }
    return { ok: true, n: item.n, idx: idx, url: p.url(), targetId: targetId, len: v2.length, fixed: fixed, sec: (Date.now() - t0) / 1000 };
  };
  const settled = await Promise.allSettled(items.map((it, i) => sendOne(pairs[i].p, it, pairs[i].idx)));
  return JSON.stringify(settled.map((r, i) => r.status === 'fulfilled'
    ? r.value
    : { ok: false, n: items[i].n, idx: pairs[i].idx, error: String(r.reason).slice(0, 300) }));
}
'@

# --- main ---------------------------------------------------------------

$prompts = @(Get-Prompts $PromptFile)
$header = [IO.File]::ReadAllText($headerFile)
$footer = [IO.File]::ReadAllText($footerFile)
$dateText = (Get-Date).ToString("d. MMMM yyyy", [Globalization.CultureInfo]::GetCultureInfo("de-DE"))
$header = $header.Replace("__DATE__", $dateText)
$footer = $footer.Replace("__DATE__", $dateText)
Write-Host "Prompts in file: $($prompts.Count)"

New-Item -ItemType Directory -Force $WorkDir | Out-Null
$jsPath = Join-Path $WorkDir "send.js"

$targets = @()
if ($NewWindow) {
    # Open a fresh Chrome window in the Default profile, one empty AI Studio
    # tab per prompt. Start-Process is used because CDP Target.createTarget
    # with newWindow:true opens the window in the session's own profile, not
    # in the profile the user is looking at (measured 2026-11-28).
    $before = @(Get-Tabs | ForEach-Object { $_.Idx })
    $url = 'https://aistudio.google.com/u/0/prompts/new_chat'
    $urls = @()
    for ($k = 0; $k -lt $prompts.Count; $k++) { $urls += $url }
    $chromeExe = (Get-Command chrome.exe -ErrorAction SilentlyContinue).Source
    if (-not $chromeExe) { $chromeExe = Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe' }
    if (-not (Test-Path -LiteralPath $chromeExe)) { throw "chrome.exe not found" }
    Start-Process $chromeExe -ArgumentList (@('--profile-directory=Default', '--new-window') + $urls)
    Start-Sleep -Seconds 6
    $tabs = @(Get-Tabs)
    $targets = @($tabs | Where-Object { $before -notcontains $_.Idx } | Sort-Object Idx | ForEach-Object { $_.Idx })
    if ($targets.Count -lt $prompts.Count) {
        Start-Sleep -Seconds 5
        $tabs = @(Get-Tabs)
        $targets = @($tabs | Where-Object { $before -notcontains $_.Idx } | Sort-Object Idx | ForEach-Object { $_.Idx })
    }
    if ($targets.Count -lt $prompts.Count) { throw "Could not open $($prompts.Count) tabs in a new window (found $($targets.Count))" }
    $targets = @($targets | Select-Object -Last $prompts.Count)
} else {
    $tabs = @(Get-Tabs)
    if ($TabIndices) {
        $targets = @($TabIndices -split ',' | ForEach-Object { [int]$_.Trim() })
    } else {
        $targets = @($tabs | Where-Object { Test-EmptyStudioTab $_ } | ForEach-Object { $_.Idx })
    }
    if ($targets.Count -lt $prompts.Count) {
        $need = $prompts.Count - $targets.Count
        Write-Host "Only $($targets.Count) tabs, opening $need new ones"
        for ($k = 0; $k -lt $need; $k++) {
            $null = Invoke-Pw @("tab-new", "https://aistudio.google.com/u/0/prompts/new_chat")
            Start-Sleep -Milliseconds 700
        }
        Start-Sleep -Seconds 2
        $tabs = @(Get-Tabs)
        $targets = @($tabs | Where-Object { Test-EmptyStudioTab $_ } | ForEach-Object { $_.Idx } | Sort-Object -Unique)
    }
    $targets = @($targets | Sort-Object)
    if ($targets.Count -gt $prompts.Count) { $targets = @($targets[0..($prompts.Count - 1)]) }
}
if ($targets.Count -gt 0) { Write-Output "Using tabs: $($targets -join ', ')" }
$skipLiteral = if ($SkipSettingsCheck) { "true" } else { "false" }

# Build all messages up front, then send them in ONE playwright call.
$items = @()
foreach ($p in $prompts) {
    $message = $header.TrimEnd() + "`n`n`n" + $p.Text.TrimEnd() + "`n`n`n" + $footer.TrimStart()
    # Browsers store \n only; CRLF input would fail the length check.
    $message = $message -replace "`r", ""
    $items += [pscustomobject]@{ n = $p.N; text = $message }
}
# -AsArray wraps an existing array a second time (measured 2026-11-28), so
# both JSON arrays are built explicitly.
$idxJson = '[' + ((@($targets) | ForEach-Object { "$_" }) -join ',') + ']'
$itemJson = '[' + ((@($items) | ForEach-Object { ConvertTo-Json $_ -Compress -Depth 5 }) -join ',') + ']'
$js = $SEND_ALL_JS.Replace('__SKIP__', $skipLiteral).
    Replace('__IDX__', $idxJson).
    Replace('__ITEMS__', $itemJson)
[IO.File]::WriteAllText($jsPath, $js, (New-Object Text.UTF8Encoding($false)))

$sw = [Diagnostics.Stopwatch]::StartNew()
$out = Invoke-Pw @("run-code", "--filename=$jsPath")
$result = ConvertFrom-PwJson $out
$sw.Stop()

$ok = @($result | Where-Object { $_.ok })
$bad = @($result | Where-Object { -not $_.ok })
foreach ($r in ($ok | Sort-Object n)) {
    Write-Host ("K{0:D2} tab {1}: sent ({2} chars) in {3:N1}s [{4}]" -f $r.n, $r.idx, $r.len, $r.sec, (($r.fixed | Where-Object { $_ }) -join ","))
}
foreach ($r in ($bad | Sort-Object n)) {
    Write-Host ("K{0:D2} tab {1}: FAILED {2}" -f $r.n, $r.idx, $r.error)
}
$used = @($ok | ForEach-Object { $_.idx } | Sort-Object)
if ($used.Count -gt 0) { Write-Output "Using tabs: $($used -join ', ')" }
$manifestItems = @($ok | Sort-Object n | Where-Object { $_.targetId } | ForEach-Object {
    [pscustomobject]@{ n = [int]$_.n; targetId = [string]$_.targetId }
})
if ($manifestItems.Count -gt 0 -and $manifestItems.Count -eq $ok.Count) {
    $manifestJson = '[' + (($manifestItems | ForEach-Object { ConvertTo-Json $_ -Compress -Depth 5 }) -join ',') + ']'
    Write-Output "Using targets: $manifestJson"
} else {
    Write-Host "WARNING: targetId missing for some tabs; run_all falls back to tab indexes."
}
Write-Host ("Send call took {0:N1}s for {1} prompts" -f $sw.Elapsed.TotalSeconds, $prompts.Count)
if ($bad.Count -gt 0) { throw "$($bad.Count) of $($result.Count) prompts failed" }
Write-Host "All prompts sent. Generation runs in parallel in the tabs."
