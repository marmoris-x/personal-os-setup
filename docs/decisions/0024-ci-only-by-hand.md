# 24. CI runs only by hand, behind a release environment

Date: 2026-12-08

## Status

Accepted by the owner. Replaces the triggers of [ADR 0011](0011-ci-scope.md).

## Context

Every push to `main` started the matrix, and a weekly schedule started the full setup on three
systems. During a rebuild the work is pushed often and is not meant to be checked each time.

## Decision

- `workflow_dispatch` is the only trigger. Every job names the GitHub environment `release`,
  which has the owner as required reviewer; self-review stays allowed, because the owner is the
  only person who starts and approves.
- Agents get deny rules for starting, rerunning and approving runs.
- verify-all check W fails on any other trigger and on a job without the environment. Checks 7, N,
  O and V judge a finished release run of the newest code commit; without one they are skipped,
  not failed.

## Consequences

- A change that breaks Linux or macOS is seen only at the next release run.
- The agent uses the owner's GitHub login. The deny rules compare command text, so they stop
  mistakes, not intent.
- GitHub creates a missing environment without protection: deleting `release` removes the gate.
  Repository administrators can also bypass it by hand on the run page.
- GitHub's own "Dependency Graph" runs are not workflows of this repository and still appear.

## Update 2026-12-08: no deny rules, no required reviewer

The owner removed both locks: the agents' deny rules and the required reviewer of `release`. In
their place stands one text rule: "Start a CI run only when the user explicitly says so."
`workflow_dispatch` as the only trigger and check W (including the environment name) stay.
