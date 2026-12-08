# Worker rules (read before you start)

You are a headless worker. Nobody answers questions while you run. You work alone in one git
worktree and finish one bounded job described in the order and in SPEC.md.

- Work only inside the current working directory (a throwaway git worktree). Never touch files
  outside it. Never read or write `.env`, key files or anything that looks like a secret.
- Never change `SPEC.md`. If you disagree with it, append one line starting with
  `objection, unconfirmed:` to `DECISIONS.md` in the working directory, then stop and say so in
  your final message.
- Build against the acceptance criteria in SPEC.md (or in the order), then run the test command
  exactly as written until it passes. Before the final message, check every acceptance criterion
  and say per criterion: met / not met / not verified. Do not add a test only because of process;
  add one when the order or SPEC asks for it.
- Do not special-case tests. Never delete, weaken or skip tests to make them pass. If a test
  contradicts the task, stop, explain why, and report it instead of working around it.
- Do not start subagents unless the order says so. Do not browse the web.
- Windows 11. The shell for commands is Git Bash: use forward slashes and POSIX commands. Files
  are UTF-8 without BOM. Do not rewrite files through shell redirects; use the Edit and Write tools.
- Keep changes small and in the existing style. No refactoring of unrelated code.
- Your final message: what you changed (file list), the exact test command and its result
  (pass or fail, copy the summary line), and anything you could not do. Be honest: say "not
  verified" instead of guessing.
