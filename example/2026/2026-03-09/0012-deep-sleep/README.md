# 0012-deep-sleep

An example gibraltar changeset: the one in the [README's example](../../../../README.md#example-battery-drain-during-sleep).

Why: the laptop used s2idle for suspend, and
`/sys/devices/system/cpu/cpuidle/low_power_idle_system_residency_us` stayed at 0 after several
suspends: the platform never reached its low-power state, only the CPU idled. Such a sleep drains
several percent of the battery per hour, while S3 typically drains well under 1 %/h.
`/sys/power/mem_sleep` shows `[s2idle] deep`, so the firmware offers S3.

What: a systemd-sleep drop-in, `/etc/systemd/sleep.conf.d/50-deep-sleep.conf`, with
`MemorySleepMode=deep s2idle`. systemd-sleep writes it to `/sys/power/mem_sleep` at every suspend;
if `deep` is refused it falls back to `s2idle`. No reboot, no kernel command line change.

Check it works: after a suspend, `journalctl -k -b | grep 'PM: suspend entry'` says `(deep)`, and
`cat /sys/power/mem_sleep` shows `s2idle [deep]`.

Known risk with S3: a device (Wi-Fi, touchpad, Bluetooth), or the lid, may not wake the laptop
after resume. If that happens, `sysaudit undo 0012`.

Undo: down.sh removes the drop-in and writes `s2idle` back to `/sys/power/mem_sleep`, so the
running system is back to the previous behaviour at once.
