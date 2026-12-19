#!/usr/bin/env python3
"""Claude Code PreToolUse hook: block changes to the machine that bypass sysaudit.

Reads the hook payload on stdin. For a Bash command or a Write/Edit/NotebookEdit that would change
the system outside a repo (packages, services, desktop settings, dotfiles, /etc ...), it answers
"deny" with a reason that tells Claude to make it a sysaudit changeset instead. Everything else passes.

It also keeps the sysaudit data folder honest: journal.tsv is written only by sysaudit, and the
files of a changeset that was applied (step.conf, up.sh, down.sh ...; README.md excepted) are changed
only after `sysaudit amend`. Drafts (changesets never applied) stay free to edit.

This is a guard rail against mistakes, not a security boundary: it matches common commands and
paths, and a determined command can get around it.
"""
import json
import os
import re
import shlex
import sys

HOME = os.path.expanduser("~")

HOW = (
    "sysaudit guard: this changes the system outside a repo ({what}). "
    "Make it a changeset instead: `sysaudit new <name>` (in the data folder `sysaudit where`), "
    "fill step.conf (reversible yes/partial/no, sudo), up.sh (safe to run twice), down.sh and "
    "README.md, then `sysaudit apply <id>` (it commits the changeset and the journal). If the "
    "changeset needs sudo, ask the user to run `sysaudit apply <id>` in a terminal. Undo the newest "
    "changeset with `sysaudit undo <id>`, an older one with `sysaudit revert <id> \"<why>\"`."
)
JOURNAL_HOW = (
    "sysaudit guard: {what}. The journal is append-only and written only by sysaudit "
    "(`sysaudit apply/undo/revert/mark/new/amend/seal`); read it with `sysaudit log`, `recent` or "
    "`show`."
)
STEP_HOW = (
    "sysaudit guard: {what}. Changeset {step} has been applied, so its files are a record of what "
    "was run. If it is the newest applied changeset, first `sysaudit amend {num} \"<why>\"` "
    "(journaled), edit, then `sysaudit apply {num}` (re-runs up.sh and records the new contents). "
    "An older changeset is changed by a new changeset: `sysaudit new <name> --supersedes {num}` "
    "(its up.sh changes what {num} left, its down.sh puts it back). README.md stays editable."
)
OTHER_HOW = (
    "sysaudit guard: {what}. Changeset {step} is a draft of another Claude session ({owner}), which may "
    "still be writing it. Leave it to that session, or ask the user; only if the user agrees, take "
    "it over with `sysaudit adopt {num}` (journaled), then edit or apply it."
)
HISTORY_HOW = (
    "sysaudit guard: {what} in the sysaudit data folder. Its git history is the audit trail; "
    "don't rewrite it. Ask the user to do it themselves if it is really needed."
)

# Paths whose change is a system change. Checked after resolving symlinks, so a file that is a
# symlink into a repo (e.g. ~/.claude/skills/x -> ~/code/repo/...) is a repo edit and passes.
PROTECTED_DIRS = [
    "/etc", "/usr", "/opt", "/boot", "/var/lib", "/lib", "/bin", "/sbin",
    f"{HOME}/.config", f"{HOME}/.local", f"{HOME}/.ssh",
]
PROTECTED_FILES = [
    f"{HOME}/.bashrc", f"{HOME}/.profile", f"{HOME}/.bash_profile", f"{HOME}/.bash_aliases",
    f"{HOME}/.zshrc", f"{HOME}/.gitconfig",
]
# Claude Code config folders: ~/.claude, a second profile such as ~/.claude-work, and the folder of
# this session ($CLAUDE_CONFIG_DIR). Their settings, CLAUDE.md, skills, hooks, commands and agents
# are protected; the rest (projects/…/memory, transcripts, caches) stays writable.
CLAUDE_DIRS = r"(?:" + re.escape(HOME) + r"/\.claude(?:-[\w.-]+)?" + (
    r"|" + re.escape(os.path.realpath(os.environ["CLAUDE_CONFIG_DIR"])) if os.environ.get("CLAUDE_CONFIG_DIR") else "") + r")"
CLAUDE_PROTECTED = re.compile(
    CLAUDE_DIRS + r"/(?:settings(?:\.local)?\.json|CLAUDE\.md|(?:skills|hooks|commands|agents)(?:/.*)?)$")

# The same places as they appear in shell text.
H = r"(?:~|\$HOME|\$\{HOME\}|" + re.escape(HOME) + r")"
P = (
    r"(?:" + H + r"/\.(?:config|local|ssh|bashrc|profile|bash_profile|bash_aliases|zshrc|gitconfig)\b"
    r"|" + H + r"/\.claude(?:-[\w.-]+)?/(?:settings(?:\.local)?\.json|CLAUDE\.md|skills|hooks|commands|agents)\b"
    r"|(?<![\w.~/-])/(?:etc|usr|opt|boot|var/lib|lib|bin|sbin)/)"
)

# adb, under its name or a path ending in /adb, with its global options (-s SERIAL, -d, -e, -H ...).
# Only in command position (line start, after ; & | ( ` $( or do/then/else/sudo/exec/timeout N),
# so `grep adb install notes.txt` passes.
CMD_POS = r"(?:^|[;&|(`]\s*|\$\(\s*|\b(?:do|then|else|sudo|exec|nohup|timeout\s+\S+)\s+)"
ADB = CMD_POS + r"(?:\S*/)?adb\s+(?:-[sHPLt]\s+\S+\s+|-\S+\s+)*"

BASH_RULES = [
    (r"\b(?:apt|apt-get|aptitude)\s+(?:-\S+\s+)*(?:install|reinstall|remove|purge|autoremove|upgrade|full-upgrade|dist-upgrade)\b", "apt package change"),
    (r"\bdpkg\s+(?:-\S*\s+)*(?:-i|--install|-r|--remove|-P|--purge|--configure)\b", "dpkg package change"),
    (r"\bsnap\s+(?:install|remove|refresh|revert|connect|disconnect|set|unset|enable|disable)\b", "snap change"),
    (r"\bflatpak\s+(?:install|uninstall|update|override|remote-add|remote-delete)\b", "flatpak change"),
    (r"\b(?:pipx|uv\s+tool)\s+(?:install|uninstall|upgrade)\b", "user-wide tool install"),
    (r"\bnpm\s+(?:i|install|uninstall|rm|update)\b[^;&|]*\s(?:-g|--global)\b", "global npm install"),
    (r"\bsystemctl\s+(?:--user\s+|--system\s+|-\S+\s+)*(?:enable|disable|mask|unmask|daemon-reload|edit|link|preset|set-property|revert|set-default)\b", "systemd unit configuration"),
    (r"\bkwriteconfig[56]?\b", "KDE settings"),
    (r"\bgsettings\s+(?:set|reset)\b", "GNOME settings"),
    (r"\bdconf\s+(?:write|reset|load)\b", "dconf settings"),
    (r"evaluateScript[\s\S]*(?:writeConfig|addWidget|new\s+Panel|\.remove\s*\()", "Plasma desktop/panel change"),
    (r"\bupdate-alternatives\s+--(?:set|install|remove|config|auto)\b", "alternatives change"),
    (r"\b(?:update-grub|grub-install|update-initramfs|chsh|usermod|useradd|userdel|groupadd|passwd|visudo)\b", "boot/user configuration"),
    (r"\bufw\s+(?!status\b)\w", "firewall change"),
    (r"\bnmcli\s+(?:connection|con|c)\s+(?:modify|mod|add|delete|del)\b", "network configuration"),
    (r"\b(?:timedatectl|hostnamectl|localectl)\s+set-", "system locale/time/host setting"),
    (r"\bcrontab\s+(?!-l\b)", "crontab change"),
    (r"\b(?:ln|cp|mv|rm|install|touch|mkdir|rmdir|chmod|chown|tee|truncate|rsync|unlink)\b[^;&|\n]*" + P, "file change in a system/config location"),
    (r"\bsed\s+(?:-\S*\s+)*-i\S*\b[^;&|\n]*" + P, "in-place edit in a system/config location"),
    (r">>?\s*" + P, "redirect into a system/config location"),
    # Only writes count (redirect or tee into /sys); reading /sys, e.g. the battery level, passes.
    (r">>?\s*/sys/|\btee\s+(?:-\S+\s+)*/sys/", "kernel/firmware setting via /sys"),
    (r"\b\d{2,}-[\w-]+/(?:up|down)\.sh\b", "running a changeset script directly (use sysaudit apply/undo so it is journaled)"),
    # Devices driven from this machine (a phone over adb, fastboot) are part of "outside a repo".
    # Changing commands are blocked; reading ones (devices, mdns, connect/pair, logcat, dumpsys,
    # getprop, pm list, screencap) and using the device like a person would (input, monkey,
    # am start) pass.
    (ADB + r"(?:install|install-multiple|install-multi-package|uninstall|push|sideload|restore|reboot|root|unroot|remount|disable-verity|enable-verity)\b", "device change over adb (apps, files, reboot)"),
    (ADB + r"(?:shell|exec-out)\b[^;&|\n]*?\b(?:"
     r"pm\s+(?:install\S*|uninstall|grant|revoke|disable\S*|enable|clear|hide|unhide|suspend|unsuspend|reset-permissions|set-\S+)"
     r"|cmd\s+(?:package|appops|settings|overlay|device_config|role|notification|statusbar|wifi|bluetooth_manager|connectivity|power|deviceidle|netpolicy)\s+(?!list\b|get\b|query\b|dump\b|help\b|-h\b)\S+"
     r"|settings\s+(?:put|delete|reset)|appops\s+(?:set|reset)|setprop|svc\s+\w+\s+\w+|wm\s+(?:size|density)\s+\S"
     r"|(?:rm|mv|cp|mkdir|rmdir|touch|chmod|chown)\s+[^;&|\n]*/(?:sdcard|storage|data)/)", "device setting/app change over adb"),
    (CMD_POS + r"(?:\S*/)?fastboot\s+(?:-[sS]\s+\S+\s+)*(?:flash\S*|erase|format\S*|oem|flashing|boot|set_active|update|wipe-super)\b|" + CMD_POS + r"(?:\S*/)?fastboot\s+(?:\S+\s+)*-w\b", "device flashing over fastboot"),
]
# The tool itself, under any of its names: sysaudit (official), gib (short), gibraltar (full).
TOOL_CMD = re.compile(r"^\s*(?:\S+=\S*\s+)*(?:\S*/)?(?:sysaudit|gib|gibraltar)(?:\s|$)")


def deny(what, how=HOW, **kw):
    print(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": how.format(what=what, **kw),
        }
    }))
    sys.exit(0)


# --- the sysaudit data folder ------------------------------------------------------------------

def data_dir():
    """$SYSAUDIT_DIR, else ~/.config/sysaudit/dir (as sysaudit itself does). None if unknown."""
    try:
        d = os.environ.get("SYSAUDIT_DIR")
        if not d:
            cfg = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config"),
                               "sysaudit", "dir")
            with open(cfg) as f:
                d = f.read().strip()
        return os.path.realpath(os.path.expanduser(d)) if d else None
    except Exception:
        return None


STEP_DIR = re.compile(r"^\d{4,}-[^/]+$")
# A daily step (ids=daily): YYYY/YYYY-MM-DD/NN-name/, named "YYYY-MM-DD/NN-name".
DAILY_DIR = re.compile(r"^\d{2,3}-[^/]+$")
YEAR_DIR = re.compile(r"^\d{4}$")
# Below a year: a day folder (YYYY-MM-DD, the layout `sysaudit` uses) or a month folder (MM, an
# older layout that `sysaudit migrate` refiles).
GROUP_DIR = re.compile(r"^(?:\d{4}-\d{2}-\d{2}|\d{2})$")
DAY_DIR = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def step_folders(sysdir):
    """{step name: folder} for every step: YYYY/YYYY-MM-DD/NNNN-name/, and the older layouts
    YYYY/MM/NNNN-name/ and NNNN-name/ at the top level."""
    out = {}
    try:
        top = os.listdir(sysdir)
    except Exception:
        return out
    for y in sorted(top):
        if YEAR_DIR.match(y) and os.path.isdir(os.path.join(sysdir, y)):
            for g in sorted(os.listdir(os.path.join(sysdir, y)), key=lambda g: not DAY_DIR.match(g)):
                if GROUP_DIR.match(g) and os.path.isdir(os.path.join(sysdir, y, g)):
                    for d in os.listdir(os.path.join(sysdir, y, g)):
                        if not os.path.isdir(os.path.join(sysdir, y, g, d)):
                            continue
                        if STEP_DIR.match(d):
                            out.setdefault(d, os.path.join(sysdir, y, g, d))
                        elif DAY_DIR.match(g) and DAILY_DIR.match(d):
                            out.setdefault(f"{g}/{d}", os.path.join(sysdir, y, g, d))
    for d in top:
        if STEP_DIR.match(d) and not DAY_DIR.match(d) and os.path.isdir(os.path.join(sysdir, d)):
            out.setdefault(d, os.path.join(sysdir, d))
    return out


def split_step(rel):
    """'YYYY/<day or month>/NNNN-name/rest' or 'NNNN-name/rest' -> ('NNNN-name', [rest...]); a
    YYYY or YYYY/<day or month> folder -> (None, 'group'); anything else -> (None, None)."""
    parts = rel.split("/")
    if STEP_DIR.match(parts[0]) and not DAY_DIR.match(parts[0]):
        return parts[0], parts[1:]
    if YEAR_DIR.match(parts[0]):
        if len(parts) == 1 or (len(parts) == 2 and GROUP_DIR.match(parts[1])):
            return None, "group"
        if len(parts) >= 3 and GROUP_DIR.match(parts[1]) and STEP_DIR.match(parts[2]):
            return parts[2], parts[3:]
        if len(parts) >= 3 and DAY_DIR.match(parts[1]) and DAILY_DIR.match(parts[2]):
            return f"{parts[1]}/{parts[2]}", parts[3:]
    return None, None


# This session, as the hook sees it: the payload's session id, and the desktop app's session id
# from the environment (it stays the same when the CLI session id changes, e.g. after a restart).
ME = {"sid": "", "desktop": os.environ.get("CLAUDE_CODE_HOST_SESSION_ID", "")}


def step_rows(sysdir, step):
    try:
        with open(os.path.join(sysdir, "journal.tsv")) as f:
            next(f, None)
            return [c for c in (line.rstrip("\n").split("\t") for line in f)
                    if len(c) >= 5 and c[2] == step]
    except Exception:
        return []


def step_lock(sysdir, step):
    """Same rule as `sysaudit` lock_state: 'draft', 'open' or 'locked'."""
    rows = step_rows(sysdir, step)
    if not any(c[3] == "up" and c[4] in ("ok", "marked") for c in rows):
        return "draft"
    if rows[-1][3] == "amend" or rows[-1][4] == "fail":
        return "open"
    return "locked"


def owner(sysdir, step):
    """(session, desktop session) of whoever last wrote the step (`new`, `adopt`, `amend`) if
    that was a Claude session, else None (the user: anyone may continue)."""
    who = None
    for c in step_rows(sysdir, step):
        if c[3] in ("new", "adopt", "amend"):
            who = (c[6], c[7] if len(c) > 7 else "-") if len(c) > 6 and c[5] == "claude" else None
    return who


def foreign(who):
    """True if `who` is a different Claude session than this one."""
    if not who or not ME["sid"]:
        return False
    if who[0] == ME["sid"]:
        return False
    if ME["desktop"] and who[1] not in ("", "-") and who[1] == ME["desktop"]:
        return False
    return True


def classify(real, sysdir, whole=False):
    """For a resolved path: ('journal', None), ('step', 'NNNN-name') if it belongs to a locked
    step, ('other', 'NNNN-name') for another session's draft, or (None, None). The step folder is
    YYYY/YYYY-MM-DD/NNNN-name/ (or an older layout). whole=True (rm, mv, git checkout ...): the
    data folder itself or a folder above it counts too, since removing or reverting it takes the
    journal with it, and so does a year or day folder with a protected step in it."""
    if not sysdir:
        return None, None
    if whole and (real == sysdir or sysdir.startswith(real.rstrip("/") + "/")):
        return "journal", None
    if not real.startswith(sysdir + "/"):
        return None, None
    rel = os.path.relpath(real, sysdir)
    if rel == "journal.tsv":
        return "journal", None
    step, rest = split_step(rel)
    if step is None and rest == "group":
        # A year or day folder: removing or moving it takes the steps in it along.
        if not whole:
            return None, None
        prefix = real.rstrip("/") + "/"
        for name, path in sorted(step_folders(sysdir).items()):
            if path.startswith(prefix):
                kind = step_kind(sysdir, name)
                if kind:
                    return kind, name
        return None, None
    folder = step_folders(sysdir).get(step) if step else None
    if folder and rest != ["README.md"] and (real + "/").startswith(folder + "/"):
        kind = step_kind(sysdir, step)
        if kind:
            return kind, step
    return None, None


def step_kind(sysdir, step):
    """'step' if the step is applied (locked), 'other' if it is another session's draft, else None."""
    if step_lock(sysdir, step) == "locked":
        return "step"
    if foreign(owner(sysdir, step)):
        return "other"
    return None


DAILY_ID = re.compile(r"^(?:(\d{4})-)?(\d{2}-\d{2})/(\d+)(-.+)?$")


def resolve_step(sysdir, q):
    """An id -> step name, or None (no match, or several), as `sysaudit` resolves: global '0003',
    '0003-name'; daily '2026-04-21/1', '04-21/01', '2026-04-21/01-name'; '3' or 'name' when only
    one step matches."""
    names = sorted(step_folders(sysdir))
    if q in names:
        return q
    short = None
    if q.isdigit():
        short = "%02d" % int(q) if len(q) < 4 else None
        q = "%04d" % int(q)
    m = DAILY_ID.match(q)
    hits = []
    for d in names:
        if "/" in d:
            day, base = d.split("/", 1)
            num, _, slug = base.partition("-")
            if m:
                yr, md, n, rest = m.groups()
                if (day[5:] == md and (not yr or day[:4] == yr) and num == "%02d" % int(n)
                        and (not rest or rest == "-" + slug)):
                    hits.append(d)
            elif slug == q or (short and num == short):
                hits.append(d)
        elif q in (d.split("-", 1)[0], d.split("-", 1)[1]):
            hits.append(d)
    return hits[0] if len(hits) == 1 else None


def short_id(step):
    """0052, or 2026-04-21/01 (as `sysaudit` shows it in messages)."""
    if "/" in step:
        day, base = step.split("/", 1)
        return f"{day}/{base.split('-', 1)[0]}"
    return step.split("-", 1)[0]


def deny_data(kind, step, what, sysdir=None):
    if kind == "journal":
        deny(what, JOURNAL_HOW)
    if kind == "other":
        o = owner(sysdir, step) or ("?", "-")
        deny(what, OTHER_HOW, step=step, num=short_id(step),
             owner=f"session {o[0][:8]}" + (f", desktop {o[1]}" if o[1] not in ("", "-") else ""))
    deny(what, STEP_HOW, step=step, num=short_id(step))


def resolve_token(tok, cwd):
    tok = re.sub(r"^(?:\$HOME|\$\{HOME\})(?=/|$)", HOME, tok)
    tok = os.path.expanduser(tok)
    if "$" in tok or "`" in tok:
        return None
    return os.path.realpath(os.path.join(cwd, tok))


# Commands that change the files they name. For cp/rsync/install only the last argument (the
# destination) is written.
WRITERS = {"rm", "mv", "tee", "truncate", "touch", "chmod", "chown", "ln", "unlink", "shred"}
WHOLE = {"rm", "mv", "git", "shred"}
DEST_LAST = {"cp", "rsync", "install"}


def check_data_bash(cmd, cwd, sysdir):
    if not sysdir:
        return
    # Rewriting the history of the data folder's git repository.
    if re.search(r"\bgit\b[^;&|\n]*\b(?:reset\s+--hard|commit\b[^;&|\n]*--amend|rebase|filter-branch|"
                 r"filter-repo|push\b[^;&|\n]*(?:\s-f\b|--force)|update-ref|reflog\s+expire)", cmd):
        m = re.search(r"\bgit\s+-C\s+(\S+)", cmd)
        where = resolve_token(m.group(1), cwd) if m else os.path.realpath(cwd)
        if where and (where == sysdir or where.startswith(sysdir + "/")):
            deny("rewriting git history", HISTORY_HOW)
    for seg in re.split(r"[;&|\n]+|\$\(|`", cmd):
        # Redirects: > file, >> file, &> file
        for m in re.finditer(r"(?<![<\d])\d?>>?\|?\s*([^\s;&|<>()]+)", seg):
            real = resolve_token(m.group(1).strip("'\""), cwd)
            if real:
                kind, step = classify(real, sysdir)
                if kind:
                    deny_data(kind, step, f"writing {m.group(1)} with a redirect", sysdir)
        try:
            words = shlex.split(seg, posix=True)
        except ValueError:
            words = seg.split()
        while words and re.match(r"^\w+=", words[0]):
            words = words[1:]
        while words and words[0] in ("sudo", "env", "command", "nice", "nohup", "time"):
            words = words[1:]
        if not words:
            continue
        prog = os.path.basename(words[0])
        wcwd = cwd
        if prog in ("sysaudit", "gib", "gibraltar") and len(words) > 2 and words[1] in ("apply", "up"):
            st = resolve_step(sysdir, words[2])
            if st and step_lock(sysdir, st) != "locked" and foreign(owner(sysdir, st)):
                deny_data("other", st, f"applying {st}", sysdir)
            continue
        args = [w for w in words[1:] if not w.startswith("-") and not re.match(r"^\d?>", w)]
        targets = []
        if prog == "dd":
            targets = [w[3:] for w in words[1:] if w.startswith("of=")]
        elif prog in WRITERS:
            targets = args
        elif prog in DEST_LAST:
            targets = args[-1:]
        elif prog == "sed" and any(re.match(r"^-[^-]*i|^--in-place", w) for w in words[1:]):
            targets = args
        elif prog == "perl" and any(re.match(r"^-\w*i", w) for w in words[1:]):
            targets = args
        elif prog == "git" and len(words) > 1:
            rest, sub = words[1:], []
            while rest:
                w = rest.pop(0)
                if w in ("-C", "-c") and rest:
                    v = rest.pop(0)
                    if w == "-C":
                        gcwd = resolve_token(v, wcwd)
                        wcwd = gcwd or wcwd
                elif not w.startswith("-"):
                    sub.append(w)
            if sub and sub[0] in ("rm", "mv", "checkout", "restore", "stash", "clean"):
                targets = sub[1:] or ["."]
        for t in targets:
            real = resolve_token(t, wcwd)
            if real:
                kind, step = classify(real, sysdir, whole=prog in WHOLE)
                if kind:
                    deny_data(kind, step, f"`{prog}` would change {t}", sysdir)


def protected(path):
    real = os.path.realpath(os.path.expanduser(path))
    if real in PROTECTED_FILES or CLAUDE_PROTECTED.match(real):
        return True
    return any(real == d or real.startswith(d + "/") for d in PROTECTED_DIRS)


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    tool = data.get("tool_name", "")
    ti = data.get("tool_input") or {}
    if os.environ.get("SYSAUDIT_GUARD") == "off":
        return
    cwd = data.get("cwd") or os.getcwd()
    sysdir = data_dir()
    ME["sid"] = data.get("session_id") or ""
    if tool == "Bash":
        cmd = ti.get("command", "")
        if TOOL_CMD.match(cmd) and not re.search(r"[;&|]", cmd):
            try:
                check_data_bash(cmd, cwd, sysdir)  # only the draft-owner check applies here
            except SystemExit:
                raise
            except Exception:
                pass
            return
        for pattern, what in BASH_RULES:
            if re.search(pattern, cmd):
                deny(what)
        try:
            check_data_bash(cmd, cwd, sysdir)
        except SystemExit:
            raise
        except Exception:
            pass  # the guard must never break a session
    elif tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        path = ti.get("file_path") or ti.get("notebook_path") or ""
        if not path:
            return
        if protected(path):
            deny(f"editing {path}")
        try:
            kind, step = classify(os.path.realpath(os.path.join(cwd, os.path.expanduser(path))), sysdir)
        except Exception:
            kind = None
        if kind:
            deny_data(kind, step, f"editing {path}", sysdir)


if __name__ == "__main__":
    main()
