#!/usr/bin/env python3
"""The guard of version 0.1 (guard_01.py, a copy; only the example name in one comment differs) and today's, side by side over guard_regressions.cases: a real
change that 0.1 stopped must still be stopped, and what only reads or is only text must pass.

Run by tests/run.sh, or alone: python3 -I tests/guard_regressions.py. The commands are only given to the guards as
text, nothing is run. A case is "deny", "allow", "more" (today's guard stops it, 0.1 did not) or "note" (0.1 does not
stop it either: shown, never a failure), then the command, then a line %%. @HOME@ stands for the home folder.
"""
import contextlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import time

os.environ.pop("SYSAUDIT_GUARD", None)
HERE = os.path.dirname(os.path.realpath(__file__))


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


OLD = load("guard_01", os.path.join(HERE, "guard_01.py"))
NEW = load("guard", os.path.join(os.path.dirname(HERE), "claude", "guard.py"))


def stopped(guard, cmd):
    out = io.StringIO()
    sys.stdin = io.StringIO(json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}, "cwd": "/tmp"}))
    with contextlib.redirect_stdout(out), contextlib.suppress(SystemExit):
        guard.main()
    return '"deny"' in out.getvalue()


wrong, count = [], 0
with open(os.path.join(HERE, "guard_regressions.cases")) as f:
    cases = f.read().replace("@HOME@", os.path.expanduser("~")).split("\n%%\n")
for case in filter(str.strip, cases):
    want, _, cmd = case.partition("\n")
    count += 1
    shown = cmd.replace("\n", " ⏎ ")
    if want not in ("deny", "allow", "more", "note"):
        wrong.append(f"not a case: {case!r}")
    elif want == "deny":
        if not stopped(OLD, cmd):
            wrong.append(f"0.1 does not stop it, so it is no regression: {shown}")
        if not stopped(NEW, cmd):
            wrong.append(f"0.1 stops it, today's guard does not: {shown}")
    elif want == "more" and not stopped(NEW, cmd):
        wrong.append(f"not stopped: {shown}")
    elif want == "allow" and stopped(NEW, cmd):
        wrong.append(f"stopped, though it changes nothing: {shown}")
    elif want == "note" and not stopped(NEW, cmd):
        print(f"known, 0.1 does not stop it either: {shown}")
# The hook has 10 seconds; a guard that is stopped lets the command run.
count += 1
start = time.monotonic()
if not stopped(NEW, "echo 'a b c' | grep x > y; " * 300 + "sudo apt install x") or time.monotonic() - start > 5:
    wrong.append("a command of 900 parts is not stopped, or not in 5 seconds")
# A process of its own with a time limit: a slow rule must not keep the test running.
for blank in ("\n", "  \n"):
    count += 1
    data = json.dumps({"tool_name": "Bash", "tool_input": {"command": "ls" + blank * 20000 + "sudo apt install x"}, "cwd": "/tmp"})
    try:
        out = subprocess.run([sys.executable, "-I", NEW.__file__], input=data, capture_output=True, text=True, timeout=5).stdout
    except subprocess.TimeoutExpired:
        out = ""
    if '"deny"' not in out:
        wrong.append(f"20,000 blank lines {blank!r} and a change: not stopped in 5 seconds")
print("\n".join(wrong))
print(f"{count} cases, {len(wrong)} wrong")
sys.exit(bool(wrong))
