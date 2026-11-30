#!/usr/bin/env bash
# Undo exactly what up.sh did, and put the running kernel back on s2idle right away.
set -euo pipefail
CONF=/etc/systemd/sleep.conf.d/50-deep-sleep.conf
if [ -e "$CONF" ]; then
  sudo rm -f "$CONF"
  echo "Removed: $CONF"
else
  echo "Already gone: $CONF (nothing to remove)"
fi
# Remove the folder only if it is empty (something else may live there).
sudo rmdir --ignore-fail-on-non-empty /etc/systemd/sleep.conf.d 2>/dev/null || true
# Without the drop-in, systemd no longer writes mem_sleep; set the kernel default back now.
if grep -q '\[deep\]' /sys/power/mem_sleep 2>/dev/null; then
  echo s2idle | sudo tee /sys/power/mem_sleep >/dev/null
fi
echo "mem_sleep now: $(cat /sys/power/mem_sleep)"
