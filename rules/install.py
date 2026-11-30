#!/usr/bin/env python3
"""Put the sysaudit rules into an agent instruction file, take them out, or show whether they are there.

The rules (rules/sysaudit.md) are plain Markdown for any coding agent. They go into an instruction
file as a marked block (<!-- sysaudit:begin --> ... <!-- sysaudit:end -->); the rest of the file is
left alone. Default file: $SYSAUDIT_RULES_FILE, else ${XDG_CONFIG_HOME:-~/.config}/agents/AGENTS.md,
a file that each coding agent's own instruction file can point to (the Claude Code adapter in
claude/install.py imports it from CLAUDE.md). Another file can be given as an argument, for an agent
that reads its own file directly.

usage: install.py install|uninstall|status [FILE]
"""
import os
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
TOOL = os.path.dirname(HERE)
TEMPLATE = os.path.join(HERE, "sysaudit.md")
BEGIN, END = "<!-- sysaudit:begin -->", "<!-- sysaudit:end -->"
OLD_MARKERS = [("<!-- syschange:begin -->", "<!-- syschange:end -->")]


def default_file():
    if os.environ.get("SYSAUDIT_RULES_FILE"):
        return os.path.expanduser(os.environ["SYSAUDIT_RULES_FILE"])
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return os.path.join(base, "agents", "AGENTS.md")


def rules_text():
    with open(TEMPLATE) as f:
        return f.read().replace("{TOOL}", TOOL).rstrip("\n")


def block(body):
    return f"{BEGIN}\n{body.rstrip(chr(10))}\n{END}\n"


def read(path):
    return open(path).read() if os.path.exists(path) else ""


def write(path, text):
    """Replace the file atomically: a crash can never leave it empty or half-written."""
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = path + ".sysaudit.tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def strip_block(text):
    for b, e in OLD_MARKERS:
        if b in text:
            head, rest = text.split(b, 1)
            text = head.rstrip("\n") + "\n" + (rest.split(e, 1)[1].lstrip("\n") if e in rest else "")
    if BEGIN not in text:
        return text
    head, rest = text.split(BEGIN, 1)
    tail = rest.split(END, 1)[1] if END in rest else ""
    return head.rstrip("\n") + ("\n" if head.strip() else "") + tail.lstrip("\n")


def block_body(path):
    """What is between the markers in the file, or None when there is no block."""
    text = read(path)
    if BEGIN not in text:
        return None
    return text.split(BEGIN, 1)[1].split(END, 1)[0].strip("\n")


def put_block(path, body):
    """Add the block at the end, or replace the one already there. Returns True if the file changed."""
    old = read(path)
    text = strip_block(old)
    new = text.rstrip("\n") + ("\n\n" if text.strip() else "") + block(body)
    if new != old:
        write(path, new)
    return new != old


def remove_block(path):
    text = read(path)  # read BEFORE opening for write: "w" empties the file
    if BEGIN in text or any(b in text for b, _ in OLD_MARKERS):
        write(path, strip_block(text))
        return True
    return False


def install(path):
    put_block(path, rules_text())
    print("rules installed in", path)


def uninstall(path):
    print(("rules removed from " if remove_block(path) else "no rules block in ") + path)


def status(path):
    body = block_body(path)
    if body is None:
        state = "not installed"
    elif body == rules_text():
        state = "installed"
    else:
        state = "installed (older text: run `sysaudit rules install` again to update it)"
    print(f"rules:  {state} ({path})")


if __name__ == "__main__":
    args = sys.argv[1:] or ["status"]
    cmd = {"install": install, "uninstall": uninstall, "status": status}.get(args[0])
    if cmd is None or len(args) > 2:
        sys.exit("usage: sysaudit rules install|uninstall|status [FILE]")
    cmd(os.path.abspath(os.path.expanduser(args[1])) if len(args) > 1 else default_file())
