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

- A library is only as trustworthy as its maintenance. Check stars, number of contributors,
  the date of the last release, open security advisories and whether the repository requires
  review before a merge - on the registry and the repository, never from memory.
- Lock files are mandatory and stay in the repository. With a lock file present, install with
  `npm ci`, not `npm install`. Never make an install work by deleting the lock file.
  `npm audit fix` changes only the lock file: run `npm ci` afterwards, then the check command
  and a start.
- Never upgrade a dependency as a side effect of something else. A version bump is its own
  step, with the check command run afterwards and the diff read.
- `npm audit` and `pip-audit` find known problems, never unknown ones, and `npm audit` sends
  the dependency list to the registry. Run them, treat the result as a hint, and do not let a
  clean report stand in for reading a package's changelog before a major upgrade.
