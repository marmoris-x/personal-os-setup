# {{DEV}}\Projects — the owner's own repositories

## Size the task first, and say which tier you picked
- small (one or two files, one sentence): do it, run one relevant check, no plan, no review.
- medium (several files or a new script): short `SPEC.md` (owner approves), the project's check command; review subagent only for security topics.
- large (system-wide, irreversible, publishing, or a task file says so): `/grill-me`, then `SPEC.md`, full acceptance run, review subagent.
- A higher tier is never a reason for longer reports. For medium and large tasks suggest `/grill-me` first; plan mode stays off while grilling.

## Planning and running
- Take stock before every plan (files, installs, earlier attempts): looked up, not assumed.
- `SPEC.md` holds: goal, return format, warnings, context, what is not part of the task, steps, test command, one acceptance command per part, default decisions, exactly two stop reasons, from medium size a pre-mortem. Written only with the owner's yes. An order already written out in the setup plan counts as approved: stop only for deleting, money, publishing, a new storage place or keys. After grill-me, implement in a fresh session.
- If a repeatable browser or shell flow succeeded, offer a Playwright or PowerShell script.
- Everything not covered by the stop reasons is decided by the defaults and reported. All questions bundled once at the start. Nothing "for later": finish leftovers; only what waits for a future event goes into `PROGRESS.md` with a date.
- While working run only the checks of changed files; the full acceptance run once at the end, in the background. No baseline measurement unless the task is about measuring or speed.
- Review (only large or security-relevant): `/code-review` for a code diff, or the `reviewer` subagent checking the result against `SPEC.md`; report only what is wrong or misses the requirement.
- Check scripts print failures plus one summary line; full output goes to a log file in the task folder. Evaluate large data with a script.
- Reuse before writing (skill `reuse-first`). Check whether a small script is enough before starting subagents. A project without a check command gets one; every new check fails once on a broken copy before it is believed.
- Measure yourself: a subagent's statement is not a measurement. Numbers that age (advisories, stars, prices) are not written into documents; point to the living source and read such a value from two sources.
- Nothing new (skill, automation) for something not yet done by hand successfully once.

## Delegation
- Opus: planning, anything critical (data, login, core logic, architecture), final acceptance. Explore (Haiku): searching and reading, before reading many files yourself. implementer (Sonnet): clear implementation. DeepSeek worker: bounded task with a `SPEC.md` and decided choices, no keys (skill `deepseek-worker`); DeepSeek never plans. reviewer: read-only at the end. One writer per worktree. Forks (run on Opus) only when a task needs much prior context.

## Project files (create only when needed)
- `CLAUDE.md`: fixed rules; changed by an agent only with the owner's yes.
- `PROGRESS.md`: working memory. Top block, overwritten: current state, next step, open questions, active files; below `---`: milestones and "do not try again". Read it at task start and compare with `git log` and the real state. Overwrite the top block before the final report, before `/clear` and before a pause.
- `SPEC.md`: frozen order. Workers never change it; objections go into `DECISIONS.md` (marked "objection, unconfirmed"), then they stop.
- `DECISIONS.md`: date, decision, why, rejected alternatives; append only, only after the owner's "festhalten"; outdated entries marked "superseded by ...".
- `BACKLOG.md` (idea with date, not an order), `docs/lessons.md` (search, never read whole), `docs/research/`, `CHANGELOG.md`.
- In a public repository `PROGRESS.md`, `SPEC.md`, `DECISIONS.md`, `BACKLOG.md` and `docs/research/` are in `.gitignore`; never run `git clean` without a yes.

## Git
- One commit per finished step; `git status` first, stage only your files. Conventional Commits (`type(scope): description`). Push after every commit (never forced); say "pushed" only with the `git ls-remote <remote> <branch>` line.
- Before the first commit `.env`, `*.key`, `*.pem` and token files are in `.gitignore`. A committed key counts as public: revoke and replace it first. Run `gitleaks version` before relying on a secret scan.

## Hub rule: write the project hub yourself, at the end of every task

After PROGRESS.md and before your final reply, update `{{VAULT}}\200-projects\<repo>.md`
(`<repo>` = the repository folder name). A task that changed nothing needs no update.

1. `## Status`: where the project stands now, 1-3 sentences in your own words. `## Next step`:
   replace it. `## Goal`: only when it changed.
2. `## Timeline`: append one line `- <YYYY-MM-DD> — <what changed>`.
3. Frontmatter: set `hub_written: <now, local time, yyyy-MM-ddTHH:mm:ss>`. Read the time with
   `Get-Date -Format s` (you have no clock), and do this step after the project's own last
   commit, because a commit newer than `hub_written` makes the hub look stale again. Change no
   other key (the tracker owns `last_activity`, `uncommitted`, `unpushed`).
4. Commit only that file in the vault, then push, never forced:
   `git -C {{VAULT}} add 200-projects/<repo>.md`, then
   `git -C {{VAULT}} commit -m "docs(hub): <repo>" -- 200-projects/<repo>.md`, then
   `git -C {{VAULT}} push`. If the push is rejected: one
   `git -C {{VAULT}} pull --rebase --autostash`, then push again.
5. The repository has no hub: say so in the final reply and create nothing.

This is the only write into the vault that a session here may make (besides /distill and the
skill `new-project`). No hook reminds you; if you forget it, only the morning run catches up
what is still missing.
