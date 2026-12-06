---
name: session-rescue
description: Diagnoses and repairs a broken Claude Code session file (.jsonl) so it resumes against DeepSeek, Claude or an OpenAI-compatible gateway. Runs a read-only diagnosis first, writes a repaired clone with new UUIDs plus an .orig backup outside projects/, and live-verifies the clone non-destructively. Invoke when a session fails with HTTP 400/422/404 errors (tool definition, thinking signature, system role, Artifact schema), hangs, or resumes with 0% context.
argument-hint: "[project-path-or-session-id] [--target deepseek|claude|gateway] [--diagnose|--fix]"
disable-model-invocation: true
---

# Session rescue

`$ARGUMENTS` carries `[project-path-or-session-id] [--target deepseek|claude|gateway] [--diagnose|--fix]`.
Pass it to the script as given.

The script and the error-pattern reference are a **baseline toolkit, not an
exhaustive checklist**. Diagnose from the actual failure, repair only an
isolated clone, and prove the result with a live test. The loop is capped at
**4 repair/test cycles**; after that, stop and report the root cause.

## Safety contract

- Never edit, move or delete an original `.jsonl` file. Read it only.
- `--diagnose` is read-only. `--fix` without `--execute` is a dry run.
- `--fix --execute` writes a byte-identical `.orig` backup **outside any
  `projects/` folder** and a clone named `<new-uuid>.jsonl`. The original stays
  untouched; the clone keeps new chain UUIDs. The clone is the only new
  `.jsonl` under `projects/`; no backup `.jsonl` is written there.
- Never create symlinks or NTFS junctions inside `projects/` or `skills/`; the
  script refuses a symlinked or junction clone directory.
- Never change `settings.json`, `profiles/*`, the registry, PowerShell
  profiles, Windows settings, `{{DEV_FWD}}/Projects/*`, `personal-os-setup`, or Git
  (no commit, no CHANGELOG edits for this skill).
- Delete nothing without the user's explicit yes. Temporary test files live in
  `%TEMP%` and are removed after the run.

## Adaptive repair loop

Run these steps in order. A cycle means repair -> live test.

1. **Diagnose.** Read-only first:
   `python -I "${CLAUDE_SKILL_DIR}/scripts/session_rescue.py" --diagnose <path-or-id>`
   Show findings, error rows and the suggested target in the user's language.
2. **Isolate.** Decide whether the failure is stored in the transcript or
   emitted at request time. A `--tools ""` run disables dynamic tool delivery;
   a `$env:CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS="1"` run disables the
   mid-conversation tool-change beta. Run both only in `%TEMP%`, only when the
   first live test fails.
3. **Repair the clone.**
   `--fix --dry-run --target <profile>` first; show the plan and ask before
   writing. Then `--fix --execute --target <profile>`. Never repair the
   original in place.
4. **Live verify** against the intended profile with the non-destructive
   command below. Record exit code, output, and the `--debug-file`.
5. **Inspect a failure.** Read the real CLI output, the debug file, and the
   offending `messages[N]` index or JSONL record. Compare stored versus
   dynamically emitted blocks with the isolation runs from step 2.
6. **Adapt the fix.** Apply the smallest targeted change to the clone. If the
   cause is purely client-side emission, use a transient launch variable or a
   local proxy (`yetone/magpie` v0.1.3085+ or `MultiClaude`) instead of editing
   the transcript. If the error is genuinely new, add it to
   `${CLAUDE_SKILL_DIR}/references/error-patterns.md` after confirming it.
7. **Re-verify.** Success means `Exit 0` and a model answer. Stop at 4 cycles
   with a clear root-cause report, what was ruled out, and the exact failing
   output.

## Live verification (non-destructive)

Start **without** extra environment flags, so a clean session stays flag-free.
Use the profile command that matches the target:

- DeepSeek: `claude-ds` (hyphenated). Never `claude -ds`; never add a second
  `--settings` when `claude-ds` already sets one.
- Claude Pro: `claude`.
- OpenRouter: `claude-or`.

```powershell
Set-Location "<project-path>"
claude-ds -p --resume "<clone-uuid>" --fork-session `
  --disallowedTools "Bash,PowerShell,Edit,Write,MultiEdit,NotebookEdit,Agent,WebFetch,WebSearch" `
  --permission-mode plan --no-session-persistence `
  --debug-file "{{TEMP_ENV}}/session-rescue-verify.log" "Answer only with OK"
```

Rules for this test:

- Always lock tools and persistence with `--disallowedTools`, `--permission-mode
  plan` and `--no-session-persistence`; always pass `--debug-file`.
- Never use `--max-turns`; it does not exist in CLI 2.1.325.
- `--fork-session` plus `--no-session-persistence` writes no new session file
  and leaves the clone hash unchanged.
- Run first without flags. Only if it fails, repeat with `--tools ""` or with
  `$env:CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS="1"` set in that one shell, and
  remove the variable afterwards.
- Any HTTP 400/422/404, a hang, or a 0%-context resume is a failure, even
  when the process exits normally.

### `-p` versus interactive: the Artifact gap

`claude -p` omits the `Artifact` tool, while an interactive DeepSeek session
includes it. Its schema regex `^[^\0]*$` can trigger
`400 Invalid schema for function 'Artifact'`. A passing `-p` test therefore does
not prove an interactive launch is clean. If the user will open the clone
interactively, include `CLAUDE_CODE_DISABLE_ARTIFACT="1"` in the launch command
below; it is a transient RAM variable and changes no file.

## Known error families

| Family | Typical message | Baseline repair |
|---|---|---|
| DeepSeek 422 tool changes | `unknown variant 'tool_definition', expected 'tool_reference'` | remove `tool_addition`/`tool_removal`; convert `tool_definition`/`tool_reference` to text; strip deferred/MCP attachment rows |
| DeepSeek 400 content | `redacted_thinking`, server-tool blocks, assistant images | `--target deepseek` removes them |
| DeepSeek missing thinking | `content[].thinking ... must be passed back` | opt-in `--fix-missing-thinking` only after this exact live failure |
| Claude thinking signature | `Invalid signature in thinking block` | `--target claude` strips thinking in the clone |
| Gateway system role | `Unexpected role "system"` / empty system block | `--target gateway` rewrites conversation system rows |
| Artifact schema | `400 Invalid schema for function 'Artifact'` | transient `CLAUDE_CODE_DISABLE_ARTIFACT=1`; no file edit |
| Structure | dangling `parentUuid`, orphan tool pairs, split `progress` leaves | DAG repair in the clone |

Full tables: `${CLAUDE_SKILL_DIR}/references/error-patterns.md`.

## Commands

```powershell
python -I "${CLAUDE_SKILL_DIR}/scripts/session_rescue.py" --help
python -I "${CLAUDE_SKILL_DIR}/scripts/session_rescue.py" --list
python -I "${CLAUDE_SKILL_DIR}/scripts/session_rescue.py" --diagnose <path-or-id>
python -I "${CLAUDE_SKILL_DIR}/scripts/session_rescue.py" --fix --dry-run --target deepseek <path-or-id>
python -I "${CLAUDE_SKILL_DIR}/scripts/session_rescue.py" --fix --execute --target deepseek --project-path "<project-path>" <path-or-id>
```

The clone defaults to the source folder. For `--resume` to find it, the clone
must sit in `<config>/projects/<slug>/`; pass `--clone-dir` when repairing from
an `.orig` backup. The backup defaults to
`<config>/backups/session-rescue/<YYYY-MM-DD>/<file>.orig` and is never placed
inside `projects/`.

## Final output: exact launch command

Only after the live verification test passes (`Exit 0`), give a short summary
(original untouched, backup path, clone path and UUID, test result) and the
exact one-liner that matches what actually worked.

Default interactive DeepSeek launch, including the Artifact guard:

```powershell
Set-Location "<project-path>"; $env:CLAUDE_CODE_DISABLE_ARTIFACT="1"; claude-ds --resume "<clone-uuid>"; Remove-Item Env:\CLAUDE_CODE_DISABLE_ARTIFACT -ErrorAction SilentlyContinue
```

If the live test proved that `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS="1"` was
also needed for dynamic MCP/ToolSearch emission, use the combined one-liner:

```powershell
Set-Location "<project-path>"; $env:CLAUDE_CODE_DISABLE_ARTIFACT="1"; $env:CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS="1"; claude-ds --resume "<clone-uuid>"; Remove-Item Env:\CLAUDE_CODE_DISABLE_ARTIFACT,Env:\CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS -ErrorAction SilentlyContinue
```

Fallback when `claude-ds` is unavailable:

```powershell
claude --settings "{{HOME}}\.claude\profiles\deepseek.json" --resume "<clone-uuid>"
```

Always remind the user to run `/rename <clear-name>` right after opening, so
the clone is unmistakable in `/resume`.
