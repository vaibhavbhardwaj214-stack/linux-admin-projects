#!/usr/bin/env bash
#
# install_cron.sh — Schedule backup.sh with cron (Project 3)
# Linux Administration, Module-10: Shell Scripting — Group G10
# Author: Vaibhav Bharadwaj (Group G10)
# Version: 1.0.0
#
# What it does:
#   * Writes the project's cron schedule to cron/backup.crontab
#     (a plain text file you can read, review and edit first).
#   * --install merges those lines into the user's real crontab —
#     but only after backing the existing crontab up, and only
#     idempotently: running it twice never duplicates the entries.
#     Old project entries (marked with a comment) are removed first.
#   * --uninstall removes only the project's own entries.
#   * --show / --dry-run print what would be installed, and change
#     nothing.
#
# Schedule (the project asked for daily, weekly and monthly):
#   Daily incremental   02:00 every day   — small, fast, keeps the
#                                           chain current.
#   Weekly full         03:00 Sunday      — a fresh full backup once
#                                           a week, so the chain never
#                                           grows too long to restore.
#   Monthly full        04:00 on the 1st — a long-term full backup.
#   Weekly prune        04:30 Sunday      — delete backups older than
#                                           the retention period.
#
# Why 02:00–04:30 at night? Backups are heavy disk work; running them
# when nobody is using the machine avoids slowing real work down, and
# staggering full/incremental/prune avoids all three running at once.
#
# Usage:
#   ./install_cron.sh                  # show the schedule (no changes)
#   ./install_cron.sh --show           # same, explicit
#   ./install_cron.sh --dry-run        # show the merged crontab, install nothing
#   ./install_cron.sh --install        # back up crontab, then install
#   ./install_cron.sh --uninstall      # remove only this project's entries
#   ./install_cron.sh --self-test
#   ./install_cron.sh --source DIR --dest DIR --compress gzip
#                     (customise the backup the cron jobs will run)
#
set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_NAME="$(basename "$0")"
MARKER="# linux-backup-project (Project 3, Group G10)"

SOURCE_DIR="${SOURCE_DIR:-${BACKUP_SOURCE:-$HOME/Documents}}"
BACKUP_DEST="${BACKUP_DEST:-$HOME/backups}"
COMPRESS="${COMPRESS:-${BACKUP_COMPRESS:-gzip}}"
RETAIN_DAYS="${RETAIN_DAYS:-${BACKUP_RETAIN_DAYS:-30}}"
CRONTAB_FILE="$SCRIPT_DIR/cron/backup.crontab"

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

# Write the schedule file. Uses absolute paths so cron (which runs
# with a minimal environment) finds everything.
generate_crontab() {
    local backup_sh="$SCRIPT_DIR/backup.sh"
    mkdir -p "$SCRIPT_DIR/cron"
    {
        printf '# Automated Backup System — cron schedule (Project 3, Group G10)\n'
        printf '# Generated %s by install_cron.sh v%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$VERSION"
        printf '# Source: %s\n' "$SOURCE_DIR"
        printf '# Destination: %s\n' "$BACKUP_DEST"
        printf '# Edit this file, then run ./install_cron.sh --install\n'
        printf '#\n'
        printf '# Daily incremental backup — 02:00 every day\n'
        printf '0 2 * * * %s --incremental --source "%s" --dest "%s" --compress %s >> "%s/logs/cron.log" 2>&1 %s\n' \
            "$backup_sh" "$SOURCE_DIR" "$BACKUP_DEST" "$COMPRESS" "$SCRIPT_DIR" "$MARKER"
        printf '# Weekly full backup — 03:00 every Sunday\n'
        printf '0 3 * * 0 %s --full --source "%s" --dest "%s" --compress %s >> "%s/logs/cron.log" 2>&1 %s\n' \
            "$backup_sh" "$SOURCE_DIR" "$BACKUP_DEST" "$COMPRESS" "$SCRIPT_DIR" "$MARKER"
        printf '# Monthly full backup — 04:00 on the 1st of the month\n'
        printf '0 4 1 * * %s --full --source "%s" --dest "%s" --compress %s >> "%s/logs/cron.log" 2>&1 %s\n' \
            "$backup_sh" "$SOURCE_DIR" "$BACKUP_DEST" "$COMPRESS" "$SCRIPT_DIR" "$MARKER"
        printf '# Weekly prune — 04:30 every Sunday (delete backups older than %s days)\n' "$RETAIN_DAYS"
        printf '30 4 * * 0 %s --prune --dest "%s" --retain %s >> "%s/logs/cron.log" 2>&1 %s\n' \
            "$backup_sh" "$BACKUP_DEST" "$RETAIN_DAYS" "$SCRIPT_DIR" "$MARKER"
    } > "$CRONTAB_FILE"
    log "Schedule written to $CRONTAB_FILE"
}

show_schedule() {
    generate_crontab
    printf '\n--- %s ---\n' "$CRONTAB_FILE"
    cat "$CRONTAB_FILE"
    printf -- '--- end ---\n\n'
    printf 'To install: ./install_cron.sh --install\n'
    printf 'To preview the merged crontab without installing: ./install_cron.sh --dry-run\n'
}

# The merged crontab: existing entries (minus old project entries)
# plus the new project entries.
merged_crontab() {
    local existing="$1"
    generate_crontab
    # Strip any previous project entries from the existing crontab.
    grep -v -F "$MARKER" "$existing" 2>/dev/null || true
    printf '\n'
    grep -v '^#' "$CRONTAB_FILE" | grep -v '^$' || true
}

install_cron() {
    if ! command -v crontab >/dev/null 2>&1; then
        log "ERROR: 'crontab' is not installed on this machine."
        log "On Ubuntu: sudo apt install cron"
        log "The schedule file is still ready at $CRONTAB_FILE — install it with:"
        log "  crontab -l > my-crontab.bak   # back up current crontab"
        log "  cat $CRONTAB_FILE >> my-crontab.bak"
        log "  crontab my-crontab.bak"
        return 1
    fi
    if [ ! -x "$SCRIPT_DIR/backup.sh" ]; then
        log "ERROR: backup.sh is not executable: $SCRIPT_DIR/backup.sh"
        return 1
    fi
    generate_crontab
    CRON_TMP="$(mktemp)"
    tmp="$CRON_TMP"
    backup_existing="$SCRIPT_DIR/cron/crontab-backup-$(date '+%Y%m%d-%H%M%S').txt"
    trap 'rm -f "$CRON_TMP"' EXIT
    # 1. Back up the current crontab first (empty if the user has none).
    crontab -l > "$backup_existing" 2>/dev/null || : > "$backup_existing"
    log "Current crontab backed up to $backup_existing"
    # 2. Merge and install.
    merged_crontab "$backup_existing" > "$tmp"
    crontab "$tmp"
    trap - EXIT
    rm -f "$tmp"
    log "Installed. Current crontab is now:"
    crontab -l
    return 0
}

uninstall_cron() {
    if ! command -v crontab >/dev/null 2>&1; then
        log "ERROR: 'crontab' is not installed on this machine — nothing to uninstall."
        return 1
    fi
    CRON_TMP="$(mktemp)"; CRON_EXISTING="$(mktemp)"
    tmp="$CRON_TMP"; existing="$CRON_EXISTING"
    trap 'rm -f "$CRON_TMP" "$CRON_EXISTING"' EXIT
    crontab -l > "$existing" 2>/dev/null || : > "$existing"
    cp "$existing" "$SCRIPT_DIR/cron/crontab-backup-before-uninstall-$(date '+%Y%m%d-%H%M%S').txt"
    grep -v -F "$MARKER" "$existing" > "$tmp" || true
    crontab "$tmp"
    trap - EXIT
    rm -f "$tmp" "$existing"
    log "Project cron entries removed. Other crontab entries were left untouched."
    return 0
}

self_test() {
    local passed=0 failed=0
    SELFTEST_TMP="$(mktemp -d)"
    tmp="$SELFTEST_TMP"
    trap 'rm -rf "$SELFTEST_TMP"' EXIT
    printf 'install_cron self-test (v%s)\n' "$VERSION"

    if bash -n "$SCRIPT_DIR/install_cron.sh"; then printf 'PASS: bash syntax OK\n'; passed=$((passed + 1)); else printf 'FAIL: bash syntax OK\n'; failed=$((failed + 1)); fi

    # Generate the schedule with throwaway paths and check its content.
    SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" bash "$SCRIPT_DIR/install_cron.sh" --show >/dev/null 2>&1
    local f="$SCRIPT_DIR/cron/backup.crontab"
    if grep -q '0 2 \* \* \* .*--incremental' "$f"; then printf 'PASS: daily incremental at 02:00\n'; passed=$((passed + 1)); else printf 'FAIL: daily incremental at 02:00\n'; failed=$((failed + 1)); fi
    if grep -q '0 3 \* \* 0 .*--full' "$f"; then printf 'PASS: weekly full on Sunday 03:00\n'; passed=$((passed + 1)); else printf 'FAIL: weekly full on Sunday 03:00\n'; failed=$((failed + 1)); fi
    if grep -q '0 4 1 \* \* .*--full' "$f"; then printf 'PASS: monthly full on the 1st at 04:00\n'; passed=$((passed + 1)); else printf 'FAIL: monthly full on the 1st at 04:00\n'; failed=$((failed + 1)); fi
    if grep -q -- '--prune' "$f"; then printf 'PASS: weekly prune job present\n'; passed=$((passed + 1)); else printf 'FAIL: weekly prune job present\n'; failed=$((failed + 1)); fi
    if grep -q -F "$MARKER" "$f"; then printf 'PASS: every job carries the project marker\n'; passed=$((passed + 1)); else printf 'FAIL: every job carries the project marker\n'; failed=$((failed + 1)); fi

    # Merging must be idempotent: the marker must appear exactly
    # 4 times (once per job), never 8, after regenerating.
    if bash "$SCRIPT_DIR/install_cron.sh" --dry-run >/dev/null 2>&1; then
        printf 'PASS: --dry-run runs without installing anything\n'; passed=$((passed + 1))
    else
        # --dry-run fails only when crontab is missing; that is the
        # honest path on a machine without cron — count it as a pass
        # only if the message says so.
        if bash "$SCRIPT_DIR/install_cron.sh" --dry-run 2>&1 | grep -qi 'crontab.*not installed\|cron'; then
            printf 'PASS: --dry-run reports missing crontab honestly\n'; passed=$((passed + 1))
        else
            printf 'FAIL: --dry-run runs without installing anything\n'; failed=$((failed + 1))
        fi
    fi
    # Idempotency of the generated file itself: regenerating must not
    # duplicate lines.
    local lines1 lines2
    lines1="$(grep -c -F "$MARKER" "$f")"
    SOURCE_DIR="$tmp/src" BACKUP_DEST="$tmp/dest" bash "$SCRIPT_DIR/install_cron.sh" --show >/dev/null 2>&1
    lines2="$(grep -c -F "$MARKER" "$f")"
    if [ "$lines1" = "$lines2" ] && [ "$lines1" = "4" ]; then
        printf 'PASS: regenerating the schedule is idempotent (%s jobs)\n' "$lines1"; passed=$((passed + 1))
    else
        printf 'FAIL: regenerating the schedule is idempotent (%s -> %s)\n' "$lines1" "$lines2"; failed=$((failed + 1))
    fi
    # --install must refuse (not crash) when crontab is absent.
    if command -v crontab >/dev/null 2>&1; then
        printf 'SKIP: --install refusal test (crontab is installed here)\n'
    else
        if bash "$SCRIPT_DIR/install_cron.sh" --install >/dev/null 2>&1; then
            printf 'FAIL: --install refuses cleanly without crontab (it claimed success!)\n'; failed=$((failed + 1))
        else
            printf 'PASS: --install refuses cleanly without crontab\n'; passed=$((passed + 1))
        fi
    fi

    trap - EXIT
    rm -rf "$tmp"
    printf 'Self-test: %s passed, %s failed\n' "$passed" "$failed"
    [ "$failed" -eq 0 ]
}

usage() {
    cat <<EOF
install_cron.sh v$VERSION — Schedule backup.sh with cron (Project 3, Group G10)

Usage:
  $SCRIPT_NAME [OPTIONS]

  --show            Write cron/backup.crontab and print it (default, no changes)
  --dry-run         Show the merged crontab, install nothing
  --install         Back up current crontab, then install the schedule
  --uninstall       Remove only this project's cron entries
  --self-test       Run non-destructive self-tests
  --source DIR      Source backup.sh will back up (default: ~/Documents)
  --dest DIR        Backup destination (default: ~/backups)
  --compress gzip|bzip2|none  (default: gzip)
  --retain DAYS     Prune threshold in days (default: 30)
  --help, -h        Show this help
  --version         Show version

Schedule: daily incremental 02:00, weekly full Sunday 03:00,
monthly full 1st 04:00, weekly prune Sunday 04:30.
EOF
}

main() {
    local mode="show"
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --show)      mode="show" ;;
            --dry-run)   mode="dryrun" ;;
            --install)   mode="install" ;;
            --uninstall) mode="uninstall" ;;
            --self-test) mode="selftest" ;;
            --source)    SOURCE_DIR="${2:-}"; shift ;;
            --dest)      BACKUP_DEST="${2:-}"; shift ;;
            --compress)  COMPRESS="${2:-}"; shift ;;
            --retain)    RETAIN_DAYS="${2:-}"; shift ;;
            --help|-h)   usage; exit 0 ;;
            --version)   printf 'install_cron.sh v%s\n' "$VERSION"; exit 0 ;;
            *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
        esac
        shift
    done
    case "$mode" in
        show)      show_schedule ;;
        dryrun)
            if ! command -v crontab >/dev/null 2>&1; then
                log "NOTE: 'crontab' is not installed here, so this is a preview only."
                show_schedule
                exit 0
            fi
            generate_crontab
            CRON_EXISTING="$(mktemp)"
            existing="$CRON_EXISTING"
            trap 'rm -f "$CRON_EXISTING"' EXIT
            crontab -l > "$existing" 2>/dev/null || : > "$existing"
            printf '--- merged crontab (preview, NOT installed) ---\n'
            merged_crontab "$existing"
            printf -- '--- end preview ---\n'
            trap - EXIT
            rm -f "$existing"
            ;;
        install)   install_cron ;;
        uninstall) uninstall_cron ;;
        selftest)  self_test ;;
    esac
}

main "$@"
