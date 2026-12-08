---
name: new-project
description: Create a new personal project in {{DEV}}\Projects the same way the existing ones are built (repo, scaffold, check command, vault hub). Use for /new-project, new project or neues Projekt.
---

# New project

Scaffold a project under `{{DEV}}\Projects` from the measured template of the owner's existing
projects. Never choose another location.

## 1. Before running

If the name, the purpose or the visibility are not clear from the request, ask for all missing
points in ONE bundled question. Name: kebab-case, for example `ledger-cli`. Purpose: one sentence.

Also ask two choices in that same question:

- Visibility: private (recommended) or public.
- GitHub repository: yes or no. Yes publishes the code outside this PC through the account
  `{{GITHUB_ACCOUNT}}`, so it needs an explicit yes.

## 2. Run the script

```powershell
pwsh -NoProfile -File "$HOME/.claude/skills/new-project/scripts/new-project.ps1" `
  -Name <kebab> -Purpose "<one line>" -Visibility private|public [-GitHub]
```

Then run the check of the new project (full path, the shell does not stay in that folder):

```powershell
pwsh -NoProfile -File "{{DEV}}\Projects\<name>\tools\check.ps1"
```

The script refuses a bad name, a non-empty target folder and an existing hub note: it exits 1,
writes nothing and names the reason. Report that and stop.

## 3. Commit the vault hub

Invoking this skill is the owner's yes for creating this one hub note. The script wrote it but did
not commit it; commit only that file in the vault:

```powershell
git -C {{VAULT}} add 200-projects/<name>.md
git -C {{VAULT}} commit -m "docs(hub): <name>" -- 200-projects/<name>.md
git -C {{VAULT}} push
```

When the script warned that `{{VAULT}}\200-projects` is missing, skip this step.

## 4. Close in German, at most 8 lines

- Which folder to open in a new Claude Desktop session: `{{DEV}}\Projects\<name>`, tab Code.
- Which model: Opus for planning and anything with data, login or core logic; Sonnet for a small,
  clear change.
- What to say first: for a medium or large task `/grill-me` plus one sentence about the goal; for a
  small task just the task itself.

## Gotchas

- `-GitHub` creates a repository on GitHub and pushes to it; deleting the local folder does not
  remove it. Ask before using it.
- Without `-GitHub` the repository has no remote and the hub's `github:` field stays empty.
