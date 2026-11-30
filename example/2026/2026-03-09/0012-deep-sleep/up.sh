#!/usr/bin/env bash
# Apply. Must be safe to run twice.
set -euo pipefail
CONF=/etc/systemd/sleep.conf.d/50-deep-sleep.conf
WANT='# sysaudit step 0012-deep-sleep: suspend to RAM with S3 (deep); fall back to s2idle if deep fails
[Sleep]
MemorySleepMode=deep s2idle'
if [ "$(cat "$CONF" 2>/dev/null)" != "$WANT" ]; then
  sudo mkdir -p /etc/systemd/sleep.conf.d
  printf '%s\n' "$WANT" | sudo tee "$CONF" >/dev/null
fi
echo "Written: $CONF"
echo "systemd-sleep writes 'deep' to /sys/power/mem_sleep at the next suspend."
echo "Check afterwards: journalctl -k -b | grep 'PM: suspend entry'  (should say 'deep')"
