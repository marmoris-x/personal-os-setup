---
name: aistudio-batch
description: Send a list of research prompts to Google AI Studio, one per tab, with Thinking Extra High, the saved "Deep research" system instructions and URL context, then extract every answer, strip the artifacts (English thinking blocks, discarded drafts, UI footer) and build one Markdown document with a single resolved source list at the end. Use when the user says "schick die Anfragen an AI Studio", "Batch in AI Studio", "AI Studio Kapitel", or hands over a prompt file in the `#### Prompt N` format.
---

# AI Studio batch: send, collect, fix, build

Sends N prompts in parallel (one tab each), then turns the answers into one
Markdown file with decoded sources. The fix step removes what AI Studio leaves
in the answer chunk: the model's English thinking blocks, discarded drafts that
were generated before the final answer, and the "Google Search Suggestions" UI
footer.

## Requirements

- Chrome running with the playwright-cli session `chrome` attached
  (`playwright-cli list --all` shows it; otherwise `playwright-cli --raw attach --cdp=chrome`).
- Logged into Google AI Studio, with the system-instruction preset "Deep research" saved.
- `pandoc` on PATH (only needed when a tab returns rendered HTML instead of Markdown).
- Keep the Chrome window not minimized while a batch runs. Add
  `aistudio.google.com` under `chrome://settings/performance` -> "Always keep
  these sites active", so Energy Saver and Memory Saver do not freeze or
  discard tabs mid-generation.

## Prompt file format

````
#### Prompt 1
```markdown
<the chapter prompt>
```
````

Every message is sent as `templates\header.txt` + prompt + `templates\footer.txt`,
joined with exactly two blank lines between the parts. Those two templates are
the fixed frame from the original 16-chapter run (THINK EXTREMELY ... + the
system_identity block "You are an autonomous ..."). The header asks for
100+ sources (owner request 2026-11-28; it was 300+ before). Change the
templates only on request. `__DATE__` in either template is replaced at send
time with the current German date (e.g. `5. Dezember 2026`).

## One command (preferred)

```powershell
pwsh -File scripts\run_all.ps1 -PromptFile <file.txt> [-OutFile <path>] [-Title <text>] [-MaxMinutes 240] [-NewWindow]
```

Runs send -> wait -> collect -> fix -> build. Collect starts immediately after
the last tab finishes, so the tabs can be closed right away; nothing is lost.
Optional `-SkipFix` stops after collect.

`-NewWindow` opens a fresh Chrome window with one empty AI Studio tab per
prompt and uses only those tabs. Without it the skill uses the empty AI Studio
tabs it finds in any window, or opens tabs in the active window.

The send step also prints `Using targets: [...]`: one immutable CDP `targetId`
per prompt. `run_all.ps1` passes that manifest to wait and collect, so a
shifted tab list or a closed neighbouring tab cannot point them at the wrong
page. `-TabIndices` stays as the legacy fallback for manual single steps.

## Workflow (single steps)

All paths: skill folder = `$HOME\.claude\skills\aistudio-batch`.

1. Send (ONE playwright call for all tabs, in parallel, no tab switching):

```powershell
pwsh -File scripts\send_prompts.ps1 -PromptFile <file.txt> [-TabIndices "25,12,19"]
```

Without `-TabIndices` it uses every empty AI Studio tab in tab order and opens
new ones when there are too few. For every tab it checks and, if needed, sets:
Thinking level = Extra High, System instructions = Deep research (preset),
URL context = on, Grounding with Google Search = on. It then inserts the message,
verifies the full text arrived, clicks Run and verifies that generation started.
Chapters map to prompts in the order the script reports. The same output carries
the `Using targets` manifest for steps 2 and 3.

2. Wait (event-driven; a tab is done when Stop is gone and an answer chunk
(`ms-cmark-node` or `div.very-large-text-container`) is stable). ONE run-code
call watches all tabs at once: a MutationObserver per tab pushes changes over
`page.exposeBinding`, Node runs an 800 ms stability timer and re-reads once.
While Stop is present the page pushes nothing, so a long generation costs
almost no events. Finished tabs report after ~0.8 s; no polling and no tab
switching, background tabs and unfocused windows are fine. Each tab is
resolved through its `targetId`; a missing or closed tab fails only its own
chapter (K0N):

```powershell
pwsh -File scripts\wait_done.ps1 -Manifest '[{"n":1,"targetId":"..."}]' -MaxMinutes 240
```

3. Collect the raw answers (manifest order -> K01..Knn). ONE run-code call
reads every page in parallel without `tab-select` and without switching tabs.
A missing tab is reported and the other chapters are still saved; duplicate
`targetId`, promptId or answer text is quarantined; `batch-report.json` records
every status; the script exits 1 if any chapter failed:

```powershell
pwsh -File scripts\collect.ps1 -Manifest '[{"n":1,"targetId":"..."}]' -WorkDir {{DEV}}\Temp\aistudio-batch
```

4. Fix and build one document (removes thinking blocks, drafts, UI footer;
resolves every masked citation link; one deduplicated source list at the end):

```powershell
python -I scripts\fix_chapters.py <WorkDir>
python -I scripts\build_document.py <WorkDir> --out <output.md>
```

`fix_chapters.py` prints one line per chapter and ends with `PROBLEMS 0` when
nothing is left to fix. `build_document.py` calls the resolver from the
`aistudio-sources` skill, reports unresolved links (must be 0), and after the
build checks the final source list for exact duplicate URLs; it exits 1 if any
exact duplicate exists. URLs that differ only in query parameters count as
different sources on purpose.

5. Report the output path and the counts from steps 4.

## What the fix removes

- The search-suggestion UI footer at the end of the chunk: the old
  `Google Search Suggestions ...` text or, since 2026-12-05, the bare list of
  `client=app-vertex-grounding` google.com/search links with its info anchor.
- Everything before the LAST `## Kapitel <n>:` occurrence: this covers the
  discarded first draft and the English thinking block ("Let's verify ...",
  "Browse Call ...", "Full text!"). The final heading often sits mid-line,
  glued to the thinking text, so no line-start anchor is used.
- Trailing English thinking paragraphs after the final chapter text
  (detected by thinking markers and English/German stop-word ratio).
- Escaped citation brackets (`\[\[1\](...)\]` -> `[[1](...)]`) left over from HTML conversion.

Rendered tabs (no `[[N](url)]` in textContent) go through clean_html + pandoc first.

## Gotchas

- AI Studio tabs lose their answers after a reload or after Chrome discards them
  (seen 2026-11-28: tabs showed only the prompt or `chunks: []`). Collect as soon
  as generation is done; if a tab is lost, fall back to an earlier `answer.md`
  (`fix_chapters.py` does this automatically when `full.json` is missing or empty).
- Answers longer than 65,536 output tokens continue "in multiple parts". If a
  chapter ends mid-sentence, the continuation part is missing; the tab shows it
  only while it is loaded. Nothing to fix in the text itself.
- The prompt echo is a `ms-prompt-chunk` too. `extract_tab.js` skips chunks that
  start with `THINK EXTREMELY`; never remove that check.
- After a send error (`Run button` timeout, `locator.click` timeout) do NOT
  resend blindly: the prompt may already sit in the tab. Probe all tabs first
  (`page.context().pages()` in one `run-code`, count `ms-prompt-chunk` and the
  Stop button); only tabs with 0 chunks are really empty. Seen 2026-11-28: a
  run aborted at K07 with "Run button" timeout although all 7 tabs had the
  prompt and were generating.
- `tab-list` indexes are not stable across windows, focus changes, or a user
  closing a tab. Send, wait and collect carry the immutable CDP `targetId`
  manifest instead; never reuse positions when the manifest exists. The legacy
  `collect -TabIndices` now aborts when `tab-select` fails, but only the
  manifest makes the wrong-tab read impossible.
- A tab of an unsaved chat keeps `.../prompts/new_chat`; several such tabs
  share the same URL. It is not an identity. `targetId` is; the promptId is
  only a secondary check, and `new_chat` is ignored for duplicates.
- Very large answers (Deep research reports) render into
  `div.very-large-text-container` and have no `ms-cmark-node`; the answer
  predicate must accept either marker. The agent-activity ("Thought") chunk
  has neither; counting it was the "done at 107 chars" bug of 2026-12-05.
- One closed or missing tab must never abort the whole collect: extract per
  entry, save the valid chapters, write `batch-report.json`, exit 1. Do not
  replace that with `Promise.all` and a shared abort.
- `run_all.ps1` propagates the collect exit code (also with `-SkipFix`); a
  failed chapter is not reported as success.
- Sending runs as ONE `run-code` call over `page.context().pages()`; every tab
  is driven directly in the background, so there is no tab switch and no
  per-tab process start. Measured 2026-11-28: 0.04 s for one tab, all 7 in
  parallel. Never reintroduce `tab-select` + one call per tab: that costs
  ~9 s per tab, and the owner rejected it twice.
- `page.context().pages()[i]` IS tab-list index `i` (verified 2026-11-28);
  the arrays handed to the JS must be built explicitly (`'[' + ... + ']'`),
  because `ConvertTo-Json -AsArray` wraps an existing array a second time.
- The system-instructions dialog save is automatic ("Instructions are saved in
  local storage"); close it with the button matching /schlie/ (German UI).
- `playwright-cli` must run from `$HOME\.playwright-chrome`; the scripts do this themselves.
- PowerShell: `$tab:` inside a double-quoted string breaks; write `${tab}:`.
- AI Studio renamed the preset to "Deep research" (seen 2026-12-05, was
  "Deep Research"); the matcher is case-insensitive, so both spellings work.
- Never close or replace a tab that already holds a sent request, even if it
  looks frozen: AI Studio almost always still delivers. Closing and resending
  burns quota and time and clutters the history. Keep probing that tab;
  `wait_done.ps1` treats a failed probe as "still running", never as lost.
- AI Studio changed the search-suggestion footer (seen 2026-12-05): no heading
  text any more, just google.com/search links tagged `client=app-vertex-grounding`
  and a `/docs/google-search` info anchor. `fix_chapters.py` cuts at that tag;
  never rely on the old "Google Search Suggestions" wording alone.
- Hidden tabs pause `requestAnimationFrame`; Playwright's click stability check
  then never completes. Settings and Run start through DOM clicks (`el.click()`)
  in `send_prompts.ps1`. A force click on Run does not start generation in a
  hidden tab; a DOM click does (measured 2026-12-05).
- `clearTimeout(t)` leaves `t` set. A watcher push cleared the 800 ms quiet
  timer but the stale handle blocked re-arming, so the watcher hung with both
  answers already done (seen 2026-12-05). Always set the handle to null after
  clearing.
- The watcher holds ONE blocking `run-code` call until all tabs settle; the
  per-tab deadline is `-MaxMinutes`. Stopping the call leaves the observers in
  the pages (harmless); a closed tab ends its watcher.
- Open all tabs of a batch in ONE action, never one per tab. Owner correction
  2026-12-05 (three separate `tab-new` calls). The loop in `send_prompts.ps1`
  that opens missing tabs is the known defect; the fix is pending.
- AI Studio can block a whole answer server-side with "Recitation block"
  (seen 2026-12-05: 3 of 9 deep-research answers). The model turn then shows
  only that warning and the answer area stays empty; `wait_done` reports
  "generation ended without answer text", collect "empty answer", the other
  chapters are still saved and `run_all` exits 1. This is not a pipeline
  defect: resend the blocked chapter. A prompt that caps verbatim quotes
  (own words otherwise, at most ~15 words per quote) passed in testing.
