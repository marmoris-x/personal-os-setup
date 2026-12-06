---
name: windows-desktop
description: Load before controlling any Windows desktop app, window, Start menu, Explorer, Settings or anything on screen via Windows-MCP (mcp__windows-mcp__*). Use when no CLI/API/shell command can do the task.
---
# Windows desktop via Windows-MCP

1. If a shell command or a file edit can do it, do that instead of GUI clicks.
2. Get state: `Snapshot` (UI elements with IDs) only for small apps or a narrow `region`. Add `use_vision=True` only if elements are missing or the app is custom-drawn. For plain looking, `Screenshot` (optionally a region).
   In Chrome windows never take a full `Snapshot` (measured about 19,500 tokens, and truncated): use `Screenshot` (about 3,100) or a narrow region (measured on a PC with about 650 tabs; varies). `use_dom=True` (web content) only with a narrow region.
   Native Chrome dialogs (extension install, permission prompts, downloads bar): take a `Screenshot` first, read the dialog's bounds from it, then a `Snapshot` limited to exactly those bounds (never wider than the dialog, never across window borders). Chrome may show the dialog with a delay and installs asynchronously: wait with `WaitFor` where possible; at most 3 checks before reporting a failure.
3. Open or switch apps: `App`. Wait with `WaitFor` (text, window or element), not fixed `Wait` pauses.
4. Act: `Click`, `Type`, `Shortcut`, `Scroll`, `Move` (drag), `MultiSelect`, `MultiEdit`, `Clipboard`.
5. After each action, verify with `WaitFor`, a `Screenshot` or a narrow `Snapshot` before going on.
6. Not supported well: selecting text inside a paragraph, typing code in an IDE, games. For IDE code edit the files directly; for canvas apps in the Desktop app, use built-in computer use.
