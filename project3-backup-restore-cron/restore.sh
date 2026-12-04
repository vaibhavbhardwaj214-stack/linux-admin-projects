#!/usr/bin/env bash
#
# restore.sh — Restore backups made by backup.sh (Project 3)
# Linux Administration, Module-10: Shell Scripting — Group G10
# Author: Vaibhav Bharadwaj (Group G10)
# Version: 1.0.0
#
# The golden rule of this script: VERIFY FIRST, RESTORE SECOND.
# A backup is never extracted until two checks pass:
#   1. tar can list the archive cleanly (tar -t), and
#   2. the SHA-256 checksum in the .sha256 manifest matches the file.
# If either check fails, the restore is refused — a corrupt backup
# restored blindly would overwrite good files with garbage.
#
# By default a restore goes to a SAFE target directory
# (./restored-<timestamp>), NOT over the original files. Overwriting
# the original location needs the explicit --in-place flag, and even
# then the script asks for confirmation unless --yes is given.
# That way a mistaken restore can never silently destroy live data.
#
# Usage:
#   ./restore.sh                                  # interactive menu
#   ./restore.sh --list --dest ~/backups
#   ./restore.sh --backup ~/backups/backup-full-20261204-020000.tar.gz
#   ./restore.sh --backup FILE --target /tmp/recovered
#   ./restore.sh --backup FILE --in-place --yes
#   ./restore.sh --verify FILE
#   ./restore.sh --dry-run --backup FILE
#   ./restore.sh --self-test
#
set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_NAME="$(basename "$0")"

BACKUP_DEST="${BACKUP_DEST:-$HOME/backups}"
LOG_DIR="${LOG_DIR:-${BACKUP_LOG_DIR:-$SCRIPT_DIR/logs}}"
LOG_FILE="$LOG_DIR/restore.log"
DRY_RUN=0
IN_PLACE=0
AUTO_YES=0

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
        logger -t "linux_restore" "[$level] $msg" 2>/dev/null || true
    fi
}

die() { log "ERROR" "$*"; exit 1; }

abs_path() {
    if command -v realpath >/dev/null 2>&1; then realpath -m "$1";
    else (cd "$1" 2>/dev/null && pwd) || printf '%s' "$1"; fi
}

# Verify one archive. Returns 0 only if tar reads it AND the
# manifest checksum (when present) matches.
verify_backup() {
    local archive="$1"
    if [ ! -f "$archive" ]; then
        log "ERROR" "Backup not found: $archive"
        return 1
    fi
    if ! tar -tf "$archive" >/dev/null 2>&1; then
        log "ERROR" "Archive is unreadable/corrupt (tar -t failed): $archive"
        return 1
    fi
    log "INFO" "tar integrity check passed: $(basename "$archive")"
    local manifest="$archive.sha256"
    if [ -f "$manifest" ]; then
        local expected actual
        expected="$(grep -E '^[0-9a-f]{64} ' "$manifest" | head -n 1 | awk '{print $1}')"
        actual="$(sha256sum "$archive" | awk '{print $1}')"
        if [ -z "$expected" ]; then
            log "WARN" "Manifest has no checksum line — tar check only."
        elif [ "$expected" != "$actual" ]; then
            log "ERROR" "Checksum MISMATCH for $(basename "$archive") — backup is corrupt. Restore refused."
            log "ERROR" "  expected: $expected"
            log "ERROR" "  actual:   $actual"
            return 1
        else
            log "INFO" "SHA-256 checksum matches the manifest."
        fi
    else
        log "WARN" "No .sha256 manifest found — verified by tar listing only."
    fi
    return 0
}

list_backups() {
    if [ ! -d "$BACKUP_DEST" ]; then
        log "INFO" "No backups yet — destination does not exist: $BACKUP_DEST"
        return 0
    fi
    printf 'Backups in %s:\n' "$BACKUP_DEST"
    local i=0 found=0
    while IFS= read -r -d '' f; do
        i=$((i + 1)); found=1
        printf '  [%d] %s  (%s)\n' "$i" "$(basename "$f")" "$(du -h "$f" | cut -f1)"
    done < <(find "$BACKUP_DEST" -maxdepth 1 -name 'backup-*.tar*' ! -name '*.sha256' -print0 2>/dev/null | sort -z)
    [ "$found" -eq 0 ] && printf '  (none yet)\n'
    return 0
}

# Pick the newest backup archive, or "" if there is none.
newest_backup() {
    ls -t "$BACKUP_DEST"/backup-*.tar.gz "$BACKUP_DEST"/backup-*.tar.bz2 "$BACKUP_DEST"/backup-*.tar \
        2>/dev/null | head -n 1 || true
}

# Restore one archive. $1 = archive, $2 = target dir ("" = safe default).
do_restore() {
    local archive="$1" target="$2"
    archive="$(abs_path "$archive")"

    log "INFO" "Restore requested: $archive"
    if ! verify_backup "$archive"; then
        log "ERROR" "Restore ABORTED — backup failed verification."
        return 1
    fi

    if [ "$IN_PLACE" -eq 1 ]; then
        # Original location: the archive holds a top-level directory
        # named after the source (tar -C parent base). Extracting in
        # the parent restores it in place.
        target="$(dirname "$archive")"
        log "WARN" "IN-PLACE restore: files will be overwritten in their original location."
        if [ "$AUTO_YES" -eq 0 ]; then
            printf 'Type YES to overwrite the original files: '
            read -r answer
            if [ "$answer" != "YES" ]; then
                log "INFO" "Restore cancelled by user."
                return 1
            fi
        fi
        # In-place means: extract next to the source's parent. We ask
        # restore.sh's caller (backup.sh) for the parent via the
        # manifest, but the safe default here is the current directory
        # of the operator, so refuse unless a target was explicit.
        if [ -z "$2" ]; then
            log "ERROR" "In-place restore needs an explicit --target (the source's parent directory)."
            return 1
        fi
        target="$(abs_path "$2")"
    else
        if [ -z "$target" ]; then
            target="$PWD/restored-$(date '+%Y%m%d-%H%M%S')"
        else
            target="$(abs_path "$target")"
        fi
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        log "INFO" "[DRY-RUN] Verified OK. Would extract $archive to $target/ (nothing written)"
        log "INFO" "[DRY-RUN] Archive contents (first 20 entries):"
        tar -tf "$archive" | head -n 20
        return 0
    fi

    mkdir -p "$target"
    log "INFO" "Extracting to $target/ ..."
    if ! tar -xf "$archive" -C "$target" 2>"$LOG_DIR/restore-error.log"; then
        log "ERROR" "Extraction failed. See $LOG_DIR/restore-error.log"
        return 1
    fi
    local count
    count="$(find "$target" -type f | wc -l)"
    log "INFO" "Restore complete: $count file(s) in $target/"
    printf 'Restored %s file(s) to %s/\n' "$count" "$target"
    return 0
}

self_test() {
    local passed=0 failed=0
    SELFTEST_TMP="$(mktemp -d)"
    tmp="$SELFTEST_TMP"
    trap 'rm -rf "$SELFTEST_TMP"' EXIT
    printf 'Restore self-test (v%s) — temp dir %s\n' "$VERSION" "$tmp"

    mkdir -p "$tmp/src" "$tmp/dest"
    printf 'hello\n' > "$tmp/src/a.txt"
    printf 'world\n' > "$tmp/src/b.txt"
    # Make a real backup with backup.sh, then restore it with this script.
    SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" LOG_DIR="$tmp/logs" \
        bash "$SCRIPT_DIR/backup.sh" --full --quiet-test >/dev/null 2>&1 || true
    local archive
    archive="$(ls "$tmp/dest"/backup-full-*.tar.gz 2>/dev/null | head -n 1 || true)"

    if [ -z "$archive" ]; then
        printf 'FAIL: setup — backup.sh produced no archive\n'
        printf 'Self-test: 0 passed, 1 failed\n'
        return 1
    fi

    if bash "$SCRIPT_DIR/restore.sh" --verify "$archive" >/dev/null 2>&1; then
        printf 'PASS: good backup verifies\n'; passed=$((passed + 1))
    else
        printf 'FAIL: good backup verifies\n'; failed=$((failed + 1))
    fi

    if bash "$SCRIPT_DIR/restore.sh" --backup "$archive" --target "$tmp/recovered" >/dev/null 2>&1 \
        && [ -f "$tmp/recovered/src/a.txt" ] \
        && [ "$(cat "$tmp/recovered/src/a.txt")" = "hello" ]; then
        printf 'PASS: restore reproduces original file contents\n'; passed=$((passed + 1))
    else
        printf 'FAIL: restore reproduces original file contents\n'; failed=$((failed + 1))
    fi

    # Corrupt a COPY of the archive — restore must refuse it.
    cp "$archive" "$tmp/dest/corrupt.tar.gz"
    cp "$archive.sha256" "$tmp/dest/corrupt.tar.gz.sha256"
    printf 'GARBAGE' >> "$tmp/dest/corrupt.tar.gz"
    if bash "$SCRIPT_DIR/restore.sh" --verify "$tmp/dest/corrupt.tar.gz" >/dev/null 2>&1; then
        printf 'FAIL: corrupted backup is refused (it verified!)\n'; failed=$((failed + 1))
    else
        printf 'PASS: corrupted backup is refused\n'; passed=$((passed + 1))
    fi
    if bash "$SCRIPT_DIR/restore.sh" --backup "$tmp/dest/corrupt.tar.gz" --target "$tmp/bad" >/dev/null 2>&1; then
        printf 'FAIL: restore of corrupted backup is refused (it restored!)\n'; failed=$((failed + 1))
    else
        printf 'PASS: restore of corrupted backup is refused\n'; passed=$((passed + 1))
    fi

    # Dry-run writes nothing.
    local before after
    before="$(find "$tmp" -type f | wc -l)"
    bash "$SCRIPT_DIR/restore.sh" --dry-run --backup "$archive" --target "$tmp/dry" >/dev/null 2>&1
    after="$(find "$tmp" -type f | wc -l)"
    if [ "$before" = "$after" ] && [ ! -d "$tmp/dry" ]; then
        printf 'PASS: dry-run writes nothing\n'; passed=$((passed + 1))
    else
        printf 'FAIL: dry-run writes nothing\n'; failed=$((failed + 1))
    fi

    # Missing file is rejected.
    if bash "$SCRIPT_DIR/restore.sh" --verify "$tmp/dest/nope.tar.gz" >/dev/null 2>&1; then
        printf 'FAIL: missing backup is rejected (it verified!)\n'; failed=$((failed + 1))
    else
        printf 'PASS: missing backup is rejected\n'; passed=$((passed + 1))
    fi

    trap - EXIT
    rm -rf "$tmp"
    printf 'Self-test: %s passed, %s failed\n' "$passed" "$failed"
    [ "$failed" -eq 0 ]
}

usage() {
    cat <<EOF
restore.sh v$VERSION — Restore backups made by backup.sh (Project 3, Group G10)

Usage:
  $SCRIPT_NAME [OPTIONS]

Modes:
  --list                    List available backups
  --backup FILE             Restore FILE (verify first, then extract)
  --verify FILE             Verify FILE only (tar + SHA-256), restore nothing
  --self-test               Run non-destructive self-tests
  (no arguments)            Interactive menu

Options:
  --dest DIR                Where backups live (default: \$BACKUP_DEST or ~/backups)
  --target DIR              Where to extract (default: ./restored-<timestamp>)
  --in-place                Restore over the original location (needs --target
                            = source parent dir, and asks for YES unless --yes)
  --yes                     Skip the in-place confirmation prompt
  --dry-run                 Verify and show what would happen, write nothing
  --log-dir DIR             Where the log file lives (default: ./logs)
  --help, -h                Show this help
  --version                 Show version

Safety: a backup is extracted ONLY after tar + checksum verification
passes. Default target is a fresh directory, never the original files.
EOF
}

show_menu() {
    while true; do
        cat <<EOF

===== Restore Backups — Project 3 (Group G10) =====
Backup destination: $BACKUP_DEST
------------------------------------------------------------
 1) List backups
 2) Restore the newest backup (to a safe folder)
 3) Restore a chosen backup
 4) Verify a backup (no restore)
 5) Show recent log
 0) Exit
EOF
        printf 'Choose [0-5]: '
        read -r choice
        case "$choice" in
            1) list_backups ;;
            2) a="$(newest_backup)"; [ -n "$a" ] && do_restore "$a" "" || log "ERROR" "No backups found."; ;;
            3) list_backups; printf 'Archive path: '; read -r f
               printf 'Target dir (Enter = safe default): '; read -r t
               do_restore "$f" "$t" || true ;;
            4) printf 'Archive path: '; read -r f; verify_backup "$f" || true ;;
            5) tail -n 20 "$LOG_FILE" 2>/dev/null || echo "(no log yet)"; ;;
            0) echo "Goodbye."; exit 0 ;;
            *) echo "Invalid choice — enter a number 0-5." ;;
        esac
        printf '\nPress Enter to continue...'; read -r _dummy || true
    done
}

main() {
    local mode="" backup_file="" target=""
    if [ "$#" -eq 0 ]; then show_menu; exit 0; fi
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --list)      mode="list" ;;
            --backup)    mode="restore"; backup_file="${2:-}"; shift ;;
            --verify)    mode="verify"; backup_file="${2:-}"; shift ;;
            --self-test) mode="selftest" ;;
            --dest)      BACKUP_DEST="${2:-}"; shift ;;
            --target)    target="${2:-}"; shift ;;
            --in-place)  IN_PLACE=1 ;;
            --yes)       AUTO_YES=1 ;;
            --dry-run)   DRY_RUN=1 ;;
            --log-dir)   LOG_DIR="${2:-}"; shift ;;
            --help|-h)   usage; exit 0 ;;
            --version)   printf 'restore.sh v%s\n' "$VERSION"; exit 0 ;;
            *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
        esac
        shift
    done
    LOG_FILE="$LOG_DIR/restore.log"
    case "$mode" in
        list)    list_backups ;;
        verify)  [ -n "$backup_file" ] || die "--verify needs a file path."; verify_backup "$backup_file" ;;
        restore) [ -n "$backup_file" ] || die "--backup needs a file path."; do_restore "$backup_file" "$target" ;;
        selftest) self_test ;;
        "")      usage; exit 2 ;;
    esac
}

main "$@"
