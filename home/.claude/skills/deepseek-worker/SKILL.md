---
name: deepseek-worker
description: Use when handing a bounded task with a SPEC.md to the headless DeepSeek worker (claude -p with the deepseek profile). No keys or passwords in the task.
---

# DeepSeek worker (headless)

**If the tool `mcp__mode__deepseek` is in your tool list and the mode is `deepseek`, `ds-explore` or `ds-implement`
(see `docs/setup/modes.md`), use only that tool**: it shows the progress band, stops on Esc and cleans up.
In every other mode the tool refuses a call; then, and when the tool is not offered at all (CLI without the
mod, a worker started from a script), the Bash route below is the way, but only when the user asked for the worker.
One exception: the tool has no resume parameter, so a fix round always starts through the script below, also
in the ds modes.

Start it only through the script, never by typing the `claude -p` line yourself:

```
pwsh -NoProfile -File "$HOME/.claude/scripts/deepseek-worker.ps1" -Project <repo> -Spec <repo>/SPEC.md `
  -TestCommand "<test command from SPEC.md>" -TaskFile <utf8-file-with-the-order> -Name <short-name> -Effort high
```

`-Effort low|high|max` (default `high`) is the worker's thinking level; it is set as the process variable
`CLAUDE_CODE_EFFORT_LEVEL`, which beats the profile's `max`. Pass the order as `-TaskFile` (a UTF-8 file):
`-Task "<text>"` also works but quotes, `$` and umlauts then depend on the calling shell.

What the script does (measured 2026-12-04, SETUP-PLAN 7.2/7.3): strips about 40 inherited
Claude/Anthropic variables and sets the DeepSeek values from `profiles/deepseek.json` as process
variables; makes a throwaway worktree under `{{DEV}}\Temp\ds-worktrees`; feeds the order as a UTF-8
file; prints one line per tool step; no fixed time limit: a watchdog kills the process tree only when
no stream-json line came for 12 minutes (`-IdleSec`, keep_alive lines do not count) or after more than
`-MaxSteps` (300) tool steps; Ctrl+C kills the tree and removes the worktree;
saves the result as `patch.diff` in `{{DEV}}\Temp\deepseek-logs\<time>-<name>\` (plus `stream.jsonl`,
`summary.json`, `result.txt`) and removes the worktree. The project's main folder is never changed.
Last line: `RESULT: ok|partial|error|testfail|idle|steplimit | steps | ... | patch=<path>` (with refused
commands the state carries the count, e.g. `partial (2 permission denials)`); exit 0 ok, 1 error/testfail/partial,
2 watchdog (idle or step limit), 3 setup. A Bash call needs no long time limit for it: start the script
as a background command (or through the mod tool `mcp__mode__deepseek`).

- Only with a `SPEC.md` (goal, steps, test command, acceptance criteria). The worker never changes
  it; an objection goes into `DECISIONS.md` (marked "objection, unconfirmed"), then it stops. The
  script puts the SPEC text and `deepseek-worker-rules.md` into the system prompt (the worktree
  lacks ignored files, so no copy of SPEC.md is needed there).
- The acceptance criteria come from `SPEC.md` (or the order) and are checked by the caller against the
  diff; there is no tests-first requirement. The worker builds against them, runs the test command
  until it passes and says per criterion met / not met / not verified. DeepSeek never plans: it only
  gets an order whose decisions are already made.
- Isolation (owner decision 2026-12-04): own config folder `~/.claude-deepseek`, no global CLAUDE.md,
  tools incl. Write, profile hooks run, project CLAUDE.md loads by itself. The mode mod does not load
  there (its `init` line lists no `mode` plugin).
- `-AllowSubagents` only when the order needs one. Without it the worker has no Agent tool.
- From a Claude Desktop session start the script as a background command so the progress lines
  show in "Background tasks".
- Never put `.env`, keys or passwords into the task. Private data and the vault are allowed (owner
  decision 2026-12-05).
- Every order carries the sentence "Do not special-case tests. Never delete, weaken or skip tests
  to make them pass. If a test contradicts the task, stop, explain why, and report it to me
  instead of working around it." (the script appends it).
- Never believe the result: read `patch.diff`, `git apply --check`, apply it in the project, run the
  test yourself, then report. A fix round continues the same session:
  `deepseek-worker.ps1 -Resume <run folder> -TaskFile <correction>`. The new `patch.diff` is
  cumulative against the first run's base commit: apply it to the state before the first patch, not on
  top of it. At most 2 fix rounds, then Opus takes over.
- Interactive DeepSeek session in a terminal: `claude-ds` (same script with `-Interactive`; it strips the
  inherited Claude variables first, so it also works when started from Desktop's terminal).
- Permissions: in the worktree the worker may run any command the order needs (pwsh, npm, python, git ...);
  the one deliberate block is `git push`. A headless run cannot ask, so a refused command is counted from the
  result message: `RESULT: partial (N permission denials)` instead of `ok` (the `[ds] REFUSED commands` line
  names them). Treat `partial` as "part of the order is missing".
- `ok` needs evidence of work (2026-12-06): a non-empty answer, and for a read-only job at least one Read/Glob/Grep
  step; otherwise `partial (empty answer)` / `partial (no read/search tool ran)`. An API failure is its own status
  `error: 402 Insufficient Balance` (or 401 ...), never `ok`. Test: `mods/mode/tests/worker-status.test.ps1`
  (fake claude, no API call; run it against a broken copy with `-Script` to see it red).

## Gotchas
- `git diff --output=<file>` writes the patch; piping it through `Set-Content` adds CRLF and breaks it.
- Never `--bare` for the worker (no Write tool, no hooks; the `-Isolation` switch is gone).
- stderr shows `unrecognized_model deepseek-flash[1m]`: harmless, the request still goes through.
- The test command runs in Git Bash (the worker's Bash tool and the script's own test run). Git Bash rewrites
  `/x`-style switches into paths (`findstr /x` fails), so no `/x` switches: use `grep -qx mars hello.txt` or
  `pwsh -NoProfile -Command "..."`. The script runs the command itself after the worker; `RESULT` carries
  `test=pass|fail (exit N)` and says `ok` only on pass (`testfail` otherwise, exit 1; output in `test.txt`).
- Pure searching/reading: the Desktop mod tool `mcp__mode__deepseek` with `readonly=true` (script `-ReadOnly`):
  tools Read/Glob/Grep only, no worktree, no test command, no patch; the answer is in `result.txt`.
- Never run `claude` with `CLAUDE_CONFIG_DIR` unset on this machine: it then builds `plugins/`, `projects/`,
  `session-env/`, `sessions/` in the current folder (2026-12-04, found in `personal-os-setup`). The script sets it.
