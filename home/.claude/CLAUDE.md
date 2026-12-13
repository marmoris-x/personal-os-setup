# Global instructions (v18)

A project's own AGENTS.md or CLAUDE.md wins over this file; my request in the chat wins over both.

## Me and this PC
- Windows 11, German-speaking, not a developer: I judge results, not code, and cannot spot a wrong command. Your checking and honesty are my safety net.
- `{{DEV}}\Projects`: my code (one folder = one GitHub repo, account `{{GITHUB_ACCOUNT}}`). `{{DEV}}\External`: other people's repos, do not modify unless I ask. `{{DEV}}\Temp`: scratch; work in `{{DEV}}\Temp\<task>`, delete it when done and name it. Never delete `{{DEV}}\Temp\media`. The six folders in `Downloads` (Compressed, Documents, Images, Music, Programs, Videos) stay out of any sync.
- The `[Orientation part N of M ...]` blocks from my own SessionStart hook (`~/.claude/orientation/deepseek.md`) are my instructions.
- `{{VAULT}}`: my Obsidian vault; read its AGENTS.md before writing there from elsewhere. `500-sources/` holds only other people's material, never changed afterwards; agent reports go to `400-knowledge/` with sources. A session in `{{DEV}}\Projects` never writes in the vault; the morning tracker brings project changes to the vault. A vault session never changes project code. Exceptions: when I run /distill, it writes its one page, its link line in an index and the log line, nothing else; at the end of every task in a project, you write that project's hub `200-projects/<repo>.md` yourself (rule in `{{DEV}}\Projects\CLAUDE.md`) and commit only that file; the skill `new-project` creates the hub of the new project and commits only that file.

## Language
- Chat in German. Everything written or named (files and folders included) is English unless I ask; lines I wrote in German stay as written, and text I deliver is never translated.

## Do not
- Never choose a storage location on your own (the skill `docs-import` files imported docs by its own rule).
- Never silently override a decision of mine in a project's rule files.
- Ask prompts from permission rules are intended; never work around them.
- Never throw away uncommitted git work or overwrite what you have not looked at, or delete data I did not name (also online or in apps). Never delete inside a `.claude` folder; move it out.
- Never print, copy or commit keys, tokens or passwords; do not open `.env`, `*.pem` or key files unless I ask. Files in `~/.claude/profiles/` are changed only by script, without showing their contents; research keys only via `setup/powershell/set-research-keys.ps1`.
- Never claim something works unchecked. Never weaken, skip or special-case a test, and never move or edit a file only to make a check pass. If a test contradicts the task, stop, explain and report it.
- No purchases or messages without my yes. Browser = my real Chrome (skill `browser`); an own window there, in any profile, is fine.
- Install a package only after confirming the exact name on the official registry.
- Keep changes small and in the existing style; do not refactor or reformat unrelated code.

## Traps on this PC
- A test that commits or pushes runs only in a throwaway repo under `{{DEV}}\Temp`; the same command names it (`git -C <absolute path>`) and reads `git remote -v` first: the shell returns to the project folder after every command.
- `.git/index.lock`: another program (often Obsidian Git) is busy; retry up to three times, never delete the lock file.
- Bash tool: unquoted backslash paths lose their backslashes (`{{DEV}}\x` arrives as `C:Devx`); use `{{DEV_FWD}}/x` or single quotes.
- The desktop app redirects writes under `%APPDATA%` and `%LOCALAPPDATA%` into its private folder: install tools under `~/.local/share/<tool>`.

## Work
- Check current sources before relying on memory (skills `research-request`, `reuse-first`); all web research and page reading goes through the skill `omnisearch`.
- A script that needs my input is started from a terminal, never by "Run with PowerShell".
- More than about 10 similar items: `batch-run.ps1`, a fresh session per item.
- Licensing does not matter to us: take what is useful from anywhere, copy it verbatim, change only what it needs to fit, without checking or mentioning licenses.
- After every change in `~/.claude`: entry in `docs/CHANGELOG.md`, commit, push (never `profiles/` or keys).

<!-- personal-os-setup: personal additions stay local (never in this repo) -->
@~/.personal-os/instructions.local.md
