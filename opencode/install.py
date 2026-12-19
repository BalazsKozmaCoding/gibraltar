#!/usr/bin/env python3
"""Install, remove or show the gibraltar guard for OpenCode in one project.

This is the OpenCode adapter. OpenCode has no setting for another config folder, and its global config
is shared by every project, so the guard is installed per project: the plugin opencode/gibraltar.js is
copied to <project>/.opencode/plugins/gibraltar.js (a repo file, not a change to the machine). The
plugin finds the guard through the `gibraltar` command, so the copy can be committed.

install:   copies the plugin (replaces an older copy of it; leaves a different file of that name alone).
uninstall: removes the copy if it is ours.
status:    installed / older copy / not installed / someone else's file.

usage: install.py install|uninstall|status [PROJECT]   (default: the current folder)
"""
import os
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
SRC = os.path.join(HERE, "gibraltar.js")
MARK = "// gibraltar-managed"


def target(project):
    return os.path.join(project, ".opencode", "plugins", "gibraltar.js")


def read(path):
    return open(path).read() if os.path.exists(path) else None


def ours(text):
    return text is not None and text.startswith(MARK)


def install(project):
    t, text = target(project), read(target(project))
    if text is not None and not ours(text):
        sys.exit(f"{t} exists and is not gibraltar's plugin: left alone")
    new = read(SRC)
    if text != new:
        os.makedirs(os.path.dirname(t), exist_ok=True)
        t_file = os.path.realpath(t)  # a link stays a link
        tmp = t_file + ".gibraltar.tmp"
        with open(tmp, "w") as f:
            f.write(new)
        os.replace(tmp, t_file)
    print("guard installed for OpenCode:", t)
    print("OpenCode sessions in this project started from now on use it.")


def uninstall(project):
    t, text = target(project), read(target(project))
    if text is None:
        print("not installed (no", t + ")")
    elif not ours(text):
        print(t, "is not gibraltar's plugin: left alone")
    else:
        os.remove(t)
        print("guard removed:", t)


def status(project):
    t, text = target(project), read(target(project))
    if text is None:
        state = "not installed"
    elif not ours(text):
        state = "something else"
    elif text == read(SRC):
        state = "installed"
    else:
        state = "installed (older copy: `gibraltar guard install opencode` updates it)"
    print("plugin:", state, f"({t})")


if __name__ == "__main__":
    args = sys.argv[1:] or ["status"]
    cmd = {"install": install, "uninstall": uninstall, "status": status}.get(args[0])
    if cmd is None or len(args) > 2:
        sys.exit("usage: gibraltar guard install|uninstall|status opencode [PROJECT]")
    cmd(os.path.abspath(os.path.expanduser(args[1] if len(args) > 1 else os.getcwd())))
