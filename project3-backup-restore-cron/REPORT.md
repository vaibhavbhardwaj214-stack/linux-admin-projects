# Project 3 — Automated Backup System using Cron Jobs

**Course:** Linux Administration (L&T EduTech), Module-10: Shell Scripting
**Activity:** 2. Shell Scripting – Part 2
**Group:** G10 — Vaibhav Bharadwaj (other members: TBD)
**Deadline:** 14 Dec 2026, 11:59 PM | **Total score:** /40
**Scripts:** `backup.sh` (v1.0.0), `restore.sh` (v1.0.0), `install_cron.sh` (v1.0.0)

---

## 1. Aim

To build an automated backup system for Linux that backs up critical
system files and user data on a schedule, without anyone having to
remember to run it — and that can bring the data back, reliably, after
data loss.

## 2. Objectives

1. Automate full and incremental backups with a shell script.
2. Compress backups (gzip / bzip2) so they use less disk space.
3. Schedule backups automatically with cron (daily, weekly, monthly).
4. Record every backup in a log and produce a report.
5. Provide a restore script that checks a backup is intact *before*
   restoring it.
6. Notify the user by e-mail when a backup succeeds or fails.
7. Test the whole cycle, including simulated data loss and recovery.

## 3. Problem statement (in simple words)

Data loss happens — a file is deleted by mistake, a disk fails, or a
system crashes. If backups are manual, people forget them, and the one
time data is lost is the time there is no backup. So the backup must
run by itself, on a timetable, and the restore must be tested — an
untested backup is only a hope, not a safety net.

## 4. Tools and technologies used

| Tool / command | Purpose (one line) |
|---|---|
| Bash (`#!/usr/bin/env bash`, `set -euo pipefail`) | The scripting language; `set -euo pipefail` stops the script on errors and unset variables |
| `tar` | Creates archive files; `--listed-incremental` makes incremental backups possible |
| `gzip` / `bzip2` | Compress the archive (gzip = faster, bzip2 = smaller) |
| `rsync` | Alternative backup method — a mirrored copy with hard-linked increments |
| `sha256sum` | Creates a checksum manifest, so integrity can be proved later |
| `cron` / `crontab` | Runs the backup automatically on a schedule |
| `logger` | Writes backup events to syslog |
| `mail` / `sendmail` | Sends success/failure e-mail notifications (when installed) |
| `find`, `du`, `awk` | Listing, sizing and reporting on backups |
| ShellCheck | Static checking of the scripts (0 warnings in the final run) |

Environment: Ubuntu Linux (tested on Ubuntu 24.04, bash 5.2.21,
GNU tar 1.35, rsync 3.2.7). The scripts were tested on a Linux machine
with the same core tools as an Ubuntu VirtualBox VM.

## 5. System design

```
                    +------------------+
                    |  install_cron.sh |
                    |  writes & installs|
                    |  cron schedule   |
                    +--------+---------+
                             | cron runs backup.sh
                             v
  Source (~/Documents, /etc, ...)      Backup destination (~/backups)
  +---------------------------+        +---------------------------+
  | files to protect          |  tar   | backup-full-*.tar.gz      |
  |                           +------->| backup-incremental-*.tar.gz|
  |                           | rsync  | rsync-full-*/ (mirror)     |
  +---------------------------+        | backup.snar (snapshot)      |
                                       | *.sha256 (manifest)         |
                                       +-------------+-------------+
                                                     | restore.sh
                                                     v
                                       +-------------+-------------+
                                       | verify: tar -t + SHA-256  |
                                       | pass -> extract to safe   |
                                       | folder (or in-place)      |
                                       | fail -> refuse, write     |
                                       | nothing                   |
                                       +---------------------------+

  Every step logs to logs/backup.log / logs/restore.log AND syslog.
```

### 5.1 How a full backup works

1. Delete the old snapshot file (`backup.snar`) so tar starts fresh.
2. Run `tar -c --listed-incremental=backup.snar -z -f <archive> -C <parent> <folder>`.
3. Write a `.sha256` manifest (checksum of the archive + list of files inside).
4. Verify the archive (tar listing + checksum). Only then call it a success.
5. Log the result and try to send an e-mail notification.

### 5.2 How an incremental backup works

The snapshot file remembers the state of every file after the last
backup. An incremental run keeps the snapshot, so tar archives only
files that changed or are new. In the test, after editing one file and
adding one file, the incremental archive contained exactly those two
files — the unchanged files were skipped.

### 5.3 Why a full backup every week

An incremental chain is only as strong as its first full backup. If
the chain grows too long, restoring needs many archives and one broken
link breaks everything. So the schedule takes a fresh full backup every
Sunday (and on the 1st of the month), and daily incrementals in between.

### 5.4 How restore works — verify first, restore second

1. `tar -tf <archive>` — can tar even read it?
2. Compare the archive's SHA-256 with the checksum stored in its
   `.sha256` manifest.
3. If either check fails, the restore is **refused** and nothing is
   written. A corrupt backup restored blindly would overwrite good
   files with garbage.
4. If both pass, extract to a fresh folder (`./restored-<timestamp>`)
   by default. Overwriting the original location needs `--in-place`
   **and** typing `YES`.

## 6. Cron schedule

| Job | Schedule | What runs |
|---|---|---|
| Daily incremental | `0 2 * * *` (02:00 daily) | `backup.sh --incremental ...` |
| Weekly full | `0 3 * * 0` (03:00 Sunday) | `backup.sh --full ...` |
| Monthly full | `0 4 1 * *` (04:00 on the 1st) | `backup.sh --full ...` |
| Weekly prune | `30 4 * * 0` (04:30 Sunday) | `backup.sh --prune --retain 30` |

The jobs run at night (02:00–04:30) because backups are heavy disk
work and should not slow down daytime use, and they are staggered so
they never run at the same time. `install_cron.sh` backs up the
existing crontab before installing, tags every job with
`# linux-backup-project (Project 3, Group G10)` so it can remove
exactly those lines later, and installing twice never duplicates them.

## 7. Module-wise explanation

### backup.sh (the backup engine)
- **Argument parsing:** `--full`, `--incremental`, `--list`, `--verify`,
  `--prune`, `--report`, `--self-test`, `--menu`, plus `--source`,
  `--dest`, `--compress`, `--method`, `--retain`, `--email`,
  `--dry-run`, `--log-dir`. Unknown options exit with code 2.
- **Validation (`validate_settings`):** source must exist and be
  readable; compression must be gzip/bzip2/none; retention must be a
  number; source and destination must not be the same directory.
- **Safety:** the destination is excluded from the backup even when it
  sits inside the source; `--dry-run` prints the exact tar command
  and writes nothing.
- **Logging (`log`):** every message goes to the screen, the log file
  and syslog. If the log file cannot be written, the script still
  prints and syslogs — a backup tool must never die silently.
- **Manifest + verification:** `write_manifest` stores the archive
  checksum; `verify_archive` checks tar readability and the checksum.
  A backup that fails verification is deleted, not kept.
- **Pruning:** deletes only this project's own old backups
  (`backup-*.tar*`, `rsync-*-*`) older than the retention period.
- **E-mail:** tries `mail`, then `sendmail`; if neither exists it logs
  `EMAIL_SKIPPED` and the backup still succeeds.

### restore.sh (the recovery tool)
- **`verify_backup`:** tar listing + SHA-256 manifest check.
- **`do_restore`:** verifies first, then extracts. Default target is
  a fresh safe folder; `--in-place` needs an explicit target and a
  typed `YES`.
- **Menu / CLI:** list backups, restore newest, restore a chosen one,
  verify only, `--dry-run` (shows contents, writes nothing),
  `--self-test`.

### install_cron.sh (the scheduler)
- **`generate_crontab`:** writes `cron/backup.crontab` with absolute
  paths (cron runs with a minimal environment, so relative paths
  would fail).
- **`install_cron`:** refuses cleanly if `crontab` is not installed
  (with Ubuntu install instructions); otherwise backs up the current
  crontab, merges idempotently, and installs.
- **`uninstall_cron`:** removes only the project's own marked lines.

## 8. Testing

Full outputs are in `TEST_EVIDENCE.md`; the complete transcripts are
in `reports/e2e-part1.log` and `reports/e2e-part2.log`.

### 8.1 Test summary

| Test | Result |
|---|---|
| `bash -n` syntax check (all 3 scripts) | Clean |
| ShellCheck 0.9.0 | **0 warnings** |
| `backup.sh --self-test` | **14/14 PASS** |
| `restore.sh --self-test` | **6/6 PASS** |
| `install_cron.sh --self-test` | **9/9 PASS** |
| Full backup (gzip) | Exit 0, archive verified |
| Incremental backup | Only the 2 changed/new files archived |
| bzip2 full backup | Exit 0, archive verified |
| rsync full backup | Exit 0, 5 files mirrored |
| Verify good archives | Exit 0 |
| Corrupted archive — verify | Refused, exit 1 |
| Corrupted archive — restore | Refused, exit 1, nothing written |
| Simulated data loss + restore | **SHA-256 checksums identical — byte-for-byte correct** |
| Prune (40-day-old backup, retain 30) | Old backup removed, recent ones kept |
| Cron schedule generation | All 4 jobs, correct times, idempotent |
| `--install` without crontab installed | Clean refusal with instructions, exit 1 |
| Missing source / bad compression / unknown option | Rejected, exit 1 / 1 / 2 |
| `--dry-run` (backup and restore) | Wrote nothing |
| Menu smoke test | Displayed, listed backups, exit 0 |

### 8.2 Test cases (expected vs actual)

| # | Test case | Expected | Actual | Status |
|---|---|---|---|---|
| 1 | Full backup of 3 files | Archive created + verified | Created, verified, 4.0K | Pass |
| 2 | Change 1 file, add 1 file, incremental | Archive holds only those 2 files | `new.txt`, `todo.txt` only | Pass |
| 3 | Verify a good archive | Exit 0, "Verified OK" | Exit 0 | Pass |
| 4 | bzip2 compression | `.tar.bz2` created + verified | Created, verified | Pass |
| 5 | rsync method | Mirror dir with all files | 5 files, 20K | Pass |
| 6 | Delete source, restore full backup | All files back, identical | 4 files, SHA-256 identical | Pass |
| 7 | Append garbage to a copy, verify | Refused, exit 1 | Refused, exit 1 | Pass |
| 8 | Restore the corrupted copy | Refused, nothing written | Refused, target never created | Pass |
| 9 | Backdate a backup 40 days, prune (retain 30) | It is deleted, recent kept | Deleted, recent kept | Pass |
| 10 | `--dry-run` full backup | No file created | File count unchanged | Pass |
| 11 | Missing source directory | Error, exit 1 | Error, exit 1 | Pass |
| 12 | `--compress zip` | Error, exit 1 | Error, exit 1 | Pass |
| 13 | Unknown flag `--bogus` | Error + usage, exit 2 | Error + usage, exit 2 | Pass |
| 14 | Cron schedule content | 4 jobs at 02:00 / Sun 03:00 / 1st 04:00 / Sun 04:30 | Exactly that | Pass |
| 15 | Install without `crontab` binary | Clean refusal, no crash | Refusal + instructions, exit 1 | Pass |
| 16 | Restore `--dry-run` | Lists contents, writes nothing | Listed, target not created | Pass |

### 8.3 Bugs found by testing and fixed

1. **Environment variables were ignored** — the script overwrote a
   `SOURCE_DIR` passed in the environment. Fixed with
   `${VAR:-default}` so environment values win.
2. **EXIT trap + `set -u` on a local variable** — the self-test's
   cleanup trap fired after its local variable went out of scope.
   Fixed by keeping temp paths in global variables.
3. **Self-test checked the wrong incremental filename**
   (`backup-inc-*` instead of `backup-incremental-*`). The backup
   was correct; the test was wrong. Fixed the test.

## 9. Sample output

A real backup report (`sample-report.txt`):

```
BACKUP REPORT — 2026-12-04 15:21:25
Source:      /tmp/p3sample/data
Destination: /tmp/p3sample/backups
Method:      tar | Compression: gzip | Retention: 30 day(s)
Snapshot:    present

Backups:
-rw-rw---- 1 root root 236 Dec  4 15:21 backup-full-20261204-152125.tar.gz
-rw-rw---- 1 root root 332 Dec  4 15:21 backup-full-20261204-152125.tar.gz.sha256
```

## 10. Conclusion

The project delivers everything the statement asked for: full and
incremental backups, compression, cron scheduling (daily, weekly,
monthly), logging, reporting, e-mail notifications, and a restore
script that verifies integrity before restoring. The full cycle was
proven on real data — a deleted folder was brought back byte-for-byte
identical (SHA-256 proof), and a corrupted backup was correctly
refused instead of being restored. The scripts are defensive by
design: they never back up their own destination, never delete from
the source, and never restore over live files without an explicit
confirmation.

## 11. Future scope

1. **Remote destination** — back up to a second disk or an SSH server
   (`rsync` over SSH), so a disk failure cannot take the backups too.
2. **Encryption** — encrypt archives (e.g. GPG) so a stolen backup
   disk does not leak data.
3. **Backup rotation (grandfather-father-son)** — keep daily backups
   for a week, weekly for a month, monthly for a year.
4. **Restore of a point in time** — one command that restores the last
   full backup plus every incremental after it, in order.
5. **Health monitoring** — alert if no successful backup has run in
   48 hours, and a weekly "restore drill" that restores to a temp
   folder automatically.

## 12. References

1. GNU tar manual — `--listed-incremental` (incremental backups).
2. `cron` / `crontab` manual pages — scheduling syntax.
3. `rsync` manual — `--link-dest` for space-efficient increments.
4. L&T EduTech, Linux Administration — Module-10: Shell Scripting,
   Project 3 statement (Linux_Project Statement.pdf).
5. ShellCheck — https://www.shellcheck.net/ (static analysis).

---

## Viva Q&A (likely questions, short answers)

**Q1. What is the difference between a full and an incremental backup?**
A full backup copies every file. An incremental backup copies only
files that changed since the last backup. Full is slower and bigger;
incremental is fast and small, but you need the full backup plus every
incremental after it to restore.

**Q2. How does tar know which files changed?**
With `--listed-incremental`, tar writes a snapshot file (`backup.snar`)
recording every file's state. On the next run it compares the files
with the snapshot and archives only the changed or new ones.

**Q3. Why do you delete the snapshot file before a full backup?**
Because deleting it makes tar start a fresh chain — otherwise the
"full" backup would behave like an incremental. The weekly full
backup resets the chain on purpose.

**Q4. What does cron do, and what do the five fields mean?**
Cron runs commands on a schedule. The fields are minute, hour,
day-of-month, month, day-of-week. So `0 2 * * *` means 02:00 every day,
and `0 3 * * 0` means 03:00 every Sunday (0 = Sunday).

**Q5. Why verify a backup before restoring it?**
Because a corrupt backup restored blindly would overwrite good files
with garbage. We check `tar -t` (can tar read it?) and the SHA-256
checksum (does it match the manifest?). If either fails, we refuse.

**Q6. What is SHA-256 and why use it here?**
SHA-256 is a hash function: it produces a fixed 64-character fingerprint
of a file. Even one changed byte gives a completely different hash. So
comparing the stored hash with a fresh hash proves the archive was not
damaged or tampered with.

**Q7. What is the difference between gzip and bzip2?**
Both compress files. gzip is faster; bzip2 usually makes a smaller file
but takes longer. That is why the script lets you choose with
`--compress`.

**Q8. What happens if the backup destination is inside the source folder?**
It would back up its own backups forever, growing without end. The
script excludes the destination from every backup, so that cannot happen.

**Q9. Why does restore go to a new folder by default instead of the original place?**
Safety. If you restore the wrong backup, or the wrong version, your
live files are still untouched — you can compare first, then copy back
what you want. Overwriting the originals needs `--in-place` and typing
`YES`.

**Q10. How does the prune job work, and why only delete the project's own files?**
`find` looks for files named `backup-*.tar*` or `rsync-*-*` older than
the retention days (30) and deletes them. It only touches the project's
own names so it can never delete a user's unrelated file by accident.

**Q11. What does `set -euo pipefail` do at the top of the scripts?**
`-e` stops on any failing command, `-u` stops on an unset variable,
and `-o pipefail` makes a pipeline fail if any part of it fails. It
turns silent mistakes into loud, immediate failures.

**Q12. What would you do if the backup disk filled up?**
Lower the retention (`--retain 14`), let the Sunday prune job run,
use a bigger destination, or switch the schedule to fewer full backups
and more incrementals.
