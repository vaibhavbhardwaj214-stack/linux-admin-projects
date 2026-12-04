# Project 3 — Automated Backup System using Cron Jobs

**Course:** Linux Administration (L&T EduTech), Module-10: Shell Scripting
**Activity:** 2. Shell Scripting – Part 2 | **Group:** G10 | **Author:** Vaibhav Bharadwaj (Group G10)
**Deadline:** 14 Dec 2026, 11:59 PM | **Total score:** /40

> One line: a full + incremental backup system that schedules itself with
> cron, proves every backup is intact with a SHA-256 checksum, and restores
> only after that proof passes — so a corrupt backup can never overwrite
> your real files.

## Files in this folder

| File | What it is |
|---|---|
| `backup.sh` | Full + incremental backups (tar, or rsync), compression, manifests, logging, pruning, reports |
| `restore.sh` | Verify-first restore to a safe folder (or in-place with explicit confirmation) |
| `install_cron.sh` | Writes `cron/backup.crontab` and installs / uninstalls it safely |
| `cron/backup.crontab` | The generated cron schedule (daily / weekly / monthly) |
| `README.md` | This file |
| `REPORT.md` | Full submission report (aim, design, tests, viva Q&A) |
| `TEST_EVIDENCE.md` | Real test outputs — nothing claimed that was not run |
| `sample-report.txt` / `sample-report.csv` | Real reports from a live run |
| `logs/` | `backup.log`, `restore.log`, `rsync.log`, `tar-error.log` |
| `reports/` | Timestamped text + CSV reports, plus the full end-to-end logs (`e2e-part1.log`, `e2e-part2.log`) |

## Project statement → how this project covers it

| Requirement (from the statement) | Where it lives |
|---|---|
| Full and incremental backups | `backup.sh --full` / `--incremental` (tar `--listed-incremental` snapshot file `backup.snar`) |
| Compress and store backups securely | `--compress gzip` (default) / `bzip2` / `none`; every archive gets a `.sha256` manifest |
| Automate backup scheduling with cron | `install_cron.sh` — daily incremental 02:00, weekly full Sunday 03:00, monthly full 1st 04:00, weekly prune Sunday 04:30 |
| Script for restoring data | `restore.sh` — interactive menu or `--backup FILE --target DIR` |
| Validate backup integrity before restoring | `restore.sh` runs `tar -t` + SHA-256 manifest check first; a failed check **refuses** the restore |
| Logging for backup status | Every run logs to `logs/backup.log` **and** syslog (`logger -t linux_backup`); cron jobs append to `logs/cron.log` |
| Email notifications for success/failure | Attempted via `mail` / `sendmail` when `BACKUP_EMAIL` is set; logged as `EMAIL_SKIPPED` when no mail program exists — never crashes the backup |
| Test: simulate data loss and test recovery | See "Failure simulation" below — the full cycle was run on throwaway data in `/tmp`, with a byte-for-byte checksum proof |

## Setup

```bash
# 1. Make the scripts executable (already done in this folder)
chmod +x backup.sh restore.sh install_cron.sh

# 2. Check the tools (all standard on Ubuntu; tar/gzip/sha256sum are pre-installed)
./backup.sh --self-test        # 14 checks, no real data touched

# 3. For cron on Ubuntu (cron is NOT installed on every minimal system):
sudo apt install cron
sudo systemctl enable --now cron
```

No other installation is needed. The scripts use only `bash`, `tar`, `gzip`/`bzip2`,
`sha256sum`, `rsync` (optional method) and `logger`.

## Usage

```bash
# Interactive menus (easiest for a demo)
./backup.sh                    # menu: backup, list, verify, prune, report, restore...
./restore.sh                   # menu: list, restore newest, restore chosen, verify...

# Command line — the way cron runs it
./backup.sh --full --source ~/Documents --dest ~/backups
./backup.sh --incremental --source ~/Documents --dest ~/backups --compress bzip2
./backup.sh --full --method rsync --source ~/data --dest ~/backups
./backup.sh --list --dest ~/backups
./backup.sh --verify ~/backups/backup-full-20261204-020000.tar.gz
./backup.sh --prune --dest ~/backups --retain 30
./backup.sh --report --source ~/Documents --dest ~/backups
./backup.sh --dry-run --full --source ~/Documents --dest ~/backups   # changes nothing

# Restore (default target is a fresh safe folder, never your original files)
./restore.sh --list --dest ~/backups
./restore.sh --backup ~/backups/backup-full-20261204-020000.tar.gz --target /tmp/recovered
./restore.sh --verify ~/backups/backup-full-20261204-020000.tar.gz   # check only

# Cron: review first, then install
./install_cron.sh --show       # print the schedule, change nothing
./install_cron.sh --dry-run    # preview the merged crontab, change nothing
./install_cron.sh --install    # back up current crontab, then install (idempotent)
./install_cron.sh --uninstall  # remove only this project's entries
crontab -l                     # confirm what is installed
```

### Cron schedule

| Job | When | Command |
|---|---|---|
| Daily incremental | 02:00 every day | `backup.sh --incremental ...` |
| Weekly full | 03:00 every Sunday | `backup.sh --full ...` |
| Monthly full | 04:00 on the 1st | `backup.sh --full ...` |
| Weekly prune | 04:30 every Sunday | `backup.sh --prune --retain 30` |

Why at night: backups are heavy disk work — running them at 02:00–04:30
avoids slowing down real work, and staggering the jobs avoids them
running at the same time. Every job is tagged
`# linux-backup-project (Project 3, Group G10)` so `--install` can
remove exactly these lines later, and running `--install` twice never
duplicates them.

### Environment variables (alternative to flags)

`BACKUP_SOURCE`, `BACKUP_DEST`, `BACKUP_COMPRESS`, `BACKUP_METHOD`,
`BACKUP_RETAIN_DAYS`, `BACKUP_EMAIL`, `BACKUP_LOG_DIR`.

## How incremental backup works (the idea in 30 seconds)

1. The **first** backup is a **full** backup. `tar` writes a snapshot file
   (`backup.snar`) recording every file's state at that moment.
2. An **incremental** backup re-uses that snapshot: `tar` compares the
   files with the snapshot and archives **only the files that changed
   or are new**. Unchanged files are skipped entirely.
3. The **next full** backup deletes the snapshot first, so it starts a
   fresh chain. That is why the schedule does a full backup every week:
   the chain never grows so long that a restore needs dozens of files.
4. To restore a point in time you restore the last full backup, then
   each incremental after it, in order. `restore.sh` does one archive
   at a time; the order is shown by `backup.sh --list`.

## Failure simulation (safe — all in /tmp, no real data)

```bash
# 1. Make throwaway data and back it up
mkdir -p /tmp/demo/data && echo hello > /tmp/demo/data/a.txt
./backup.sh --full --source /tmp/demo/data --dest /tmp/demo/backups

# 2. Simulate data loss
rm -rf /tmp/demo/data

# 3. Restore to a safe folder and prove it matches
./restore.sh --backup /tmp/demo/backups/backup-full-*.tar.gz --target /tmp/demo/recovered
cat /tmp/demo/recovered/data/a.txt        # hello

# 4. Corrupt a copy and watch restore refuse it
cp /tmp/demo/backups/backup-full-*.tar.gz /tmp/demo/backups/corrupt.tar.gz
cp /tmp/demo/backups/backup-full-*.tar.gz.sha256 /tmp/demo/backups/corrupt.tar.gz.sha256
echo GARBAGE >> /tmp/demo/backups/corrupt.tar.gz
./restore.sh --backup /tmp/demo/backups/corrupt.tar.gz --target /tmp/demo/bad
# -> ERROR, restore ABORTED, nothing is written
```

The exact run of this simulation, with before/after SHA-256 checksums
proving the restore is byte-for-byte identical, is in `TEST_EVIDENCE.md`
and `reports/e2e-part1.log` / `reports/e2e-part2.log`.

## Safety rules built into the scripts

1. **The backup destination is never backed up**, even if it sits inside
   the source directory (it is excluded from every `tar`/`rsync` run).
2. **A backup only counts as successful after verification** — tar listing
   + SHA-256 manifest. A corrupt archive is deleted, not kept.
3. **Restore verifies first.** A failed check aborts before anything
   is extracted.
4. **Restore defaults to a fresh folder.** Overwriting the originals
   needs `--in-place` **and** typing `YES`.
5. **Nothing is ever deleted from the source.** Pruning only removes old
   files inside the backup destination, and only files this project made
   (`backup-*.tar*`, `rsync-*-*`).
6. **`--dry-run` changes nothing** on disk (verified by a self-test).

## Limitations (honest)

- **No `crontab` on the test machine.** This sandbox has no `cron`
  package, so `install_cron.sh --install` was tested only as far as
  refusing cleanly with install instructions; the generated
  `cron/backup.crontab` was verified line by line, and the merge logic
  is covered by the self-test. On an Ubuntu VM with `cron` installed,
  `--install` works as documented.
- **No real e-mail delivery tested.** No `mail`/`sendmail` exists on the
  test machine, so only the attempt + `EMAIL_SKIPPED` logging path was
  verified. On the VM: `sudo apt install mailutils`, set
  `BACKUP_EMAIL=you@example.com`, and notifications will be sent.
- **No remote backup destination tested.** The scripts accept any path
  (including an SSHFS mount or mounted remote share) as `--dest`, but
  the tests used local directories only.
- **tar returns 1 when files change mid-backup.** The script treats
  exit 0 and 1 as success (that is tar's documented "files changed
  while reading" warning), and anything else as failure.
- **A full backup resets the incremental chain.** After a full backup,
  the next incremental only contains changes made after that full
  backup — by design.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Source directory does not exist` | Check the `--source` path; the default is `~/Documents` — create it or pass your real folder |
| `Unknown compression 'zip'` | Only `gzip`, `bzip2`, `none` are supported |
| `crontab is not installed` | `sudo apt install cron` on Ubuntu, then re-run `--install` |
| Restore says `Checksum MISMATCH` | The archive is corrupt — do **not** force it; restore the previous backup instead |
| Incremental backup is as big as a full one | Normal the first time (no snapshot yet) or after a full backup reset the chain |
| `EMAIL_SKIPPED` in the log | No mail program installed; install `mailutils` or ignore it — the backup itself succeeded |
| Backups fill the disk | Lower `--retain` (e.g. 14 days) and let the Sunday prune job run, or point `--dest` at a bigger disk |
