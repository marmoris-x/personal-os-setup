---
paths:
  - "**/*.{py,pyi,ipynb}"
---

# Python on this PC

- `py -3` is Python 3.13 and follows `PY_PYTHON3`, a bare `py` follows `PY_PYTHON`; both must point to an installed version (`py -0p` lists them, some entries are stale).
- One virtual environment per project; never install into the system Python.
- Windows default encoding is not UTF-8: always pass `encoding="utf-8"`.
- Never pass input to a `.bat` or `.cmd` file, not even with a list and `shell=False` (measured 2026-09-30: `x&echo` ran a second command, `%VAR%` expanded). If unavoidable, allow only letters, digits, `.`, `_`, `-`.
