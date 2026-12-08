@AGENTS.md

# Notes for Claude Code in this repo

The rules, the check commands and the layout are in `AGENTS.md` above. Only what is specific to
Claude Code stands here.

- The repo is opened as a project, so the working directory is the repo root.
  `install.ps1` is right there; everything else is one level down in `setup/`.
- Do not run `install.ps1` without `-TargetRoot` while working on the repo: that is a live
  install on the machine you are sitting on. The safe form is
  `pwsh install.ps1 -TargetRoot <empty dir> -NonInteractive`.
- No guard hook is active on this machine: ask the owner before deleting a whole folder or
  discarding uncommitted git work.
- Before you report a task as finished, run `pwsh setup/tools/verify-all.ps1` and paste its
  output. Its last line must be exactly `VERIFY-ALL: ALL CHECKS PASSED`.
- Two kinds of upload, defined in `AGENTS.md` ("CI and the two kinds of upload"): "Zwischenstand
  sichern" pushes what is committed here; "Setup veröffentlichen" refreshes the repo from the live
  machine and happens only when the owner says so. Start a CI run only when the user explicitly says so.
