#!/usr/bin/env python3
"""Claude Code PreToolUse hook: block changes to the machine that bypass sysaudit.

Reads the hook payload on stdin. For a Bash command or a Write/Edit/NotebookEdit that would change
the system outside a repo (packages, services, desktop settings, dotfiles, /etc ...), it answers
"deny" with a reason that tells Claude to make it a sysaudit changeset instead. Everything else passes.

It also keeps the sysaudit data folder honest: journal.tsv is written only by sysaudit, and the
files of a changeset that was applied (step.conf, up.sh, down.sh ...; README.md excepted) are changed
only after `sysaudit amend`. Drafts (changesets never applied) stay free to edit.

And it keeps saved Claude Code conversations (the .jsonl files under projects/ in every profile folder)
from being changed or deleted; reading them, copying them out and writing memory notes pass.

Text inside a command is not a command, and reading is not a change: the body of a here-document that goes to
a file (or to Python or Node code that starts no programs), a commit message, what grep searches for, what echo
prints and the files that cp only reads are left out before the rules look.

This is a guard rail against mistakes, not a security boundary: it matches common commands and
paths, and a determined command can get around it.
"""
import fnmatch
import json
import os
import re
import shlex
import sys

HOME = os.path.expanduser("~")

TOOL = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
STOPPED = "Stopped by the gibraltar guard (sysaudit). Nothing was run and nothing was changed. Why: "
HOW = STOPPED + (
    "this would change the computer itself, outside a repository ({what}). "
    "What to do next: put the change into a changeset, so that it is recorded and can be undone. "
    "`sysaudit new <name>` makes its folder; fill in step.conf (title, why, touches, reversible yes/partial/no, "
    "sudo), up.sh (makes the change, safe to run twice), down.sh (undoes it) and README.md; then run "
    "`sysaudit apply <id>` as a command of its own. If it needs root, ask the user to run "
    "`sysaudit apply <id>` in a terminal. Taking it back later: `sysaudit undo <id>` for the newest "
    "changeset, `sysaudit revert <id> \"<why>\"` for an older one. (If `sysaudit` is not found: "
    + TOOL.replace("{", "{{").replace("}", "}}") + "/sysaudit.)"
)
TEXT_HOW = (
    " What matched: {matched}. If that is only text, or the command only reads, no changeset is needed: "
    "write the text with the Write tool, give a message as a file (`git commit -F <file>`), read and search "
    "with the Read and Grep tools. Never use this for a real change."
)
JOURNAL_HOW = STOPPED + (
    "{what}. The journal is append-only and written only by sysaudit "
    "(`sysaudit apply/undo/revert/mark/new/amend/seal`); read it with `sysaudit log`, `recent` or "
    "`show`."
)
STEP_HOW = STOPPED + (
    "{what}. Changeset {step} has been applied, so its files are a record of what "
    "was run. If it is the newest applied changeset, first `sysaudit amend {num} \"<why>\"` "
    "(journaled), edit, then `sysaudit apply {num}` (re-runs up.sh and records the new contents). "
    "An older changeset is changed by a new changeset: `sysaudit new <name> --supersedes {num}` "
    "(its up.sh changes what {num} left, its down.sh puts it back). README.md stays editable."
)
OTHER_HOW = STOPPED + (
    "{what}. Changeset {step} is a draft of another Claude session ({owner}), which may "
    "still be writing it. Leave it to that session, or ask the user; only if the user agrees, take "
    "it over with `sysaudit adopt {num}` (journaled), then edit or apply it."
)
HISTORY_HOW = STOPPED + (
    "{what} in the sysaudit data folder. Its git history is the audit trail; "
    "don't rewrite it. Ask the user to do it themselves if it is really needed."
)

CONVERSATION_HOW = STOPPED + (
    "{what}. Saved conversations (the .jsonl files under projects/ in a Claude Code "
    "profile folder, and the folders that hold them) are not changed or deleted by an agent. Reading "
    "them, copying them elsewhere and writing notes in a project's memory/ folder are fine. Work on "
    "a copy; if the original really has to change, ask the user to do it themselves in a terminal."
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
# are protected; the rest (projects/…/memory, caches) stays writable, except saved conversations (below).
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
# Only where a command can start, so `grep adb install notes.txt` passes: at the start of the text or of any
# line, after ; & | ( ) { ! ` $( or a word such as do, then, if, sudo, timeout N; then options and NAME=value.
# tests/guard_table.py tries every rule at each of these places.
CMD_POS = (r"(?:(?:^|[;&|(!`\n])\s*|[){]\s+|\b(?:do|then|else|elif|if|while|until|sudo|exec|nohup|time|"
           r"timeout\s+(?:-\S+\s+)*\S+)\s+)"
           r"(?:-\S+\s+(?:(?<=-[ugnc]\s)\S+\s+)?)*(?:\w+=\S*\s+)*")
ADB = CMD_POS + r"(?:\S*/)?adb\s+(?:-[sHPLt]\s+\S+\s+|-\S+\s+)*"

# Where a program's name stands when it is run, not only named: CMD_POS, after a program that runs another
# (env, nice, doas ...), in a shell's or su's -c '...', or as the first word of a program started from code
# (run(["useradd", ...]), system("...")); with options, NAME=value and the program's folder in between.
# `command -v useradd` and `getent passwd` pass.
RUN = (r"(?:" + CMD_POS + r"|\b(?:doas|pkexec|run0|env|nice|ionice|setsid|xargs)\s+|\beval\s+[\"']?"
       r"|\b(?:ba|z|da)?sh\s+-\w*c\s+[\"']|\bsu\s[^;&|\n]*?-c\s+[\"']|[(\[]\s*[\"'])"
       r"(?:-\S+\s+(?:(?<=-[ugnc]\s)\S+\s+)?)*(?:\w+=\S*\s+)*(?:\S*/)?")
# A file command's name: not a part of another name (install-guide, x/install.sh), but also /bin/rm.
VERB = r"(?:(?<![\w./-])|(?<=bin/))"

CHANGES_FILES = r"(?:ln|cp|mv|rm|install|touch|mkdir|rmdir|chmod|chown|tee|truncate|rsync|unlink)"
# os.unlink("/etc/x"), shutil's and Node's too: Python and Node code that starts no programs is text apart from these.
CODE_CALL = r"(?:(?<![\w.])|\b(?:os|shutil|fs|fsp|promises)\.)" + CHANGES_FILES + r"\(" + r"[^;&|\n]*" + P

# Programs whose name counts wherever it stands, as anything may start them (chroot, systemd-run, `command`,
# a variable); names_only() lists the places where a name is only looked at (which, cat, bash -n ...).
BOOT = r"(?:update-grub|grub-install|update-initramfs|chsh|usermod|useradd|userdel|groupadd|passwd|visudo)"
STEP_SCRIPT = r"\b\d{2,}-[\w-]+/(?:up|down)\.sh\b"
NAMED_RULES = [
    (r"\bkwriteconfig[56]?\b(?!\s+--?h)", "KDE settings"),
    (r"(?<!/etc/)(?<!getent )\b" + BOOT + r"\b", "boot/user configuration"),
    (r"\bufw\s+(?:-\S+\s+)*(?!status\b|version\b|show\b|help\b)\w", "firewall change"),
    # ./install.sh --prefix ~/.local: a script with such a name that is given a system or config path.
    (r"(?:^|(?<=[\s\"'`(=;&|]))(?=[^\s;&|\"'()]*[/.])[^\s;&|\"'()]*\b" + CHANGES_FILES + r"\b[^;&|\n]*[\s=][\"']?" + P,
     "script that installs or changes files in a system/config location"),
    (STEP_SCRIPT, "running a changeset script directly (use sysaudit apply/undo so it is journaled)"),
]
# In Python and Node code that starts programs: such a name as an item of a list or an argument
# (["sudo", "useradd", "x"]), or where a string starts it (system("sudo useradd x")).
CODE_NAMED = re.compile(
    r"(?<!open)[(\[,]\s*[rbf]{0,2}[\"'](?:\S*/)?(?:kwriteconfig[56]?|" + BOOT + r"|[^\s\"']*" + STEP_SCRIPT + r")[\"']"
    r"|[\"'`](?:[^\"'`\n]*(?:[;&|]|\b(?:sudo|doas|pkexec|command|env|exec|then|do|chroot\s+\S+|systemd-run|xargs|bash|sh|source))"
    r"\s+(?:-\S+\s+)*)?(?:\w+=\S*\s+)*(?:\S*/)?(?:(?:kwriteconfig[56]?|ufw|" + BOOT + r")\s+[^\s\"'`][^\"'`\n]*"
    r"|(?:kwriteconfig[56]?|" + BOOT + r")[\"'`]\s*[,)])"
    r"|[\"'`](?:[^\"'`\n]*[;&|\s])?(?:bash|sh|source|\.|sudo|exec|command|env)\s+[^\s\"'`]*" + STEP_SCRIPT +
    r"|[\"'`](?=[^\s\"'`]*[/.])[^\s\"'`]*\b" + CHANGES_FILES + r"\b[^\"'`;&|\n]*[\s=]" + P)
BASH_RULES = [
    (r"\b(?:apt|apt-get|aptitude)\s+(?![^;&|\n#)\"']*(?<=\s)(?:-s|--simulate|--dry-run|--just-print|--no-act)\b)(?:-\S+\s+)*(?:install|reinstall|remove|purge|autoremove|upgrade|full-upgrade|dist-upgrade)\b", "apt package change"),
    (r"\bdpkg\s+(?:-\S*\s+)*(?:-i|--install|-r|--remove|-P|--purge|--configure)\b", "dpkg package change"),
    (RUN + r"(?:dnf5?|yum|microdnf|zypper)\s+(?:-\S+\s+)*(?:install|in|localinstall|reinstall|remove|rm|erase|autoremove|upgrade|update|up|dup|downgrade|swap|distro-sync|group\s+(?:install|remove|upgrade)|groupinstall|copr\s+(?:enable|disable|remove)|config-manager)\b", "dnf/zypper package change"),
    (RUN + r"rpm-ostree\s+(?:install|uninstall|upgrade|rebase|rollback|override|kargs)\b", "rpm-ostree package change"),
    (RUN + r"rpm\s+(?:-(?![a-zA-Z]*[qVK])[a-zA-Z]*[iUFe]|--(?:install|upgrade|freshen|erase|import)\b)", "rpm package change"),
    (RUN + r"(?:pacman|yay|paru)\s+(?:-{1,2}[a-z]\S*\s+)*(?:-(?:S(?![a-z]*[silgp])|R(?![a-z]*p)|U|D)[a-z]*|--(?:sync|remove|upgrade|database))(?![\w-])", "pacman package change"),
    (r"\bsnap\s+(?!refresh\s+--(?:time|list)\b)(?:install|remove|refresh|revert|connect|disconnect|set|unset|enable|disable)\b", "snap change"),
    (r"\bflatpak\s+(?:install|uninstall|update|override|remote-add|remote-delete)\b", "flatpak change"),
    (r"\b(?:pipx|uv\s+tool)\s+(?:install|uninstall|upgrade)\b", "user-wide tool install"),
    (r"\bnpm\s+(?:i|install|uninstall|rm|update)\b[^;&|]*\s(?:-g|--global)\b", "global npm install"),
    (r"\bsystemctl\s+(?:--user\s+|--system\s+|-\S+\s+)*(?:enable|disable|mask|unmask|daemon-reload|edit|link|preset|set-property|revert|set-default)\b", "systemd unit configuration"),
    (r"\bgsettings\s+(?:set|reset)\b", "GNOME settings"),
    (r"\bdconf\s+(?:write|reset|load)\b", "dconf settings"),
    (r"evaluateScript[\s\S]*(?:writeConfig|addWidget|new\s+Panel|\.remove\s*\()", "Plasma desktop/panel change"),
    (r"\bupdate-alternatives\s+--(?:set|install|remove|config|auto)\b", "alternatives change"),
    (r"\bnmcli\s+(?:connection|con|c)\s+(?:modify|mod|add|delete|del)\b", "network configuration"),
    (r"\b(?:timedatectl|hostnamectl|localectl)\s+set-", "system locale/time/host setting"),
    (r"\bcrontab\s+(?!-l\b)", "crontab change"),
    (VERB + CHANGES_FILES + r"(?=\s|[\"'],|\)[\"']?\s|(?<=[\"']\w\w)[\"']\s)[^;&|\n]*" + P, "file change in a system/config location"),
    (CODE_CALL, "file change in a system/config location, from code"),
    (VERB + r"git\s+(?:-\S+\s+)*clone\s[^;&|\n]*\s[\"']?" + P + r"[^\s;&|]*\s*(?=[;&|)\n]|\d?>|$)", "git clone into a system/config location"),
    (VERB + r"(?:curl|wget)\s[^;&|\n]*\s?(?<=\s)(?:-[a-zA-Z]*[oOP]|--output(?:-dir|-document)?|--directory-prefix)[\s=]*[\"']?" + P, "download into a system/config location"),
    (VERB + r"tar\s+(?:--extract|-?[a-zA-Z]*x[a-zA-Z]*)\b[^;&|\n]*\s(?:-C|--directory)[\s=]*[\"']?" + P, "unpacking into a system/config location"),
    (VERB + r"unzip\s[^;&|\n]*\s-d\s*[\"']?" + P, "unpacking into a system/config location"),
    (r"\bsed\s+(?:-\S*\s+)*(?:-[a-zA-Z]*i|--in-place)\S*(?=\s)[^;&|\n]*" + P, "in-place edit in a system/config location"),
    (r">>?\s*[\"']?" + P, "redirect into a system/config location"),
    # Only writes count (redirect or tee into /sys); reading /sys, e.g. the battery level, passes.
    (r">>?\s*/sys/|\btee\s+(?:-\S+\s+)*/sys/", "kernel/firmware setting via /sys"),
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


# Two or more blank lines. The rules look for a command after every new line and take the space there: over a long run of
# blank lines that work grows with the square of their number, past the time the hook has. The rules get one blank line
# (one stays: a line that ends in \ and a here-document see the same as before).
BLANK_LINES = re.compile(r"\n(?:[^\S\n]*\n){2,}")


def excerpt(text):
    """The matched part of a command on one line, its middle left out when it is long."""
    text = " ".join(text.split())
    return f"`{text}`" if len(text) <= 90 else f"`{text[:40]} ... {text[-45:]}`"


def deny(what, how=HOW, **kw):
    print(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": how.format(what=what, **kw),
        }
    }))
    sys.exit(0)


JOINED = re.compile(r"(?:^|[;&|\n(]|\$\()\s*(?:\w+=\S*\s+)*(?:\S*/)?(?:sysaudit|gib|gibraltar)\s+(?:new|apply|undo|revert|amend)\b")
JOINED_HOW = (
    " This command also calls sysaudit: run each sysaudit command on its own, and write the changeset's files "
    "in between with the Write tool."
)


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
    """{step name: folder} for every step: YYYY/YYYY-MM-DD/NNNN-name/, dev steps in
    dev/YYYY/YYYY-MM-DD/NNNN-name/, and the older layouts YYYY/MM/NNNN-name/ and NNNN-name/ at the
    top level."""
    out = {}
    try:
        top = os.listdir(sysdir)
    except Exception:
        return out
    for base in (sysdir, os.path.join(sysdir, "dev")):
        try:
            years = sorted(os.listdir(base))
        except Exception:
            continue
        for y in years:
            if YEAR_DIR.match(y) and os.path.isdir(os.path.join(base, y)):
                for g in sorted(os.listdir(os.path.join(base, y)), key=lambda g: not DAY_DIR.match(g)):
                    if GROUP_DIR.match(g) and os.path.isdir(os.path.join(base, y, g)):
                        for d in os.listdir(os.path.join(base, y, g)):
                            if not os.path.isdir(os.path.join(base, y, g, d)):
                                continue
                            if STEP_DIR.match(d):
                                out.setdefault(d, os.path.join(base, y, g, d))
                            elif DAY_DIR.match(g) and DAILY_DIR.match(d):
                                out.setdefault(f"{g}/{d}", os.path.join(base, y, g, d))
    for d in top:
        if STEP_DIR.match(d) and not DAY_DIR.match(d) and os.path.isdir(os.path.join(sysdir, d)):
            out.setdefault(d, os.path.join(sysdir, d))
    return out


def split_step(rel):
    """'YYYY/<day or month>/NNNN-name/rest' or 'NNNN-name/rest' -> ('NNNN-name', [rest...]); a
    YYYY or YYYY/<day or month> folder -> (None, 'group'); anything else -> (None, None)."""
    parts = rel.split("/")
    if parts[0] == "dev":  # dev steps: dev/YYYY/YYYY-MM-DD/NN-name/; dev/ itself holds steps
        return split_step("/".join(parts[1:])) if len(parts) > 1 else (None, "group")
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
    """Same rule as `sysaudit` lock_state: 'draft', 'open' or 'locked'. A `refile` row (moving
    the step between the system and dev sets) is bookkeeping and does not count."""
    rows = [c for c in step_rows(sysdir, step) if c[3] != "refile"]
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
        if prog in ("sysaudit", "gib", "gibraltar") and len(words) > 2 and words[1] in ("apply", "up", "refile"):
            st = resolve_step(sysdir, words[2])
            if st and step_lock(sysdir, st) != "locked" and foreign(owner(sysdir, st)):
                deny_data("other", st, f"{'applying' if words[1] != 'refile' else 'moving'} {st}", sysdir)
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


# --- saved conversations -----------------------------------------------------------------------
# <profile>/projects/<project>/<session>.jsonl, and <session>/subagents/*.jsonl next to it. The
# command is split into words and followed roughly the way a shell would: cd, NAME=value, for loops,
# `find | xargs`. UNKNOWN stands for a part that only the shell knows ($(...), an unset variable).

UNKNOWN = "\0"
PUNCT = ";|&()<>\n"
SHELLS = {"bash", "sh", "zsh", "dash"}
KEYWORDS = {"do", "then", "else", "elif", "if", "while", "until", "!", "{", "time", "sudo", "env",
            "command", "nice", "nohup", "exec", "builtin"}
REMOVERS = {"rm", "shred", "unlink", "trash", "trash-put"}
CHANGERS = {"tee", "truncate", "touch", "chmod", "chown", "sponge", "rename"}
PACKERS = {"gzip", "gunzip", "bzip2", "bunzip2", "xz", "unxz", "lzma"}  # replace the file they pack
DEST_WRITERS = {"cp", "mv", "rsync", "install", "ln"}
FIND_EXEC = re.compile(r"(?:^|[\s/;'\"])(?:rm|mv|shred|unlink|truncate|touch|tee|chmod|chown|gzip|xz|bzip2|"
                       r"trash|trash-put|(?:sed|perl)\s+-\w*i)(?:\s|$)")
HEREDOC = re.compile(r"^(.*?)<<-?\s*(['\"]?)([\w.-]+)\2([^\n]*)\n(.*?)^\s*\3[ \t]*$", re.M | re.S)
VAR = re.compile(r"\$(?:\{(\w+)\}|(\w+)|\{[^}]*\}|[@*#?$!-])")


def conversation_stores():
    """The projects/ folder of every Claude Code profile: ~/.claude, ~/.claude-*, $CLAUDE_CONFIG_DIR."""
    profiles = {os.path.join(HOME, ".claude")}
    try:
        profiles.update(os.path.join(HOME, n) for n in os.listdir(HOME) if n.startswith(".claude-"))
    except OSError:
        pass
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        profiles.add(os.path.abspath(os.environ["CLAUDE_CONFIG_DIR"]))
    stores = {os.path.join(p, "projects") for p in profiles}
    return stores | {os.path.realpath(s) for s in stores}


def has_glob(s):
    return any(c in s for c in "*?[{" + UNKNOWN)


def may_be_jsonl(name):
    """Could this file name, possibly with wildcards, be a .jsonl file?"""
    if not has_glob(name):
        return name.endswith(".jsonl")
    tail = re.split(r"[*?\]}" + UNKNOWN + "]", name)[-1]
    return tail.endswith(".jsonl") or ".jsonl".endswith(tail)


def conversation(path, stores):
    """What an absolute path is: 'file' (a conversation), 'folder' (one in projects/ that can hold
    conversations, or projects/ itself), 'above' (a folder above projects/), else None."""
    paths = {os.path.normpath(path)}
    if not has_glob(path):
        paths.add(os.path.realpath(path))
    found = set()
    for p in paths:
        parts = p.rstrip("/").split("/")
        for store in stores:
            base = store.split("/")
            if not all(a == b or (has_glob(b) and (a[0:1] != "." or b[0:1] == ".")
                                  and fnmatch.fnmatchcase(a, b.replace(UNKNOWN, "*")))
                       for a, b in zip(base, parts)):
                continue
            rel = parts[len(base):]
            if len(parts) < len(base):
                if UNKNOWN not in p:
                    found.add("above")
            elif not rel:
                found.add("folder")
            elif rel[1:2] == ["memory"]:
                pass
            elif len(rel) > 1 and may_be_jsonl(rel[-1]):
                found.add("file")
            elif len(rel) == 1 or ("." not in rel[-1] and "tool-results" not in rel[2:3]):
                found.add("folder")
    return next((k for k in ("file", "folder", "above") if k in found), None)


def shell_words(cmd):
    """The command as words; operators (; && | > newline ...) come as ("op", text)."""
    lex = shlex.shlex(cmd, posix=True, punctuation_chars=PUNCT)
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    return [("op", t) if t and not t.strip(PUNCT) else ("word", t) for t in lex]


def check_conversations(cmd, cwd, stores=None, names=None, depth=0):
    if depth > 3:
        return
    stores = stores or conversation_stores()
    names = dict(names or {})  # shell variable -> its possible values

    def nested(text):
        check_conversations(text, cwd, stores, names, depth + 1)

    def expand(word):
        out = [re.sub(r"`[^`]*`|\$\(.*\)|\$$", UNKNOWN, word, flags=re.S)]
        for _ in range(8):
            m = next((m for m in (VAR.search(w) for w in out) if m), None)
            if not m:
                break
            name = m.group(1) or m.group(2) or ""
            values = names.get(name) or ([os.environ[name]] if os.environ.get(name) else [UNKNOWN])
            out = [w.replace(m.group(0), v.replace("$", UNKNOWN)) for w in out for v in values][:200]
        return out

    def paths(word):
        out = []
        for w in expand(word):
            w = re.sub(r"^~(?=/|$)", lambda _: HOME, w)
            if w and w[0] != UNKNOWN and (w[0] == "/" or cwd):
                out.append(os.path.join(cwd or "/", w))
        return out

    def kinds(word):
        return {conversation(p, stores) for p in paths(word)} - {None}

    def taken(path):
        """Is something there already (or can't we tell)? Copying a conversation to a new place is fine."""
        return has_glob(path) or os.path.lexists(path)

    def stop(prog, word):
        deny(f"`{prog}` would change or delete saved conversations ({word.replace(UNKNOWN, '?')})",
             CONVERSATION_HOW)

    def simple(words, piped):
        """One simple command; `piped` are the paths named earlier in its pipeline."""
        nonlocal cwd
        while words:
            m = re.match(r"^(\w+)=(.*)$", words[0], re.S)
            if m:
                names[m.group(1)] = expand(m.group(2))
            elif words[0] == "timeout":
                words = words[1:]
                while words and words[0].startswith("-"):
                    words = words[1:]
            elif words[0] not in KEYWORDS and not (words[0] in ("export", "local", "declare")):
                break
            words = words[1:]
            while words and words[0].startswith("-"):  # options of sudo, env, nice ...
                words = words[1:]
        if not words:
            return
        prog, args = os.path.basename(words[0]), words[1:]
        if prog == "for" and args[1:2] == ["in"]:
            names[args[0]] = [v for w in args[2:] for v in expand(w)]
            return
        if prog == "read" and piped:
            for w in args:
                if not w.startswith("-"):
                    names[w] = piped
            return
        if prog == "xargs":
            i = next((i for i, w in enumerate(args) if os.path.basename(w) in
                      REMOVERS | CHANGERS | PACKERS | SHELLS | {"mv", "sed", "perl"}), None)
            if i is not None and piped:
                if os.path.basename(args[i]) in SHELLS:
                    if not FIND_EXEC.search(" ".join(args[i + 1:])):
                        return
                    args, i = ["rm"], 0
                rest = [w for w in args[i:] if w != "{}"]
                simple(rest[:1] + [w for w in rest[1:] if w.startswith("-")] + piped
                       + [w for w in rest[1:] if not w.startswith("-")], [])
            return
        if prog in ("cd", "pushd"):
            to = [w for w in args if not w.startswith("-")]
            got = paths(to[0]) if to else []
            cwd = got[0] if got else None
            return
        if prog == "eval" or (prog in SHELLS and any(re.match(r"^-\w*c$", w) for w in args)):
            for w in args:
                if not w.startswith("-"):
                    nested(w)
            return
        if prog == "claude" and "purge" in args[:2] and "--dry-run" not in args:
            stop("claude purge", " ".join(args))
        if prog == "gio" and args[:1] == ["trash"]:
            prog, args = "trash", args[1:]
        opts = [w for w in args if w.startswith("-") and w != "-"]
        plain = [w for w in args if not w.startswith("-")]
        short = "".join(w[1:] for w in opts if not w.startswith("--"))
        if prog == "find":
            start = []
            for w in args:
                if w[:1] in ("-", "!"):
                    break
                start.append(w)
            execs = [" ".join(args[i + 1:]) for i, w in enumerate(args) if w in ("-exec", "-execdir", "-ok", "-okdir")]
            if not ("-delete" in args or any(FIND_EXEC.search(e) for e in execs)) or "-empty" in args:
                return
            for opt, val in zip(args, args[1:]):
                if opt in ("-name", "-iname") and not may_be_jsonl(val) and "." in val:
                    return
                if opt in ("-path", "-wholename") and "/memory" in val:
                    return
            for w in start or ["."]:
                if kinds(w):
                    stop("find", w)
        elif prog in REMOVERS:
            for w in plain:
                if kinds(w) and not all(os.path.islink(p) for p in paths(w)):  # a link is not a conversation
                    stop(prog, w)
        elif prog in DEST_WRITERS:
            dest = [w.split("=", 1)[1] for w in opts if w.startswith("--target-directory=")]
            if prog != "rsync" and "-t" in args[:-1]:
                dest = [args[args.index("-t") + 1]]
            sources = [w for w in plain if w not in dest] if dest else plain[:-1]
            dest = dest or plain[-1:]
            if prog == "mv" or "--remove-source-files" in opts:
                for w in sources:
                    if kinds(w):
                        stop(prog, w)
            for w in dest if sources else []:
                k = kinds(w)
                if any(o.startswith("--del") for o in opts) and k:
                    stop(prog, w)
                if "n" in short and prog in ("cp", "mv") or {"--no-clobber", "--update=none",
                                                             "--ignore-existing", "--dry-run"} & set(opts):
                    continue  # never replaces an existing file
                if "file" in k and any(taken(p) for p in paths(w)):
                    stop(prog, w)
                whole = prog != "ln" and (re.search("[raR]", short) or {"--recursive", "--archive"} & set(opts))
                into = [p for p in paths(w) if conversation(p, stores) == "folder"]
                if any(taken(p) if whole else may_be_jsonl(name) and taken(os.path.join(p, name))
                       for p in into for s in sources for name in map(os.path.basename, expand(s))):
                    stop(prog, w)
        else:
            targets = []
            if prog in CHANGERS:
                targets = plain
            elif prog in PACKERS and not (re.search("[kclt]", short) or
                                          {"--keep", "--stdout", "--list", "--test"} & set(opts)):
                targets = plain
            elif prog in ("sed", "perl") and any(re.match(r"^-[a-zA-Z]*i|^--in-place", w) for w in opts):
                targets = plain
            elif prog == "dd":
                targets = [w[3:] for w in args if w.startswith("of=")]
            elif prog == "sort" and "-o" in args[:-1]:
                targets = [args[args.index("-o") + 1]]
            for w in targets:
                if "file" in kinds(w):
                    stop(prog, w)

    # Here-documents: text, unless a shell reads them or may run them.
    run, inside = run_heredocs(cmd, cwd)

    def heredoc(m):
        if m.start(5) in run or re.search(r"(?:^|[\s;&|/(])(?:bash|sh|zsh|dash)(?:\s+-\w*)*\s*$", m.group(1).rsplit("\n", 1)[-1]):
            return f"{m.group(1)}{m.group(4)}\n{m.group(5)}\n"
        return f"{m.group(1)}{m.group(4)}\n"

    cmd = "\n".join([HEREDOC.sub(heredoc, cmd)] + inside).replace("\\\n", " ")
    cmd = re.sub(r"^[ \t]*#.*$", "", cmd, flags=re.M)
    # F=$(ls -t some/path | head -1): the variable may hold any path named in there.
    for m in re.finditer(r"\b(\w+)=\"?\$\(([^()]*)\)", cmd):
        named = [w.strip("'\"") for w in m.group(2).split() if "/" in w and not w.startswith(("/dev/", "2>"))]
        values = [v for w in named for v in paths(w)]
        if values and re.match(r"\s*(?:ls|find|echo|realpath|readlink|grep)\b", m.group(2)):
            names[m.group(1)] = values
            cmd = cmd.replace(m.group(0), "true ", 1)
    try:
        tokens = shell_words(cmd)
    except ValueError:  # unbalanced quotes: line by line, as far as it goes
        tokens = []
        for line in cmd.split("\n"):
            try:
                tokens += shell_words(line)
            except ValueError:
                tokens += [("word", w) for w in line.split()]
            tokens.append(("op", "\n"))
    words, piped, redirect, outer = [], [], None, []
    for what, text in tokens + [("op", "\n")]:
        if what == "word":
            if redirect:
                if ">" in redirect and "file" in kinds(text):
                    stop(">", text)
                redirect = None
            else:
                words.append(text)
            continue
        if ("<" in text or ">" in text) and "(" not in text:
            if words and words[-1].isdigit():
                words.pop()  # the 2 of 2>file
            redirect = text
            continue
        redirect = None
        if words:
            simple(list(words), piped)
        for c in text:  # a cd inside ( ) ends with it
            if c == "(":
                outer.append(cwd)
            elif c == ")" and outer:
                cwd = outer.pop()
        if text.strip("()\n") in ("|", "|&"):
            piped = piped + [p for w in words[1:] if not w.startswith("-") for p in paths(w)
                             if conversation(p, stores)]
        else:
            piped = []
        words = []


# --- text in a command ---------------------------------------------------------------------------
# A here-document written to a file and the message of a commit are text: words in them do not run.
# shell_text() takes them out before the rules look at the command. It only does so when it is sure;
# anything it cannot follow stays in and is judged as a command.

TEXT_READERS = {"cat", "tee", "git", "gh", "claude"}  # their standard input or argument is text
CODE_READERS = re.compile(r"^(?:python[\d.]*|node)$")  # text too, unless the code starts programs
TEXT_TOOLS = TEXT_READERS | {"echo", "printf", "grep", "rg", "head", "tail", "wc", "sort", "uniq", "sed",
                             "awk", "tr", "cut", "jq", "nl", "fold", "column", "diff", "less", "md5sum",
                             "sha256sum"}
# Given a file's name, these do not run it. Any other program might.
DONT_RUN = TEXT_TOOLS | {"ls", "stat", "file", "test", "[", "[[", "cd", "for", "rm", "mkdir", "chmod", "chown", "touch",
                         "cp", "mv", "ln", "rsync", "install", "realpath", "basename", "dirname", "readlink",
                         "shellcheck", "sysaudit", "gib", "gibraltar"}
STARTS_PROGRAMS = re.compile(r"subprocess|popen|child_process|pexpect|\bpty\b|\bsystem\s*\(|\bos\s*\.\s*system\b|"
                             r"import[^\n]*\bsystem\b|\bexec[lv]\w*|spawn", re.I)
SETTERS = {"export", "local", "declare", "readonly", "typeset"}
OPENERS = {"{", "if", "for", "while", "until", "select", "case"}
CLOSERS = {"}", "fi", "done", "esac"}
REDIRECT = re.compile(r"&>>?|<<<|<<-?|<>|<&|>>|>\||>&|<|>")


class Unsure(Exception):
    """The command has something the scanner does not follow."""


class Word:
    def __init__(self, start):
        self.start, self.end, self.value, self.quoted, self.subs = start, start, "", False, []


class Command:
    """`outer` is how many ( ) and { }, if, loops are around it, `nest` the same for its words (`{ echo x`: one
    more); `before` and `after` are the operators next to it."""

    def __init__(self, parent, piped, start=0, outer=0, before=""):
        self.parent, self.piped, self.words, self.outputs, self.heredocs = parent, piped, [], [], []
        self.start, self.outer, self.nest, self.before, self.after = start, outer, outer, before, ""
        self.inputs, self.output_spans, self.known, self.may_run = [], [], None, None

    def program(self):
        """The program's name without sudo, timeout, NAME=value and the like, and its arguments."""
        if self.known is None or self.known[0] != len(self.words):
            self.known = (len(self.words), *self.find_program())
        return self.known[1:]

    def find_program(self):
        for i, w in enumerate(self.words):
            v = w.value
            if not (v in KEYWORDS or v == "timeout" or re.match(r"^\w+=", v)
                    or i and (v.startswith("-") or re.match(r"^\d+[smhd]?$", v))):
                return os.path.basename(v), self.words[i + 1:]
        return "", []


class Heredoc:
    def __init__(self, command, word, dash):
        self.command, self.end_word, self.quoted, self.dash = command, word.value, word.quoted, dash
        self.start = self.end = 0


class Scan:
    """Splits a shell command into its simple commands (also the ones inside $(...)), their words and
    here-documents, with the place of each in the text."""

    def __init__(self, text):
        self.s, self.commands, self.comments, self.functions, self.names = text, [], [], set(), None
        self.running = None
        self.list(0, None, "")
        self.commands.sort(key=lambda c: c.start)

    def list(self, i, parent, closer):
        """Commands from i up to `closer` (")" or "`"; "" is the end of the text); returns its place."""
        s, n, depth, pending, target = self.s, len(self.s), 0, [], None
        level = 0  # open { }, if and loops
        cur = Command(parent, False, i)

        def finish(op=""):
            nonlocal cur, level
            if target:
                raise Unsure
            if cur.words or cur.outputs or cur.heredocs or cur.inputs:
                for w in cur.words:
                    if w.quoted or w.value not in OPENERS | CLOSERS | KEYWORDS:
                        break
                    if w.value in CLOSERS:
                        level -= 1
                        cur.outer = cur.nest = depth + level
                    elif w.value in OPENERS:
                        level += 1
                if len(cur.words) > 1 and cur.words[0].value == "function":
                    self.functions.add(cur.words[1].value)
                    level += any(w.value == "{" for w in cur.words[2:3])
                cur.nest, cur.after = depth + level, op
                self.commands.append(cur)
            elif cur.piped and op == "(" or cur.before in ("|", "&&", "||") and op == "\n":
                return  # ... | ( ... ), and a line that ends with |
            cur = Command(parent, op == "|", i, depth + level, op)

        while True:
            if i >= n:
                if closer or depth or pending:
                    raise Unsure
                finish()
                return i
            c = s[i]
            op = REDIRECT.match(s, i)
            if c == closer and not depth:
                if pending:
                    raise Unsure
                finish()
                return i
            if c in " \t\r":
                i += 1
            elif s.startswith("\\\n", i):
                i += 2
            elif c == "#":
                start = i
                while i < n and s[i] != "\n":
                    i += 1
                self.comments.append((start, i))
            elif c == "\n":
                finish(c)
                i += 1
                for h in pending:
                    i = self.body(h, i)
                pending = []
            elif s.startswith(">(", i):
                raise Unsure
            elif op and not s.startswith("<(", i):
                if target:
                    raise Unsure
                if cur.words and cur.words[-1].end == i and cur.words[-1].value.isdigit():
                    cur.words.pop()  # the 2 of 2>file
                target = op.group(0)
                i = op.end()
            elif c in ";&|":
                op = s[i:i + 2] if s[i:i + 2] in ("||", "&&", ";;", "|&") else c
                finish("|" if op == "|&" else op)
                i += len(op)
            elif c in "()":
                if c == "(" and len(cur.words) == 1 and cur.words[0].end == i:
                    self.functions.add(cur.words[0].value)
                finish(c)
                depth += 1 if c == "(" else -1
                if not cur.words:
                    cur.nest = depth + level
                    if c == ")":
                        cur.outer = cur.nest
                if depth < 0:
                    raise Unsure
                i += 1
            else:
                word = Word(i)
                i = self.word(i, word, cur)
                if pending and "\n" in s[word.start:i]:
                    raise Unsure
                if target in ("<<", "<<-"):
                    h = Heredoc(cur, word, target == "<<-")
                    if word.subs or "$" in word.value:
                        raise Unsure
                    cur.heredocs.append(h)
                    pending.append(h)
                elif target and ">" in target:
                    if not (target == ">&" and re.match(r"^(?:\d+|-)$", word.value)):
                        cur.outputs.append(word.value)
                        cur.output_spans.append((word.start, word.end))
                elif target:
                    cur.inputs.append(word.value)
                else:
                    cur.words.append(word)
                target = None

    def word(self, i, w, cur):
        s, n = self.s, len(self.s)
        while i < n and s[i] not in " \t\r\n;&|()<>" or s.startswith("<(", i):
            c = s[i]
            if c == "\\":
                if s[i + 1:i + 2] != "\n":
                    w.value += s[i + 1:i + 2]
                    w.quoted = True
                i += 2
            elif c == "'" or s.startswith("$'", i):
                w.quoted, i = True, i + (1 if c == "'" else 2)
                start = i
                while i < n and s[i] != "'":
                    i += 2 if c == "$" and s[i] == "\\" else 1
                if i >= n:
                    raise Unsure
                w.value += s[start:i]
                i += 1
            elif c == '"':
                w.quoted, i = True, i + 1
                while i < n and s[i] != '"':
                    if s[i] == "\\":
                        w.value += s[i + 1:i + 2] if s[i + 1:i + 2] in ('"', "\\", "$", "`") else s[i:i + 2]
                        i += 2
                    else:
                        i = self.expansion(i, w, cur)
                if i >= n:
                    raise Unsure
                i += 1
            else:
                i = self.expansion(i, w, cur)
        if i > n:
            raise Unsure
        w.end = i
        return i

    def expansion(self, i, w, cur):
        """One character, or a whole $(...), `...`, <(...), $((...)) or ${...}."""
        s = self.s
        if s.startswith("$((", i):
            end = s.find("))", i)
            if end < 0 or "$(" in s[i + 3:end] or "`" in s[i + 3:end]:
                raise Unsure
            w.value += UNKNOWN
            return end + 2
        if s.startswith(("$(", "<("), i) or s[i] == "`":
            tick = s[i] == "`"
            end = self.list(i + (1 if tick else 2), cur, "`" if tick else ")") + 1
            w.subs.append((i, end))
            w.value += UNKNOWN
            return end
        if s.startswith("${", i):
            m = re.compile(r"\$\{[^{}'\"`\\()]*\}").match(s, i)
            if not m:
                raise Unsure
            w.value += m.group(0)
            return m.end()
        w.value += s[i]
        return i + 1

    def body(self, h, i):
        h.start = i
        while i < len(self.s):
            end = self.s.find("\n", i)
            end = len(self.s) if end < 0 else end
            line = self.s[i:end]
            if (line.lstrip("\t") if h.dash else line) == h.end_word:
                h.end = i
                return min(end + 1, len(self.s))
            i = end + 1
        raise Unsure

    def substitutions(self, h):
        """The $(...) and `...` in the body: the shell runs them unless the end word is quoted."""
        w, i = Word(h.start), h.start
        known = len(self.commands)
        while not h.quoted and i < h.end:
            i = i + 2 if self.s[i] == "\\" else self.expansion(i, w, Command(None, False))
        del self.commands[known:]
        return w.subs


def settings(scan):
    """{variable: [(value, the text it was set with)]}, for every variable the command sets."""
    if scan.names is None:
        scan.names = {}
        for c in scan.commands:
            values = [w.value for w in c.words]
            prog, args = c.program()
            for w in c.words:
                m = re.match(r"^(\w+)\+?=(.*)$", w.value, re.S)
                if m:
                    scan.names.setdefault(m.group(1), []).append((m.group(2), scan.s[w.start:w.end]))
                elif not (w.value in KEYWORDS or w.value in SETTERS or w.value.startswith("-")):
                    break
            if "for" in values[:2] and "in" in values[2:4]:
                name = values[values.index("for") + 1]
                for w in c.words[values.index("in") + 1:]:
                    scan.names.setdefault(name, []).append((w.value, scan.s[w.start:w.end]))
            elif prog in ("read", "mapfile", "readarray") or prog == "printf" and "-v" in values:
                for w in args:
                    scan.names.setdefault(w.value, []).append((UNKNOWN, ""))
    return scan.names


def expanded(scan, word):
    """The possible values of a word; UNKNOWN stands for what only the shell knows."""
    out = [word]
    for _ in range(8):
        m = next((m for m in (VAR.search(w) for w in out) if m), None)
        if not m:
            break
        name = m.group(1) or m.group(2) or ""
        values = [v for v, _ in settings(scan).get(name, [])] or [HOME if name == "HOME" else os.environ.get(name) or UNKNOWN]
        out = [w.replace(m.group(0), v if not VAR.search(v) or name not in v else UNKNOWN) for w in out for v in values][:100]
    return [re.sub(r"^~(?=/|$)", lambda _: HOME, w) for w in out]


def child(values):
    """The program that xargs, or find after -exec, starts, and its arguments."""
    i = 0
    while i < len(values):
        if values[i] in ("-I", "-n", "-P", "-L", "-d", "-a", "-E", "-s"):
            i += 2
        elif values[i].startswith("-") or values[i] in KEYWORDS or re.match(r"^\w+=", values[i]):
            i += 1
        else:
            return os.path.basename(values[i]), values[i + 1:]
    return "", []


def children(prog, values):
    if prog == "find":
        return [child(values[i + 1:]) for i, v in enumerate(values) if v in ("-exec", "-execdir", "-ok", "-okdir")]
    return [child(values)] if prog in ("xargs", "parallel") else []


RUNS_VALUE = re.compile(r"(?:^|[;&|(\n]\s*|\b(?:do|then|else|eval|exec|sudo)\s+)[\"']?(?:\$[\w{@*]|\{\}|" + UNKNOWN + ")|"
                        r"(?:^|[\s;&|(])(?:bash|sh|zsh|dash|source|eval|\.)\s")
# Programs that run files without naming them, and the names of those files.
RUNNERS = {
    "make": r"(?:GNU)?[mM]akefile|.*\.mk", "ninja": r"build\.ninja", "just": r"\.?justfile", "task": r"Taskfile\.ya?ml",
    "npm": r"package\.json", "rake": r"Rakefile", "tox": r"tox\.ini", "nox": r"noxfile\.py", "cargo": r"build\.rs",
    "cmake": r"CMakeLists\.txt|.*\.cmake", "meson": r"meson\.build", "gradle": r"build\.gradle(?:\.kts)?",
    "pre-commit": r"\.pre-commit-config\.yaml", "composer": r"composer\.json", "direnv": r"\.envrc",
}
RUNNERS.update({"gmake": RUNNERS["make"], "yarn": RUNNERS["npm"], "pnpm": RUNNERS["npm"], "bun": RUNNERS["npm"]})
HOOKS = re.compile(r"(?:^|/)(?:\.git/hooks|\.husky|\.githooks|hooks)/[^/]+$")


def runs_file(command, path, body=""):
    """Could this command run the file at `path` (a script written earlier in the same command)?"""
    name = os.path.basename(path)
    prog, args = command.program()
    values = [w.value for w in args]
    if not prog:
        return False
    if prog == name or "$" in prog or UNKNOWN in prog or prog == "eval":
        return True
    if any(name in v for v in command.inputs) and not (prog in DONT_RUN or CODE_READERS.match(prog)):
        return True  # bash < x.sh
    for sub, rest in children(prog, values):
        wanted = [v for o, v in zip(values, values[1:]) if o in ("-name", "-iname")]
        if wanted and not any(fnmatch.fnmatchcase(name, v) or "$" in v or UNKNOWN in v for v in wanted):
            continue
        if sub in SHELLS and any(re.match(r"^-\w*c$", v) for v in rest):
            if any(RUNS_VALUE.search(v) for v in rest if not v.startswith("-")):
                return True
        elif sub in SHELLS and "-n" not in rest or sub == "{}" or "$" in sub or UNKNOWN in sub:
            return True
    if prog == "run-parts":
        folder = os.path.basename(os.path.dirname(path)) or "."
        return any(folder in v or "$" in v or UNKNOWN in v or folder == "." for v in values if not v.startswith("-"))
    if prog in RUNNERS and (re.fullmatch(RUNNERS[prog], name) or re.search(r"\.(?:ba|z)?sh$", name) or body.startswith("#!")):
        return True
    if prog == "git" and HOOKS.search(path) and {"commit", "merge", "push", "pull", "rebase", "checkout", "switch", "am",
                                                 "cherry-pick", "revert", "hook", "gc"} & set(values):
        return True
    if not ({prog, *map(os.path.basename, values)} & (SHELLS | {"source", "."})):
        return not (prog in DONT_RUN or CODE_READERS.match(prog)) and any(name in v for v in values)
    if prog in SHELLS and "-n" in values:  # only checks the syntax
        return False
    if any(name in v for v in values):
        return True
    first = next((v for v in values if not v.startswith("-")), "")
    if any(re.match(r"^-\w*c$", v) for v in values):  # bash -c '...': its text is judged by the rules anyway
        return first[:1] in ("$", UNKNOWN) or bool(re.search(r"(?:^|[\s;&|(])(?:bash|sh|zsh|dash|source|eval|\.)\s", first))
    return has_glob(os.path.basename(first)) or "$" in os.path.basename(first)


def takes_text(command, code=True):
    """Given text on its standard input, does this command only read it? (bash, ssh and unknown programs may run it;
    code=False: Python and Node scripts too.)"""
    prog, args = command.program()
    values = [w.value for w in args]
    if prog in ("xargs", "parallel"):
        sub, _ = child(values)
        return not sub or sub in DONT_RUN
    if CODE_READERS.match(prog):  # python3 x.py, python3 -c '...'; not python3 alone
        return code and (bool(command.heredocs) or any(not v.startswith("-") for v in values))
    return not prog or prog in DONT_RUN or prog in ("read", "mapfile", "readarray", "for")


def runs_value(scan):
    """Does a command run what is in a variable that got its value from another command (eval "$x", bash -c "$x")?"""
    for c in scan.commands:
        prog, args = c.program()
        values = [w.value for w in args]
        if prog == "eval":
            return True
        for m in VAR.finditer(prog):
            if any(UNKNOWN in v for v, _ in settings(scan).get(m.group(1) or m.group(2) or "", [])):
                return True
        if prog in SHELLS | {"source", ".", "su", "ssh"} and (any("$" in v or UNKNOWN in v for v in c.inputs) or any(
                re.match(r"^-\w*c$", o) and RUNS_VALUE.search(v) for o, v in zip(values, values[1:]))):
            return True
    return False


def flow(scan, c):
    """Where the output of a command goes: the commands that read it, and the files it is written to. The output of
    the ( ), { } or loop around it, and of a function it is in, counts too."""
    readers, files, level, live, inside = [], list(c.outputs), c.nest, True, None
    for o in scan.commands:
        if o.start <= c.start or o.parent is not c.parent:
            continue
        if inside is not None:
            if o.nest > inside or o.outer > inside:
                readers.append(o)
                continue
            inside, live = None, True
            if not o.piped:
                files += o.outputs
                continue
        if o.outer > level:
            continue
        closed = o.outer < level
        if closed:
            level, live = o.outer, True
        if o.piped and live:
            readers.append(o)
            inside = o.outer if o.nest > o.outer else None
        elif closed and (not o.words or o.words[0].value in CLOSERS):
            files += o.outputs
        else:
            live = False
    if c.nest and scan.functions:
        readers += [o for o in scan.commands if o.piped and o.start > c.start and o not in readers]
        files += [f for o in scan.commands if o.program()[0] in scan.functions for f in o.outputs]
    files += [f for o in scan.commands if o.words and o.words[0].value == "exec" and not o.program()[0] for f in o.outputs]
    for o in readers:
        files += o.outputs
    for o in [c] + readers:
        if o.program()[0] == "tee":
            files += [w.value for w in o.program()[1] if not w.value.startswith("-")]
    return readers, [f for f in files if not f.startswith("/dev/")]


def may_run(scan, c, seen=None):
    """Could a shell run what this command prints: piped into one, written to a file that is then run, kept in a
    variable that is run, or used as (a part of) a command that is not known to only read?"""
    if seen is None:
        if c.may_run is None:
            c.may_run = may_run(scan, c, set())
        return c.may_run
    if c in seen:
        return False
    seen.add(c)
    prog, args = c.program()
    if prog in GREPS and any(re.match(r"^(?:-[a-zA-Z]*q[a-zA-Z]*|--quiet|--silent)$", w.value) for w in args):
        return False  # prints nothing
    if prog == "printf" and any(w.value == "-v" for w in args):
        return runs_value(scan)
    readers, files = flow(scan, c)
    if not all(takes_text(o, prog not in ("echo", "printf")) for o in readers) or any(o.program()[0] == "read" for o in readers) and runs_value(scan):
        return True
    if c.parent:
        prog = c.parent.program()[0]
        if not prog or prog in SETTERS | {"for"}:
            if runs_value(scan):
                return True
        elif prog in TEXT_TOOLS | {"[", "[[", "test"}:
            if may_run(scan, c.parent, seen):
                return True
        else:
            return True
    return runs_files(scan, files, [c], seen=seen)


SYSAUDIT_NAMES = {"sysaudit", "gib", "gibraltar"}
# Its commands that are no program of their own: what `$S apply` runs when S is empty after all does no harm.
SYSAUDIT_COMMANDS = set("new apply undo revert rewind status where show path log history recent amend mark adopt".split())


def is_sysaudit(scan, command):
    """`$S apply`, where every value S is set to is sysaudit: the same as the literal name."""
    prog, args = command.program()
    m = re.fullmatch(r"\$\{?(\w+)\}?", prog)
    return bool(m and args and args[0].value in SYSAUDIT_COMMANDS and settings(scan).get(m.group(1))) and all(
        os.path.basename(v) in SYSAUDIT_NAMES for v in expanded(scan, prog))


def runs_files(scan, files, skip, body="", seen=None):
    """Is one of these files, or a copy of it, run by another command?"""
    seen, files, done = set() if seen is None else seen, list(files), set()
    if scan.running is None:  # the commands that may run a file they are given, the rest only under its own name
        scan.running = [o for o in scan.commands if o.program()[0] not in DONT_RUN - {"git"} or (SHELLS | {"source", "."}) & {
            os.path.basename(w.value) for w in o.program()[1]}]
    for f in files:
        if len(files) > 50:
            return True
        if f in done:
            continue
        done.add(f)
        same = {f, *(v for v in expanded(scan, f) if UNKNOWN not in os.path.basename(v))}
        names = {os.path.basename(v) for v in same} - {""}
        own = [o for o in scan.commands if o.program()[0] in names]
        if any(runs_file(o, v, body) for o in scan.running + own if not any(o is c for c in skip) for v in same
               if os.path.basename(v) and not (os.path.basename(v) not in SYSAUDIT_NAMES and is_sysaudit(scan, o))):
            return True
        for o in scan.commands:
            if any(o is c for c in skip):
                continue
            prog, args = o.program()
            if any(n in v for n in names for v in [w.value for w in args] + o.inputs):
                if prog in DEST_WRITERS and args and args[-1].value not in files:
                    files.append(args[-1].value)
                elif prog in TEXT_TOOLS - {"echo", "printf", "git", "gh", "claude"} and may_run(scan, o, seen):
                    return True
    return False


def is_text(scan, h, cwd):
    """Is this here-document only text, for sure?"""
    body = scan.s[h.start:h.end]
    chain, c = [h.command], h.command
    while c.parent:
        c = c.parent
        chain.append(c)
    prog, _ = h.command.program()
    code = CODE_READERS.match(prog)
    if not (prog in TEXT_READERS or code):
        return False
    starts = STARTS_PROGRAMS.search(body)  # run, when Python or Node gets it
    if code and starts:
        return False
    if any(c.program()[0] not in TEXT_READERS | {"echo", "printf"} for c in chain[1:]):
        return False  # e.g. bash -c "$(cat <<E ...)"
    files = [f for c in chain for f in c.outputs + flow(scan, c)[1]]
    # ( ... ) > file and { ...; } > file.
    files += [f for c in scan.commands if c.program()[0] in ("", "}", "done", "fi") for f in c.outputs]
    if code:  # files the code may write: named in it, and run by another command
        for c in scan.commands:
            runs = c.program()[0] in SHELLS | {"source", "."}
            files += [w.value for w in c.words if os.path.basename(w.value) and os.path.basename(w.value) in body
                      and (runs or "/" in w.value or w.value.endswith(".sh"))]
        files.append(UNKNOWN)  # a shell that runs a file we can't name
    for f in files:
        real = resolve_token(f, cwd) if UNKNOWN not in f else None
        if real and protected(real) and not code:
            return False
        for other in scan.commands:
            if starts and CODE_READERS.match(other.program()[0]) and other not in chain and any(
                    os.path.basename(f) in v for v in [w.value for w in other.program()[1]] + other.inputs):
                return False
    if runs_files(scan, files, chain, body):
        return False
    # What it prints may go on to a program that runs it.
    if not all(c.outputs for c in chain) or any(c.program()[0] == "tee" for c in chain):
        if not all(takes_text(o) for c in chain for o in flow(scan, c)[0]):
            return False
        for other in scan.commands:
            name = other.program()[0]
            if other.piped and not (name in TEXT_TOOLS or CODE_READERS.match(name)):
                return False
    return True


def run_heredocs(cmd, cwd):
    """For check_conversations: where the here-documents start that a shell may run (cat <<E | bash, a script
    run in the same command), and the $(...) in the others, as commands. Python and Node code is not
    looked at, as everywhere in that check. Nothing when the command can't be followed."""
    if "<<" not in cmd:
        return set(), []
    run, inside = set(), []
    try:
        scan = Scan(cmd)
        for c in list(scan.commands):
            for h in c.heredocs:
                if not CODE_READERS.match(c.program()[0]) and not is_text(scan, h, cwd or "/"):
                    run.add(h.start)
                else:
                    inside += [cmd[a:b].strip("`") if cmd[a] == "`" else cmd[a + 2:b - 1]
                               for a, b in scan.substitutions(h)]
    except (Unsure, RecursionError):
        return set(), []
    return run, inside


GREPS = {"grep", "egrep", "fgrep", "rg"}


def message_words(prog, args):
    """The words that hold a message: of `git commit`, `merge` and `tag` after -m, --message, --trailer; the
    arguments of `gh` and `claude` that are sentences (a title, a body, a prompt)."""
    if prog in ("gh", "claude"):
        if args and args[0].value in ("mcp", "plugin", "config", "alias", "codespace", "cs", "extension"):
            return []  # these keep or run a command
        return [w for w in args if w.quoted and re.search(r"\s", w.value)]
    if prog != "git":
        return []
    i = 0
    while i < len(args) and args[i].value.startswith("-"):
        i += 2 if args[i].value in ("-C", "-c") else 1
    if i >= len(args) or args[i].value not in ("commit", "merge", "tag"):
        return []
    out, rest = [], args[i + 1:]
    for k, w in enumerate(rest):
        if w.value == "--":
            break
        if re.match(r"^(?:-[a-zA-Z]*m|--message|--trailer)$", w.value):
            out += rest[k + 1:k + 2]
        elif re.match(r"^(?:-[aeinopqsvz]*m.|--message=|--trailer=)", w.value, re.S):
            out.append(w)
    return out


def child_of_protected(folder, name):
    """Is there a protected file or folder right in `folder` (or on the way to one) that `name`, maybe with
    wildcards, means? An empty name means everything in the folder."""
    for p in PROTECTED_DIRS + PROTECTED_FILES:
        if p.startswith(folder.rstrip("/") + "/"):
            first = p[len(folder.rstrip("/")) + 1:].split("/")[0]
            if not name or first == name or has_glob(name) and (first[0] != "." or name[0] in ("." + UNKNOWN)) \
                    and fnmatch.fnmatchcase(first, name.replace(UNKNOWN, "*")):
                return True
    return bool(re.fullmatch(CLAUDE_DIRS, folder)) and (not name or has_glob(name))


HOME_LIKE = re.compile(r"~(?![\w/])|\$HOME\b(?!/\w)|\$\{HOME\}(?!/\w)|\bgetent\b|\bexpanduser\b")


def lands_on_protected(scan, prog, sources, dest, cwd):
    """Would copying `sources` to `dest` change a protected file, also one in the folder `dest`: cp /etc/skel/.bashrc ~/ ?"""
    bases = [cwd]
    for c in scan.commands:
        name, args = c.program()
        if name in ("cd", "pushd"):
            to = [w.value for w in args if not w.value.startswith("-") or w.value == "-"]
            for v in expanded(scan, to[0]) if to else [HOME]:
                if UNKNOWN in v or v == "-":
                    bases.append(None)
                else:
                    bases += [os.path.join(b, v) for b in bases if b and os.path.join(b, v) not in bases][:20]
    for d in expanded(scan, dest.value):
        if UNKNOWN in d:
            texts = [scan.s[dest.start:dest.end]] + [t for m in VAR.finditer(dest.value)
                                                     for _, t in settings(scan).get(m.group(1) or m.group(2) or "", [])]
            if any("$(" in t and HOME_LIKE.search(t) for t in texts):
                return True
            continue
        for base in bases if not d.startswith("/") else [cwd]:
            if base is None:
                return True
            real = os.path.realpath(os.path.join(base, d))
            if protected(real):
                return True
            for source in (v for w in sources for v in expanded(scan, w.value)):
                name = os.path.basename(source.rstrip("/"))
                if name in (".", "..") or source.endswith("/") and prog == "rsync":
                    name = ""
                if child_of_protected(real, name) or name and not has_glob(name) and protected(os.path.join(real, name)):
                    return True
    return False


def runs_sed(script):
    """Has a sed script the command e, or s///e, which run programs?"""
    return bool(re.search(r"(?:^|[;{}\n\d$/!,|#@]\s*)[gpiIm\d]*e(?:\s|$|[;}])", script))


def only_read(scan, command, cwd):
    """The words of a command that it only prints, searches for or reads: messages, what grep gets, what
    echo prints on the screen, the sources of cp, ln, install and rsync, the script of `sed -i`. Nothing when
    what it prints may be run."""
    prog, args = command.program()
    if prog in ("git", "gh", "claude"):
        return message_words(prog, args)
    if prog in GREPS:
        return [] if may_run(scan, command) else args
    if prog in ("echo", "printf"):
        return args if not command.outputs and not command.parent and not may_run(scan, command) else []
    values = [w.value for w in args]
    plain = next((i for i, v in enumerate(values) if not v.startswith("-")), len(values))
    if prog == "sed":
        if any(re.match(r"^(?:-[a-zA-Z]*[ef]|--expression|--file)", v) for v in values):
            out = [args[i + 1] for i, v in enumerate(values[:-1]) if v in ("-e", "--expression")]
        else:
            out = args[plain:plain + 1]
        return [] if any(runs_sed(w.value) for w in out) or may_run(scan, command) else out
    if prog in ("cp", "ln", "install", "rsync"):
        options, rest = values[:plain], values[plain:]
        # Only the plain form: the options, the sources, and the destination as the last word.
        if len(rest) < 2 or any(v.startswith("-") for v in rest) or any(
                re.match(r"^-[a-zA-Z]*t|^--(?:target|remove-source|directory)", v) for v in options) or (
                prog == "install" and any(re.match(r"^-[a-zA-Z]*d", v) for v in options)):
            return []
        return [] if lands_on_protected(scan, prog, args[plain:-1], args[-1], cwd) else args[plain:-1]
    return []


LOOKS = DONT_RUN - {"for"} | {"which", "type", "whence", "whereis", "man", "apropos", "getent", "id", "groups", "more", "bat", "cmp",
                    "tree", "du", "pgrep", "pidof", "journalctl", "dpkg-query", "apt-cache", "desktop-file-validate"}
# Programs that change things too, but only look with these as the first word or option.
LOOKS_WITH = {
    "systemctl": r"status|is-\w+|show|cat|list-\S+", "apt": r"list|show|search|policy|depends|rdepends|changelog|-s",
    "apt-get": r"changelog|-s|--simulate", "dpkg": r"-[lLsS]|--(?:list|listfiles|status|search)", "rpm": r"-q\w*|--query",
    "pacman": r"-Q\w*|-F\w*|-S[si]+", "dnf": r"search|info|list|repoquery|provides", "zypper": r"search|se|info|if",
    "snap": r"list|info|find", "flatpak": r"list|info|search",
}


def names_only(scan, command):
    """The words of a command that only name a program or a script, which is looked at and not run: which, cat, ls,
    bash -n, systemctl is-active. Nothing when its output may be run (`$(which x) ...`)."""
    values = [w.value for w in command.words]
    i = next((i for i, v in enumerate(values) if v == "command"), None)
    if i is not None and re.match(r"^-[pvV]*[vV]$", "".join(values[i + 1:i + 2])):
        out = command.words[i + 2:]
    else:
        prog, args = command.program()
        values = [w.value for w in args]
        if prog == "awk" and any(re.search(r"\bsystem\b|\|", v) for v in values) or prog == "sed" and any(map(runs_sed, values)):
            return []
        if prog == "git" and {"bisect", "foreach", "--exec", "-x", "filter-branch", "config"} & set(values) or prog == "git" and any(
                v.startswith("alias.") for v in values) or prog in ("gh", "claude"):
            return []
        first = next((v for v in values if v not in ("--user", "--system", "--no-pager")), "")
        if not (prog in LOOKS or prog in SHELLS and "-n" in values[:2]
                or prog in LOOKS_WITH and re.fullmatch(LOOKS_WITH[prog], first)
                or prog == "find" and not children(prog, values) or prog in ("xargs",) and child(values)[0] in LOOKS):
            return []
        out = args
    return [] if may_run(scan, command) else out


def named_cuts(scan):
    """What names_only() finds in every command; the files that commands write to; and the words that set a variable
    (K=x, for k in x) which only such commands use."""
    cuts, users = [], {}
    for c in scan.commands:
        looked = names_only(scan, c)
        cuts += [(w.start, w.end, w.subs) for w in looked] + [(a, b, []) for a, b in c.output_spans]
        setters = [w for w in c.words if re.match(r"^\w+\+?=", w.value)]
        for w in c.words:
            for m in VAR.finditer(w.value):
                # An unquoted value taken over by another variable may be run through that one.
                if not any(w is x for x in looked):
                    users[m.group(1) or m.group(2) or ""] = True
        c.setters = setters
    for c in scan.commands:
        values = [w.value for w in c.words]
        prog, _ = c.program()
        if not prog or prog in SETTERS:
            cuts += [(w.start, w.end, w.subs) for w in c.setters if w.value.split("=")[0].rstrip("+") not in users]
        if "for" in values[:2] and "in" in values[2:4] and values[values.index("for") + 1] not in users:
            cuts += [(w.start, w.end, w.subs) for w in c.words[values.index("in") + 1:]]
    return cuts


# t=~/.local/bin/x; ln -s y "$t": the variable is written out, so that the rules see the path.
ASSIGN = re.compile(r"(?:^|(?<=[\s;&|(]))(\w+)=([\"']?)([^\s;&|\"'()`<>]*)\2(?=[\s;&|)]|$)", re.M)
PATH_VALUE = re.compile(r"^" + P)


def with_paths(cmd):
    """The command with each variable that was set to a system or config path in it replaced by that path.
    Here-documents stay as they are: they have variables of their own."""
    bodies = [m.span(5) for m in HEREDOC.finditer(cmd) if m.group(5)]
    sets = [m for m in ASSIGN.finditer(cmd) if not any(a <= m.start() < b for a, b in bodies)]
    if not any(PATH_VALUE.match(m.group(3)) for m in sets):
        return cmd
    out, values, at = [], {}, 0

    def fill(start, end):
        for a, b in bodies:
            if start <= a and b <= end:
                return fill(start, a) + cmd[a:b] + fill(b, end)
        text = cmd[start:end]
        for name, value in values.items():
            text = re.sub(r"\"\$(?:\{%s\}|%s)\"|\$(?:\{%s\}|%s\b)" % ((name,) * 4), lambda _: value, text)
        return text

    for m in sets:
        out.append(fill(at, m.end()))
        at = m.end()
        if PATH_VALUE.match(m.group(3)):
            values[m.group(1)] = m.group(3)
        else:
            values.pop(m.group(1), None)
    return "".join(out + [fill(at, len(cmd))])


def with_trial_home(cmd):
    """The command with ~ and $HOME written out after `export HOME=/tmp/trial`. Only when that is certain: it is the
    one time HOME is set for this shell, not in ( ), an if, a loop or a function, and to another folder."""
    if "HOME=" not in cmd:
        return cmd
    try:
        scan = Scan(cmd)
    except (Unsure, RecursionError):
        return cmd
    sets = [(c, w) for c in scan.commands if not c.program()[0] or c.program()[0] in SETTERS | {"unset", "read", "for"}
            for w in c.words if re.match(r"^HOME\+?(?:=|$)", w.value)]
    if len(sets) != 1:
        return cmd
    (c, w), value = sets[0], sets[0][1].value[5:]
    if (c.words[0].value != "export" or c.parent or c.nest or c.outer or c.piped or c.before not in ("", ";", "\n", "&&")
            or c.after not in ("", ";", "\n", "&&") or any(x.value == "-n" for x in c.words)):
        return cmd
    for v in expanded(scan, value):
        known = v.strip(UNKNOWN)
        if not known and "mktemp" not in cmd[:c.words[-1].end] or not v.startswith(("/", UNKNOWN)) \
                or UNKNOWN not in v and os.path.realpath(v) == os.path.realpath(HOME):
            return cmd
    end = len(cmd)
    if c.before == "&&":  # the rest of a && b && c runs only if this did
        end = next((o.start for o in scan.commands if o.start > c.start and not o.parent and not o.outer and o.before != "&&"), end)
    start, new = c.words[-1].end, value if not re.search(r"[\s\0]", value) else "/tmp/trial-home"
    rest = cmd[start:end]
    if re.search(r"\bHOME=[\"']?(?:" + re.escape(HOME) + r"(?![\w/.-])|\$\{?\w*(?:OLD|REAL|ORIG))", rest, re.I):
        return cmd
    return cmd[:start] + re.sub(r"\$HOME\b|\$\{HOME\}|(?<![\w/])~(?=/)", lambda _: new, rest) + cmd[end:]


def shell_text(cmd, cwd, depth=0):
    """The command without the parts that are only text, twice: for BASH_RULES, and for NAMED_RULES (also without the
    names that are only looked at). What a shell runs inside them, $(...), stays, each on a line of its own at the
    end. When in doubt, the command as it is."""
    try:
        scan = Scan(cmd)
        cuts = {a: (b, []) for a, b in scan.comments}  # start -> (end, the $(...) in it)
        scripts, code = {}, []  # start -> (end, what is left of it twice): here-documents that a shell may run
        for c in list(scan.commands):
            for h in c.heredocs:
                if is_text(scan, h, cwd):
                    cuts[h.start] = (h.end, scan.substitutions(h))
                    if CODE_READERS.match(c.program()[0]):
                        code += [m.group(0) for m in re.finditer(CODE_CALL, cmd[h.start:h.end])]
                elif CODE_READERS.match(c.program()[0]):
                    ran = "".join(m.group(0) + "\n" for m in CODE_NAMED.finditer(cmd, h.start, h.end))
                    scripts[h.start] = (h.end, None, ran)
                else:
                    body = cmd[h.start:h.end]
                    scripts[h.start] = (h.end, *shell_text(with_trial_home(body) if h.quoted else body, cwd, depth + 1))
            for w in only_read(scan, c, cwd):
                cuts[w.start] = (w.end, w.subs)
        names = dict(cuts)
        for a, b, subs in named_cuts(scan):
            names.setdefault(a, (b, subs))
        for c in scan.commands:  # bash -c 'cat 08-x/up.sh' only looks too
            prog, args = c.program()
            if prog in SHELLS and depth < 3:
                for o, w in zip(args, args[1:]):
                    if re.match(r"^-\w*c$", o.value) and not w.subs:
                        scripts.setdefault(w.start, (w.end, None, shell_text(w.value, cwd, depth + 1)[1]))
                        break
    except (Unsure, RecursionError):
        text = re.sub(r"^[ \t]*#[^'\"`\n]*$", "", cmd, flags=re.M)  # no quote in it: certainly not the end of a text
        return text, text

    def render(i, end, cuts, which, extra):
        out = []
        while i < end:
            if cuts.get(i, (i,))[0] > i:
                i, subs = cuts[i]
                extra.extend(render(a + (1 if cmd[a] == "`" else 2), b - 1, cuts, which, extra) for a, b in subs)
            elif scripts.get(i, (i,))[0] > i and scripts[i][which] is not None:
                text = scripts[i][which]
                i = scripts[i][0]
                out.append(text)
            else:
                out.append(cmd[i])
                i += 1
        return "".join(out)

    result = []
    for which, cut in ((1, cuts), (2, names)):
        extra = []
        result.append("\n".join([render(0, len(cmd), cut, which, extra)] + extra + code))
    return tuple(result)


def protected(path):
    real = os.path.realpath(os.path.expanduser(path))
    if real in PROTECTED_FILES or CLAUDE_PROTECTED.match(real):
        return True
    return any(real == d or real.startswith(d + "/") for d in PROTECTED_DIRS)


def beyond_tool(cmd):
    """For a command that starts with sysaudit and has no ; & |: None when sysaudit is all it runs and nothing is
    redirected (quoted text of several lines is one word), else what to judge: the command without the words that sysaudit
    itself gets after its subcommand (and after a changeset's id, which the owner check reads): a search or a reason may
    name anything."""
    try:
        scan = Scan(cmd)
        if len(scan.commands) == 1 and not scan.commands[0].outputs:
            return None
        texts = []
        for c in scan.commands:
            prog, args = c.program()
            if prog in ("sysaudit", "gib", "gibraltar"):
                keep = 2 if args and args[0].value in ("apply", "up", "refile") else 1
                texts += [w for w in args[keep:] if not w.subs]
        for w in sorted(texts, key=lambda w: w.start, reverse=True):
            cmd = cmd[:w.start] + "''" + cmd[w.end:]
    except Exception:
        pass  # not understood: judge it all
    return cmd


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
        cmd = BLANK_LINES.sub("\n\n", ti.get("command", ""))
        rest = beyond_tool(cmd) if TOOL_CMD.match(cmd) and not re.search(r"[;&|]", cmd) else cmd
        if rest is None:
            try:
                check_data_bash(cmd, cwd, sysdir)  # only the draft-owner check applies here
            except SystemExit:
                raise
            except Exception:
                pass
            return
        cmd = rest
        try:
            live, named = shell_text(cmd, cwd)
        except Exception:
            live = named = cmd
        try:
            full = with_paths(with_trial_home(live))
            if full != live:
                live, named = shell_text(full, cwd)
        except Exception:
            pass
        for rules, text in ((BASH_RULES, live), (NAMED_RULES, named)):
            text = text.replace("\\\n", " ")  # a continued line is one line
            for pattern, what in rules:
                m = re.search(pattern, text)
                if m:
                    deny(what, HOW + (JOINED_HOW if JOINED.search(live) else "") + TEXT_HOW, matched=excerpt(m.group(0)))
        try:
            check_data_bash(live, cwd, sysdir)
        except SystemExit:
            raise
        except Exception:
            pass  # the guard must never break a session
        try:
            check_conversations(cmd, cwd)
        except SystemExit:
            raise
        except Exception:
            pass
    elif tool in ("Write", "Edit", "MultiEdit", "NotebookEdit"):
        path = ti.get("file_path") or ti.get("notebook_path") or ""
        if not path:
            return
        if protected(path):
            deny(f"editing {path}")
        try:
            full = os.path.join(cwd, os.path.expanduser(path))
            talk = conversation(full, conversation_stores()) == "file"
        except Exception:
            talk = False
        if talk:
            deny(f"editing {path} would change a saved conversation", CONVERSATION_HOW)
        try:
            kind, step = classify(os.path.realpath(os.path.join(cwd, os.path.expanduser(path))), sysdir)
        except Exception:
            kind = None
        if kind:
            deny_data(kind, step, f"editing {path}", sysdir)


if __name__ == "__main__":
    main()
