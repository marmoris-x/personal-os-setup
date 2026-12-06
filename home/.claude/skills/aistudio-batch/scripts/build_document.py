"""Combine fixed chapter files into one Markdown document and resolve sources.

Usage: python -I build_document.py <workdir> [--out <file>] [--title <title>]

Reads <workdir>\\K01..K16\\answer_fixed.md, joins them in order under one
title, then runs the aistudio-sources resolver so that ALL citations share
one deduplicated source list at the very end of the document.
"""
import datetime
import os
import subprocess
import sys

RESOLVER = os.path.join(
    os.path.expanduser("~"), ".claude", "skills", "aistudio-sources",
    "scripts", "resolve_sources.py",
)


def main():
    args = [a for a in sys.argv[1:] if a]
    if not args:
        print(__doc__)
        return 2
    base = args[0]
    out = None
    title = "Fazit vorab – vollständige Recherche in 16 Kapiteln"
    if "--out" in args:
        out = args[args.index("--out") + 1]
    if "--title" in args:
        title = args[args.index("--title") + 1]
    if out is None:
        out = os.path.join(base, "Fazit-vorab-16-Kapitel.md")

    import re
    parts = []
    found = []
    for name in sorted(os.listdir(base)):
        if not re.match(r"K\d+$", name):
            continue
        p = os.path.join(base, name, "answer_fixed.md")
        if os.path.exists(p):
            parts.append(open(p, encoding="utf-8", newline="").read().strip())
            found.append(int(name[1:]))
    if not parts:
        print("no answer_fixed.md files found in %s" % base)
        return 1
    expected = range(1, max(found) + 1)
    missing = [n for n in expected if n not in found]
    if missing:
        print("WARNING missing chapters: %s" % ", ".join("K%02d" % n for n in missing))

    today = datetime.date.today().isoformat()
    sep = "---"
    head = (
        "# %s\n\n"
        "*Extrahiert am %s aus %d Google-AI-Studio-Antworten. Die Referenznummern "
        "im Text verweisen auf die Quellenliste am Ende des Beitrags; alle Links "
        "wurden aus den maskierten Weiterleitungen entschlüsselt.*\n\n%s\n"
        % (title, today, len(parts), sep)
    )
    doc = head + ("\n\n%s\n\n" % sep).join(parts) + "\n"
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write(doc)
    print("document: %s (%d chars, %d chapters)" % (out, len(doc), len(parts)))

    if not os.path.exists(RESOLVER):
        print("resolver not found: %s" % RESOLVER)
        return 1
    work = os.path.join(base, "gesamt-work")
    r = subprocess.run(
        [sys.executable, "-I", RESOLVER, out, "--workdir", work],
        capture_output=True, text=True, encoding="utf-8",
    )
    print((r.stdout or "").strip())
    if r.returncode != 0:
        print("RESOLVER FAILED:\n%s" % (r.stderr or "").strip()[:800])
        return r.returncode

    # Hard guarantee: no exact duplicate URL in the resolved source list.
    import re
    text = open(out, encoding="utf-8", newline="").read()
    i = text.find("## Sources")
    if i < 0:
        print("WARNING: no source list found in the document")
        return 1
    urls = re.findall(r"(?m)^\d+\. \[[^\]]*\]\(([^)]+)\)", text[i:])
    seen = {}
    for u in urls:
        seen[u] = seen.get(u, 0) + 1
    dups = {u: c for u, c in seen.items() if c > 1}
    if dups:
        print("ERROR: %d exact duplicate URLs in the source list" % len(dups))
        for u, c in list(dups.items())[:10]:
            print("  x%d %s" % (c, u))
        return 1
    print("source list: %d entries, 0 exact duplicates" % len(urls))
    return 0


if __name__ == "__main__":
    sys.exit(main())
