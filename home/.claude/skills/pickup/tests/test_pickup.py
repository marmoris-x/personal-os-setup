import json, os, subprocess, sys, shutil, tempfile, time
from pathlib import Path
base = Path(tempfile.mkdtemp(prefix="pickup-test-")); work = base/"work"; work.mkdir()
SCRIPT = str(Path(__file__).resolve().parent.parent / "pickup.py")
def u(uid, parent, text, **kw):
    return {"type": "user", "uuid": uid, "parentUuid": parent, "cwd": str(work), "entrypoint": "cli", "message": {"role": "user", "content": text}, **kw}
def a(uid, parent, *blocks, **kw):
    bl = [{"type": "text", "text": b} if isinstance(b, str) else b for b in blocks]
    return {"type": "assistant", "uuid": uid, "parentUuid": parent, "cwd": str(work), "entrypoint": "cli", "message": {"role": "assistant", "id": "m"+uid, "model": "claude-x", "content": bl}, **kw}
def use(i, name, **inp): return {"type": "tool_use", "id": i, "name": name, "input": inp}
def res(uid, parent, i, text, **kw):
    return u(uid, parent, [{"type": "tool_result", "tool_use_id": i, "content": text, **kw}])
failures = []
def run(*sessions, args=("--session", "none"), env_extra=None):
    home = base/"h"; shutil.rmtree(home, ignore_errors=True)
    d = home/".claude/projects"/"".join(c if c.isalnum() else "-" for c in str(work)); d.mkdir(parents=True)
    for n, recs in enumerate(sessions):
        p = d/f"s{n}.jsonl"; p.write_text("\n".join(json.dumps(r) for r in recs)+"\n"+" "*1100, encoding="utf-8")
        os.utime(p, (time.time()-100+n, time.time()-100+n))
    env = dict(os.environ, USERPROFILE=str(home), CLAUDE_CONFIG_DIR="", **(env_extra or {}))
    o = subprocess.run([sys.executable, "-I", "-X", "utf8", SCRIPT, *args], cwd=work, env=env, capture_output=True).stdout.decode("utf-8").replace("\r", "")
    last = next((home/".claude/pickup").glob("last-*.md"), None) if (home/".claude/pickup").is_dir() else None
    return o, (last.read_text(encoding="utf-8") if last else "")
def ok(name, good):
    print(("ok   " if good else "FAIL ") + name)
    if not good: failures.append(name)
def saved(pattern):
    f = next((base/"h/.claude/pickup").glob(pattern), None)
    return f.read_text(encoding="utf-8") if f else ""
def saved_bytes(pattern):
    f = next((base/"h/.claude/pickup").glob(pattern), None)
    return f.read_bytes() if f else b""
hist = [u("u1", None, "REAL_HISTORY"), a("a1", "u1", "did it")]
o, _ = run(hist + [u("u2", "a1", "go on"), a("a2", "u2", "live answer"), u("m", "a1", "machine stub", origin={"kind": "coordinator"})])
ok("machine record does not wipe history", "live answer" in o and "go on" in o)
o, _ = run([u("g", None, "TAKEN_BACK_ROOT"), a("g1", "g", "old"), u("n", None, "new start"), a("n1", "n", "new answer")])
ok("rewound very first prompt is left out", "TAKEN_BACK_ROOT" not in o and "new answer" in o)
o, _ = run([u("a", None, "before compaction"), a("b", "a", "x"), {"type": "system", "subtype": "compact_boundary", "uuid": "c", "parentUuid": None, "cwd": str(work)}, u("d", "c", "after compaction"), a("e", "d", "y")])
ok("compaction keeps both sides", "before compaction" in o and "after compaction" in o)
o, _ = run(hist, [u("x", None, "crashed order"), a("y", "x", use("t", "Bash", command="ls"))])
ok("newest session without answer text is named", "skipped" in o and "crashed order" in o)
o, _ = run(hist, [dict(r, entrypoint="sdk-cli") for r in [u("w", None, "worker")] + [a(f"w{i}", "w", use(f"t{i}", "Bash")) for i in range(5)]])
ok("worker run causes no format warning", "FORMAT" not in o)
o, _ = run(hist + [u("u2", "a1", "send"), a("a2", "u2", use("t", "DeliverFile", files="C:\\a.md"), "sent"), res("r", "a2", "t", "1 file delivered to user.")])
ok("renamed tool with one path as text", "[Sent file: C:\\a.md]" in o and "[Sent file: C]" not in o)
o, _ = run(hist + [u("u2", "a1", "edit"), a("a2", "u2", use("t", "Edit", file_path="C:\\nope.py"), "failed"), res("r", "a2", "t", "error", is_error=True)])
ok("failed edit is not listed as changed", "C:\\nope.py" not in o)
big = [u("u1", None, "first"), a("a1", "u1", "ok")]
o, _ = run(big + [u("u2", "a1", "OLDER_PROMPT " + "p"*40), a("a2", "u2", "z"*15000), u("u3", "a2", "next"), a("a3", "u3", "q"*15000), {"type": "last-prompt", "lastPrompt": "OLDER_PROMPT " + "p"*40}])
ok("check looks at what is really printed", "CHECK FAILED" in o)
o, _ = run(hist + [{"type": "last-prompt", "lastPrompt": "never recorded"}, {"type": "last-prompt", "lastPrompt": "/model opus"}])
ok("slash command clears the newest-message check", "CHECK FAILED" not in o)
o, _ = run(hist + [u("u2", "a1", "[Request interrupted by user]"), {"type": "assistant", "uuid": "s", "parentUuid": "u2", "cwd": str(work), "message": {"model": "<synthetic>", "content": []}}])
ok("interruption stays visible", "ended on an error" in o)
key = "sk-" + "A1b2"*6
o, last = run(hist + [{"type": "custom-title", "customTitle": "key " + key}])
ok("title is masked", key not in o and key not in last)
pem = "-----BEGIN RSA " + "PRIVATE KEY-----\nMIIEsecretsecret\n-----END RSA " + "PRIVATE KEY-----"
o, _ = run(hist + [u("u2", "a1", pem + " https://bob:" + "hunter2pass@host/x ASIA" + "B"*16), a("a2", "u2", "noted")])
ok("private key, address password, temporary key masked", "MIIEsecret" not in o and "hunter2pass" not in o and "ASIABBBB" not in o)
o, _ = run(hist + [u("u2", "a1", "api_key = os.environ.get('X') and password = input('p')"), a("a2", "u2", "ok")])
ok("ordinary code is not mangled", "os.environ.get" in o and "input('p')" in o)
o, _ = run(hist + [u("u2", "a1", "password: Sup3rSecretValue99"), a("a2", "u2", "ok")])
ok("a written password is still masked", "Sup3rSecretValue99" not in o)
q = [u("u2", "a1", "ask"), a("a2", "u2", use("q", "AskUserQuestion", questions=[{"question": "which?"}]), use("b", "Bash")), u("r", "a2", [{"type": "tool_result", "tool_use_id": "q", "content": "x"}, {"type": "tool_result", "tool_use_id": "b", "content": "y"}], toolUseResult={"answers": {"which?": "UNIQUE_ANSWER"}}), a("a3", "r", "ok")]
o, _ = run(hist + q)
ok("dialog answer appears once", o.count("UNIQUE_ANSWER") == 1)
o, _ = run([u("u1", None, "a"*27000), a("a1", "u1", "ok")] , [u(f"u{i}", f"a{i-1}" if i else None, "m") for i in range(1)] + [a("a0", "u0", {"type": "n"*40, "text": "t"*20}, "m"*27600)])
ok("output stays under the limit with warnings", len(o) <= 14000)
many = [u("u0", None, "GOAL " + "g"*3000), a("a0", "u0", "ok")]
for i in range(1, 8): many += [u(f"u{i}", f"a{i-1}", f"t{i}"), a(f"a{i}", f"u{i}", f"r{i}")]
o, _ = run(many)
ok("long first request is not dropped silently", "GOAL" in o or "First request of that session" in o)
pre = [a("a0", None, "kept after compaction")]
for i in range(1, 8): pre += [u(f"u{i}", f"a{i-1}", f"REQUEST_{i}"), a(f"a{i}", f"u{i}", f"r{i}")]
o, _ = run(pre)
ok("first request is found when the file starts with an agent message", "## First request of that session\nREQUEST_1\n" in o)
paths = [f"C:\\folder\\{'n'*60}-{i}.md" for i in range(12)]
o, _ = run(hist + [u("u2", "a1", "send"), a("a2", "u2", use("t", "SendUserFile", files=paths), "sent")])
listed = o.split("Files sent to the user in that session (newest first):\n")[1].split("\n\n")[0].split("\n")
ok("file list never cuts a path", len(listed) > 1 and all(line in paths for line in listed))
o, _ = run(hist + [u("u2", "a1", "send"), a("a2", "u2", use("t", "SendUserFile", files=["C:\\gone.md"]), "tried"), res("r", "a2", "t", "not found", is_error=True)])
ok("failed send is not shown as sent", "[Sent file: C:\\gone.md]" not in o and "[Sending failed: C:\\gone.md]" in o)
long = []
for i in range(1, 31): long += [u(f"u{i}", f"a{i-1}" if i > 1 else None, f"ASK_{i}\nline two"), a(f"a{i}", f"u{i}", f"REPLY_{i}\n\nmore")]
big_hist = []
for i in range(1, 8): big_hist += [u(f"u{i}", f"a{i-1}" if i > 1 else None, f"BIG_{i} " + "w"*4000), a(f"a{i}", f"u{i}", "ok")]
bo, _ = run(big_hist)
ok("long history stays inline and points at the file", len(bo) <= 14000 and "BIG_7" in bo and "read them from older_exchanges_file" in bo and "BIG_3" in saved("recent-*.md"))
many_more = []
for i in range(1, 111): many_more += [u(f"u{i}", f"a{i-1}" if i > 1 else None, f"N_{i}."), a(f"a{i}", f"u{i}", "r")]
run(many_more)
capped = saved("recent-*.md")
ok("history file holds 100 older exchanges", "N_10.\n" in capped and "N_9.\n" not in capped)
o, _ = run(long)
recent = saved("recent-*.md")
ok("older exchanges are saved and named", "older_exchanges_file: " in o and "ASK_29\n" in recent and "ASK_30" not in recent)
ok("history is newest first and complete", "ASK_1\n" in recent and recent.index("ASK_29\n") < recent.index("ASK_28\n"))
rows = recent.split("\n")
spans = [(int(l.split()[1].rstrip(":")), *map(int, l.split()[-1].split("-"))) for l in rows if l.startswith("Exchange ")]
ok("line index points at the right lines", len(spans) == 29 and all(rows[s-1] == f"## Exchange {n}" and rows[e-1] == "more" for n, s, e in spans))
o, _ = run(hist + [u("s", None, "OLD_SUMMARY password: Sup3rSecretValue99", isCompactSummary=True), u("u2", "a1", "on"), a("a2", "u2", "ok")])
ok("summary is saved, masked and named", "compaction_summary_file: " in o and "OLD_SUMMARY" in saved("compact-*.md") and "Sup3r" not in saved("compact-*.md"))
o, _ = run(hist)
ok("no history file for a single exchange", "older_exchanges_file" not in o and "compaction_summary_file" not in o)
o, _ = run(hist, args=("--session", ""), env_extra={"CLAUDE_CODE_SESSION_ID": "s0"})
ok("empty --session falls back to the environment", "NO EARLIER SESSION FOUND" in o)
o, _ = run(hist, [u("x", None, "SECOND_SESSION"), a("y", "x", "answer")], args=("--session", ""), env_extra={"CLAUDE_CODE_SESSION_ID": "s0"})
ok("empty --session still finds another session", "SECOND_SESSION" in o)
o, _ = run([u("u1", None, "CR_ONE\r\nCR_TWO"), a("a1", "u1", "ANSWER"), u("u2", "u1", "third"), a("a2", "u2", "fourth")])
lb, rb = saved_bytes("last-*.md"), saved_bytes("recent-*.md")
ok("written history files use LF only", b"CR_ONE\nCR_TWO" in rb and b"\r\n" not in rb and b"\r\n" not in lb)
o, _ = run(hist + [u("s", None, "SUM_ONE\r\nSUM_TWO", isCompactSummary=True), u("u2", "a1", "on"), a("a2", "u2", "ok")])
cb = saved_bytes("compact-*.md")
ok("compaction summary file uses LF only", b"SUM_ONE\nSUM_TWO" in cb and b"\r\n" not in cb)
o, _ = run(hist + [{"type": "user", "uuid": "bad", "parentUuid": "a1", "cwd": str(work), "message": "not an object"},
                   {"type": "user", "uuid": "bad2", "parentUuid": "a1", "cwd": str(work), "message": [1, 2]},
                   u("u2", "a1", "AFTER_BAD"), a("a2", "u2", "answer")])
ok("record with a non-object message is skipped", "AFTER_BAD" in o and "pickup failed" not in o)
progress = work/"PROGRESS.md"
o, _ = run(hist)
ok("no PROGRESS.md means no progress line", "progress_file" not in o)
now = time.time()
def iso(epoch): return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(epoch))
progress.write_text("state\n", encoding="utf-8")
o, _ = run([u("u1", None, "hi", timestamp=iso(now - 3600)), a("a1", "u1", "yo", timestamp=iso(now - 3600))])
ok("PROGRESS.md changed after the session is marked", "progress_file: " in o and "(changed after that session ended)" in o)
os.utime(progress, (now - 4000, now - 4000))
o, _ = run([u("u1", None, "hi", timestamp=iso(now - 1200)), a("a1", "u1", "yo", timestamp=iso(now - 1200))])
ok("PROGRESS.md older than the session end is marked", "(older than the end of that session)" in o)
os.utime(progress, (now - 2400, now - 2400))
o, _ = run([u("u1", None, "hi", timestamp=iso(now - 1200)), a("a1", "u1", "yo", timestamp=iso(now - 1200))])
ok("PROGRESS.md within 30 minutes of the session end counts as changed after", "(changed after that session ended)" in o)
progress.unlink()
many_read = []
for i in range(1, 8): many_read += [u(f"u{i}", f"r{i-1}" if i > 1 else None, f"ASK_{i}."), a(f"r{i}", f"u{i}", use(f"t{i}", "Read", file_path="C:\\x\\.claude\\read.md"), "ok")]
many_read += [u("u8", "r7", "ASK_8."), a("r8", "u8", use("t8", "Read", file_path="C:\\gone.md"), "no"), res("x8", "r8", "t8", "missing", is_error=True)]
title = {"type": "custom-title", "customTitle": 'Fix: "the" /pickup file?'}
o, _ = run([title] + many_read)
report = saved("????-??-?? *.md")
files = [f.name for f in (base/"h/.claude/pickup").glob("????-??-?? *.md")]
ok("record is named after date and session title", len(files) == 1 and files[0].endswith(" Fix the pickup file.md") and f"session_file: {base/'h/.claude/pickup'/files[0]}" in o)
ok("record is newest first: loaded part, then older ones", report.index("# Loaded into the new chat") < report.index("ASK_7.") < report.index("# Older exchanges") < report.index("ASK_2."))
ok("record lists read files once, without failed reads", "# Files read (1)" in report and "- `C:\\x\\.claude\\read.md`" in report and "gone.md" not in report)
many7 = []
for i in range(1, 8): many7 += [u(f"u{i}", f"a{i-1}" if i > 1 else None, f"FIRSTQ_{i}."), a(f"a{i}", f"u{i}", "r")]
run(many7)
report = saved("????-??-?? *.md")
ok("first request appears once in the record, with its answer", report.count("FIRSTQ_1.") == 1 and "## Exchange 1\n" in report)
run([title, u("u1", None, "ONE."), a("a1", "u1", "r")])
env_dir = base/"h/.claude/pickup"
named = next(env_dir.glob("????-??-?? *.md"))
named.write_text("Transcript: `other.jsonl`\n", encoding="utf-8")
o2 = subprocess.run([sys.executable, "-I", "-X", "utf8", SCRIPT, "--session", "none"], cwd=work, env=dict(os.environ, USERPROFILE=str(base/"h"), CLAUDE_CONFIG_DIR=""), capture_output=True).stdout.decode("utf-8")
ok("a record of another session is not overwritten", named.read_text(encoding="utf-8").startswith("Transcript: `other") and len(list(env_dir.glob("????-??-?? *.md"))) == 2 and "(s0).md" in o2)
stale = next(env_dir.glob("????-??-?? * (s0).md")); plain = stale.with_name(stale.name.replace(" (s0)", ""))
stale.unlink(); os.utime(plain, (time.time() - 40 * 86400,) * 2)
o3 = subprocess.run([sys.executable, "-I", "-X", "utf8", SCRIPT, "--session", "none"], cwd=work, env=dict(os.environ, USERPROFILE=str(base/"h"), CLAUDE_CONFIG_DIR=""), capture_output=True).stdout.decode("utf-8")
ok("the named record is the written one after old ones are removed", f"session_file: {plain}" in o3 and plain.is_file() and len(list(env_dir.glob("????-??-?? *.md"))) == 1)
shutil.rmtree(base, ignore_errors=True)
print(f"Errors: {len(failures)}")
sys.exit(1 if failures else 0)
