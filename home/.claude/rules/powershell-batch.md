---
paths:
  - "**/*.{ps1,psm1,psd1,bat,cmd,sh}"
---

# PowerShell and batch files

Script traps only; traps for plain commands on this PC are in the global `CLAUDE.md`.

## Encoding

- Keep `.ps1` files ASCII-only: Windows PowerShell 5.1 reads a file without a BOM as ANSI.
- In 5.1, `Set-Content` writes ANSI, `-Encoding utf8` writes UTF-8 with BOM, `Out-File` and `>` write
  UTF-16. For UTF-8 without BOM use `[IO.File]::WriteAllText($absolutePath, $text,
  (New-Object Text.UTF8Encoding($false)))`; .NET resolves relative paths against its own folder, not `$PWD`.

## 5.1 against 7

- 5.1 has no `&&`, `||`, `??`, `?.`, `? :` and no `ConvertFrom-Json -AsHashtable`. `curl` is an alias there:
  write `curl.exe`.

## Errors

- Set `$ErrorActionPreference = 'Stop'` and check `$LASTEXITCODE` after native programs. In 5.1, `2>&1` on a
  native program turns its stderr into errors.
- `-ErrorAction SilentlyContinue` still leaves `$?` false: `powershell -Command` exits 1 when it was the last
  command. To ignore a failure use `try { ... -ErrorAction Stop } catch { $null = $_ }`.
- A reported success is not proof. Read back what was created (`Get-ScheduledTask`, `Test-Path`); measured:
  `Register-ScheduledTask` once printed an error, returned normally and created nothing.
- `Register-ScheduledTask -Xml`: no `encoding="UTF-8"` declaration in the string ("encoding cannot be
  changed"); omit it. A logon trigger needs administrator rights only without `<UserId>` (all users); with the
  current user's `<UserId>` inside `<LogonTrigger>` it works without.

## Syntax traps

- `return $null` counts as one element: `@(Get-Hits).Count` is 1. A function that outputs nothing counts 0.
- A comma operator inside a method call splits the arguments: write `$list.Add(($s -replace 'a','b'))`.

## Scripts an agent runs

- No `Read-Host`, `pause`, `Get-Credential` or `Out-GridView`; add `-Confirm:$false` where a cmdlet would ask.
- Run a script once to its last line before calling it finished. A new hook is run once by hand with a
  harmless call before it is registered.
