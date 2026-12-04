# TEST EVIDENCE — Project 1: User & Group Management (`user_mgmt.sh` v1.0.0)

> Every output below is pasted from a real run on this machine. Nothing is
> invented. Where a test exposed a bug, the bug, the fix and the re-test are
> recorded too — that is part of the evidence.

**Test date:** 3 December 2026
**Machine:** Linux container, hostname `htch-runtime`
**Shell:** GNU bash 5.2.21
**Test account:** `root` (uid 0) — so real user/group operations could be
tested for real, not just in demo mode. All test users and groups were
deleted afterwards (see §8).
**Static analysis:** ShellCheck 0.9.0 (installed for this test with
`apt-get install -y shellcheck`)

---

## 1. Syntax check and ShellCheck

```
$ bash -n user_mgmt.sh && echo "SYNTAX OK"
SYNTAX OK

$ shellcheck -S warning user_mgmt.sh && echo "SHELLCHECK CLEAN"
SHELLCHECK CLEAN
```

First run actually reported **2 warnings**, both fixed before the final run:

- `SC2034: BOLD appears unused` — the unused colour variable was removed.
- `SC2120: require_root references arguments, but none are ever passed` —
  the function was changed to a fixed message instead of using `$*`.

Re-run after the fixes: **clean, zero warnings**.

## 2. `--help` and `--version`

```
$ ./user_mgmt.sh --help
Usage: user_mgmt.sh [OPTIONS]

Interactive mode (no options):
  sudo ./user_mgmt.sh            Open the menu-driven interface.

Non-interactive commands (for scripts and demos):
  --create-user USER [--fullname NAME] [--shell SHELL]
  --create-group GROUP
  --add-to-group USER GROUP
  --modify-user USER [--new-shell SHELL] [--new-name NAME]
  --delete-user USER [--remove-home]
  --lock-user USER
  --unlock-user USER
  --set-password USER            (prompts twice, input hidden)
  --set-policy USER --min-days N --max-days N --warn-days N --inactive-days N
  --set-permissions PATH --mode OCTAL [--owner USER] [--group GROUP]
  --list-users
  --list-groups
  --report [--output-dir DIR]    Write text + CSV activity report.

Safe / diagnostic modes (no root needed, change nothing):
  --demo                         Full scenario in dry-run mode.
  --dry-run                      Preview only; combine with any command.
  --self-test                    Non-destructive checks; exit code 0 = pass.
  --help                         Show this help.
  --version                      Show the version.
...
$ ./user_mgmt.sh --version
user_mgmt.sh version 1.0.0
```

Result: **PASS** (exit 0).

## 3. `--self-test` (30 non-destructive checks)

```
$ ./user_mgmt.sh --self-test
Running self-test (non-destructive) ...
----------------------------------------
PASS bash version >= 4
PASS required command: useradd
PASS required command: groupadd
PASS required command: usermod
PASS required command: userdel
PASS required command: chage
PASS required command: logger
PASS required command: passwd
PASS required command: chpasswd
PASS required command: who
PASS required command: last
PASS valid username accepted: alice
PASS valid username accepted: user_01
PASS invalid username rejected: Alice (uppercase)
PASS invalid username rejected: 1bob (starts with digit)
PASS invalid username rejected: 'bob; rm -rf /' (injection)
PASS invalid username rejected: empty
PASS valid octal accepted: 755
PASS valid octal accepted: 0640
PASS invalid octal rejected: 888
PASS invalid octal rejected: abc
PASS number check accepts 90
PASS number check rejects 9x
PASS root account exists
PASS nonsense user does not exist
PASS root group exists
PASS nonsense group does not exist
PASS log file is writable (/var/log/user_mgmt.log)
PASS report generation produces non-empty .txt and .csv
PASS dry-run creates nothing on the system
----------------------------------------
[OK] Self-test passed: all checks OK.
```

Exit code **0**. Result: **PASS**.

## 4. `--demo` (dry-run — changes nothing)

```
$ ./user_mgmt.sh --demo
============================================================
  DEMO MODE — nothing on this system will be changed.
  Every line below shows the exact command that WOULD run.
============================================================
[LOG] 2026-12-03 16:01:49 | actor=root | action=DEMO_START | target=- | result=SUCCESS | details=dry-run demonstration
[DRY-RUN] Creating group 'devteam' — would run: groupadd devteam
[LOG] ... | action=CREATE_GROUP | target=devteam | result=DRY-RUN | details=
[OK] Group 'devteam' created. (dry-run preview — not actually done)
[DRY-RUN] Creating user 'demo_user' — would run: useradd -m -s /bin/bash -c Demo User demo_user
[LOG] ... | action=CREATE_USER | target=demo_user | result=DRY-RUN | details=shell=/bin/bash
[OK] User 'demo_user' created (account locked until a password is set). (dry-run preview — not actually done)
[DRY-RUN] Adding user 'demo_user' to group 'devteam' — would run: usermod -aG devteam demo_user
[DRY-RUN] Setting password policy for 'demo_user' (min=1 max=90 warn=7 inactive=30) — would run: chage -m 1 -M 90 -W 7 -I 30 demo_user
[DRY-RUN] Set password for demo_user — would run: echo "demo_user:********" | chpasswd (password never shown)
[DRY-RUN] Changing owner of '/tmp/demo_project' to demo_user:devteam — would run: chown demo_user:devteam /tmp/demo_project
[DRY-RUN] Setting permissions of '/tmp/demo_project' to 750 — would run: chmod 750 /tmp/demo_project
[DRY-RUN] Locking account 'demo_user' — would run: usermod -L demo_user
[DRY-RUN] Unlocking account 'demo_user' — would run: usermod -U demo_user
[DRY-RUN] Deleting user 'demo_user' and home directory — would run: userdel -r demo_user
[INFO] Demo scenario complete. Generating a (real, read-only) report from live data:
[OK] Report written:
  Text: ./reports/user_activity_report_20261203_160149.txt
  CSV : ./reports/user_activity_report_20261203_160149.csv
============================================================
[OK] Demo finished — no users, groups or files were changed.
```

Exit code **0**. Verification afterwards:

```
$ id demo_user
id: 'demo_user': no such user
$ getent group devteam
(no output — group was never created)
```

Result: **PASS** — full scenario previewed, nothing created.

### Bug found by this test (fixed, then re-tested)

The **first** `--demo` run failed halfway:

```
[ERROR] User 'demo_user' does not exist.
DEMO_EXIT=1
```

Cause: `add_user_to_group` demanded that `demo_user` really exist, but in
dry-run mode the earlier "create" step had only been previewed. Fix:
`must_exist_user` / `must_exist_group` helpers that skip the existence
check in dry-run mode (real mode is still strict), plus `result_status`
and `done_msg` helpers so dry-run log lines and messages say `DRY-RUN`
instead of claiming `SUCCESS`. The same first run also exposed that
dry-run actions were logged as `SUCCESS` in `/var/log/user_mgmt.log`
(those early lines are still visible in the log file — see §7). After
the fix the demo ran end-to-end with exit 0, and `--self-test` was
re-run green.

A second, smaller bug was found by the non-root test: a failed log-file
redirection printed a stray `Permission denied` line, because the shell
reports a failed `>>` redirection itself and plain `2>/dev/null` on the
`echo` does not hide it. Fix: `{ echo ... >> "$LOG_FILE"; } 2>/dev/null`,
and a fallback chain for the log file (`/var/log` → `./logs/` →
`$TMPDIR` → `/dev/null`). Re-tested clean (§6).

## 5. Real operations as root (test users `p1alice`, group `p1team`)

Each command was run for real, then verified with an independent system
command (`id`, `chage`, `passwd -S`, `ls -ld`).

| Step | Command | Verified result |
|---|---|---|
| Create group | `--create-group p1team` | `groupadd` ran, exit 0 |
| Create again | `--create-group p1team` | `[WARN] Group 'p1team' already exists — nothing to do (idempotent).` exit 0 |
| Create user | `--create-user p1alice --fullname "Alice Test"` | `p1alice:x:1000:1001:Alice Test:/home/p1alice:/bin/bash` |
| Create again | `--create-user p1alice` | `[WARN] User 'p1alice' already exists` exit 0 |
| Invalid name | `--create-user 'Bad;User'` | `[ERROR] Invalid username 'Bad;User'...` exit **1** |
| Add to group | `--add-to-group p1alice p1team` | `uid=1000(p1alice) groups=1001(p1alice),1000(p1team)` |
| Missing group | `--add-to-group p1alice nosuchgroup` | `[ERROR] Group 'nosuchgroup' does not exist.` exit **1** |
| Set policy | `--set-policy p1alice --min-days 1 --max-days 90 --warn-days 7 --inactive-days 30` | `chage -l` → `Password expires: Mar 03, 2027`, min 1, max 90 |
| Bad policy | `--set-policy p1alice --min-days 99 --max-days 10 ...` | `[ERROR] Minimum days (99) cannot exceed maximum days (10).` exit **1** |
| Set password | `--set-password p1alice` (typed twice) | `passwd -S` → `p1alice P 2026-12-03 1 90 7 30` |
| Lock | `--lock-user p1alice` | `passwd -S` → `p1alice L ...` |
| Unlock | `--unlock-user p1alice` | `passwd -S` → `p1alice P ...` |
| Modify shell | `--modify-user p1alice --new-shell /bin/sh` | `/etc/passwd` → `...:/home/p1alice:/bin/sh` |
| Permissions | `--set-permissions /tmp/p1shared --mode 770 --owner p1alice --group p1team` | `drwxrwx--- 2 p1alice p1team ... /tmp/p1shared` |
| Bad mode | `--set-permissions /tmp/p1shared --mode 888` | `[ERROR] Invalid permission mode '888'...` exit **1** |
| System path | `--set-permissions /etc --mode 755` | `[ERROR] Refusing to change permissions on system path '/etc'` exit **1** |
| Delete root | `--delete-user root` | `[ERROR] Refusing to delete the root account.` exit **1** |
| List | `--list-users` / `--list-groups` | Correct tables, `p1team` shown with member `p1alice` |
| Delete user | `--delete-user p1alice --remove-home` | `id: 'p1alice': no such user`; `/home/p1alice` gone |
| Delete again | `--delete-user p1alice` | `[WARN] User 'p1alice' does not exist` exit 0 |
| Unknown option | `--frobnicate` | `[ERROR] Unknown option: --frobnicate (try --help).` exit **1** |
| Dry-run create | `--dry-run --create-user p1ghost` | Printed `would run: useradd ...`; `id: 'p1ghost': no such user` |

Notes:

- `userdel` printed a harmless warning on stderr when deleting a user:
  `userdel: p1alice mail spool (/var/mail/p1alice) not found`. The user was
  still deleted and the exit code was 0; the mail spool simply never
  existed because the account never received mail.
- The password typed during the test (`TestPass123`) was a throwaway test
  password for a deleted account. No password appears in any log line.

Result: **all 21 real-operation checks PASS**.

## 6. Non-root behaviour (run as user `nobody`)

```
$ su nobody -s /bin/bash -c '/tmp/user_mgmt_nobody.sh --create-user p1nobody'
[ERROR] This operation needs administrator (root) privileges. Re-run with sudo: sudo user_mgmt_nobody.sh --help
(non-root rc=1, no stray error lines after the log-redirection fix)

$ su nobody -s /bin/bash -c '/tmp/user_mgmt_nobody.sh --list-users'
[INFO] System users (from /etc/passwd):
USERNAME             UID    GID    HOME                           SHELL
--------             ---    ---    ----                           -----
root                 0      0      /root                          /bin/bash
nobody               65534  65534  /nonexistent                   /usr/sbin/nologin
(non-root list rc=0)
```

Result: **PASS** — mutating commands are blocked with a clear message;
read-only commands still work without root.

## 7. Logging — local file and syslog

Local log (`/var/log/user_mgmt.log`, 89 lines at the end of testing):

```
2026-12-03 16:01:53 | actor=root | action=CREATE_GROUP | target=p1team | result=SUCCESS | details=
2026-12-03 16:01:53 | actor=root | action=CREATE_GROUP | target=p1team | result=SKIPPED | details=group already exists
2026-12-03 16:01:59 | actor=root | action=ERROR | target=- | result=FAILURE | details=Unknown option: --frobnicate (try --help).
2026-12-03 16:02:00 | actor=root | action=CREATE_USER | target=p1ghost | result=DRY-RUN | details=shell=/bin/bash
```

Syslog (systemd journal — `journalctl -t user_mgmt` returned 94 entries,
including entries from the `nobody` runs):

```
Dec 03 16:02:06 htch-runtime user_mgmt[6604]: ... | actor=nobody | action=ERROR | target=- | result=FAILURE | details=This operation needs administrator (root) privileges...
Dec 03 16:02:06 htch-runtime user_mgmt[6618]: ... | actor=nobody | action=LIST_USERS | target=- | result=SUCCESS | details=listed users
```

Result: **PASS** — every action is recorded in both places, with
timestamp, actor, action, target and result. (The log also still holds
the pre-fix demo lines logged as `SUCCESS` — see the bug note in §4;
they are from the first, buggy run, not from the final code.)

## 8. Report generation and cleanup verification

A full scenario was run for real (`demogrp` group, user `sampleuser`,
policy, password, then locked) and a report generated. The outputs are
saved as `sample-report.txt` (8,498 bytes) and `sample-report.csv`
(251 bytes). CSV content:

```
username,uid,gid,home,shell,groups,account_status,password_expires
root,0,0,/root,/bin/bash,root,L,never
nobody,65534,65534,/nonexistent,/usr/sbin/nologin,nogroup,L,never
sampleuser,1000,1001,/home/sampleuser,/bin/bash,sampleuser;demogrp,L,Mar03,2027
```

The locked account (`L`) and the expiry date (`Mar03,2027`) in the CSV
come from live `passwd -S` / `chage -l` data — that is the report
proving the policy and lock actually took effect.

Cleanup check after all tests:

```
$ id p1alice sampleuser demo_user p1ghost
id: 'p1alice': no such user
id: 'sampleuser': no such user
id: 'demo_user': no such user
id: 'p1ghost': no such user
$ getent group p1team demogrp devteam
(no output — all test groups removed)
```

Result: **PASS** — no test users, groups or home directories remain.

## 9. Menu smoke test

```
$ printf '11\n\n0\n' | ./user_mgmt.sh
... menu renders (options 1-15, 0 to exit) ...
... list-users output shown ...
[INFO] Goodbye.
```

Exit code **0**. Result: **PASS**. (An earlier attempt piped through
`head -20` returned 141 — that was SIGPIPE from `head` closing the
pipe, a harness artefact, not a script failure; the full run above
exits 0.)

## 10. What was NOT tested (honest limits)

- **Real email delivery.** No `mail`/`sendmail` is installed on this
  machine, so the notification path was only verified as far as
  "attempted, then logged `EMAIL_SKIPPED` and continued without
  crashing". Real delivery needs `mailutils` + an SMTP setup on the
  Ubuntu VM (see README troubleshooting).
- **The interactive password prompt by hand.** `--set-password` was
  tested with piped stdin (`printf '...\n...\n' | ...`), which exercises
  the same `read -rs` code path; a human typing at a keyboard was not
  needed to validate it.
- **VirtualBox/Ubuntu VM install.** Testing ran on this Linux machine
  (bash 5.2, same core tools as Ubuntu 22.04+). The README setup steps
  for VirtualBox are standard Ubuntu steps and were not executed here
  because no VM was provisioned in this session.
