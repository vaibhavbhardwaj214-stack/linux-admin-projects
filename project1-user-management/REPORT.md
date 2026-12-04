# Project Report — Automating User & Group Management in Linux with a Shell Script

**Course:** L&T EduTech — Linux Administration (Module-10: Shell Scripting)
**Activity:** 2. Shell Scripting – Part 2 — Project 1
**Submitted by:** Vaibhav Bharadwaj (Group G10)
**Date:** December 2026
**Script:** `user_mgmt.sh`, version 1.0.0 (959 lines, Bash)

---

## 1. Aim

To develop a shell script that automates user and group management on a
Linux system — creating, modifying and deleting users and groups, managing
passwords and password policies, controlling file permissions, and keeping
a complete audit trail through logs and activity reports — so that routine
system-administration work becomes faster, repeatable, and less prone to
human error.

## 2. Objectives

1. Automate user and group creation, modification and deletion using
   `useradd`, `groupadd`, `usermod` and `userdel`.
2. Manage passwords securely — setting them without ever displaying,
   storing or logging the password value.
3. Enforce password policies (expiry, warning period, inactivity lockout)
   using `chage`, and support locking/unlocking accounts.
4. Manage file ownership and permissions with `chown` and `chmod`, with
   safeguards against dangerous operations.
5. Log every action to syslog and to a local log file for auditing.
6. Generate user-activity reports (text and CSV) from live system data
   (`who`, `last`, `chage`, `passwd`).
7. Provide both a menu-driven interface (for interactive use and
   demonstration) and command-line flags (for scripting).
8. Handle errors gracefully: validate all input before changing anything,
   refuse unsafe operations, and never crash because an optional feature
   (e.g. email) is unavailable.
9. Provide a dry-run/demo mode so the script can be shown and tested
   without root privileges and without changing the system.

## 3. Tools & Technologies Used

| Tool | Purpose |
|---|---|
| Ubuntu Linux (on VirtualBox) | Development and test environment |
| GNU Bash 5.2 | Scripting language |
| `useradd`, `groupadd`, `usermod`, `userdel` | User/group account operations |
| `passwd`, `chpasswd`, `chage` | Password setting, status, and ageing policy |
| `chmod`, `chown` | File permissions and ownership |
| `logger` | Writing audit entries to syslog |
| `who`, `last` | Currently logged-in users and login history |
| `awk`, `grep`, `getent`, `id` | Reading and filtering system account data |
| ShellCheck 0.9.0 | Static analysis of the script |
| `bash -n` | Syntax checking |

## 4. System Design

### 4.1 How the script is organised

The script is divided into layers, so each part can be understood and
tested on its own:

```
user_mgmt.sh
├── Configuration      — version, log file, report directory, colours
├── Logging            — log_action() → local file + syslog; notify_admin()
├── Helpers            — info/success/warn/error, require_root, run_cmd(),
│                        validation (valid_username, valid_octal, is_number)
├── Core operations    — create_user, create_group, add_user_to_group,
│                        modify_user, delete_user, lock/unlock_user,
│                        set_password, set_password_policy, set_permissions
├── Read-only ops     — list_users, list_groups, generate_report
├── Safe modes         — run_demo() (dry-run), run_self_test()
├── Menu               — show_menu(), menu_loop()
└── CLI / main()       — argument parsing, then dispatch to one action
```

### 4.2 Flow of a typical operation

```
User (menu or CLI flag)
   │
   ▼
Input validation  ──► invalid? ──► clear error message, exit 1, NOTHING changed
   │ valid
   ▼
Root check (mutating commands only)
   │
   ▼
run_cmd() executes the system command
   │   (in --demo / --dry-run it only PRINTS the command)
   ▼
Log the outcome (local log file + syslog, with timestamp/actor/result)
   │
   ▼
Email notification attempted (logged as SKIPPED if no mail program exists)
```

### 4.3 Key design decisions (and why)

- **`set -euo pipefail`.** The script stops at the first error instead of
  continuing after a half-finished change. A script that silently carries
  on after `useradd` fails is worse than one that stops.
- **One choke-point for changes (`run_cmd`).** Every system-changing
  command passes through a single function. That is what makes dry-run
  mode trustworthy: the demo prints the *exact* command that would run,
  not a description of it.
- **Validate before you act.** Usernames, group names, octal modes and
  numbers are checked with patterns before any system command runs, so a
  typo or an injected string such as `bob; rm -rf /` is rejected up front.
- **Log twice.** Syslog (via `logger -t user_mgmt`) and a local file
  (`/var/log/user_mgmt.log`). If one destination is lost, the other
  still holds the audit trail.
- **Passwords never touch a log, a command line, or the screen.** The
  password is read with `read -rs` (input hidden), compared in memory,
  and handed to `chpasswd` through stdin. It never appears in `ps`
  output, in shell history, or in any log file, and it is cleared from
  memory immediately after use.
- **Idempotent operations.** Creating a user or group that already exists
  prints a warning and exits 0 instead of failing. Running the same
  script twice therefore cannot create duplicates.
- **Safety guards.** The script refuses to delete `root`, refuses to
  delete your own account, and refuses to `chmod`/`chown` system paths
  such as `/`, `/etc`, `/usr` and `/boot`.
- **Graceful degradation.** Email notification is attempted with `mail`,
  then `sendmail`; if neither exists, the event is logged as
  `EMAIL_SKIPPED` and the admin task still completes. A missing optional
  feature must never fail a required task.

## 5. Module-wise Explanation

### Module 1 — User Management
`create_user` (with `-m` home directory, `-s` shell, `-c` full name),
`modify_user` (shell/full name via `usermod`), `delete_user`
(`userdel`, with optional `-r` to remove the home directory), and
`lock_user`/`unlock_user` (`usermod -L`/`-U`). New accounts are created
*without* a password, so they stay locked until `set_password` is used —
an account must never be usable before its owner sets a password.

### Module 2 — Group Management
`create_group` (`groupadd`) and `add_user_to_group` (`usermod -aG`).
The `-a` (append) flag matters: plain `usermod -G` would silently remove
the user from all their other groups.

### Module 3 — Password Management & Policy
`set_password` reads the password twice with echo disabled and applies it
with `chpasswd`. `set_password_policy` enforces ageing with `chage -m`
(minimum days), `-M` (maximum validity), `-W` (warning days) and `-I`
(days after expiry before the account is disabled), and rejects
inconsistent values such as minimum > maximum.

### Module 4 — Permissions & Access Control
`set_permissions` validates that the path exists, that the mode is a
valid octal number (e.g. `750`, `0640`), and that the path is not a
system directory, then applies `chown` (optional owner/group) and
`chmod`.

### Module 5 — Logging
`log_action` writes one line per action in a fixed format —
`timestamp | actor=... | action=... | target=... | result=... | details=...`
— to the local log file and to syslog. In dry-run mode the result is
recorded as `DRY-RUN`, never `SUCCESS`, so the audit trail never claims
something happened when it was only previewed.

### Module 6 — Reporting
`generate_report` builds two files from live system data: a text report
(users, group membership, `passwd -S` lock status, `chage -l` expiry,
`who`, `last -n 20`, and the last 30 lines of the script log) and a CSV
with one row per user (`username,uid,gid,home,shell,groups,
account_status,password_expires`) that opens directly in a spreadsheet.

### Module 7 — Interface (menu + CLI)
The menu (options 1–15) is for interactive use and demonstration; the
CLI flags (`--create-user`, `--set-policy`, `--report`, …) do one action
per run for scripting. `--demo` runs a complete scenario in dry-run mode
and `--self-test` runs 30 non-destructive checks.

## 6. Testing

Full evidence with real command output is in `TEST_EVIDENCE.md`.
Summary of what was tested on a real Linux machine as root:

| Area | Tests | Result |
|---|---|---|
| Static checks | `bash -n`, ShellCheck (2 warnings found and fixed) | Clean |
| Help / version | `--help`, `--version` | Pass |
| Self-test | 30 checks (commands, validation, log write, report, dry-run) | All PASS, exit 0 |
| Demo mode | Full scenario, verified nothing was created | Pass, exit 0 |
| Real operations | Create/modify/delete user & group, policy, password, lock/unlock, permissions | All verified with `id` / `chage -l` / `passwd -S` / `ls -ld` |
| Error cases | Bad username, missing group, min > max, bad mode `888`, `chmod` on `/etc`, delete `root`, unknown option | All correctly rejected (exit 1) |
| Idempotency | Re-creating an existing user/group | Warning, exit 0 |
| Non-root use | Run as `nobody` | Mutating commands blocked; listing works |
| Logging | Local log + `journalctl -t user_mgmt` | Entries present in both |
| Reporting | Text + CSV from a real scenario (locked user, expiry date) | Pass |
| Cleanup | All test users/groups removed afterwards | Verified |

Two bugs were found *by* testing and fixed (see `TEST_EVIDENCE.md` §4):
the demo failed midway because existence checks were too strict in
dry-run mode, and a failed log redirection leaked a stray error message
for non-root users. Both were fixed and re-tested green.

## 7. Sample Output

Report generated by the script (from `sample-report.txt`):

```
============================================================
  USER ACTIVITY REPORT
============================================================
Generated : 2026-12-03 16:02:34 UTC
Host      : htch-runtime
Generated by: root via user_mgmt.sh v1.0.0

--- 1. Users on this system --------------------------------
root                 UID=0      GID=0      home=/root shell=/bin/bash
sampleuser           UID=1000   GID=1001   home=/home/sampleuser shell=/bin/bash
```

CSV (`sample-report.csv`):

```
username,uid,gid,home,shell,groups,account_status,password_expires
root,0,0,/root,/bin/bash,root,L,never
sampleuser,1000,1001,/home/sampleuser,/bin/bash,sampleuser;demogrp,L,Mar03,2027
```

Log line format (`/var/log/user_mgmt.log`):

```
2026-12-03 16:01:53 | actor=root | action=CREATE_GROUP | target=p1team | result=SUCCESS | details=
```

## 8. Conclusion

The script meets every point of the project statement: it automates user
and group creation, modification and deletion; manages passwords and
enforces password policies; controls file permissions; logs every action
to syslog and a local file; and generates user-activity reports in text
and CSV form. It adds the professional touches a real administrator
expects — input validation, idempotent operations, safety guards, a
dry-run demo mode, and a self-test — and every feature was tested on a
real Linux system, with the evidence preserved in `TEST_EVIDENCE.md`.
The main lesson from building it is that the safety code (validation,
logging, dry-run) is most of the work: the `useradd` call itself is one
line; making sure it runs only when it should, and proving afterwards
that it ran, is the real project.

## 9. Future Scope

1. **Bulk import** — create many users at once from a CSV file.
2. **Real email delivery** — configure `mailutils`/Postfix so
   notifications actually reach the admin.
3. **Account expiry** — set account expiry dates with `chage -E` and
   report accounts expiring in the next 7 days.
4. **Backups before deletion** — archive a user's home directory before
   `userdel -r` removes it.
5. **Configuration file** — move defaults (log path, admin email,
   default policy) into `/etc/user_mgmt.conf`.
6. **Scheduled reports** — a weekly report via `cron` mailed to the admin.
7. **Sudoers management** — safely grant/revoke `sudo` access with
   `visudo`-checked rules.

## 10. References

1. L&T EduTech — Linux Administration, Module-10: Shell Scripting,
   Activity "2. Shell Scripting – Part 2", Project 1 statement.
2. `man useradd`, `man usermod`, `man userdel`, `man groupadd`,
   `man chage`, `man passwd`, `man chmod`, `man chown` (Ubuntu man pages).
3. GNU Bash manual — https://www.gnu.org/software/bash/manual/
4. ShellCheck — https://www.shellcheck.net/
5. The Linux Documentation Project, System Administrator's Guide —
   user account management.

---

## Appendix A — Viva Q&A (likely questions and short answers)

**Q1. What does your script do, in one line?**
It automates Linux user and group administration — creating, modifying
and deleting users/groups, managing passwords and policies, setting file
permissions — and logs every action and generates activity reports.

**Q2. Why did you use `set -euo pipefail`?**
So the script fails fast: `-e` stops on the first failed command,
`-u` treats an unset variable as an error, and `-o pipefail` makes a
pipeline fail if any part of it fails. Without it, the script could
silently continue after a half-finished change.

**Q3. What is the difference between `useradd` and `adduser`?**
`useradd` is the low-level system command; `adduser` is a friendlier
Debian/Ubuntu wrapper around it. The script uses `useradd` because it
behaves the same on every Linux distribution and is script-friendly.

**Q4. How does the script keep passwords safe?**
Three ways: the password is typed with echo off (`read -rs`) so nobody
can see it; it is passed to `chpasswd` through stdin, so it never
appears in the command line or `ps` output; and it is never written to
any log — only the fact *that* the password changed is logged.

**Q5. What does `chage` do, and what do `-m`, `-M`, `-W`, `-I` mean?**
`chage` controls password ageing. `-m` = minimum days between password
changes, `-M` = maximum days a password stays valid, `-W` = how many
days before expiry the user is warned, `-I` = days after expiry before
the account is disabled.

**Q6. Why log to both syslog and a local file?**
Redundancy. If the local log file is deleted or the disk fills up, the
syslog/journal copy survives, and vice versa. `logger -t user_mgmt`
tags entries so they can be found with `journalctl -t user_mgmt`.

**Q7. What is dry-run mode, and why does it matter?**
With `--demo` or `--dry-run`, the script prints the exact commands it
*would* run instead of running them. It lets you demonstrate and test
the script without root and without any risk of breaking the system.

**Q8. How is `usermod -aG` different from `usermod -G`?**
`-G` *replaces* the user's supplementary groups; `-aG` *appends* the
new group and keeps the existing ones. Using `-G` by mistake would
silently remove the user from all their other groups.

**Q9. Why is creating an existing user not an error in your script?**
Idempotency: running the same command twice should be safe. The script
warns and exits 0, so an automation run that repeats a step does not
fail or create duplicates.

**Q10. What happens if the `mail` command is not installed?**
The notification function logs `EMAIL_SKIPPED` and the admin task still
completes. Email is a nice-to-have; a missing mail program must never
fail a user-creation task.

**Q11. How does the report get its data?**
From live system sources, not from stored copies: `/etc/passwd` for
users, `passwd -S` for lock status, `chage -l` for expiry, `who` for
current sessions, `last` for login history, and the script's own log
for recent admin actions.

**Q12. Why does the script refuse to `chmod /etc`?**
Because a wrong permission change on a system directory can break the
whole system (for example, locking root out of its own configuration).
The guard trades a little flexibility for safety — a deliberate design
choice.

**Q13. What is the difference between locking an account and deleting it?**
Locking (`usermod -L`) disables login but keeps the account, home
directory and files, so it can be unlocked later. Deleting (`userdel`)
removes the account, and with `-r` also the home directory — that data
is gone for good.

**Q14. What would you add next?**
Bulk user import from a CSV file, real email delivery via a configured
mail server, and a weekly scheduled report through `cron`.
