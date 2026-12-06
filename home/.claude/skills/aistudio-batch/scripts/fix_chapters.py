"""Clean Google AI Studio answer chunks into chapter Markdown files.

Usage: python -I fix_chapters.py <workdir> [--only 5,7]

<workdir> contains K01 .. K16 subfolders. Each may hold:
  full.json  - output of extract_tab.js (text, html, sources)
  answer.md  - fallback: an older, already converted chapter file

What it removes:
  - UI footer: "Google Search Suggestions" or the newer list of
    google.com/search suggestion links (client=app-vertex-grounding)
  - discarded drafts and English thinking blocks: everything before the
    LAST occurrence of "## Kapitel <n>:" (the model often drafts, thinks,
    then writes the final answer in the same chunk)
  - escaped citation brackets left over from HTML conversion

Writes Kxx/answer_fixed.md and prints one status line per chapter.
Exit code 1 if any chapter still looks broken (thinking markers left,
no chapter heading found, no data at all).
"""
import json
import os
import re
import subprocess
import sys
import tempfile

BASE = None
ONLY = None

THINK_RE = re.compile(
    r"(Let's |Wait[:—, ]|I MUST |I must |scratchpad|word count|Tool Call \d|"
    r"Browse Call|Full text!|hallucinat|`\[\d+(?:\.\d+)*\]`)"
)


def load_json(path):
    raw = open(path, encoding="utf-8", newline="").read()
    obj = json.loads(raw)
    if isinstance(obj, str):
        obj = json.loads(obj)
    return obj


def strip_footer(text):
    cut = len(text)
    for marker in ("Google Search Suggestions", "Display of Search Suggestions"):
        i = text.find(marker)
        if 0 <= i < cut:
            cut = i
    # New footer shape (seen 2026-12-05): a list of google.com/search links
    # tagged client=app-vertex-grounding and a /docs/google-search info
    # anchor; the old heading text is gone, so cut at the first link's line.
    i = text.find("client=app-vertex-grounding")
    if 0 <= i < cut:
        line_start = text.rfind("\n", 0, i) + 1
        cut = min(cut, line_start)
    return text[:cut].rstrip()


def cut_to_final(text, n):
    """Keep the text from the last '## Kapitel n:' heading on.

    The final heading often sits in the middle of a line, glued to the end
    of the model's thinking block ("...citations!## Kapitel 1: ..."), so no
    line-start anchor here. The last occurrence is the real heading; earlier
    ones are either a discarded draft or a backticked quote of the heading.
    """
    ms = list(re.finditer(r"## Kapitel %d(?=[:\s])" % n, text))
    if ms:
        return text[ms[-1].start():].lstrip("\n"), len(ms)
    return text, 0


EN_STOP = {"the", "and", "is", "not", "with", "this", "that", "for", "you", "we",
           "it", "to", "of", "a", "are", "was", "were", "be", "been", "no", "yes",
           "if", "then", "so", "all", "any", "can", "will", "would", "should", "do"}
DE_STOP = {"der", "die", "das", "und", "ist", "nicht", "mit", "für", "sich", "ein",
           "eine", "zu", "von", "den", "dem", "auf", "im", "in", "als", "auch",
           "werden", "wird", "sind", "bei", "aus", "oder", "aber", "des", "zum"}


def word_stats(par):
    words = re.findall(r"[A-Za-zÄÖÜäöüß]+", par.lower())
    if not words:
        return 0.0, 0.0
    en = sum(1 for w in words if w in EN_STOP) / len(words)
    de = sum(1 for w in words if w in DE_STOP) / len(words)
    return en, de


def is_thinking_par(par):
    s = par.strip()
    if not s:
        return False
    if THINK_RE.search(s):
        return True
    if "|" in s:  # tables and data rows are content
        return False
    if len(s) < 80:
        return False
    en, de = word_stats(s)
    return en > 0.10 and de < 0.05


def trim_trailing_thinking(text):
    """Drop English thinking paragraphs that sit after the final chapter text."""
    paras = text.split("\n\n")
    removed = 0
    while paras:
        last = paras[-1]
        if not last.strip():
            paras.pop()
            continue
        if is_thinking_par(last):
            paras.pop()
            removed += 1
            continue
        break
    return "\n\n".join(paras).rstrip(), removed


def decode_entities(s):
    return (
        s.replace("&gt;", ">").replace("&lt;", "<").replace("&quot;", '"')
        .replace("&#39;", "'").replace("&amp;", "&")
    )


def protect_katex(h, math):
    """Turn AI Studio's KaTeX widget into placeholder markers.

    The widget contains the TeX source (annotation) AND the rendered copy
    (katex-html) plus MathML, so textContent shows every formula three
    times. Only the TeX source is kept; the $...$ wrapper is added after
    pandoc, because pandoc escapes $ in HTML input.
    """
    def repl(m):
        tex = decode_entities(m.group(1)).strip()
        idx = len(math)
        math.append(tex)
        is_block = 'class="block' in m.group(0)[:160]
        if is_block:
            return "\n\n@@MATH%d@@\n\n" % idx
        return "@@MATH%d@@" % idx
    return re.sub(
        r'(?s)<ms-katex[^>]*>.*?<annotation encoding="application/x-tex">(.*?)</annotation>.*?</ms-katex>',
        repl,
        h,
    )


def clean_html_to_md(html):
    h = html
    math = []
    h = protect_katex(h, math)
    h = re.sub(r"<h([1-6])[^>]*>(?:\s|<[^>]+>)*</h\1>", "", h)
    h = re.sub(r"(?s)<ms-grounding-sources.*?</ms-grounding-sources>", "", h)
    h = re.sub(r"(?s)<ms-thought-chunk.*?</ms-thought-chunk>", "", h)
    h = re.sub(r"(?s)<!--.*?-->", "", h)
    h = re.sub(
        r'\s(?:class|data-[a-zA-Z0-9_-]+|jslog|_ngcontent[^=\s]*|_nghost[^=\s]*'
        r'|aria-[a-zA-Z0-9_-]+|tabindex|style|id|target|rel)="[^"]*"',
        "",
        h,
    )
    h = re.sub(r"</?(?:span|div|ms-[a-z0-9-]+)(?:\s[^<>]*)?>", "", h)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".html", delete=False) as f:
        f.write(h)
        tmp = f.name
    try:
        out = subprocess.run(
            ["pandoc", "-f", "html", "-t", "gfm", "--wrap=none", tmp],
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
    finally:
        os.unlink(tmp)
    if out.returncode != 0:
        raise RuntimeError("pandoc failed: %s" % (out.stderr or "")[:400])
    md = out.stdout
    for idx, tex in enumerate(math):
        md = md.replace("@@MATH%d@@" % idx, "$%s$" % tex)
    md = re.sub(r"(?m)^[ \t]*#{2,6}[ \t]*$\n?", "", md)
    return md


def normalize_cites(text):
    return re.sub(r"\\\[\[(\d+)\]\(([^)\s]+)\)\\\]", r"[[\1](\2)]", text)


def tidy_heading(text):
    """Drop a stray bold marker glued to the end of the first heading line."""
    lines = text.split("\n")
    if lines and lines[0].startswith("## Kapitel") and lines[0].rstrip().endswith("**"):
        lines[0] = lines[0].rstrip()[:-2]
    return "\n".join(lines)


def process(n):
    d = os.path.join(BASE, "K%02d" % n)
    if not os.path.isdir(d):
        return n, None, "skip"
    full = os.path.join(d, "full.json")
    text = None
    method = None
    notes = []

    if os.path.exists(full):
        try:
            obj = load_json(full)
        except Exception as e:
            return n, None, "full.json unreadable: %s" % e
        raw_text = obj.get("text") or ""
        html = obj.get("html") or ""
        if len(raw_text) > 5000:
            if re.search(r"\[\[\d+\]\(https?://", raw_text):
                text = raw_text
                method = "raw"
            elif html:
                text = clean_html_to_md(html)
                method = "html"
                notes.append("html->pandoc")
        else:
            notes.append("full.json too small (%d chars)" % len(raw_text))

    if text is None:
        am = os.path.join(d, "answer.md")
        if os.path.exists(am):
            text = open(am, encoding="utf-8", newline="").read()
            i = text.find("\n## Sources")
            if i >= 0:
                text = text[:i]
            method = "answer.md"
            notes.append("fallback to existing answer.md")
        else:
            return n, None, "no data"

    before = len(text)
    text = strip_footer(text)
    text, n_kap = cut_to_final(text, n)
    text, n_trim = trim_trailing_thinking(text)
    if n_trim:
        notes.append("%d trailing thinking paragraphs removed" % n_trim)
    text = normalize_cites(text)
    text = tidy_heading(text).strip() + "\n"
    # Drop empty heading lines that survive any conversion path (e.g. "#####").
    text = re.sub(r"(?m)^[ \t]*#{2,6}[ \t]*$\n?", "", text).rstrip() + "\n"
    # Normalise long dashed rules inside the answer text to the short form.
    text = re.sub(r"(?m)^[ \t]*-{4,}[ \t]*$", "---", text)
    after = len(text)

    leftovers = THINK_RE.findall(text)
    # Free-form answers (no chapter heading in the prompt) are valid; only
    # complain when a chapter heading exists somewhere but not at the start.
    has_kap = re.search(r"## Kapitel \d+", text) is not None
    if has_kap and not text.startswith("## Kapitel %d" % n):
        notes.append("WARNING: does not start with '## Kapitel %d'" % n)
    if leftovers:
        notes.append("WARNING: %d thinking markers left" % len(leftovers))
    if n_kap == 0 and has_kap:
        notes.append("WARNING: no '## Kapitel %d' heading found" % n)

    with open(os.path.join(d, "answer_fixed.md"), "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    status = "%d -> %d chars via %s, headings %d%s" % (
        before, after, method, n_kap,
        ("; " + "; ".join(notes)) if notes else "",
    )
    broken = any(x.startswith("WARNING") for x in notes)
    return n, status, ("BROKEN" if broken else "ok")


def main():
    global BASE, ONLY
    args = [a for a in sys.argv[1:] if a]
    if not args:
        print(__doc__)
        return 2
    BASE = args[0]
    if "--only" in args:
        i = args.index("--only")
        ONLY = {int(x) for x in args[i + 1].split(",")}
    problems = 0
    for n in range(1, 17):
        if ONLY and n not in ONLY:
            continue
        try:
            num, status, verdict = process(n)
        except Exception as e:
            print("K%02d ERROR %s" % (n, e))
            problems += 1
            continue
        if verdict == "skip":
            continue
        if status is None:
            print("K%02d %s" % (n, verdict))
            problems += 1
        else:
            print("K%02d %s | %s" % (n, verdict, status))
            if verdict == "BROKEN":
                problems += 1
    print("PROBLEMS %d" % problems)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
