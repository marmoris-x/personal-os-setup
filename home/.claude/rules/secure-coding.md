---
paths:
  - '**/*.{py,js,jsx,mjs,cjs,ts,tsx,mts,cts,ps1,cs,go,rs,php,sh}'
---

# Secure coding

- Validate input at the edge against a list of what is allowed. SQL only with placeholders.
- Never give input to a shell, `eval`/`exec`, `pickle` or `yaml.load`; pass program arguments as a list.
- Never take a whole file path from input.
- Least privilege; a local server binds to `127.0.0.1` (also `server.listen(port, "127.0.0.1")`).
- Never put a key into front-end code, an extension or a userscript.
