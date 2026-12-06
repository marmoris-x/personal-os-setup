"""Offline check of the three scripts of save-run (no browser). Prints failures and one summary line.

Usage: py -3 -I test-save-run.py [--scripts <folder with the scripts to test>]
"""
import argparse
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

SESSION = "11111111-2222-3333-4444-555555555555"
SHELLS = tuple(s for s in ("pwsh", "powershell") if shutil.which(s))  # PowerShell 7 and 5.1, as installed
failures, total = [], 0


def check(name, condition):
    global total
    total += 1
    if not condition:
        failures.append(name)


def call(identifier, name, data):
    return {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": identifier, "name": name, "input": data}]}}


def result(identifier, text, error=False):
    block = {"type": "tool_result", "tool_use_id": identifier, "content": text, "is_error": error}
    return {"type": "user", "message": {"content": [block]}}


def shell(path, shell_name="pwsh"):
    def run(script, *args):
        return subprocess.run([shell_name, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(path / script), *args],
                              capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
    return run


def check_powershell(shell_name, scripts, root, session, skills):
    run = shell(scripts, shell_name)

    def check_here(name, condition):
        check(f"[{shell_name}] {name}", condition)

    common = ["-ProjectsRoot", str(root / "projects"), "-SkillsRoot", str(skills)]
    good = run("find-session.ps1", "-SessionId", SESSION, "-SkillName", "my-run", *common)
    check_here("session found", good.returncode == 0 and good.stdout.strip() == str(session))
    for label, args in (("bad name", ["-SessionId", SESSION, "-SkillName", "..\\x"]),
                        ("upper-case name", ["-SessionId", SESSION, "-SkillName", "MyRun"]),
                        ("existing skill", ["-SessionId", SESSION, "-SkillName", "taken"]),
                        ("unknown session", ["-SessionId", SESSION.replace("5", "6")]),
                        ("bad session id", ["-SessionId", "*"])):
        bad = run("find-session.ps1", *args, *common)
        check_here(f"refuses {label}", bad.returncode == 1 and "find-session:" in bad.stdout)

    script = root / "run.js"
    script.write_text("// note\nasync (page, input) => { const re = /[.*+?^${}()|[\\]\\\\]/g; const t = await page.getByText(`${input.x}`).innerText(); return { ok: true, t }; }", encoding="utf-8")
    ok = run("run-browser.ps1", "-Script", str(script), "-CheckOnly")
    check_here("allowed locators pass", ok.returncode == 0)
    for sample in ("page.locator('#a')", "page.getByTestId('a')", "page.click('#a')", "page.evaluate(() => 1)", "page.$('#a')",
                   "page.context().pages()[0].close()", "page['locator']('#a')", "page.setInputFiles('#a', 'x')",
                   "page.getByText('a').evaluateAll(e => 1)", "page.context().browser()"):
        script.write_text(f"async page => {{ await {sample}; return {{ ok: true }}; }}", encoding="utf-8")
        bad = run("run-browser.ps1", "-Script", str(script), "-CheckOnly")
        check_here(f"refuses {sample}", bad.returncode == 1 and "not allowed" in bad.stdout)
    script.write_text("async p => { await p.click('#a'); return { ok: true }; }", encoding="utf-8")
    bad = run("run-browser.ps1", "-Script", str(script), "-CheckOnly")
    check_here("refuses a renamed page parameter", bad.returncode == 1)
    guard = "if (input.dryRun !== false) return { ok: true, dryRun: true, ready: true };"
    final = "// FINAL ACTION\n  await page.getByRole('button', { name: 'Send' }).click();"
    for label, body, expected in (("a guarded final action passes", f"{guard}\n  {final}", 0),
                                  ("an unguarded final action is refused", final, 1),
                                  ("a guard after the final action is refused", f"{final}\n  {guard}", 1),
                                  ("a guard that defaults to sending is refused",
                                   f"{guard.replace(' !== false', '')}\n  {final}", 1)):
        script.write_text(f"async (page, input) => {{\n  {body}\n  return {{ ok: true }};\n}}", encoding="utf-8")
        done = run("run-browser.ps1", "-Script", str(script), "-CheckOnly")
        check_here(label, done.returncode == expected and ("FINAL ACTION" in done.stdout) == bool(expected))
    button_call = "await page.getByRole('button', { name: '%s' });"
    for label, name, expected in (("a final-looking button without the marker is refused", "Send", 1),
                                  ("the final-looking button check ignores case", "ABSENDEN", 1),
                                  ("the button 'Löschen' is refused", "Löschen", 1),
                                  ("the button 'LÖSCHEN' is refused", "LÖSCHEN", 1),
                                  ("the button 'Veröffentlichen' is refused", "Veröffentlichen", 1),
                                  ("a harmless button name passes", "Mehr anzeigen", 0)):
        script.write_text(f"async (page, input) => {{\n  {button_call % name}\n  return {{ ok: true }};\n}}", encoding="utf-8")
        done = run("run-browser.ps1", "-Script", str(script), "-CheckOnly")
        check_here(label, done.returncode == expected and
                   ("Possible final action without FINAL ACTION marker" in done.stdout) == bool(expected))
    script.write_text("async (page, input) => ({ ok: true })", encoding="utf-8")
    command = f"& '{scripts / 'run-browser.ps1'}' -Script '{script}' -CheckOnly -Parameters @{{ dryRun = $false }}; exit $LASTEXITCODE"
    done = subprocess.run([shell_name, "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", command],
                          capture_output=True, text=True, errors="replace", timeout=60)
    check_here("dryRun cannot come in through -Parameters", done.returncode == 1 and "-DryRun" in done.stdout)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scripts", default=str(Path(__file__).resolve().parent))
    scripts = Path(parser.parse_args().scripts)
    fake_key = "ghp_" + "A1b2" * 9
    hover = "### Ran Playwright code\n```js\nawait page.getByRole('link', { name: 'More' }).hover();\n```\n### Open tabs\n- 0: PRIVATE-TAB\n### Page\n- Page URL: https://example.com/"
    entries = [
        {"type": "user", "message": {"content": "old task: unrelated"}},
        call("a", "PowerShell", {"command": "Get-Date -Format old"}), result("a", "x"),
        {"type": "user", "message": {"content": "<pasted_content id=\"1\">read the number on the page</pasted_content>"}},
        {"type": "user", "message": {"content": "<task-notification>noise-marker</task-notification>"}},
        call("b", "PowerShell", {"command": "playwright-cli -s=chrome hover e1"}), result("b", hover),
        call("c", "PowerShell", {"command": "playwright-cli click e9999"}), result("c", "### Error\nRef not found"),
        call("d", "PowerShell", {"command": "Get-Item missing"}), result("d", "not found", True),
        call("e", "PowerShell", {"command": "Get-Process twice"}), result("e", "ok"),
        call("f", "PowerShell", {"command": "Get-Process twice"}), result("f", "ok"),
        call("twin", "PowerShell", {"command": "Get-Twin"}), call("sep", "PowerShell", {"command": "Get-Between"}),
        call("twin", "PowerShell", {"command": "Get-Twin"}), result("twin", "ok"), result("sep", "ok"),
        call("g", "mcp__windows-mcp__Click", {"loc": [1, 2]}), result("g", "clicked"),
        call("h", "mcp__windows-mcp__Screenshot", {}), result("h", "image"),
        call("i", "Bash", {"command": "ls -la"}), result("i", "files"),
        call("j", "PowerShell", {"command": f"$env:X = '{fake_key}'; playwright-cli fill e3 'hunter2'"}), result("j", "- textbox: hunter2"),
        call("n", "PowerShell", {"command": "$env:DB_PASSWORD='sample-db-value'; Get-One"}), result("n", "ok"),
        call("o", "PowerShell", {"command": "$h = @{ Authorization = \"Bearer sample-bearer-value-123\" }; Get-Two"}), result("o", "ok"),
        call("p", "PowerShell", {"command": "Send-It '{\"password\": \"sample-json-value\"}'"}), result("p", "ok"),
        call("q", "mcp__windows-mcp__Type", {"loc": [1, 2], "text": "sample-typed-value"}), result("q", "typed"),
        call("r", "PowerShell", {"command": "ConvertTo-SecureString 'sample-secure-value' -AsPlainText"}), result("r", "ok"),
        call("t", "PowerShell", {"command": "playwright-cli --raw -s=chrome type \"sample-cli-value\""}),
        result("t", "### Ran Playwright code\n```js\nawait page.getByRole('textbox').fill('sample-code-value');\n```"),
        call("u", "Write", {"file_path": "C:\\x\\do.ps1", "content": "BROKEN-LINE"}), result("u", "written"),
        call("v", "Edit", {"file_path": "C:\\x\\do.ps1", "old_string": "BROKEN-LINE", "new_string": "FIXED-LINE"}), result("v", "edited"),
        call("w", "PowerShell", {"command": "& C:\\x\\do.ps1"}), result("w", "done"),
        call("k", "PowerShell", {"command": "Get-Unfinished"}),
        {"type": "assistant", "isSidechain": True, "message": {"content": [{"type": "tool_use", "id": "s", "name": "PowerShell", "input": {"command": "Get-Sidechain"}}]}},
        result("s", "ok"),
        call("l", "Write", {"file_path": "C:\\x\\read.js", "content": "async page => 42"}), result("l", "written"),
        call("m", "PowerShell", {"command": "playwright-cli run-code --filename=read.js"}), result("m", "42"),
    ]
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        session = root / "projects" / "p1" / f"{SESSION}.jsonl"
        session.parent.mkdir(parents=True)
        session.write_text("\n".join(json.dumps(e) for e in entries) + "\nnot json\n", encoding="utf-8")
        out = root / "steps.md"
        done = subprocess.run([sys.executable, "-I", str(scripts / "extract-steps.py"), "--session", str(session),
                               "--out", str(out), "--since", "read the number"], capture_output=True, text=True, timeout=60)
        text = out.read_text(encoding="utf-8") if out.exists() else ""
        check("extract exit 0", done.returncode == 0)
        check("playwright code kept", "getByRole('link', { name: 'More' }).hover()" in text)
        check("open tabs list removed", text and "PRIVATE-TAB" not in text)
        check("### Error call dropped", text and "e9999" not in text)
        check("failed call dropped", text and "Get-Item missing" not in text)
        check("repeat merged", text.count("Get-Process twice") == 1 and "repeated 1 more times" in text)
        check("record logged twice counted once", text.count("Get-Twin") == 1)
        check("windows action kept", "windows / Click" in text)
        check("look-only tool dropped", text and "Screenshot" not in text)
        check("other bash dropped", text and "ls -la" not in text)
        check("key redacted", text and fake_key not in text)
        check("password input redacted", text and "hunter2" not in text)
        check("call without result dropped", text and "Get-Unfinished" not in text)
        check("sidechain dropped", text and "Get-Sidechain" not in text)
        check("written script attached", "File read.js:" in text and "async page => 42" in text)
        check("--since cuts older steps", text and "Format old" not in text)
        for value in ("sample-db-value", "sample-bearer-value-123", "sample-json-value", "sample-typed-value",
                      "sample-secure-value", "sample-cli-value", "sample-code-value"):
            check(f"masked {value}", text and value not in text)
        check("edited script attached in its final form", "FIXED-LINE" in text and "BROKEN-LINE" not in text)
        check("pasted prompt kept", "## User: <pasted_content" in text)
        check("system message dropped", text and "noise-marker" not in text)
        check("summary counts", "2 failed calls and 1 repeats" in done.stdout)

        skills = root / "skills"
        (skills / "taken").mkdir(parents=True)
        for shell_name in SHELLS:
            check_powershell(shell_name, scripts, root, session, skills)

    for name in failures:
        print(f"FAIL {name}")
    print(f"test-save-run: {total - len(failures)} pass, {len(failures)} fail")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
