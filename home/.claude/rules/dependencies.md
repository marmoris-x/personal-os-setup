---
paths:
  - '**/package.json'
  - '**/package-lock.json'
  - '**/yarn.lock'
  - '**/pnpm-lock.yaml'
  - '**/requirements*.txt'
  - '**/pyproject.toml'
  - '**/poetry.lock'
  - '**/Cargo.toml'
  - '**/Cargo.lock'
---

# Dependencies

- Never delete or regenerate a lock file to make an install work; commit it. Clean install with `npm ci`, not `npm install`.
- `npm audit fix` changes only the lock file: run `npm ci` afterwards, then the check command and a start.
- Never upgrade a dependency as a side effect of something else.
- Confirm the exact package name on the official registry; copy it, never type it from memory.
