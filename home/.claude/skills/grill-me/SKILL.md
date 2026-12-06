---
name: grill-me
description: Interview the owner one question at a time until the plan is shared and settled, then write SPEC.md. Manual only - the owner types /grill-me; the agent proposes it for medium and large tasks.
disable-model-invocation: true
---

<!-- Source: https://github.com/mattpocock/skills @ 7739eaed7f8f3915437a8def198a6d0d7206dbc7 (skills/productivity/grilling/SKILL.md, merged with grill-me).
Changed: one question per message instead of whole rounds, recommendation first, plain-language format, facts found by the agent, prototype for looks questions, "open questions" log, plan mode off, SPEC.md/DECISIONS.md/PROGRESS.md at the end. -->

Interview the user until you reach a shared understanding. Map the topic as a **design tree**: every
decision branches into the decisions that hang off it. Ask the next question whose prerequisites are
already settled; a question that depends on an open answer waits.

Talk to the user in German, in plain words.

## How to ask

- **Exactly one question per message.** No sub-questions a/b/c.
- **Recommendation first**: one sentence on what you recommend and why, and what happens if the user
  chooses otherwise. Then the question in everyday language, at most about 4 sentences, technical
  terms explained in a few words. Word it so "yes" accepts your recommendation.
- Ask only what changes behavior, data, security or scope. Simplest solution first.
- **Facts are your job, never the user's.** Look them up yourself (an Explore subagent, or a
  research order for the owner via the skill `research-request`). Decisions belong to the user.
- Questions about looks or operation: do not talk them through; show a small throwaway HTML prototype.
- The user may answer "don't know": explain the consequences once, or write the question under
  "Open questions" in `PROGRESS.md`. Never decide it yourself.
- Plan mode stays off while grilling (it pushes toward a premature plan).

## End

The session is done when every branch is visited and nothing is silently assumed. In the same
conversation write `SPEC.md` (goal, return format, warnings, context, not part of the task, steps,
test command, acceptance criteria), `DECISIONS.md` (only what the user confirms) and the top block of
`PROGRESS.md`; show them. The SPEC's test command must run in Git Bash (a worker runs it there): no
`/x`-style switches, which Git Bash rewrites into paths; use `grep` or `pwsh -NoProfile -Command "..."`.
Implement nothing until the user confirms. Then suggest `/clear` and a fresh
session for the implementation.
