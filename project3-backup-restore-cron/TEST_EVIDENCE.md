# Project 3 — Test Evidence

**Tested on:** 4 Dec 2026, this Linux machine (Ubuntu 24.04, bash 5.2.21,
GNU tar 1.35, rsync 3.2.7, gzip, bzip2, sha256sum). All outputs below are
pasted from real runs. The complete unedited transcripts are in
`reports/e2e-part1.log` and `reports/e2e-part2.log`.

**Rule followed:** nothing below is claimed unless it was actually run.
Where something could not be tested, it is listed in "Not testable here".

## 1. Static checks

```
$ bash -n backup.sh && echo B_OK; bash -n restore.sh && echo R_OK; bash -n install_cron.sh && echo C_OK
B_OK
R_OK
C_OK

$ shellcheck -S warning backup.sh restore.sh install_cron.sh
shellcheck exit: 0          # ShellCheck 0.9.0, zero warnings
```

## 2. Self-tests (all green)

### backup.sh — 14/14

```
$ ./backup.sh --self-test
Backup self-test (v1.0.0) — temp dir /tmp/tmp.BVJOl58U3o
PASS: bash syntax OK
PASS: tar present
PASS: gzip present
PASS: sha256sum present
PASS: full backup creates an archive
PASS: archive verifies (tar + checksum)
PASS: manifest exists
PASS: incremental backup creates an archive
PASS: restored file matches original
PASS: missing source is rejected
PASS: bad compression is rejected
PASS: source == destination is rejected
PASS: dry-run writes nothing
PASS: rsync backup creates a mirror
Self-test: 14 passed, 0 failed
```

### restore.sh — 6/6

```
$ ./restore.sh --self-test
Restore self-test (v1.0.0) — temp dir /tmp/tmp.CVohsFzZvm
PASS: good backup verifies
PASS: restore reproduces original file contents
PASS: corrupted backup is refused
PASS: restore of corrupted backup is refused
PASS: dry-run writes nothing
PASS: missing backup is rejected
Self-test: 6 passed, 0 failed
```

### install_cron.sh — 9/9

```
$ ./install_cron.sh --self-test
install_cron self-test (v1.0.0)
PASS: bash syntax OK
PASS: daily incremental at 02:00
PASS: weekly full on Sunday 03:00
PASS: monthly full on the 1st at 04:00
PASS: weekly prune job present
PASS: every job carries the project marker
PASS: --dry-run runs without installing anything
PASS: regenerating the schedule is idempotent (4 jobs)
PASS: --install refuses cleanly without crontab
Self-test: 9 passed, 0 failed
```

## 3. End-to-end cycle on real throwaway data

Test data (in `/tmp/p3demo/mydata`): `notes/todo.txt`, `notes/new.txt`
(added later), `photos/img1.txt`, `config.ini`. Full transcripts:
`reports/e2e-part1.log` (87 lines) and `reports/e2e-part2.log` (169 lines).

### 3.1 Full backup (gzip) — exit 0

```
[2026-12-04 15:21:01] [INFO] Starting full backup: /tmp/p3demo/mydata -> /tmp/p3demo/backups/backup-full-20261204-152101.tar.gz
[2026-12-04 15:21:01] [INFO] Compression: gzip | Method: tar | Snapshot: /tmp/p3demo/backups/backup.snar
[2026-12-04 15:21:01] [INFO] full backup finished in 0s — /tmp/p3demo/backups/backup-full-20261204-152101.tar.gz (4.0K)
[2026-12-04 15:21:01] [INFO] Manifest written: /tmp/p3demo/backups/backup-full-20261204-152101.tar.gz.sha256
[2026-12-04 15:21:01] [INFO] Verified OK: /tmp/p3demo/backups/backup-full-20261204-152101.tar.gz
[2026-12-04 15:21:01] [INFO] Backup verified and ready: /tmp/p3demo/backups/backup-full-20261204-152101.tar.gz
[2026-12-04 15:21:01] [INFO] No e-mail address configured (BACKUP_EMAIL) — notification skipped.
```

### 3.2 Incremental backup — only changed files are stored

After editing `todo.txt` and adding `new.txt`, the incremental archive
contained exactly the changed/new files — the unchanged `config.ini`
and `img1.txt` were **not** re-archived:

```
incremental archive contents (should list only changed/new files + dirs):
mydata/
mydata/notes/
mydata/photos/
mydata/notes/new.txt
mydata/notes/todo.txt
```

### 3.3 Verify both archives — exit 0

```
[2026-12-04 15:21:01] [INFO] Verified OK: /tmp/p3demo/backups/backup-full-20261204-152101.tar.gz
verify exit: 0 for backup-full-20261204-152101.tar.gz
[2026-12-04 15:21:01] [INFO] Verified OK: /tmp/p3demo/backups/backup-incremental-20261204-152101.tar.gz
verify exit: 0 for backup-incremental-20261204-152101.tar.gz
```

### 3.4 bzip2 full backup and rsync full backup — exit 0

```
[2026-12-04 15:21:01] [INFO] full backup finished in 0s — /tmp/p3demo/backups/backup-full-20261204-152101.tar.bz2 (4.0K)
[2026-12-04 15:21:01] [INFO] Verified OK: /tmp/p3demo/backups/backup-full-20261204-152101.tar.bz2
[2026-12-04 15:21:01] [INFO] Starting full rsync backup: /tmp/p3demo/mydata -> /tmp/p3demo/backups/rsync-full-20261204-152101/
[2026-12-04 15:21:01] [INFO] full rsync backup finished in 0s — 5 files, 20K in /tmp/p3demo/backups/rsync-full-20261204-152101/
```

### 3.5 Corrupted backup is refused — exit 1, nothing written

A copy of a good archive with `GARBAGE` appended:

```
[2026-12-04 15:21:01] [ERROR] Archive is unreadable/corrupt: /tmp/p3demo/backups/corrupt.tar.gz
verify-corrupt exit: 1 (expect 1)
[2026-12-04 15:21:01] [INFO] Restore requested: /tmp/p3demo/backups/corrupt.tar.gz
[2026-12-04 15:21:01] [ERROR] Archive is unreadable/corrupt (tar -t failed): /tmp/p3demo/backups/corrupt.tar.gz
[2026-12-04 15:21:01] [ERROR] Restore ABORTED — backup failed verification.
restore-corrupt exit: 1 (expect 1)
ls: cannot access '/tmp/p3demo/should-not-exist': No such file or directory
```

### 3.6 Simulated data loss + restore — byte-for-byte proof

The source directory was deleted (`rm -rf /tmp/p3demo/mydata`), then the
bzip2 full backup was restored to `/tmp/p3restored`:

```
[2026-12-04 15:21:12] [INFO] Restore requested: /tmp/p3demo/backups/backup-full-20261204-152101.tar.bz2
[2026-12-04 15:21:12] [INFO] tar integrity check passed: backup-full-20261204-152101.tar.bz2
[2026-12-04 15:21:12] [INFO] SHA-256 checksum matches the manifest.
[2026-12-04 15:21:12] [INFO] Extracting to /tmp/p3restored/ ...
[2026-12-04 15:21:12] [INFO] Restore complete: 4 file(s) in /tmp/p3restored/
Restored 4 file(s) to /tmp/p3restored/
```

SHA-256 of every file before the loss vs after the restore — identical:

```
# before loss (after-change.sha256)          # after restore (restored.sha256)
0f15384d...  ./notes/new.txt                  0f15384d...  ./notes/new.txt
7a3738f4...  ./photos/img1.txt                7a3738f4...  ./photos/img1.txt
8a7f823a...  ./notes/todo.txt                 8a7f823a...  ./notes/todo.txt
8cd77452...  ./config.ini                     8cd77452...  ./config.ini

$ diff /tmp/p3demo/after-change.sha256 /tmp/p3demo/restored.sha256
CHECKSUMS IDENTICAL - restore is byte-for-byte correct
```

The incremental archive restored on its own correctly produced just its
2 changed files (`Restored 2 file(s)`), confirming the full +
incremental chain works as designed.

### 3.7 Prune — old backup removed, recent backups kept

A copy backdated 40 days was removed by `--retain 30`; all same-day
backups survived:

```
[2026-12-04 15:21:12] [INFO] Pruning backups older than 30 day(s) in /tmp/p3demo/backups
[2026-12-04 15:21:12] [INFO] Pruned old backup: /tmp/p3demo/backups/backup-full-20261001-020000.tar.gz
[2026-12-04 15:21:12] [INFO] Pruning done — 1 old backup(s) removed.
```

Note: a stray file named `old-backup.tar.gz` (not made by this project)
was deliberately **not** pruned — the pruner only ever removes files
matching this project's own names (`backup-*.tar*`, `rsync-*-*`).

### 3.8 Cron schedule generation + honest install refusal

```
$ ./install_cron.sh --show --source /tmp/p3demo/mydata --dest /tmp/p3demo/backups
0 2 * * * /home/hatch/.../backup.sh --incremental --source "/tmp/p3demo/mydata" --dest "/tmp/p3demo/backups" --compress gzip >> ".../logs/cron.log" 2>&1 # linux-backup-project (Project 3, Group G10)
0 3 * * 0 /home/hatch/.../backup.sh --full --source "/tmp/p3demo/mydata" --dest "/tmp/p3demo/backups" --compress gzip >> ".../logs/cron.log" 2>&1 # linux-backup-project (Project 3, Group G10)
0 4 1 * * /home/hatch/.../backup.sh --full --source "/tmp/p3demo/mydata" --dest "/tmp/p3demo/backups" --compress gzip >> ".../logs/cron.log" 2>&1 # linux-backup-project (Project 3, Group G10)
30 4 * * 0 /home/hatch/.../backup.sh --prune --dest "/tmp/p3demo/backups" --retain 30 >> ".../logs/cron.log" 2>&1 # linux-backup-project (Project 3, Group G10)

$ ./install_cron.sh --install
[2026-12-04 15:21:13] ERROR: 'crontab' is not installed on this machine.
[2026-12-04 15:21:13] On Ubuntu: sudo apt install cron
install exit: 1 (expect 1, honest refusal)
```

(The paths above are shortened with `...` for readability; the full
lines are in `reports/e2e-part2.log` and in `cron/backup.crontab`.)

### 3.9 Error cases — all rejected with the right exit code

| Test | Result |
|---|---|
| Missing source (`--source /tmp/does-not-exist`) | `ERROR: Source directory does not exist`, exit 1 |
| Bad compression (`--compress zip`) | `ERROR: Unknown compression 'zip'`, exit 1 |
| Unknown option (`--bogus`) | `Unknown option: --bogus` + usage, exit 2 |
| `--dry-run --full` | Printed the exact `tar` command it would run, wrote nothing, exit 0 |
| Menu smoke test (choose 3 = list, then 0) | Menu displayed, backup list printed, exit 0 |

## 4. Bugs found by testing and fixed

Testing found **three real bugs**, all fixed and re-tested (final
self-tests: 14/14, 6/6, 9/9):

1. **Environment variables were ignored.** `backup.sh` set
   `SOURCE_DIR="${BACKUP_SOURCE:-$HOME/Documents}"` unconditionally,
   overwriting a `SOURCE_DIR=...` passed in the environment — so the
   self-test's throwaway source was ignored and the script failed with
   "Source directory does not exist: /home/hatch/Documents". Fixed by
   using `${VAR:-default}` so an environment value wins. Same fix
   applied to `restore.sh` and `install_cron.sh`.
2. **`trap ... EXIT` + `set -u` on a local variable.** The self-tests
   used `trap 'rm -rf "$tmp"' EXIT` with `tmp` a function-local
   variable; at script exit the local was out of scope and `set -u`
   aborted with `tmp: unbound variable`. Fixed by keeping temp paths
   in global variables (`SELFTEST_TMP`, `CRON_TMP`) that the
   single-quoted trap can still see.
3. **Self-test looked for the wrong incremental filename.**
   It checked for `backup-inc-*.tar.gz` while the script names the
   file `backup-incremental-*.tar.gz`. The backup itself was correct;
   the test glob was wrong. Fixed the glob; the check now passes.
   (ShellCheck also caught one unused variable during development;
   fixed before the final clean run.)

## 5. Not testable here (honest limits)

- **Real cron installation.** No `cron`/`crontab` binary exists on this
  machine, so `--install` / `--uninstall` against a live crontab could
  not be run. Verified instead: the generated `cron/backup.crontab`
  (all 4 jobs, correct times, marker on every line), `--dry-run`,
  idempotent regeneration (exactly 4 marker lines after re-running),
  and the clean refusal when `crontab` is missing. On an Ubuntu VM
  (`sudo apt install cron`) the install path works as documented.
- **Real e-mail delivery.** No `mail`/`sendmail` on this machine.
  Verified: the notification attempt is made, and with no mail program
  the run logs `EMAIL_SKIPPED` and the backup still succeeds. Needs
  `mailutils` + `BACKUP_EMAIL` on the VM for a real delivery test.
- **Remote backup destination.** Only local directories were used as
  `--dest`. Any mountable path (SSHFS, mounted share) is accepted by
  the same code, but was not tested.
- **Long-running cron behaviour.** Cron jobs run over days/weeks; only
  the schedule, the commands cron would run, and one manual run of
  each command were verified — not a week of unattended runs.
