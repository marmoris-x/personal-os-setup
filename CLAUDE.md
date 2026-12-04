@AGENTS.md

# Notes for Claude Code in this repo

The rules, the check commands and the layout are in `AGENTS.md` above. Only what is specific to
Claude Code stands here.

- The repo is opened as a project, so the working directory is the repo root.
  `install.ps1` is right there; everything else is one level down in `setup/`.
- Do not run `install.ps1` without `-TargetRoot` while working on the repo: that is a live
  install on the machine you are sitting on. The safe form is
  `pwsh install.ps1 -TargetRoot <empty dir> -NonInteractive`.
- A guard hook blocks deleting whole folders and discarding uncommitted git work. Follow its
  message; never add the confirmation marker yourself.
- Before you report a task as finished, run `pwsh setup/tools/verify-all.ps1` and paste its
  output. Its last line must be exactly `VERIFY-ALL: ALL CHECKS PASSED`.
- This public repo is updated from the live machine only when the owner explicitly asks to publish
  the setup (his German trigger phrase is in the global CLAUDE.md). Then, in this order: `pwsh setup/export.ps1`, `pwsh setup/tools/drift-check.ps1`,
  `pwsh setup/tools/check.ps1`, commit and push. Never wait for GitHub CI results.
