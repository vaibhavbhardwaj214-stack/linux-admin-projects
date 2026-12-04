# Project 5 — Linux Boot Process & System Logging Toolkit

**Course:** L&T EduTech Linux Administration, Module-10: Shell Scripting
**Activity:** 2. Shell Scripting – Part 2 · **Group:** G10 · **Student:** Vaibhav Bharadwaj (other members: TBD)
**Deadline:** 14 Dec 2026, 11:59 PM · **Total score:** /40

## What this project does

A single Bash toolkit (`boot_toolkit.sh`, 798 lines) that:

1. **Customises GRUB safely** — generates a customised `/etc/default/grub`
   from a *copy* (`configs/grub.sample` → `configs/grub.custom`), validates
   it, shows the diff, and prints the exact commands to apply it in a VM.
2. **Analyses boot logs** — counts errors/warnings/failed units in any boot
   log, and diagnoses common boot failures (kernel panic, GRUB rescue,
   filesystem/emergency mode, black screen) with cause + GRUB recovery steps
   + permanent fix for each one.
3. **Manages system logging** — validates journald, rsyslog and logrotate
   configuration *snippets* (copies in `configs/`, never installed).
4. **Reads real boot history** — `journalctl --list-boots` and
   `systemd-analyze` (read-only).

## ⚠️ Safety — read this first

This project **never** edits `/etc/default/grub`, never runs
`grub-mkconfig` / `update-grub` / `grub-install`, never changes kernel
parameters, and never restarts or reconfigures rsyslog or journald on the
machine it runs on. All GRUB work happens on copy files inside this
project folder. Boot failures are simulated with sample log files only.
Proof is in `TEST_EVIDENCE.md` §13 (`/etc/default/grub` does not exist
on the test machine and was not created).

## Files

| File / folder | What it is |
|---|---|
| `boot_toolkit.sh` | The toolkit: menu + CLI, `--self-test`, `--demo`, `--report` |
| `configs/grub.sample` | Sample `/etc/default/grub` — the "before" version |
| `configs/grub.custom` | Generated customised GRUB config — the "after" version |
| `configs/journald.conf` | journald snippet (every line commented) |
| `configs/rsyslog-boot.conf` | rsyslog snippet (every rule explained) |
| `configs/logrotate-boot` | logrotate snippet (every directive explained) |
| `sample-boot-failures/` | 4 sample failed-boot logs, written for this project, each diagnosed by the toolkit |
| `sample-report.txt` | Full toolkit report from a real run |
| `reports/` | Timestamped `.txt` + `.csv` reports from `--report` |
| `logs/` | The toolkit's own log (`boot_toolkit.log`) |
| `TEST_EVIDENCE.md` | Verbatim test outputs + bugs found + honest limits |
| `REPORT.md` | Full submission report (aim, design, tests, viva Q&A) |

## Quick start

```bash
cd project5-boot-and-logging
chmod +x boot_toolkit.sh
./boot_toolkit.sh --help        # all options
./boot_toolkit.sh --self-test   # 18 tests, safe, no system changes
./boot_toolkit.sh --demo        # guided 5-minute demo
./boot_toolkit.sh --menu        # interactive menu
```

## Usage examples

```bash
# 1. Generate a custom GRUB config (copy only) — timeout 10s, show menu,
#    boot with nomodeset (the standard black-screen fix)
./boot_toolkit.sh --grub-apply --timeout 10 --default 0 \
    --cmdline "quiet splash nomodeset" --output configs/grub.custom

# 2. Validate any GRUB config file
./boot_toolkit.sh --grub-validate configs/grub.custom

# 3. Diagnose a failed boot from its log
./boot_toolkit.sh --diagnose sample-boot-failures/01-kernel-panic-root-not-found.log
./boot_toolkit.sh --diagnose sample-boot-failures/04-grub-rescue-unknown-filesystem.log

# 4. Analyse a boot log (counts + failed units + error lines)
./boot_toolkit.sh --analyse-log sample-boot-failures/02-graphics-black-screen.log

# 5. Real boot history on this machine (read-only)
./boot_toolkit.sh --boots
./boot_toolkit.sh --boot-time
./boot_toolkit.sh --analyse-journal 200

# 6. Validate the logging configs (copies only)
./boot_toolkit.sh --validate-configs

# 7. Full report (saved to reports/boot-report-<date>.txt and .csv)
./boot_toolkit.sh --report
```

## Feature → project statement mapping

| Statement requirement | Where it is done |
|---|---|
| Customize the GRUB bootloader | `--grub-apply` / `--grub-validate` on copies in `configs/`; VM runbook below |
| Modify kernel boot parameters | `--grub-apply --cmdline "..."`; `nomodeset`, `systemd.unit=`, `single` explained in `REPORT.md` |
| Manage system logging (rsyslog, journald) | `configs/rsyslog-boot.conf`, `configs/journald.conf`, `--validate-configs`, `--analyse-journal` |
| Set up log rotation (logrotate) | `configs/logrotate-boot`, validated by `--validate-configs` |
| Boot troubleshooting methods | `--diagnose` on 4 sample failures; troubleshooting table below |
| Simulate boot failures and recover using GRUB options | Sample logs + diagnosis (simulated, safe); recovery steps are GRUB-menu edits |
| Document solutions for common boot issues | `REPORT.md` §6 and the table below |

## VM runbook — applying the GRUB changes for real (VirtualBox only)

Do this **inside a VirtualBox Ubuntu VM**, never on your main machine.

```bash
# 0. Take a VM snapshot first (VirtualBox: Machine → Take Snapshot).
#    If anything goes wrong, restore the snapshot — 2 minutes, no damage.

# 1. Back up the real GRUB config inside the VM:
sudo cp /etc/default/grub /etc/default/grub.bak

# 2. Copy the generated config into place:
sudo cp configs/grub.custom /etc/default/grub

# 3. Rebuild the bootloader menu (this is the step the toolkit never runs
#    on the host — it only prints it):
sudo update-grub
#    (Debian equivalent: sudo grub-mkconfig -o /boot/grub/grub.cfg)

# 4. Reboot the VM and watch: the GRUB menu should now show for 10 seconds.
sudo reboot

# 5. Check it worked:
#    - Menu visible for 10 seconds? Yes → timeout change worked.
#    - Press 'e' on an entry: the linux line should end with
#      "quiet splash nomodeset".
#    - After booting: cat /proc/cmdline  (should show quiet splash nomodeset)
#      and journalctl -b -p err  (any boot errors?)

# To undo (or if the VM fails to boot):
#    At the GRUB menu press 'e', delete the bad parameter, press Ctrl+X.
#    Then: sudo cp /etc/default/grub.bak /etc/default/grub && sudo update-grub
```

**Applying the logging configs in the VM** (same rule: backup first):

```bash
sudo cp /etc/systemd/journald.conf /etc/systemd/journald.conf.bak
sudo cp configs/journald.conf /etc/systemd/journald.conf.d/boot-project.conf
sudo systemctl restart systemd-journald

sudo cp configs/rsyslog-boot.conf /etc/rsyslog.d/50-boot-project.conf
sudo rsyslogd -N1            # validate first — must say "End of config validation run"
sudo systemctl restart rsyslog

sudo cp configs/logrotate-boot /etc/logrotate.d/boot-project
sudo logrotate -d /etc/logrotate.d/boot-project   # debug: changes nothing
```

## Troubleshooting table — 8 common boot issues

| # | Symptom | Likely cause | GRUB recovery (at the menu, press `e`) | Permanent fix |
|---|---|---|---|---|
| 1 | `Kernel panic - not syncing: VFS: Unable to mount root fs` | Wrong `root=` (UUID changed) or corrupt initramfs | Boot previous kernel from "Advanced options"; try `root=/dev/sda2` | Live USB → `blkid` → fix `root=` in `/etc/default/grub`; `sudo update-initramfs -u && sudo update-grub` |
| 2 | `error: unknown filesystem` → `grub rescue>` | GRUB can't read its partition (resized/deleted) or `grub.cfg` damaged | `ls`, `set root=(hd0,msdos2)`, `set prefix=(hd0,msdos2)/boot/grub`, `insmod normal`, `normal` | Live USB → `sudo grub-install /dev/sda && sudo update-grub` |
| 3 | Dropped to emergency mode, `Failed to mount /home` | Filesystem in `/etc/fstab` corrupt or disk/UUID gone | Add `systemd.unit=emergency.target`, log in as root | `fsck -y /dev/sda3`, or fix/comment the bad `/etc/fstab` line |
| 4 | Black screen after boot, `gdm.service: Failed` | Graphics driver (nouveau/NVIDIA) fails | Add `nomodeset`, delete `quiet splash` so messages show, Ctrl+X | Add `nomodeset` to `GRUB_CMDLINE_LINUX_DEFAULT` + `update-grub`; install correct driver |
| 5 | `Failed to start <service>` but boot continues | One service broken (bad config, missing file) | Add `systemd.unit=rescue.target`, check `systemctl status <name>` | Fix/disable the service, then reboot |
| 6 | Boot hangs, no error, disk light busy | Filesystem check (`fsck`) running on a big disk, or a service timing out | Wait 2–3 min; if stuck, `systemd.unit=emergency.target` | Let `fsck` finish once; check `systemd-analyze blame` for slow services |
| 7 | `Out of memory` / processes killed at boot | Too little RAM in the VM, or a service leaking memory | Boot to `rescue.target`, check `free -h` | Give the VM ≥ 2 GB RAM; disable heavy startup services |
| 8 | GRUB menu never appears (boots straight in) | `GRUB_TIMEOUT=0` + `GRUB_TIMEOUT_STYLE=hidden` | Hold `Shift` (BIOS) or press `Esc` repeatedly (UEFI) during boot | Set `GRUB_TIMEOUT=10` and `GRUB_TIMEOUT_STYLE=menu`, then `update-grub` |

## Test summary (see TEST_EVIDENCE.md for verbatim outputs)

- `bash -n`: clean. **ShellCheck: 0 warnings.**
- **`--self-test`: 18/18 PASS, exit 0.**
- GRUB generation + validation + diff: verified (timeout 10, `nomodeset`).
- All 4 sample failures diagnosed (1 diagnosis each); a healthy log
  correctly produces no diagnosis.
- All 3 logging configs validated. Real boot history read:
  `journalctl --list-boots` (1 boot) and `systemd-analyze` (1.7 s boot).
- 4 bugs found by testing, all fixed and re-tested (documented in
  TEST_EVIDENCE.md §12).
- **Not testable here:** installing the GRUB config, a real reboot,
  `logrotate -d` (logrotate not installed), `rsyslogd -N1` on files
  outside `/etc` (sandbox restriction — see evidence §6).

## What the toolkit does NOT do (by design)

- It never writes outside its own project folder (except its own log).
- It never touches `/etc/default/grub`, `/boot/grub/grub.cfg`, rsyslog,
  journald, or any service on the host.
- It never reboots anything.
