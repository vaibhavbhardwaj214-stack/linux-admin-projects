# Project 5 — Linux Boot Process & System Logging

**Course:** L&T EduTech Linux Administration, Module-10: Shell Scripting
**Activity:** 2. Shell Scripting – Part 2 · **Group:** G10
**Student:** Vaibhav Bharadwaj (other group members: TBD)
**Deadline:** 14 Dec 2026, 11:59 PM · **Total score:** /40

---

## 1. Aim

To understand, modify and document the Linux boot process: customise the
GRUB bootloader, change kernel boot parameters, manage system logging with
journald and rsyslog (including log rotation), and demonstrate boot
troubleshooting — safely, by working on copy files and sample logs instead
of risking a real system.

## 2. Objectives

1. Explain the Linux boot process in simple words, stage by stage.
2. Build a shell-script toolkit that generates and validates a GRUB
   configuration from a copy of `/etc/default/grub`.
3. Show how kernel boot parameters change what happens at boot
   (`quiet`, `splash`, `nomodeset`, `systemd.unit=…`, `single`).
4. Configure and validate system logging with journald and rsyslog, and
   set up log rotation with logrotate.
5. Simulate common boot failures and document, for each one, the cause,
   the GRUB recovery steps, and the permanent fix.
6. Test everything with real runs and record honest evidence, including
   what could not be tested on the available machine.

## 3. The Linux boot process, in simple words

When you switch a computer on, it does not jump straight to the desktop.
It passes through a chain, and each stage hands over to the next:

```
Power on
   |
   v
BIOS / UEFI  -- finds the boot disk, runs a self-test, loads the bootloader
   |
   v
GRUB         -- shows a menu, lets you pick a kernel and edit boot options
   |
   v
Kernel       -- takes over the hardware, loads drivers, mounts the root disk
   |
   v
initramfs    -- a tiny temporary filesystem that helps the kernel find the
               real root filesystem (drivers, disk decryption, etc.)
   |
   v
systemd      -- the first real program (PID 1); starts all services,
(PID 1)         mounts filesystems, and brings up the login screen / desktop
```

- **BIOS** is the old firmware; **UEFI** is the modern replacement. Both
  do the same job: find a bootable disk and load the bootloader.
- **GRUB** (GRand Unified Bootloader) is the menu you see for a few
  seconds at startup. It knows where the kernel lives, and it passes
  **kernel parameters** to the kernel — small instructions such as
  `quiet` (hide messages) or `nomodeset` (don't load the graphics driver
  early). Pressing `e` at the GRUB menu lets you edit those parameters
  for one boot only — that is the main troubleshooting tool in this
  project, because a bad permanent change can stop the system booting,
  while a one-time edit at the menu is undone by the next reboot.
- **The kernel** is the core of the operating system. It talks to the
  hardware (disk, memory, screen) and starts the first user program.
- **systemd** (PID 1) starts everything else as "units": mounting disks,
  networking, the display manager. If a unit fails, systemd records it
  in the journal — which is why logging matters for troubleshooting.

If any stage fails, the stages after it never run, so the *first* error
in the log usually tells you which stage broke. That is the whole idea
behind the toolkit's log analyser.

## 4. GRUB parameters explained

These live in `/etc/default/grub` (in this project: the copy in
`configs/grub.sample`). After editing that file you must rebuild the
boot menu with `sudo update-grub` (or `sudo grub-mkconfig -o
/boot/grub/grub.cfg`); editing the file alone changes nothing.

| Setting | What it does | Value used here |
|---|---|---|
| `GRUB_DEFAULT` | Which menu entry boots by default | `0` (first entry = newest kernel). `saved` would boot the last entry you chose. |
| `GRUB_TIMEOUT` | Seconds the menu waits before booting | `0` → `10`. With 0 the menu never shows, so you cannot interrupt a bad boot. |
| `GRUB_TIMEOUT_STYLE` | Whether the menu is shown at all | `hidden` → `menu`, so the menu is always visible for troubleshooting. |
| `GRUB_CMDLINE_LINUX_DEFAULT` | Kernel parameters for a normal boot | `quiet splash` → `quiet splash nomodeset` |
| `GRUB_CMDLINE_LINUX` | Parameters for *every* boot, including recovery | empty (nothing extra) |
| `GRUB_DISABLE_OS_PROBER` | Whether to detect other operating systems | `false` (detect Windows / other Linux) |

Kernel parameters used in this project:

- `quiet` — hide most kernel messages during boot (clean screen).
- `splash` — show the graphical boot splash instead of text.
- `nomodeset` — do **not** load the graphics driver early; use a basic
  display mode. This is the standard first fix for a black screen.
- `single` / `systemd.unit=rescue.target` — boot to a single-user shell
  with almost no services (for repairs).
- `systemd.unit=emergency.target` — boot to the emergency shell (even
  fewer services than rescue mode).
- `root=/dev/sda2` — tell the kernel where the root filesystem is, used
  when the UUID in `root=UUID=…` is wrong.

The toolkit validates every parameter against a list of known-safe ones
and warns about unknown ones, so a typo such as `nomodset` is caught
before it reaches a real machine.

## 5. System logging — journald vs rsyslog vs logrotate

Three tools, three jobs — they work together, not against each other:

- **journald** (`systemd-journald`) is the *collector*. It gathers log
  messages from the kernel, systemd and services into a binary journal.
  You read it with `journalctl` (for example `journalctl -b -p err`
  shows only errors from this boot, and `journalctl --list-boots`
  lists every recorded boot). Its settings live in
  `/etc/systemd/journald.conf` — in this project, the copy is
  `configs/journald.conf`. The important choice is
  `Storage=persistent`, which keeps logs on disk so boot history
  survives a reboot; without it, logs live in RAM and are lost.
- **rsyslog** is the *file writer*. It takes messages (including ones
  forwarded from journald) and writes them as plain-text files such as
  `/var/log/syslog`. Its rules are "selector → action" pairs, for
  example `kern.*  /var/log/boot-kernel.log` (all kernel messages go to
  that file) and `*.err  /var/log/boot-errors.log` (all errors go to
  that file). The snippet in this project is
  `configs/rsyslog-boot.conf`. Before restarting rsyslog you validate
  with `rsyslogd -N1`.
- **logrotate** is the *housekeeper*. Log files grow forever, so
  logrotate renames them (`boot.log` → `boot.log.1`), compresses the
  old ones, and starts a fresh empty log — so logs never fill the disk.
  Its settings for this project are in `configs/logrotate-boot`
  (weekly rotation, keep 4 copies, compress, and reload rsyslog after
  rotating so it writes to the new file). Test it safely with
  `logrotate -d` (debug mode — it changes nothing).

The toolkit validates all three snippets without installing any of
them (`--validate-configs`).

## 6. Boot troubleshooting — what was simulated and what to do

Four failures were simulated with sample logs in
`sample-boot-failures/` (each log is labelled as a sample written for
this project). The toolkit's `--diagnose` maps each one to a cause, a
GRUB recovery, and a permanent fix. The full table is in `README.md`;
the short version:

| Sample | Failure | One-line recovery |
|---|---|---|
| 01 | Kernel panic — root filesystem not found | Boot the previous kernel; check `root=` at the GRUB menu (`e`) |
| 02 | Black screen — graphics driver fails, gdm fails | Add `nomodeset` at the GRUB menu, Ctrl+X |
| 03 | Filesystem fails to mount — emergency mode | Emergency shell → `fsck` the bad partition; fix `/etc/fstab` |
| 04 | `grub rescue>` — unknown filesystem | `set root=…`, `set prefix=…`, `insmod normal`, `normal`; then reinstall GRUB from a live USB |

General troubleshooting method (the same for any boot failure):
1. **Read the first error** in the log (`journalctl -b -p err`) — the
   first error is usually the cause; later errors are usually effects.
2. **Interrupt the boot** at the GRUB menu (`e` to edit one boot, or
   pick "Advanced options" for an older kernel).
3. **Change one thing at a time** (for example only add `nomodeset`),
   boot, and see if it helps. One-time GRUB edits are safe because the
   next reboot forgets them.
4. **Make the fix permanent only after it works** — edit
   `/etc/default/grub`, run `sudo update-grub`, reboot, verify with
   `cat /proc/cmdline` and `journalctl -b -p err`.
5. **Always have a way back** — a backup (`/etc/default/grub.bak`) and
   a VM snapshot before you change anything.

## 7. System design

```
User
  |
  v
boot_toolkit.sh  (menu or CLI, set -euo pipefail)
  |-- GRUB module      -- validate / generate configs/grub.* (copies only)
  |-- Log analyser     -- count errors/warnings/failed units in any log
  |-- Diagnosis module -- pattern -> cause + GRUB recovery + fix
  |-- Config validator -- journald / rsyslog / logrotate snippets
  |-- Boot history     -- journalctl --list-boots, systemd-analyze (read-only)
  |-- Report generator -- reports/boot-report-<date>.txt + .csv
  |
  v
logs/boot_toolkit.log  (every action)  +  syslog via logger
```

Design choices, and why:

- **Copy-only GRUB work.** The most dangerous part of this project is
  a wrong GRUB change, so the script physically cannot touch the live
  files: it only ever reads/writes paths inside its own folder, and it
  prints the real `update-grub` commands for the user to run in a VM.
- **Validation before generation.** A generated config is validated
  with the same checks as a hand-written one (required keys, no spaces
  around `=`, numeric timeout 0–30, known kernel parameters).
- **Fail-safe logging.** Logging never crashes the script: if the log
  file cannot be written, or `logger` is missing, the action still runs.
- **Graceful degradation.** Missing tools (`logrotate`, `traceroute`,
  GRUB itself on this machine) produce a clear warning and a fallback,
  never a crash — the script was tested on a machine without GRUB or
  logrotate installed.
- **Sample logs are labelled samples.** Nothing in this project pretends
  a written sample is a real boot log.

## 8. Module-wise explanation

| Module (function) | What it does |
|---|---|
| `grub_validate` | Checks a GRUB file: required keys present once, `KEY=value` syntax, timeout 0–30, valid default, known kernel parameters |
| `grub_apply` | Builds a custom config from the sample with `--timeout/--default/--cmdline`, validates it, shows `diff`, prints VM apply commands |
| `analyse_log` | Counts lines/errors/warnings/failed units; lists error lines and boot-outcome lines |
| `diagnose_log` | Matches 6 failure patterns and prints cause + GRUB recovery + permanent fix for each |
| `show_boots` / `show_boot_time` | Read-only `journalctl --list-boots` and `systemd-analyze` |
| `analyse_journal` | Runs the analyser on the last N lines of this boot's journal |
| `validate_journald` / `validate_rsyslog` / `validate_logrotate` | Validate the three config snippets (rsyslog also tries `rsyslogd -N1`) |
| `generate_report` | Full run into `reports/boot-report-<date>.txt` + `.csv` |
| `run_self_test` | 18 built-in tests, safe, exit 0 = all pass |
| `run_demo` / `show_menu` | Guided demo and interactive menu |

## 9. Test cases — expected vs actual

Full verbatim outputs are in `TEST_EVIDENCE.md`. Summary:

| # | Test | Expected | Actual |
|---|---|---|---|
| 1 | `bash -n` syntax check | Clean | Clean |
| 2 | ShellCheck | 0 warnings | 0 warnings |
| 3 | `--self-test` | All pass | **18/18 PASS, exit 0** |
| 4 | `grub_validate` (sample + custom) | Valid | Valid (sample: 1 warning — timeout 0, by design) |
| 5 | `grub_validate` (bad timeout / missing key) | Rejected | Rejected |
| 6 | `grub_apply` (timeout 5, `quiet splash`) | File contains the values | File contains them; diff shows exactly the changed lines |
| 7 | `grub_apply` (timeout 99 / `;` in cmdline) | Rejected | Rejected |
| 8 | Diagnose sample 01–04 | 1 diagnosis each | 1 each |
| 9 | Diagnose a healthy log | No diagnosis | No diagnosis (correct) |
| 10 | Validate journald / rsyslog / logrotate | Valid | Valid |
| 11 | `analyse_log` sample 01 | Counts real errors | 3 error lines (all real kernel lines) |
| 12 | `--boots` | Lists boots | 1 boot listed |
| 13 | `--boot-time` | Shows timing | Startup 1.703 s; slowest service listed |
| 14 | `--report` | Creates .txt + .csv | Created; CSV shows 1 diagnosis per sample |
| 15 | Unknown option `--bogus` | Error + usage, exit 2 | Error + usage, exit 2 |
| 16 | Menu smoke test (self-test → exit) | Exit 0 | Exit 0 |

Four bugs were found by testing and fixed (details in
TEST_EVIDENCE.md §12): the rsyslog rule regex, sample header comments
being counted as errors, a `grep -q` + `pipefail` SIGPIPE failure in
the self-test, and temp-file permissions for `rsyslogd -N1`.

## 10. Conclusion

The toolkit does everything the project statement asks for, without
ever risking the machine it runs on: GRUB is customised and validated
on copies, kernel parameters are explained and checked, journald and
rsyslog are configured as validated snippets with logrotate keeping the
logs under control, and four realistic boot failures are diagnosed
with exact GRUB recovery steps. The honest limits are stated in
§11 — the config was validated, not installed, and no real reboot was
performed — and the VM runbook in `README.md` is the safe next step
for demonstrating the changes live.

## 11. Limitations (honest)

- The GRUB config was validated, never installed (`grub-mkconfig` /
  `update-grub` are not installed on the test machine and it must not
  be rebooted for this project).
- Boot failures were simulated with sample logs; no real boot was broken.
- `logrotate` is not installed here, so only its manual check ran.
- `rsyslogd -N1` refuses config files outside `/etc` in this sandbox;
  the snippet was validated by the manual rule check instead.
- Only 1 boot is recorded in this machine's journal, so `--boots` was
  verified with a single entry.

## 12. Future scope

- Add a `--watch` mode that tails the journal during a boot and alerts
  on new errors.
- Add more diagnosis patterns (disk-full at boot, wrong timezone/clock,
  Secure Boot failures) as more sample logs are collected.
- Generate the report as a PDF alongside the text/CSV versions.
- Add a VM provisioning script (VBoxManage) that creates the test VM,
  copies the configs in, and snapshots before/after — so the runbook
  becomes one command.

## 13. References

- GRUB manual — GNU GRUB documentation (grub.cfg, `/etc/default/grub`).
- `man journalctl`, `man systemd-journald`, `man journald.conf`.
- `man rsyslog.conf`, `man rsyslogd`.
- `man logrotate`.
- Ubuntu Server Guide — boot process and systemd.
- L&T EduTech, Linux Administration, Module-10: Shell Scripting —
  Linux_Project Statement.pdf (Project 5 statement).

## 14. Viva Q&A (likely questions, short answers)

1. **What is GRUB?** The bootloader — a small program that runs after
   BIOS/UEFI, shows a menu, and loads the Linux kernel.
2. **Where is the GRUB config, and what must you do after editing it?**
   `/etc/default/grub`. After editing, run `sudo update-grub` to rebuild
   `/boot/grub/grub.cfg`; editing alone changes nothing.
3. **What does `GRUB_TIMEOUT=0` do, and why is it bad?** The menu never
   shows, so you cannot interrupt a bad boot. Use 10 seconds instead.
4. **What is `nomodeset` and when do you use it?** It stops the kernel
   loading the graphics driver early. Use it first for a black screen.
5. **How do you edit boot options for one boot only?** At the GRUB menu
   press `e`, edit the `linux` line, press Ctrl+X. The change is
   forgotten on the next reboot.
6. **What is the difference between journald and rsyslog?** journald
   collects logs into a binary journal (`journalctl` reads it); rsyslog
   writes logs as plain-text files such as `/var/log/syslog`.
7. **How do you see only errors from the current boot?**
   `journalctl -b -p err`.
8. **What does logrotate do?** It renames old log files, compresses
   them, and starts fresh ones, so logs never fill the disk.
9. **Your system drops to emergency mode. What is the first step?**
   Read the first error (`journalctl -xb`), then fix the cause —
   usually `fsck` on a corrupt filesystem or a bad `/etc/fstab` line.
10. **You see `grub rescue>`. What do you type?** `ls` to find the
    partition with `/boot/grub`, then `set root=…`, `set prefix=…`,
    `insmod normal`, `normal` — then reinstall GRUB from a live USB.
11. **Why did this project not edit the real GRUB config?** Because a
    wrong GRUB change can stop the system booting. All work was done on
    copies and validated; the real change belongs in a VM with a
    snapshot and a backup.
12. **How is a kernel panic different from a failed service?** A kernel
    panic stops everything (no PID 1, no shell); a failed service only
    stops that service, and the system usually keeps booting.
