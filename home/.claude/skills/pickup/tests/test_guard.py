import json, os, subprocess, sys, shutil, tempfile
from pathlib import Path
base = Path(tempfile.mkdtemp(prefix="pickup-guard-test-"))
GUARD = str(Path(__file__).resolve().parent.parent / "guard.py")
(base / ".claude/pickup").mkdir(parents=True)
def mk(name, size):
    p = base / name; p.write_text("x" * (size - 1) + "\n", encoding="utf-8"); return str(p)
small, small2, mid, big, _ = mk("a.md", 1000), mk("b.md", 1000), mk("mid.md", 14000), mk("big.md", 50000), None
(base / ".claude/projects/p").mkdir(parents=True)
raw, data = mk(".claude/projects/p/t.jsonl", 500), mk("train.jsonl", 500)
hist = mk(".claude/pickup/recent-1.md", 80000)
lines = str(base / "lines.md"); Path(lines).write_text(("y" * 99 + "\n") * 1000, encoding="utf-8")
def invoke(args, **kw):
    return {"type": "user", "message": {"role": "user", "content": f"<command-message>pickup</command-message>\n<command-name>/pickup</command-name>\n<command-args>{args}</command-args>"}, **kw}
def user(text, **kw): return {"type": "user", "message": {"role": "user", "content": text}, **kw}
def used(i, path, **kw): return {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": i, "name": "Read", "input": {"file_path": path, **kw}}]}}
def result(i, err): return {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": i, "content": "x", "is_error": err}]}}
failures = []
def run(records, tool, inp, **extra):
    t = base / "session.jsonl"; t.write_text("\n".join(json.dumps(r) for r in records) + "\n", encoding="utf-8")
    payload = {"tool_name": tool, "tool_input": inp, "transcript_path": str(t), "tool_use_id": "now", "session_id": "s", **extra}
    env = dict(os.environ, USERPROFILE=str(base), HOME=str(base), CLAUDE_CONFIG_DIR="")
    p = subprocess.run([sys.executable, "-I", "-X", "utf8", GUARD], input=json.dumps(payload).encode(), env=env, capture_output=True)
    return p.returncode, '"deny"' in p.stdout.decode()
def case(name, denied, records, tool, inp, **extra):
    for f in (base / ".claude/pickup").glob("reads-*"): f.unlink()
    before = [b for r in records if r.get("type") == "assistant" for b in r["message"]["content"]]
    last_prompt = max((i for i, r in enumerate(records) if r.get("type") == "user" and isinstance(r["message"]["content"], str) and not r.get("isMeta")), default=0)
    failed = {b.get("tool_use_id") for r in records if r.get("type") == "user" and isinstance(r["message"]["content"], list) for b in r["message"]["content"] if b.get("is_error")}
    for r in records[last_prompt:]:  # replay the earlier reads through the guard
        for b in (r["message"]["content"] if r.get("type") == "assistant" else []):
            if b["id"] not in failed and b["id"] != "now": run(records[:last_prompt + 1], "Read", b["input"], tool_use_id=b["id"])
    got = run(records, tool, inp, **extra)
    good = got == (0, denied); failures.extend([] if good else [name])
    print(("ok   " if good else "FAIL ") + name)
def read(p, **kw): return ("Read", {"file_path": p, **kw})

none, task = [invoke("")], [invoke("build the thing")]
for tool in ("Edit", "Write", "Bash", "PowerShell", "Skill", "WebFetch", "WebSearch", "CronCreate", "RemoteTrigger", "SendMessage", "mcp__ccd_session__start_session"):
    case(f"no task: {tool} refused", True, none, tool, {})
    case(f"with task: {tool} allowed", False, task, tool, {})
for tool in ("mcp__computer-use__left_click", "mcp__claude-in-chrome__navigate", "mcp__windows-mcp__Click"):
    case(f"no task: {tool} refused", True, none, tool, {})
    case(f"with task: {tool} refused", True, task, tool, {})
case("with task: playwright-cli in Bash refused", True, task, "Bash", {"command": "npx playwright-cli open"})
case("no task: playwright-cli in PowerShell refused", True, none, "PowerShell", {"command": "playwright-cli screenshot"})
case("with task: another Bash command allowed", False, task, "Bash", {"command": "git status"})
for tool in ("Glob", "SendUserFile", "ToolSearch", "AskUserQuestion", "mcp__ccd_turn__update_plan"):
    case(f"no task: {tool} allowed", False, none, tool, {})
case("number only counts as no task", True, [invoke("12")], "Edit", {})
case("number and dot counts as no task", True, [invoke("12.")], "Edit", {})
case("punctuation only counts as no task", True, [invoke("...")], "Edit", {})
case("number plus words is a task", False, [invoke("12 and fix it")], "Edit", {})
case("no task: pickup-reader allowed", False, none, "Agent", {"subagent_type": "pickup-reader"})
case("no task: agent named Explore refused", True, none, "Agent", {"subagent_type": "Explore"})
case("no task: other agent refused", True, none, "Agent", {"subagent_type": "general-purpose"})
case("no task: agent without type refused", True, none, "Agent", {})
case("with task: other agent allowed", False, task, "Agent", {"subagent_type": "general-purpose"})
case("no task: readonly worker allowed", False, none, "mcp__mode__deepseek", {"readonly": True, "task": "x"})
case("no task: writing worker refused", True, none, "mcp__mode__deepseek", {"task": "x"})
case("no task: one writing job in a batch refused", True, none, "mcp__mode__deepseek", {"readonly": True, "tasks": [{"task": "a"}, {"task": "b", "readonly": False}]})
case("helper's own calls are free", False, none, "Edit", {}, agent_id="abc")
case("history file is free", False, none + [used("1", small)], *read(hist))
case("one short file allowed", False, none, *read(small))
case("second file refused", True, none + [used("1", small), result("1", False)], *read(small2))
case("a refused read does not use the budget", False, none + [used("1", big), result("1", True)], *read(small))
case("history read does not use the budget", False, none + [used("1", hist)], *read(small))
def parallel(records, names):
    for f in (base / ".claude/pickup").glob("reads-*"): f.unlink()
    procs = []
    t = base / "par.jsonl"; t.write_text("\n".join(json.dumps(r) for r in records) + "\n", encoding="utf-8")
    env = dict(os.environ, USERPROFILE=str(base), HOME=str(base), CLAUDE_CONFIG_DIR="")
    for i, p in enumerate(names):
        payload = {"tool_name": "Read", "tool_input": {"file_path": p}, "transcript_path": str(t), "tool_use_id": f"p{i}", "session_id": "s"}
        proc = subprocess.Popen([sys.executable, "-I", "-X", "utf8", GUARD], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        proc.stdin.write(json.dumps(payload).encode()); procs.append(proc)
    for proc in procs: proc.stdin.close()
    return sum(b'"deny"' not in proc.stdout.read() for proc in procs)
for label, records, names, want in (("no task: only one of four parallel reads", none, [small, small2, small, small2], 1),
                                    ("task: budget holds for six parallel reads", task, [mid] * 6, 4)):
    for attempt in range(25):
        got = parallel(records, names)
        if got != want: break
    good = got == want; failures.extend([] if good else [label])
    print(("ok   " if good else "FAIL ") + label + ("" if good else f" (passed: {got})"))
for f in (base / ".claude/pickup").glob("reads-*"): f.unlink()
held = base / ".claude/pickup/reads-s-0.lock"
held.write_text("", encoding="utf-8")
got = run(none, *read(small))
good = got == (0, False) and held.exists(); failures.extend([] if good else ["foreign lock"])
print(("ok   " if good else "FAIL ") + "a lock held by another process is not deleted")
held.unlink(missing_ok=True)
case("large file refused without task", True, none, *read(big))
case("short range of a large file allowed", False, none, *read(lines, offset=10, limit=100))
case("long range refused", True, none, *read(lines, offset=1, limit=500))
case("task: several files allowed", False, task + [used("1", mid), used("2", mid)], *read(mid))
case("task: total budget enforced", True, task + [used("1", big)], *read(mid))
case("no task: negative read limit is no limit", True, none, *read(big, limit=-1))
case("no task: non-number read limit is no limit", True, none, *read(big, limit="x"))
case("no task: non-number read offset is no offset", True, none, *read(big, offset="x"))
case("no task: ~ in a read path is expanded", True, none, *read("~/big.md"))
case("raw transcript via ~ refused", True, task, *read("~/.claude/projects/p/t.jsonl"))
case("raw transcript refused", True, task, *read(raw))
case("grep content of transcripts refused", True, none, "Grep", {"path": raw, "output_mode": "content"})
case("project .jsonl file is an ordinary file", False, task, *read(data))
case("grep content of the transcript folder refused", True, task, "Grep", {"path": str(base / ".claude/projects/p"), "output_mode": "content"})
case("grep content of a small project .jsonl allowed", False, task, "Grep", {"path": data, "output_mode": "content"})
case("a slash command without text ends the guard", False, none + [user("<command-name>/commit</command-name>\n<command-args></command-args>")], "Edit", {})
def grep(p, **kw): return ("Grep", {"path": p, "output_mode": "content", "pattern": "x", **kw})
case("no task: grep of a large file refused", True, none, *grep(big))
case("no task: grep of one short file allowed", False, none, *grep(small))
case("grep of a folder refused", True, task, *grep(str(base)))
case("grep of a history file is free", False, none, *grep(hist))
case("task: grep counts into the budget", True, task + [used("1", big)], *grep(mid))
case("no task: negative head_limit is no limit", True, none, *grep(big, head_limit=-5))
case("no task: non-number head_limit is no limit", True, none, *grep(big, head_limit="x"))
case("grep of a history file via ~ is free", False, none, *grep("~/.claude/pickup/recent-1.md"))
case("with task: grep of a ~ file is bounded and allowed", False, task, *grep("~/mid.md"))
for f in (base / ".claude/pickup").glob("reads-*"): f.unlink()
got = run(task, *grep(mid, head_limit=-3))
books = [int(x) for p in (base / ".claude/pickup").glob("reads-*.txt") for x in p.read_text(encoding="utf-8").split()]
good = got == (0, False) and books and min(books) >= 0
failures.extend([] if good else ["negative head_limit booked"])
print(("ok   " if good else "FAIL ") + "a negative head_limit is never booked as a negative cost")
case("grep file list allowed", False, none, "Grep", {"path": raw})
case("missing file is left to the tool", False, none, *read(str(base / "nope.md")))
case("next message ends the guard", False, none + [user("go")], "Edit", {})
case("next message ends the read limit", False, none + [used("1", small), user("go")], *read(big))
case("task notification does not end it", True, none + [user("<task-notification>x</task-notification>")], "Edit", {})
case("skill text does not end it", True, none + [user("skill body", isMeta=True)], "Edit", {})
case("new /pickup starts a new turn", True, none + [user("go"), invoke("")], "Edit", {})
case("session without /pickup is untouched", False, [user("hello")], "Edit", {})
case("quoted command text in a result is ignored", False, [user("hello"), result("1", False) | {"note": "<command-name>/pickup</command-name>"}], "Edit", {})
case("missing transcript allows", False, [], "Edit", {}, transcript_path=str(base / "none.jsonl"))
p = subprocess.run([sys.executable, "-I", GUARD], input=b"not json", capture_output=True)
good = p.returncode == 0 and b"deny" not in p.stdout; failures.extend([] if good else ["garbage"])
print(("ok   " if good else "FAIL ") + "broken input allows")
shutil.rmtree(base, ignore_errors=True)
print(f"Errors: {len(failures)}"); sys.exit(1 if failures else 0)
