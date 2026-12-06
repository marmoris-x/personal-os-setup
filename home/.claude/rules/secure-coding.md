---
paths:
  - '**/*.py'
  - '**/*.js'
  - '**/*.ts'
  - '**/*.tsx'
  - '**/*.jsx'
  - '**/*.ps1'
  - '**/*.cs'
  - '**/*.go'
  - '**/*.rs'
  - '**/*.php'
  - '**/*.sh'
---

# Secure coding

- Validate every input at the edge, against a list of what is allowed rather than a list of
  what is forbidden. Build SQL with placeholders, never by joining strings.
- Never give input to a shell, to `eval`/`exec`, or to `pickle`/`yaml.load`. Pass a program's
  arguments as a list, and use `json` or `yaml.safe_load` for data.
- Never take the whole path of a file from input. Choose the folder yourself and let the
  program generate the file name.
- Least privilege: a service runs with the rights it needs and no more, never as
  administrator. A local server binds to `127.0.0.1`, not `0.0.0.0`. A development server
  that still has debug mode on never goes on the internet.
