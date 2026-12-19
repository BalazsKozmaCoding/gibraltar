#!/usr/bin/env python3
"""Install, remove or show the sysaudit guard for Claude Code (one config folder, all projects).

This is the Claude Code adapter. The config folder is $CLAUDE_CONFIG_DIR, else ~/.claude; a second
Claude Code profile (another config folder) is set up by running this with CLAUDE_CONFIG_DIR set.

install:   adds a PreToolUse hook to <config>/settings.json that runs claude/guard.py; puts the
           rules into the shared rules file (rules/install.py, default ~/.config/agents/AGENTS.md);
           and adds a marked block to <config>/CLAUDE.md that imports that file (@path), so every
           Claude Code session loads the rules at start. An older install that has the full rules in
           CLAUDE.md is switched to the import.
uninstall: removes the hook and the CLAUDE.md block. The shared rules file is kept: other agents may
           read it (`sysaudit rules uninstall` removes the rules from it).
status:    shows whether each is present.

All edits are idempotent and touch nothing else in those files.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "rules"))  # python3 -I does not add it
import install as rules  # noqa: E402  (rules/install.py)

GUARD = os.path.join(HERE, "guard.py")
CLAUDE_DIR = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
SETTINGS = os.path.join(CLAUDE_DIR, "settings.json")
CLAUDE_MD = os.path.join(CLAUDE_DIR, "CLAUDE.md")
MATCHER = "Bash|Write|Edit|MultiEdit|NotebookEdit"
COMMAND = f"python3 -I {GUARD}"


def load_settings():
    if not os.path.exists(SETTINGS):
        return {}
    with open(SETTINGS) as f:
        return json.load(f)


def save_settings(d):
    rules.write(SETTINGS, json.dumps(d, indent=2) + "\n")


def is_ours(entry):
    """This guard's entry, also one from a folder the tool was in before."""
    commands = [h.get("command") or "" for h in entry.get("hooks", [])]
    return any(GUARD in c or "/claude/guard.py" in c and any(n in c for n in ("gibraltar", "sysaudit", "syschange"))
               for c in commands)


def hook_present(d):
    return any(is_ours(e) for e in d.get("hooks", {}).get("PreToolUse", []))


def install():
    rules.refuse_unclosed(rules.default_file(), CLAUDE_MD)  # before anything is written
    d = load_settings()
    pre = d.setdefault("hooks", {}).setdefault("PreToolUse", [])
    pre[:] = [e for e in pre if not is_ours(e)]
    pre.append({"matcher": MATCHER, "hooks": [{"type": "command", "command": COMMAND, "timeout": 10}]})
    save_settings(d)
    rules_file = rules.default_file()
    rules.put_block(rules_file, rules.rules_text())
    rules.put_block(CLAUDE_MD, "@" + rules_file)
    print("guard installed: hook in", SETTINGS)
    print("rules in", rules_file + ", imported by", CLAUDE_MD)
    print("Start Claude Code again: the rules are read when a session starts, and only then is the guard sure to work.")


def uninstall():
    rules.refuse_unclosed(CLAUDE_MD)  # before anything is written
    d = load_settings()
    pre = d.get("hooks", {}).get("PreToolUse")
    if pre is not None:
        pre[:] = [e for e in pre if not is_ours(e)]
        if not pre:
            del d["hooks"]["PreToolUse"]
        if not d["hooks"]:
            del d["hooks"]
        save_settings(d)
    rules.remove_block(CLAUDE_MD)
    print("guard removed (hook and CLAUDE.md block)")
    print("kept: the rules in", rules.default_file(), "(other agents may read them; "
          "`sysaudit rules uninstall` removes them)")


def status():
    print("hook:  ", "installed" if hook_present(load_settings()) else "not installed", f"({SETTINGS})")
    body = rules.block_body(CLAUDE_MD)
    pair = rules.unclosed(rules.read(CLAUDE_MD))
    if pair:
        state = f"broken: the line {pair[1]} is missing"
    elif body is None:
        state = "not installed"
    elif body.startswith("@") and "\n" not in body:
        state = f"installed (imports {body[1:]})"
    else:
        state = "installed (old format: full rules in CLAUDE.md; `sysaudit guard install` switches it to the import)"
    print("import:", state, f"({CLAUDE_MD})")
    rules.status(rules.default_file())


if __name__ == "__main__":
    {"install": install, "uninstall": uninstall, "status": status}.get(
        (sys.argv[1:] or ["status"])[0], lambda: sys.exit("usage: install.py install|uninstall|status"))()
