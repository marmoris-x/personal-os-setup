# Error patterns for session rescue

Deeper tables for `SKILL.md`. Each entry gives the exact symptom, the root
cause, and the smallest clone-only repair. The live test decides whether a fix
worked; a clean diagnosis is not proof.

## a) DeepSeek and third-party 422 tool errors

| Symptom | Cause | Repair |
|---|---|---|
| `API Error: 422 ... messages[N].content: unknown variant 'tool_definition', expected 'tool_reference'` | A mid-conversation `tool_addition` block contains a `tool_definition`. DeepSeek's Anthropic-compatible endpoint only accepts `tool_reference` there. | `--target deepseek`: remove `tool_addition` / `tool_removal`; convert `tool_definition` / `tool_reference` to short text blocks. |
| `422 ... tool_addition` / `... tool_removal` | Tools are declared or removed in the middle of a conversation, a beta feature the endpoint does not implement. | Same transform. |
| `422 ... tool_reference` inside `tool_result.content[]` | A tool result references a tool the endpoint does not know, or one that was never declared. | Recursive conversion of inner `tool_definition` / `tool_reference` to text. |
| 422 returns after a data-only repair | The client regenerates the `tool_addition` block from `deferred_tools_delta`, `deferred_tools_record` and `mcp_instructions_delta` attachments when the mid-conversation tool-change beta is active. The stored blocks were clean; the request was not. | Strip those attachment rows (`--target deepseek`). Permanent alternatives: `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` in the profile env, or a proxy that removes the beta header. |

The `messages[N]` index is the request position, not a JSONL line number.
Search the file for `tool_addition` and `tool_definition` instead.

`--target deepseek` also removes unsupported content: `redacted_thinking`,
`mcp_tool_use`, `mcp_tool_result`, `search_result`,
`code_execution_tool_result`, `container_upload`, and assistant `image`
blocks.

## b) DeepSeek thinking and content errors

| Symptom | Cause | Repair |
|---|---|---|
| `400 The content[].thinking in the thinking mode must be passed back to the API` | An assistant turn in thinking mode lost its thinking block after an edit or provider switch. | Reactive only: `--fix-missing-thinking` inserts an empty `thinking` block in assistant messages that have none. Use it only after this exact live failure; never inject placeholders proactively. |
| `redacted_thinking` rejected | DeepSeek has no redacted thinking. | Removed by `--target deepseek`. |
| Server tool blocks rejected | Anthropic server-side blocks are unknown to the endpoint. | Removed by `--target deepseek`. |
| Assistant images rejected | DeepSeek does not accept assistant-side images. | Removed by `--target deepseek`. |

## c) DeepSeek `Artifact` schema error

| Symptom | Cause | Repair |
|---|---|---|
| `400 Invalid schema for function 'Artifact'` | Interactive DeepSeek sessions include the `Artifact` tool; its schema regex `^[^\0]*$` is rejected by the endpoint. `claude -p` omits `Artifact`, so a CLI test can pass while the interactive launch fails. | No file edit. Launch with the transient PowerShell variable `CLAUDE_CODE_DISABLE_ARTIFACT="1"` and remove it after the process starts. Use the exact one-liner in `SKILL.md`. |

Because a passing `-p` test does not exercise `Artifact`, add
`CLAUDE_CODE_DISABLE_ARTIFACT="1"` to every interactive DeepSeek launch unless
the live interactive test proved it is unnecessary.

## d) Switching back to Claude: thinking signature errors

| Symptom | Cause | Repair |
|---|---|---|
| `400 Invalid signature in thinking block` | Thinking blocks were produced by another provider and carry no Anthropic signature. | `--target claude` removes `thinking` and `redacted_thinking` from assistant messages in the clone. |
| `thinking or redacted_thinking blocks in the latest assistant message cannot be modified` | History was edited where the API requires the original signed blocks. | Same transform; no modified signed block remains. |
| `bound to a different conversation` | A signed thinking block belongs to another session or key. | Same transform. |

Claude does not require thinking blocks, so stripping them is safe. Never strip
them for a DeepSeek target: thinking mode may require them back.

## e) Gateway system-message errors

| Symptom | Cause | Repair |
|---|---|---|
| `400 Unexpected role "system"` | A conversation row carries `role: "system"` inside `messages[]`; gateways accept a system prompt only at the top level. | `--target gateway` rewrites conversation system rows to `user` and prefixes text with `[System] `. |
| `400 system content must contain at least one block` | The system message is empty. | Empty conversation system rows become a `user` row with a placeholder. |

`api-request-blob` rows with role `system` are request snapshots, not
conversation messages. They are reported separately and left unchanged.

## f) Structural JSONL DAG and profile checks

| Symptom | Cause | Repair |
|---|---|---|
| Resume stops or branches wrongly | `parentUuid`, `logicalParentUuid`, `leafUuid` or `sourceToolAssistantUUID` points at a missing row. | Relink to the previous kept row; `leafUuid` to the last kept row; `sourceToolAssistantUUID` to null. |
| Orphaned `progress` forks | UI progress rows left as leaves. | Remove leaf progress rows only; rows with children stay. |
| Broken `compact_boundary` jump | `logicalParentUuid` does not resolve after a compact. | Covered by dangling-reference repair. Compact boundary and `isCompactSummary` rows are preserved even when their content becomes empty. |
| `tool_use` without `tool_result`, or the reverse | A turn was cut off or a result was lost. | The orphan block becomes a text placeholder. Pairs are counted from conversation rows only, never from request snapshots. Valid pairs are preserved. |
| Several session ids in one file | The file was copied or merged between sessions. | Every inherited `sessionId` / `session_id` value is set to the new clone id. |
| Split assistant responses | One model answer spans several JSONL rows sharing `message.id`. | Preserved as-is and reported as a group; rows are never merged destructively. |
| `toolUseResult` payload | A tool result row carries extra raw JSON. | Preserved verbatim; the tool never interprets or rewrites it. |
| `api-request-blob.hash` mismatch | A stored message was edited without rehashing. | Hash = SHA-256 of compact, sorted-key JSON of `message`; recomputed. |
| Wrong project folder | Claude Code slugs a project path by replacing every non-alphanumeric character with `-`: `{{DEV_FWD}}/Projects/x` -> `C--Dev-Projects-x`. | The script computes the slug and checks every config folder. |
| Session exists in another profile | Two `CLAUDE_CONFIG_DIR` folders hold a copy. | The report lists same-name files in other config dirs. |
| Bad `env` entries in `settings.json` | A profile sets base URLs, auth variables or experimental switches. | The report lists env variable **names only**, never values. |

## Isolation tests and CLI flags

- `--tools ""` removes every built-in tool for the test. In PowerShell pass it
  as two tokens: `--tools ""`.
- `--disallowedTools "Bash,PowerShell,Edit,Write,MultiEdit,NotebookEdit,Agent,WebFetch,WebSearch"`
  keeps tools enabled but unable to act: use it for every live test.
- `--permission-mode plan` blocks writes and delegation.
- `--no-session-persistence` stops new session files.
- `--fork-session` with `--resume <id>` branches without changing the source.
- `--debug-file <path>` records the request/response detail needed for
  root-cause analysis. Put it in `%TEMP%`.
- `--max-turns` does not exist in CLI 2.1.325. Do not pass it.
- `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` suppresses regenerated
  `tool_addition` blocks. Set it in one test shell, then remove it.
- `CLAUDE_CODE_DISABLE_ARTIFACT=1` suppresses the interactive `Artifact` tool.
  It is a transient variable, not a profile change.

## Client-side emission and proxies

When `--tools ""` passes but the normal run fails, the transcript is clean and
the failure is emitted by the client or an MCP server. Options, smallest first:

1. Remove the replay source from the clone (deferred/MCP attachments).
2. Use the minimal transient environment variable for the test or launch.
3. Use a local proxy that normalizes the request, such as `yetone/magpie`
   v0.1.3085+ or `MultiClaude`. This is a launch-time choice, not a session
   edit; never modify `settings.json` or a profile as part of a rescue.

## Test output and the 4-cycle cap

Success is `Exit 0` plus a model answer. A hang, a 0%-context resume, or any
HTTP 400/422/404 is a failure. The skill runs at most four repair/test cycles;
after that it stops and reports the root cause, the ruled-out causes and the
exact failing output instead of guessing again.

## Measured case (2026-11-15)

Two sessions failed with `422 ... messages[4].content: unknown variant
'tool_definition', expected 'tool_reference'` after switching to a DeepSeek
profile. Observations:

- The 422 came from a `tool_addition` block regenerated at request time; the
  stored conversation still had the block after a first data-only repair.
- With the beta flag set, both clones resumed (`Exit 0`; one answered exactly
  `OK`, the other answered about its old task).
- After additionally removing `deferred_tools_delta`, `deferred_tools_record`
  and `mcp_instructions_delta` attachments, both clones resumed **without** the
  beta flag in a copy test; the same cleanup was then applied to the real
  clones.
- `--fork-session` plus `--no-session-persistence` left the clone hash
  unchanged and created no new session file.

## Output of `--diagnose`

Each finding has a code and a severity. `HIGH` blocks the named profile;
`MEDIUM` is a likely cause after a first failure; `LOW` is cosmetic or
structural clean-up. `OK` means no blocking structural problem was found; only
the live test proves the endpoint accepts the session.
