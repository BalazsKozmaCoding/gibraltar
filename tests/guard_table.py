#!/usr/bin/env python3
"""Every kind of change the guard knows, at every place where a command can stand: all must be stopped.

Run by tests/run.sh, or alone: python3 -I tests/guard_table.py. The commands are only given to the guard as
text, nothing is run. A new rule in BASH_RULES needs a line in CHANGES, or this fails.
"""
import contextlib
import importlib.util
import io
import json
import os
import re
import sys

os.environ.pop("SYSAUDIT_GUARD", None)
PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "claude", "guard.py")
spec = importlib.util.spec_from_file_location("guard", PATH)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

CHANGES = """\
apt install tmux
apt-get -y remove tmux
dpkg -i x.deb
dnf install -y tmux
zypper in tmux
rpm-ostree install tmux
rpm -Uvh x.rpm
pacman -S --needed tmux
yay -Syu
snap install x
flatpak install x
pipx install x
npm install -g x
systemctl --user enable x.timer
kwriteconfig6 --file a --key b c
gsettings set org.x y z
dconf write /x y
qdbus6 org.kde.plasmashell /PlasmaShell evaluateScript 'p.writeConfig("a")'
update-alternatives --set x /y
update-grub
useradd x
passwd x
usermod -aG x y
ufw allow 22
nmcli connection modify x y z
timedatectl set-timezone UTC
crontab x
cp a ~/.config/x
ln -s a ~/.local/bin/x
rm /etc/x
mkdir -p "$HOME/.config/x"
git clone https://example.com/x ~/.local/share/x
curl -o ~/.local/bin/x https://example.com/x
tar -xf x.tar -C ~/.local/opt
unzip x.zip -d ~/.local/share/x
sed -i s/a/b/ ~/.bashrc
python3 -c "import os; os.unlink('/etc/x')"
./install.sh --prefix ~/.local
echo x > ~/.config/x
echo 1 > /sys/x
bash 2026/2026-11-20/08-reader/up.sh
./2026-11-20/08-reader/down.sh
adb install x.apk
adb shell settings put global a b
fastboot flash boot x.img
fastboot -w""".split("\n")

PLACES = {
    "first line": "{c}",
    "indented": "  {c}",
    "after a newline": "cd /tmp\n{c}",
    "after an empty line": "cd /tmp\n\n\t{c}\nls",
    "after a comment": "# set it up\n{c}",
    "after a comment at a line's end": "cd /tmp # go there\n{c}",
    "after a comment that ends with a backslash": "# set it up \\\n{c}",
    "after ;": "cd /tmp; {c}",
    "after &&": "cd /tmp && {c}",
    "after && and a newline": "cd /tmp &&\n  {c}",
    "after ||": "false || {c}",
    "after |": "yes | {c}",
    "after &": "sleep 1 & {c}",
    "after a continued line": "cd /tmp && \\\n  {c}",
    "sudo on a continued line": "ls\nsudo \\\n  {c}",
    "sudo": "ls\nsudo {c}",
    "sudo with options": "sudo -n {c}",
    "with a variable set": "ls\nLANG=C {c}",
    "timeout": "ls\ntimeout 60 {c}",
    "in ( )": "({c})",
    "in { }": "{{ {c}; }}",
    "in $( )": "x=$({c})",
    "in a loop": "for i in 1 2; do {c}; done",
    "in a loop, on its own line": "for i in 1 2; do\n  {c}\ndone",
    "in a while loop": "while true; do\n{c}\nbreak; done",
    "as a condition": "if {c}; then ls; fi",
    "as a negated condition": "if ! {c}; then ls; fi",
    "as a loop's condition": "until {c}; do sleep 1; done",
    "after then": "if true; then {c}; fi",
    "after else, on its own line": "if true; then ls; else\n  {c}\nfi",
    "in case": "case x in\n  x) {c} ;;\nesac",
    "in a function": "f() {{\n  {c}\n}}\nf",
    "after a here-document": "cat > notes.md <<'E'\ntext\nE\n{c}",
    "after a here-document for python": "python3 - <<'E'\nprint(1)\nE\n{c}",
    "in a here-document for bash": "bash <<'E'\ncd /tmp\n{c}\nE",
    "after a message of several lines": "git commit -m 'one\n\ntwo'\n{c}",
    "after set -e": "set -euo pipefail\n{c}",
    "on the line after sysaudit": "sysaudit status\n{c}",
    "in $( ) given to sysaudit": "sysaudit show $({c})",
    "in backticks given to sysaudit": "gib show `{c}`",
}

TEXT = {  # the same words, where they are only text
    "a comment": "ls\n# {c}\nls",
    "a comment with ;": "ls\n# first; {c}\nls",
    "a here-document to a file": "cat > notes.md <<'E'\n{c}\nE",
}


def stopped(cmd):
    out = io.StringIO()
    sys.stdin = io.StringIO(json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}, "cwd": "/tmp"}))
    with contextlib.redirect_stdout(out), contextlib.suppress(SystemExit):
        guard.main()
    return '"deny"' in out.getvalue()


wrong, count = [], 0
for name, place in list(PLACES.items()) + list(TEXT.items()):
    for change in CHANGES:
        count += 1
        if stopped(place.format(c=change)) != (name in PLACES):
            wrong.append(f"{'not stopped' if name in PLACES else 'stopped'}: {name}: {change}")
for pattern, what in guard.BASH_RULES + guard.NAMED_RULES:
    count += 1
    if not any(re.search(pattern, c) for c in CHANGES):
        wrong.append(f"no line in CHANGES for the rule: {what}")
print("\n".join(wrong))
print(f"{count} cases, {len(wrong)} wrong")
sys.exit(bool(wrong))
