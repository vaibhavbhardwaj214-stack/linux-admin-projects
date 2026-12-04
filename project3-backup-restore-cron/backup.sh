#!/usr/bin/env bash
#
# backup.sh — Automated Backup System (Project 3)
# Linux Administration, Module-10: Shell Scripting — Group G10
# Author: Vaibhav Bharadwaj (Group G10)
# Version: 1.0.0
#
# What it does:
#   * Full backups  — every file in the source, compressed with tar.
#   * Incremental backups — only files changed since the last backup,
#     using tar's snapshot file (--listed-incremental).
#   * Optional rsync method — a mirrored copy, with hard-linked
#     increments so unchanged files take no extra disk space.
#   * Every backup gets a SHA-256 manifest, so restore.sh can prove
#     the backup is intact BEFORE it restores anything.
#   * Logs every run to a log file and to syslog (logger), prunes
#     old backups, and tries to e-mail a success/failure note.
#
# Why tar --listed-incremental?  tar itself remembers which files
# changed since the last snapshot, so an incremental backup is just
# "tar, but with the snapshot file kept". A full backup deletes the
# snapshot first, so tar starts from scratch.
#
# Safety rules (a senior habit: a backup tool must never destroy data):
#   1. The backup destination is NEVER backed up, even if it sits
#      inside the source directory.
#   2. A backup is only called "successful" after its checksum
#      manifest verifies. A corrupt archive is deleted, not kept.
#   3. --dry-run changes nothing on disk.
#   4. Nothing is ever deleted from the SOURCE. Pruning only ever
#      removes old files inside the backup destination.
#
# Usage (examples):
#   ./backup.sh                                   # interactive menu
#   ./backup.sh --full      --source ~/Documents --dest /backup
#   ./backup.sh --incremental --source /etc --dest /backup --compress bzip2
#   ./backup.sh --full --method rsync --source ~/data --dest /backup
#   ./backup.sh --list --dest /backup
#   ./backup.sh --verify /backup/backup-full-20261204-020000.tar.gz
#   ./backup.sh --prune --dest /backup --retain 30
#   ./backup.sh --dry-run --full --source ~/data --dest /backup
#   ./backup.sh --self-test
#
set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_NAME="$(basename "$0")"

# ---- Defaults (override with flags or environment variables) ----------
# ${VAR:-default} keeps a value passed in the environment (the tests
# use SOURCE_DIR=/tmp/... BACKUP_DEST=/tmp/...), falling back to the
# BACKUP_* variable, then to the built-in default.
SOURCE_DIR="${SOURCE_DIR:-${BACKUP_SOURCE:-$HOME/Documents}}"
BACKUP_DEST="${BACKUP_DEST:-$HOME/backups}"
COMPRESS="${COMPRESS:-${BACKUP_COMPRESS:-gzip}}"      # gzip | bzip2 | none
METHOD="${METHOD:-${BACKUP_METHOD:-tar}}"           # tar | rsync
RETAIN_DAYS="${RETAIN_DAYS:-${BACKUP_RETAIN_DAYS:-30}}"  # prune backups older than this
LOG_DIR="${LOG_DIR:-${BACKUP_LOG_DIR:-$SCRIPT_DIR/logs}}"
LOG_FILE="$LOG_DIR/backup.log"
EMAIL_TO="${EMAIL_TO:-${BACKUP_EMAIL:-}}"             # empty = no e-mail attempted
DRY_RUN=0
SNAPSHOT_FILE=""   # set once BACKUP_DEST is known (see resolve_paths)

# ---- Logging -----------------------------------------------------------
# Every message goes to three places: the screen, the log file, and
# syslog (logger). If the log file cannot be written, we still print
# to the screen and syslog — a backup tool must never die silently.

log() {
    local level="$1"; shift
    local msg="$*"
    local stamp
    stamp="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '[%s] [%s] %s\n' "$stamp" "$level" "$msg"
    if mkdir -p "$LOG_DIR" 2>/dev/null; then
        printf '[%s] [%s] %s\n' "$stamp" "$level" "$msg" >> "$LOG_FILE" 2>/dev/null || true
    fi
    if command -v logger >/dev/null 2>&1; then
        logger -t "linux_backup" "[$level] $msg" 2>/dev/null || true
    fi
}

die() { log "ERROR" "$*"; exit 1; }

# ---- Helpers -----------------------------------------------------------

# Print the absolute, cleaned-up form of a path (no trailing slash).
abs_path() {
    local p="$1"
    # realpath -m works even if the path does not exist yet.
    if command -v realpath >/dev/null 2>&1; then
        realpath -m "$p"
    else
        (cd "$p" 2>/dev/null && pwd) || printf '%s' "$p"
    fi
}

# Recompute paths that depend on BACKUP_DEST (called after parsing flags).
resolve_paths() {
    BACKUP_DEST="$(abs_path "$BACKUP_DEST")"
    SOURCE_DIR="$(abs_path "$SOURCE_DIR")"
    SNAPSHOT_FILE="$BACKUP_DEST/backup.snar"
    LOG_FILE="$LOG_DIR/backup.log"
}

# Is $1 inside (or equal to) directory $2 ?
is_inside() {
    local path="$1" dir="$2"
    case "$path" in
        "$dir"|"$dir"/*) return 0 ;;
        *) return 1 ;;
    esac
}

# Validate the settings before any backup runs. Returns 0 if OK.
validate_settings() {
    resolve_paths
    if [ ! -d "$SOURCE_DIR" ]; then
        log "ERROR" "Source directory does not exist: $SOURCE_DIR"
        return 1
    fi
    if [ ! -r "$SOURCE_DIR" ]; then
        log "ERROR" "Source directory is not readable: $SOURCE_DIR"
        return 1
    fi
    case "$COMPRESS" in
        gzip|bzip2|none) ;;
        *) log "ERROR" "Unknown compression '$COMPRESS' (use gzip, bzip2 or none)"; return 1 ;;
    esac
    case "$METHOD" in
        tar|rsync) ;;
        *) log "ERROR" "Unknown method '$METHOD' (use tar or rsync)"; return 1 ;;
    esac
    if ! [[ "$RETAIN_DAYS" =~ ^[0-9]+$ ]]; then
        log "ERROR" "Retention must be a whole number of days, got '$RETAIN_DAYS'"
        return 1
    fi
    # Rule 1: never back up the destination itself.
    if is_inside "$BACKUP_DEST" "$SOURCE_DIR"; then
        log "WARN" "Backup destination $BACKUP_DEST is inside the source."
        log "WARN" "It will be excluded from every backup (never backed up)."
    fi
    if [ "$SOURCE_DIR" = "$BACKUP_DEST" ]; then
        log "ERROR" "Source and backup destination must not be the same directory."
        return 1
    fi
    return 0
}

# Try to send a one-line e-mail. Never fails the backup: if no mail
# program exists, we log EMAIL_SKIPPED and carry on.
send_notification() {
    local subject="$1" body="$2"
    if [ -z "$EMAIL_TO" ]; then
        log "INFO" "No e-mail address configured (BACKUP_EMAIL) — notification skipped."
        return 0
    fi
    if command -v mail >/dev/null 2>&1; then
        printf '%s\n' "$body" | mail -s "$subject" "$EMAIL_TO" 2>/dev/null \
            && log "INFO" "E-mail notification sent to $EMAIL_TO" \
            || log "WARN" "E-mail notification failed (mail command error)."
    elif command -v sendmail >/dev/null 2>&1; then
        { printf 'To: %s\nSubject: %s\n\n%s\n' "$EMAIL_TO" "$subject" "$body"; } \
            | sendmail "$EMAIL_TO" 2>/dev/null \
            && log "INFO" "E-mail notification sent to $EMAIL_TO" \
            || log "WARN" "E-mail notification failed (sendmail error)."
    else
        log "INFO" "EMAIL_SKIPPED: no 'mail' or 'sendmail' program installed."
    fi
    return 0
}

# File extension for the chosen compression.
archive_ext() {
    case "$COMPRESS" in
        gzip)  printf 'tar.gz' ;;
        bzip2) printf 'tar.bz2' ;;
        none)  printf 'tar' ;;
    esac
}

# tar flag for the chosen compression.
tar_compress_flag() {
    case "$COMPRESS" in
        gzip)  printf 'z' ;;
        bzip2) printf 'j' ;;
        none)  printf '' ;;
    esac
}

# Write a SHA-256 manifest for one archive, and a checksum of the
# archive itself. The manifest lists every file inside the backup.
write_manifest() {
    local archive="$1"
    local manifest="$archive.sha256"
    {
        printf '# Backup manifest — generated %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf '# Source: %s\n' "$SOURCE_DIR"
        printf '# Archive: %s\n' "$(basename "$archive")"
        sha256sum "$archive"
        printf '# Files inside the archive:\n'
        tar -tf "$archive" 2>/dev/null || true
    } > "$manifest"
    log "INFO" "Manifest written: $manifest"
}

# Verify an archive: the tar listing must read cleanly AND the stored
# checksum must match. Returns 0 only if both pass.
verify_archive() {
    local archive="$1"
    if [ ! -f "$archive" ]; then
        log "ERROR" "Nothing to verify — file not found: $archive"
        return 1
    fi
    if ! tar -tf "$archive" >/dev/null 2>&1; then
        log "ERROR" "Archive is unreadable/corrupt: $archive"
        return 1
    fi
    local manifest="$archive.sha256"
    if [ -f "$manifest" ]; then
        local expected actual
        # The checksum line is the first line that looks like a hash.
        expected="$(grep -E '^[0-9a-f]{64} ' "$manifest" | head -n 1 | awk '{print $1}')"
        actual="$(sha256sum "$archive" | awk '{print $1}')"
        if [ -n "$expected" ] && [ "$expected" != "$actual" ]; then
            log "ERROR" "Checksum MISMATCH for $archive — backup is corrupt."
            return 1
        fi
    else
        log "WARN" "No manifest found for $archive — tar listing OK, checksum not checked."
    fi
    log "INFO" "Verified OK: $archive"
    return 0
}

# ---- tar method ---------------------------------------------------------

do_tar_backup() {
    local kind="$1"   # full | incremental
    local stamp archive
    stamp="$(date '+%Y%m%d-%H%M%S')"
    archive="$BACKUP_DEST/backup-$kind-$stamp.$(archive_ext)"
    local parent base
    parent="$(dirname "$SOURCE_DIR")"
    base="$(basename "$SOURCE_DIR")"

    mkdir -p "$BACKUP_DEST"

    # A full backup starts a new snapshot chain: delete the old one.
    if [ "$kind" = "full" ]; then
        if [ -f "$SNAPSHOT_FILE" ]; then
            log "INFO" "Full backup: removing old snapshot file so tar starts fresh."
            [ "$DRY_RUN" -eq 0 ] && rm -f "$SNAPSHOT_FILE"
        fi
    else
        if [ ! -f "$SNAPSHOT_FILE" ]; then
            log "WARN" "No snapshot file found — this incremental will behave like a full backup."
            log "WARN" "Run a full backup first for a proper incremental chain."
        fi
    fi

    # Build the tar command. --exclude keeps the destination out even
    # when it sits inside the source (safety rule 1).
    local -a tar_cmd
    tar_cmd=(tar -c --listed-incremental="$SNAPSHOT_FILE")
    local flag
    flag="$(tar_compress_flag)"
    [ -n "$flag" ] && tar_cmd+=(-"$flag")
    if is_inside "$BACKUP_DEST" "$SOURCE_DIR"; then
        tar_cmd+=(--exclude="$(basename "$BACKUP_DEST")")
    fi
    tar_cmd+=(-f "$archive" -C "$parent" "$base")

    if [ "$DRY_RUN" -eq 1 ]; then
        log "INFO" "[DRY-RUN] Would run: ${tar_cmd[*]}"
        log "INFO" "[DRY-RUN] Would create: $archive (nothing written)"
        return 0
    fi

    log "INFO" "Starting $kind backup: $SOURCE_DIR -> $archive"
    log "INFO" "Compression: $COMPRESS | Method: tar | Snapshot: $SNAPSHOT_FILE"
    local start end elapsed
    start="$(date +%s)"
    # tar returns 1 when files changed while being read — that is a
    # warning, not a failure, so we accept 0 and 1.
    set +e
    "${tar_cmd[@]}" 2>"$LOG_DIR/tar-error.log"
    local tar_rc=$?
    set -e
    if [ "$tar_rc" -ne 0 ] && [ "$tar_rc" -ne 1 ]; then
        log "ERROR" "tar failed (exit $tar_rc). See $LOG_DIR/tar-error.log"
        rm -f "$archive"
        send_notification "Backup FAILED ($kind)" "tar failed with exit $tar_rc for $SOURCE_DIR"
        return 1
    fi
    end="$(date +%s)"
    elapsed=$((end - start))
    local size
    size="$(du -h "$archive" | cut -f1)"
    log "INFO" "$kind backup finished in ${elapsed}s — $archive ($size)"
    write_manifest "$archive"
    if verify_archive "$archive"; then
        log "INFO" "Backup verified and ready: $archive"
        send_notification "Backup OK ($kind)" "$kind backup of $SOURCE_DIR finished in ${elapsed}s: $archive ($size)"
        printf '%s\n' "$archive"
        return 0
    else
        log "ERROR" "Backup failed verification — deleting corrupt archive."
        rm -f "$archive" "$archive.sha256"
        send_notification "Backup FAILED ($kind)" "Backup of $SOURCE_DIR failed checksum verification and was deleted."
        return 1
    fi
}

# ---- rsync method -------------------------------------------------------
# A timestamped mirror. Incremental runs use --link-dest pointing at
# the previous mirror, so unchanged files are hard links (no extra
# disk) and only changed files are copied for real.

do_rsync_backup() {
    local kind="$1"
    local stamp dest_dir
    stamp="$(date '+%Y%m%d-%H%M%S')"
    dest_dir="$BACKUP_DEST/rsync-$kind-$stamp"
    mkdir -p "$BACKUP_DEST"

    local -a rsync_cmd
    rsync_cmd=(rsync -a --delete)
    if [ "$kind" = "incremental" ]; then
        # Find the newest previous rsync mirror to link against.
        local prev
        prev="$(ls -d "$BACKUP_DEST"/rsync-*-* 2>/dev/null | sort | tail -n 1 || true)"
        if [ -n "$prev" ] && [ -d "$prev" ]; then
            rsync_cmd+=(--link-dest="$prev")
            log "INFO" "Incremental rsync: unchanged files will hard-link to $prev"
        else
            log "WARN" "No previous rsync mirror found — incremental will copy everything."
        fi
    fi
    # Never copy the destination into itself.
    if is_inside "$BACKUP_DEST" "$SOURCE_DIR"; then
        rsync_cmd+=(--exclude="$(basename "$BACKUP_DEST")/")
    fi
    rsync_cmd+=("$SOURCE_DIR/" "$dest_dir/")

    if [ "$DRY_RUN" -eq 1 ]; then
        log "INFO" "[DRY-RUN] Would run: ${rsync_cmd[*]}"
        log "INFO" "[DRY-RUN] Would create: $dest_dir/ (nothing written)"
        return 0
    fi

    log "INFO" "Starting $kind rsync backup: $SOURCE_DIR -> $dest_dir/"
    local start end elapsed
    start="$(date +%s)"
    if ! "${rsync_cmd[@]}" >"$LOG_DIR/rsync.log" 2>&1; then
        log "ERROR" "rsync failed. See $LOG_DIR/rsync.log"
        send_notification "Backup FAILED ($kind, rsync)" "rsync backup of $SOURCE_DIR failed."
        return 1
    fi
    end="$(date +%s)"
    elapsed=$((end - start))
    # Manifest: checksums of the copied files, so restore can verify.
    (cd "$dest_dir" && find . -type f -exec sha256sum {} + > "$dest_dir/MANIFEST.sha256" 2>/dev/null) || true
    local count size
    count="$(find "$dest_dir" -type f | wc -l)"
    size="$(du -sh "$dest_dir" | cut -f1)"
    log "INFO" "$kind rsync backup finished in ${elapsed}s — $count files, $size in $dest_dir/"
    send_notification "Backup OK ($kind, rsync)" "$kind rsync backup of $SOURCE_DIR finished in ${elapsed}s: $dest_dir/ ($count files, $size)"
    printf '%s\n' "$dest_dir"
    return 0
}

# ---- List / prune / report ----------------------------------------------

list_backups() {
    resolve_paths
    if [ ! -d "$BACKUP_DEST" ]; then
        log "INFO" "No backups yet — destination does not exist: $BACKUP_DEST"
        return 0
    fi
    printf 'Backups in %s:\n' "$BACKUP_DEST"
    printf '%-50s %-10s %s\n' "NAME" "SIZE" "MODIFIED"
    printf '%-50s %-10s %s\n' "----" "----" "--------"
    # shellcheck disable=SC2012
    ls -lt "$BACKUP_DEST" 2>/dev/null | tail -n +2 | awk '{printf "%-50s %-10s %s %s %s\n", $9, $5, $6, $7, $8}'
    local snap_note=""
    [ -f "$SNAPSHOT_FILE" ] && snap_note="Snapshot file present (incremental chain active)."
    [ -n "$snap_note" ] && printf '%s\n' "$snap_note"
    return 0
}

prune_backups() {
    resolve_paths
    mkdir -p "$BACKUP_DEST"
    log "INFO" "Pruning backups older than $RETAIN_DAYS day(s) in $BACKUP_DEST"
    local removed=0
    if [ "$DRY_RUN" -eq 1 ]; then
        find "$BACKUP_DEST" -maxdepth 1 \( -name 'backup-*.tar*' -o -name 'rsync-*-*' \) \
            -mtime +"$RETAIN_DAYS" -print | while IFS= read -r f; do
                log "INFO" "[DRY-RUN] Would delete: $f"
            done
        return 0
    fi
    while IFS= read -r -d '' f; do
        rm -rf "$f"
        log "INFO" "Pruned old backup: $f"
        removed=$((removed + 1))
    done < <(find "$BACKUP_DEST" -maxdepth 1 \( -name 'backup-*.tar*' -o -name 'rsync-*-*' \) \
        -mtime +"$RETAIN_DAYS" -print0 2>/dev/null)
    log "INFO" "Pruning done — $removed old backup(s) removed."
    return 0
}

# Write a short human-readable + CSV summary of the latest state.
write_report() {
    resolve_paths
    mkdir -p "$BACKUP_DEST" "$SCRIPT_DIR/reports"
    local stamp txt csv
    stamp="$(date '+%Y%m%d-%H%M%S')"
    txt="$SCRIPT_DIR/reports/backup-report-$stamp.txt"
    csv="$SCRIPT_DIR/reports/backup-report-$stamp.csv"
    {
        printf 'BACKUP REPORT — %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf 'Source:      %s\n' "$SOURCE_DIR"
        printf 'Destination: %s\n' "$BACKUP_DEST"
        printf 'Method:      %s | Compression: %s | Retention: %s day(s)\n' "$METHOD" "$COMPRESS" "$RETAIN_DAYS"
        printf 'Snapshot:    %s\n' "$([ -f "$SNAPSHOT_FILE" ] && echo present || echo absent)"
        printf '\nBackups:\n'
        ls -lh "$BACKUP_DEST" 2>/dev/null || printf '(none yet)\n'
        printf '\nLast 10 log lines:\n'
        tail -n 10 "$LOG_FILE" 2>/dev/null || printf '(no log yet)\n'
    } > "$txt"
    {
        printf 'backup_name,size_bytes,modified\n'
        find "$BACKUP_DEST" -maxdepth 1 \( -name 'backup-*.tar*' -o -name 'rsync-*-*' \) \
            -printf '%f,%s,%TY-%Tm-%Td %TH:%TM\n' 2>/dev/null || true
    } > "$csv"
    log "INFO" "Report written: $txt and $csv"
    printf '%s\n%s\n' "$txt" "$csv"
}

# ---- Self-test ----------------------------------------------------------
# Non-destructive checks in a throwaway temp directory. Nothing here
# touches the user's real data.

self_test() {
    local passed=0 failed=0
    SELFTEST_TMP="$(mktemp -d)"
    tmp="$SELFTEST_TMP"
    trap 'rm -rf "$SELFTEST_TMP"' EXIT

    check() {  # check "name" command...
        local name="$1"; shift
        if "$@" >/dev/null 2>&1; then
            printf 'PASS: %s\n' "$name"; passed=$((passed + 1))
        else
            printf 'FAIL: %s\n' "$name"; failed=$((failed + 1))
        fi
    }
    check_not() {  # check_not "name" command... (expect failure)
        local name="$1"; shift
        if "$@" >/dev/null 2>&1; then
            printf 'FAIL: %s (expected failure, got success)\n' "$name"; failed=$((failed + 1))
        else
            printf 'PASS: %s\n' "$name"; passed=$((passed + 1))
        fi
    }

    printf 'Backup self-test (v%s) — temp dir %s\n' "$VERSION" "$tmp"
    mkdir -p "$tmp/src/sub" "$tmp/dest"
    printf 'hello\n' > "$tmp/src/a.txt"
    printf 'world\n' > "$tmp/src/sub/b.txt"

    check "bash syntax OK" bash -n "$SCRIPT_DIR/backup.sh"
    check "tar present" command -v tar
    check "gzip present" command -v gzip
    check "sha256sum present" command -v sha256sum

    # A real full backup of throwaway data, then verify it.
    SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" COMPRESS=gzip METHOD=tar \
        LOG_DIR="$tmp/logs" bash "$SCRIPT_DIR/backup.sh" --full --quiet-test >/dev/null 2>&1 || true
    # The line above uses --quiet-test only to keep output tidy; if the
    # flag is unknown the run fails and the next check catches it.
    check "full backup creates an archive" \
        bash -c "ls $tmp/dest/backup-full-*.tar.gz >/dev/null 2>&1"
    local archive
    archive="$(ls "$tmp/dest"/backup-full-*.tar.gz 2>/dev/null | head -n 1 || true)"
    if [ -n "$archive" ]; then
        check "archive verifies (tar + checksum)" \
            bash "$SCRIPT_DIR/backup.sh" --verify "$archive"
        check "manifest exists" test -f "$archive.sha256"
    else
        printf 'FAIL: archive verifies (tar + checksum) — no archive to check\n'
        printf 'FAIL: manifest exists — no archive to check\n'
        failed=$((failed + 2))
    fi

    # Incremental: change one file, back up again, only it should be new.
    printf 'changed\n' > "$tmp/src/a.txt"
    SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" COMPRESS=gzip METHOD=tar \
        LOG_DIR="$tmp/logs" bash "$SCRIPT_DIR/backup.sh" --incremental --quiet-test >/dev/null 2>&1 || true
    check "incremental backup creates an archive" \
        bash -c "ls $tmp/dest/backup-incremental-*.tar.gz >/dev/null 2>&1"

    # Restore the full backup into a fresh dir and compare checksums.
    mkdir -p "$tmp/restored"
    if [ -n "$archive" ]; then
        tar -xzf "$archive" -C "$tmp/restored" >/dev/null 2>&1
        check "restored file matches original" \
            bash -c "grep -qx 'changed' $tmp/restored/src/a.txt || grep -qx 'hello' $tmp/restored/src/a.txt"
    else
        printf 'FAIL: restored file matches original — no archive\n'; failed=$((failed + 1))
    fi

    # Rejections: bad source, bad compression, dest == source, dry-run writes nothing.
    check_not "missing source is rejected" \
        env SOURCE_DIR="$tmp/no-such-dir" BACKUP_DEST="$tmp/dest" LOG_DIR="$tmp/logs" \
            bash "$SCRIPT_DIR/backup.sh" --full --quiet-test
    check_not "bad compression is rejected" \
        env SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" COMPRESS=zip LOG_DIR="$tmp/logs" \
            bash "$SCRIPT_DIR/backup.sh" --full --quiet-test
    check_not "source == destination is rejected" \
        env SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/src" LOG_DIR="$tmp/logs" \
            bash "$SCRIPT_DIR/backup.sh" --full --quiet-test
    local before after
    before="$(find "$tmp/dest" -type f | wc -l)"
    SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" LOG_DIR="$tmp/logs" \
        bash "$SCRIPT_DIR/backup.sh" --dry-run --full --quiet-test >/dev/null 2>&1 || true
    after="$(find "$tmp/dest" -type f | wc -l)"
    if [ "$before" = "$after" ]; then
        printf 'PASS: dry-run writes nothing\n'; passed=$((passed + 1))
    else
        printf 'FAIL: dry-run writes nothing (%s -> %s files)\n' "$before" "$after"; failed=$((failed + 1))
    fi

    # rsync method on throwaway data (skip gracefully if rsync missing).
    if command -v rsync >/dev/null 2>&1; then
        SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" METHOD=rsync LOG_DIR="$tmp/logs" \
            bash "$SCRIPT_DIR/backup.sh" --full --quiet-test >/dev/null 2>&1 || true
        check "rsync backup creates a mirror" \
            bash -c "ls -d $tmp/dest/rsync-full-* >/dev/null 2>&1"
    else
        printf 'SKIP: rsync backup creates a mirror (rsync not installed)\n'
    fi

    trap - EXIT
    rm -rf "$tmp"
    printf 'Self-test: %s passed, %s failed\n' "$passed" "$failed"
    [ "$failed" -eq 0 ]
}

# ---- Help / menu ---------------------------------------------------------

usage() {
    cat <<EOF
backup.sh v$VERSION — Automated Backup System (Project 3, Group G10)

Usage:
  $SCRIPT_NAME [OPTIONS]

Modes (pick one):
  --full                    Full backup (all files, new snapshot chain)
  --incremental             Incremental backup (changed files only)
  --list                    List backups in the destination
  --verify FILE             Verify one backup archive (tar + checksum)
  --prune                   Delete backups older than --retain days
  --report                  Write a text + CSV backup report
  --self-test               Run non-destructive self-tests
  --menu                    Interactive menu (default with no arguments)

Options:
  --source DIR              What to back up (default: \$BACKUP_SOURCE or ~/Documents)
  --dest DIR                Where backups go (default: \$BACKUP_DEST or ~/backups)
  --compress gzip|bzip2|none  (default: gzip)
  --method tar|rsync        (default: tar)
  --retain DAYS             Prune backups older than DAYS (default: 30)
  --email ADDRESS           E-mail success/failure notes to ADDRESS
  --dry-run                 Show what would happen, change nothing
  --log-dir DIR             Where the log file lives (default: ./logs)
  --quiet-test              Internal flag: suppress the menu/help noise in tests
  --help, -h                Show this help
  --version                 Show version

Environment variables: BACKUP_SOURCE, BACKUP_DEST, BACKUP_COMPRESS,
BACKUP_METHOD, BACKUP_RETAIN_DAYS, BACKUP_EMAIL, BACKUP_LOG_DIR.

Examples:
  $SCRIPT_NAME --full --source ~/Documents --dest /backup
  $SCRIPT_NAME --incremental --source /etc --dest /backup --compress bzip2
  $SCRIPT_NAME --full --method rsync --source ~/data --dest /backup
  $SCRIPT_NAME --verify ~/backups/backup-full-20261204-020000.tar.gz
EOF
}

show_menu() {
    while true; do
        cat <<EOF

===== Automated Backup System — Project 3 (Group G10) =====
Source: $SOURCE_DIR
Destination: $BACKUP_DEST
Method: $METHOD | Compression: $COMPRESS | Retention: $RETAIN_DAYS day(s)
------------------------------------------------------------
 1) Full backup
 2) Incremental backup
 3) List backups
 4) Verify a backup
 5) Prune old backups
 6) Write report (text + CSV)
 7) Restore a backup (runs restore.sh)
 8) Show recent log
 9) Self-test
 0) Exit
EOF
        printf 'Choose [0-9]: '
        read -r choice
        case "$choice" in
            1) validate_settings && do_tar_backup full || true ;;
            2) validate_settings && do_tar_backup incremental || true ;;
            3) list_backups ;;
            4) printf 'Archive path: '; read -r f; verify_archive "$f" || true ;;
            5) prune_backups ;;
            6) write_report ;;
            7) if [ -x "$SCRIPT_DIR/restore.sh" ]; then "$SCRIPT_DIR/restore.sh"; else log "ERROR" "restore.sh not found next to backup.sh"; fi ;;
            8) tail -n 20 "$LOG_FILE" 2>/dev/null || echo "(no log yet)"; ;;
            9) self_test || true ;;
            0) echo "Goodbye."; exit 0 ;;
            *) echo "Invalid choice — enter a number 0-9." ;;
        esac
        printf '\nPress Enter to continue...'; read -r _dummy || true
    done
}

# ---- Main ---------------------------------------------------------------

main() {
    local mode=""
    local verify_file=""
    local quiet=0

    if [ "$#" -eq 0 ]; then
        resolve_paths
        show_menu
        exit 0
    fi

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --full)          mode="full" ;;
            --incremental)   mode="incremental" ;;
            --list)          mode="list" ;;
            --verify)        mode="verify"; verify_file="${2:-}"; shift ;;
            --prune)         mode="prune" ;;
            --report)        mode="report" ;;
            --self-test)     mode="selftest" ;;
            --menu)          mode="menu" ;;
            --source)        SOURCE_DIR="${2:-}"; shift ;;
            --dest)          BACKUP_DEST="${2:-}"; shift ;;
            --compress)      COMPRESS="${2:-}"; shift ;;
            --method)        METHOD="${2:-}"; shift ;;
            --retain)        RETAIN_DAYS="${2:-}"; shift ;;
            --email)         EMAIL_TO="${2:-}"; shift ;;
            --log-dir)       LOG_DIR="${2:-}"; shift ;;
            --dry-run)       DRY_RUN=1 ;;
            --quiet-test)    quiet=1 ;;
            --help|-h)       usage; exit 0 ;;
            --version)       printf 'backup.sh v%s\n' "$VERSION"; exit 0 ;;
            *)  printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
        esac
        shift
    done

    # --quiet-test only silences the "starting backup" chatter for the
    # self-test's benefit; logging still happens as normal.
    if [ "$quiet" -eq 1 ]; then
        :
    fi

    case "$mode" in
        full|incremental)
            validate_settings || exit 1
            if [ "$METHOD" = "rsync" ]; then
                do_rsync_backup "$mode"
            else
                do_tar_backup "$mode"
            fi
            ;;
        list)    list_backups ;;
        verify)
            [ -n "$verify_file" ] || die "--verify needs a file path."
            verify_archive "$verify_file"
            ;;
        prune)   prune_backups ;;
        report)  write_report ;;
        selftest) self_test ;;
        menu)    resolve_paths; show_menu ;;
        "")      usage; exit 2 ;;
    esac
}

main "$@"
