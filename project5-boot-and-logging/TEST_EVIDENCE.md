# Project 5 — Test Evidence (real outputs only)

Project: Linux Boot Process & System Logging Toolkit (`boot_toolkit.sh`, v1.0.0, 798 lines).
Date: 4 Dec 2026. Machine: this Linux machine (bash 5.2.21, Ubuntu-based, running as root).
Every block below is the verbatim output of a command that was actually run.
Nothing here is typed from memory and no test is claimed that was not run.

## 1. Syntax check — `bash -n`
```
SYNTAX OK
```

## 2. ShellCheck — `shellcheck -S warning boot_toolkit.sh`
```
ShellCheck - shell script analysis tool
SHELLCHECK: 0 warnings
```
One syntax error was found during development and fixed before this run: a `[[ =~ ]]` pattern containing a bare `;` broke parsing — the regex was moved into a variable (see §12, bug 1 is a different, later bug in the same area). ShellCheck itself reported 0 warnings on the final script.

## 3. Version — `./boot_toolkit.sh --version`
```
boot_toolkit.sh version 1.0.0
```

## 4. Self-test — `./boot_toolkit.sh --self-test` (18 tests)
```

============================================================
Self-test (safe — no system changes)
============================================================
[PASS] TEST PASS: grub_validate(sample)
[PASS] TEST PASS: grub_validate(custom)
[PASS] TEST PASS: grub_validate(rejects bad timeout)
[PASS] TEST PASS: grub_validate(rejects missing GRUB_TIMEOUT)
[PASS] TEST PASS: grub_apply(timeout 5, default 0)
[PASS] TEST PASS: grub_apply(rejects timeout 99)
[PASS] TEST PASS: grub_apply(rejects ; in cmdline)
[PASS] TEST PASS: generated GRUB file contains requested values
[PASS] TEST PASS: diagnose(01-kernel-panic-root-not-found.log)
[PASS] TEST PASS: diagnose(02-graphics-black-screen.log)
[PASS] TEST PASS: diagnose(03-filesystem-emergency-mode.log)
[PASS] TEST PASS: diagnose(04-grub-rescue-unknown-filesystem.log)
[PASS] TEST PASS: diagnose(healthy log finds nothing)
[PASS] TEST PASS: validate_journald
[PASS] TEST PASS: validate_rsyslog
[PASS] TEST PASS: validate_logrotate
[PASS] TEST PASS: analyse_log counts errors in sample 01
[PASS] TEST PASS: generate_report creates .txt and .csv

Self-test result: 18 passed, 0 failed.
exit=0
```

## 5. GRUB generation — `./boot_toolkit.sh --grub-apply --timeout 10 --default 0 --cmdline "quiet splash nomodeset"`
```

============================================================
GRUB customisation (COPY ONLY — nothing installed)
============================================================
[INFO] Base file : /home/hatch/workspace/linux-projects/project5-boot-and-logging/configs/grub.sample
[INFO] Output    : /tmp/ev/grub-custom-out
[INFO] Changes   : GRUB_TIMEOUT=10, GRUB_DEFAULT=0
[INFO]             GRUB_CMDLINE_LINUX_DEFAULT="quiet splash nomodeset", GRUB_TIMEOUT_STYLE=menu
[PASS] Custom GRUB config written to: /tmp/ev/grub-custom-out

--- diff: sample -> custom ---
--- /home/hatch/workspace/linux-projects/project5-boot-and-logging/configs/grub.sample	2026-12-04 15:18:15.897892181 +0000
+++ /tmp/ev/grub-custom-out	2026-12-04 15:22:49.147723233 +0000
@@ -15,18 +15,18 @@
 
 # GRUB_TIMEOUT_STYLE: hidden = no menu shown unless you hold Shift/Esc.
 # menu = always show the menu. countdown = show a countdown.
-GRUB_TIMEOUT_STYLE=hidden
+GRUB_TIMEOUT_STYLE=menu
 
 # GRUB_TIMEOUT: seconds the menu waits before booting the default entry.
 # 0 boots immediately (bad for troubleshooting — you cannot interrupt it).
-GRUB_TIMEOUT=0
+GRUB_TIMEOUT=10
 
 # GRUB_DISTRIBUTOR: name shown in the menu (Ubuntu, Debian, ...).
 GRUB_DISTRIBUTOR=`lsb_release -i -s 2> /dev/null || echo Debian`
 
 # GRUB_CMDLINE_LINUX_DEFAULT: kernel parameters for a NORMAL boot.
 # quiet = hide most kernel messages. splash = show the boot splash screen.
-GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"
+GRUB_CMDLINE_LINUX_DEFAULT="quiet splash nomodeset"
 
 # GRUB_CMDLINE_LINUX: kernel parameters for EVERY boot, including recovery.
 # Empty here means "add nothing extra".
--- end of diff ---

[INFO] Validating GRUB config: /tmp/ev/grub-custom-out
[PASS] GRUB config is VALID: /tmp/ev/grub-custom-out (0 warning(s))

TO APPLY THIS FOR REAL (in a VirtualBox VM only — see README.md):
  1. cp /tmp/ev/grub-custom-out /etc/default/grub      # inside the VM, after backing up
     (backup first: sudo cp /etc/default/grub /etc/default/grub.bak)
  2. sudo update-grub                     # or: sudo grub-mkconfig -o /boot/grub/grub.cfg
  3. sudo reboot                          # menu should show for 10 seconds
  To undo: sudo cp /etc/default/grub.bak /etc/default/grub && sudo update-grub
exit=0
```
The diff between the sample and the generated custom config:
```
--- configs/grub.sample	2026-12-04 15:18:15.897892181 +0000
+++ configs/grub.custom	2026-12-04 15:22:30.544084013 +0000
@@ -15,18 +15,18 @@
 
 # GRUB_TIMEOUT_STYLE: hidden = no menu shown unless you hold Shift/Esc.
 # menu = always show the menu. countdown = show a countdown.
-GRUB_TIMEOUT_STYLE=hidden
+GRUB_TIMEOUT_STYLE=menu
 
 # GRUB_TIMEOUT: seconds the menu waits before booting the default entry.
 # 0 boots immediately (bad for troubleshooting — you cannot interrupt it).
-GRUB_TIMEOUT=0
+GRUB_TIMEOUT=10
 
 # GRUB_DISTRIBUTOR: name shown in the menu (Ubuntu, Debian, ...).
 GRUB_DISTRIBUTOR=`lsb_release -i -s 2> /dev/null || echo Debian`
 
 # GRUB_CMDLINE_LINUX_DEFAULT: kernel parameters for a NORMAL boot.
 # quiet = hide most kernel messages. splash = show the boot splash screen.
-GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"
+GRUB_CMDLINE_LINUX_DEFAULT="quiet splash nomodeset"
 
 # GRUB_CMDLINE_LINUX: kernel parameters for EVERY boot, including recovery.
 # Empty here means "add nothing extra".
```

## 6. Logging-config validation — `./boot_toolkit.sh --validate-configs`
```

============================================================
Validating logging configs (copies only — nothing installed)
============================================================
[INFO] Validating journald snippet: /home/hatch/workspace/linux-projects/project5-boot-and-logging/configs/journald.conf
[PASS] journald snippet is VALID
[INFO] Validating rsyslog snippet: /home/hatch/workspace/linux-projects/project5-boot-and-logging/configs/rsyslog-boot.conf
[WARN] rsyslogd -N1 cannot open files outside /etc on this machine (sandbox restriction); tool check skipped, manual check stands
[PASS] rsyslog snippet is VALID
[INFO] Validating logrotate snippet: /home/hatch/workspace/linux-projects/project5-boot-and-logging/configs/logrotate-boot
[WARN] logrotate is not installed on this machine — only the manual check ran
[PASS] logrotate snippet is VALID

[PASS] All 3 logging configs are VALID
exit=0
```
Note the rsyslog line: `rsyslogd -N1` cannot open config files outside `/etc` on this machine (proven separately — it validates `/etc/rsyslog.conf` fine but refuses any other path, even a world-readable one). That is a sandbox restriction, not a snippet error; the manual rule check is authoritative here and it passed.

## 7. Diagnosis, sample 01 (kernel panic) — `./boot_toolkit.sh --diagnose sample-boot-failures/01-kernel-panic-root-not-found.log`
```

============================================================
Boot-failure diagnosis: sample-boot-failures/01-kernel-panic-root-not-found.log
============================================================
------------------------------------------------------------
DIAGNOSIS 1: Kernel panic — root filesystem not found
  Likely cause   : The kernel cannot find the root filesystem: wrong root= parameter, a missing/corrupt initramfs, or the disk was not detected.
  GRUB recovery  : At the GRUB menu press 'e', check the linux line (root=UUID=...), try root=/dev/sda2 instead of the UUID, or boot the previous kernel from 'Advanced options'. Remove any bad parameter you added last time.
  Permanent fix  : Boot a live USB, run blkid to get the real UUID, fix root= in /etc/default/grub, rebuild the initramfs (sudo update-initramfs -u) and run sudo update-grub.
------------------------------------------------------------
Diagnoses made: 1
NOTE: this is a SIMULATED diagnosis from a sample log. No boot was
changed. Apply the recovery steps in a VM, never on a live system
you cannot afford to lose.
exit=0
```

## 8. Diagnosis, sample 04 (GRUB rescue) — `./boot_toolkit.sh --diagnose sample-boot-failures/04-grub-rescue-unknown-filesystem.log`
```

============================================================
Boot-failure diagnosis: sample-boot-failures/04-grub-rescue-unknown-filesystem.log
============================================================
------------------------------------------------------------
DIAGNOSIS 1: GRUB rescue — unknown filesystem / GRUB cannot find its files
  Likely cause   : GRUB cannot read the partition it was told to use: the partition was resized/deleted, or grub.cfg / the boot partition is damaged.
  GRUB recovery  : At the grub rescue> prompt: ls to list disks, set root=(hd0,msdos2) and prefix=(hd0,msdos2)/boot/grub for the partition that contains /boot/grub, then insmod normal and normal to reach the menu.
  Permanent fix  : Boot a live USB, mount the root partition, reinstall GRUB (sudo grub-install /dev/sda) and rebuild the config (sudo update-grub).
------------------------------------------------------------
Diagnoses made: 1
NOTE: this is a SIMULATED diagnosis from a sample log. No boot was
changed. Apply the recovery steps in a VM, never on a live system
you cannot afford to lose.
exit=0
```
Samples 02 (black screen) and 03 (emergency mode) each also produced exactly 1 diagnosis — see the self-test (§4) and the full report (`sample-report.txt`).

## 9. Real boot history — `./boot_toolkit.sh --boots` and `--boot-time`
```

============================================================
Recorded boots (read-only)
============================================================
IDX BOOT ID                          FIRST ENTRY                 LAST ENTRY
  0 d6fea8d050144ea08d4ff385ca115223 Fri 2026-12-04 13:47:37 UTC Fri 2026-12-04 15:22:49 UTC
[PASS] Boot history listed above (newest last). Each boot ID can be inspected with: journalctl -b <ID> -p err
exit=0
```
```

============================================================
Boot timing (read-only)
============================================================
Startup finished in 1.703s (userspace) 
default.target reached after 112ms in userspace.

1.169s hatch-ca-trust.service
 824ms ldconfig.service
 170ms home-assistant-ensure.service
  77ms hatch-git-guard.service
  62ms systemd-tmpfiles-setup.service
  41ms keyboard-setup.service
  31ms systemd-journald.service
  26ms systemd-journal-catalog-update.service
  15ms systemd-sysctl.service
  13ms systemd-journal-flush.service
[PASS] Boot timing shown above. Slowest services are listed first.
exit=0
```

## 10. Log analysis, sample 02 — `./boot_toolkit.sh --analyse-log sample-boot-failures/02-graphics-black-screen.log`
```

============================================================
Boot-log analysis: sample-boot-failures/02-graphics-black-screen.log
============================================================
Total lines        : 13
Error/failure lines: 7
Warning lines      : 0
Failed units/jobs  : 3

--- failed units / jobs ---
[    3.915220] gdm[1024]: Gdm: Failed to start display server: no screens found
[    3.915380] systemd[1]: Failed to start GNOME Display Manager.
[    3.915500] systemd[1]: Failed to start GNOME Display Manager.

--- error lines (first 10) ---
[    2.104512] nouveau 0000:01:00.0: DRM: failed to create kernel channel, -22
[    2.104588] nouveau 0000:01:00.0: DRM: failed to initialise sync, -22
[    2.104601] [drm] *ERROR* [drm] failed to load kernel module
[    3.915220] gdm[1024]: Gdm: Failed to start display server: no screens found
[    3.915340] systemd[1]: gdm.service: Failed with result 'exit-code'.
[    3.915380] systemd[1]: Failed to start GNOME Display Manager.
[    3.915500] systemd[1]: Failed to start GNOME Display Manager.

--- boot outcome lines ---
[    4.102000] systemd[1]: Reached target Graphical Interface.

[WARN] This log contains 7 error/failure line(s). Run --diagnose for the fix.
exit=0
```

## 11. Error handling — unknown option `./boot_toolkit.sh --bogus` (first lines only; full help follows in the real output)
```
[FAIL] Unknown option: --bogus
boot_toolkit.sh — Linux Boot Process & System Logging Toolkit (Project 5)

exit=2
```

## 12. Bugs found by testing (all fixed and re-tested)

1. **rsyslog rule regex** — the validator required a `;` after `facility.priority`, so valid rules such as `kern.*  /var/log/boot-kernel.log` were wrongly rejected. Fixed: the regex now accepts `;`, `,` or whitespace after the selector. Re-test: §6 passes.
2. **Sample-log header comments counted as errors** — the `# SAMPLE LOG … Kernel panic …` header lines were counted as error lines and printed as error lines. Fixed: analysis and diagnosis now run on the log body only (`grep -v '^#'`). Re-test: sample 01 now reports 3 error lines, all real kernel lines (§10 in the earlier run; self-test §4 passes).
3. **`grep -q` + `set -o pipefail` + SIGPIPE** — the self-test piped `analyse_log` into `grep -q`; grep exits as soon as it matches, the producer dies with SIGPIPE (exit 141), and `pipefail` fails the whole pipeline even though grep matched. Fixed: the test captures output to a file first, then greps the file. Re-test: self-test 18/18 (§4).
4. **rsyslogd temp-config permissions** — the first version created the check config with `mktemp` (mode 700/600); rsyslogd drops privileges to read it. Fixed with `chmod 755`/`644`. The remaining refusal is the sandbox restriction in §6, not a file-permission problem.

## 13. Safety proof — the host boot configuration was NOT changed
```
$ ls -l /etc/default/grub
ls: cannot access '/etc/default/grub': No such file or directory
$ ls -l /boot/grub/grub.cfg
ls: cannot access '/boot/grub/grub.cfg': No such file or directory
$ systemctl status rsyslog (NOT restarted by this project — check only)
inactive
```
No `/etc/default/grub` exists on this machine and none was created; no `grub-mkconfig`, `update-grub`, `grub-install`, or service restart was run by this project. The only files written are inside `~/workspace/linux-projects/project5-boot-and-logging/` (plus the toolkit's own log in its `logs/` folder).

## 14. What could NOT be tested on this machine (honest limits)

- **Applying the GRUB config for real** — no GRUB is installed here (`grub-mkconfig`/`update-grub` not present) and this is not a VM that may be rebooted. The generated config was validated (syntax + values + diff) but never installed. Follow the VM runbook in README.md.
- **An actual reboot / boot-failure recovery** — boot failures were simulated with sample logs only. The recovery steps were verified against the documented GRUB rescue procedure, not by breaking a real boot.
- **`logrotate -d`** — `logrotate` is not installed here, so only the manual config check ran (braces, `rotate N`, frequency, `postrotate`/`endscript`).
- **`rsyslogd -N1` on the snippet** — see §6: the tool refuses files outside `/etc` in this sandbox. The snippet was validated by the manual rule check and by reading it against rsyslog syntax.
- **A real multi-boot journal** — `journalctl --list-boots` shows only 1 boot on this machine (it is a container/VM that is rarely rebooted), so `--boots` was verified with 1 entry, not many.
- **journald restart** — the journald snippet was validated, never installed or applied; `systemd-journald` was not restarted.
- **Interactive menu, full run** — the menu was smoke-tested (self-test → exit 0); a human typing through every menu option was not tested.

