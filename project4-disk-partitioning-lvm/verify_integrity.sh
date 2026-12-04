#!/usr/bin/env bash
# ============================================================================
# verify_integrity.sh — Data-integrity checker for Project 4 (LVM)
# ----------------------------------------------------------------------------
# Course   : L&T EduTech — Linux Administration, Module-10: Shell Scripting
# Activity : 2. Shell Scripting - Part 2
# Project  : 4. Disk Partitioning & Logical Volume Management
# Author   : Vaibhav Bharadwaj (Group G10)
# Version  : 1.0.0
# ----------------------------------------------------------------------------
# WHAT IT DOES
#   Proves the data on a Logical Volume (or on its file-backed slice)
#   survived a storage change. It writes test files with known content,
#   records their sha256 checksums, then reads the files back and
#   compares — PASS only if every checksum matches.
#
#   Why debugfs? On a mounted LV it uses plain cp/sha256sum. On a
#   file-backed slice (no loop device, no mount — this sandbox) it uses
#   debugfs to write/read files inside the ext4 image directly, so the
#   check is still real, not simulated.
#
# USAGE
#   ./verify_integrity.sh --write  --target <lv-mount-dir | image-file>
#   ./verify_integrity.sh --verify --target <lv-mount-dir | image-file>
#   ./verify_integrity.sh --tamper-test --target <image-file>
#       (self-check: corrupts one file on a COPY and proves --verify FAILs)
#   ./verify_integrity.sh --help
#
# EXIT CODES: 0 = all checksums match (PASS), 1 = mismatch / missing file.
# ============================================================================

set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CHECKSUM_FILE="${CHECKSUM_FILE:-$SCRIPT_DIR/lvm-demo/.checksums.sha256}"

# Test files: small, deterministic content (same bytes every run), so a
# checksum change can only mean the storage changed the data.
test_files() {
    printf '%s\n' "readme.txt" "notes.txt" "data.csv"
}

test_content() {
    case "$1" in
        readme.txt) printf 'Project 4 — LVM integrity test file\nLine 2: the quick brown fox\nLine 3: 0123456789\n' ;;
        notes.txt)  printf 'Migration test notes\n- extend, migrate, shrink must not change this file\n- checksum is the proof\n' ;;
        data.csv)   printf 'id,name,marks\n1,alice,88\n2,bob,91\n3,carol,76\n' ;;
    esac
}

usage() {
    cat <<'EOF'
verify_integrity.sh v1.0.0 — checksum data-integrity checker for Project 4

USAGE
  ./verify_integrity.sh --write  --target <mount-dir | image-file>
  ./verify_integrity.sh --verify --target <mount-dir | image-file>
  ./verify_integrity.sh --tamper-test --target <image-file>
  ./verify_integrity.sh --help

  --target can be a mounted LV directory (/mnt/lv_data) or an ext4
  image file (the p2 slice). Mounted dirs use cp/sha256sum; image
  files use debugfs (no mount needed). Checksums live in
  lvm-demo/.checksums.sha256 next to the script.
EOF
}

is_image() { [[ -f "$1" ]]; }

# write_files: put the test files onto the target and record checksums.
write_files() {
    local target="$1"
    local tmp; tmp="$(mktemp -d)"
    # shellcheck disable=SC2064  # $tmp expanded now on purpose (local is gone at RETURN)
    trap "rm -rf '$tmp'" RETURN
    mkdir -p "$(dirname "$CHECKSUM_FILE")"
    : > "$CHECKSUM_FILE"
    local f
    for f in $(test_files); do
        test_content "$f" > "$tmp/$f"
        if is_image "$target"; then
            # Idempotent: debugfs `write` refuses an existing file, so
            # remove it first (|| true: it may not exist yet).
            debugfs -w -R "rm $f" "$target" >/dev/null 2>&1 || true
            debugfs -w -R "write $tmp/$f $f" "$target" >/dev/null 2>&1
        else
            cp "$tmp/$f" "$target/$f"
        fi
        (cd "$tmp" && sha256sum "$f") >> "$CHECKSUM_FILE"
    done
    # Re-read the recorded sums for the log line (accurate, not guessed).
    while read -r sum name; do
        printf '  wrote %-12s sha256=%s\n' "$name" "$sum"
    done < "$CHECKSUM_FILE"
    printf 'Checksums recorded: %s\n' "$CHECKSUM_FILE"
}

# verify_files: read the files back and compare with the recorded sums.
verify_files() {
    local target="$1"
    [[ -f "$CHECKSUM_FILE" ]] || { echo "ERROR: no checksum file yet — run --write first." >&2; return 1; }
    local tmp; tmp="$(mktemp -d)"
    # shellcheck disable=SC2064  # $tmp expanded now on purpose (local is gone at RETURN)
    trap "rm -rf '$tmp'" RETURN
    local passed=0 failed=0 sum name got
    while read -r sum name; do
        if is_image "$target"; then
            if ! debugfs -R "dump $name $tmp/$name" "$target" >/dev/null 2>&1; then
                printf '  FAIL: %s — missing on target\n' "$name"; failed=$((failed+1)); continue
            fi
        else
            if [[ ! -f "$target/$name" ]]; then
                printf '  FAIL: %s — missing on target\n' "$name"; failed=$((failed+1)); continue
            fi
            cp "$target/$name" "$tmp/$name"
        fi
        got="$(sha256sum "$tmp/$name" | awk '{print $1}')"
        if [[ "$got" == "$sum" ]]; then
            printf '  PASS: %s  sha256=%s\n' "$name" "$got"; passed=$((passed+1))
        else
            printf '  FAIL: %s  expected=%s got=%s\n' "$name" "$sum" "$got"; failed=$((failed+1))
        fi
    done < "$CHECKSUM_FILE"
    printf 'INTEGRITY: %s passed, %s failed\n' "$passed" "$failed"
    if [[ "$failed" -eq 0 && "$passed" -gt 0 ]]; then
        echo "RESULT: PASS — data is intact."
        return 0
    fi
    echo "RESULT: FAIL — data changed or is missing. Do not trust this volume."
    return 1
}

# tamper_test: prove --verify can actually catch corruption. Copies the
# image, corrupts one file inside the COPY with debugfs, and checks that
# --verify on the copy FAILs. The original is never touched.
tamper_test() {
    local target="$1"
    is_image "$target" || { echo "ERROR: --tamper-test needs an image file target." >&2; return 1; }
    local tmp; tmp="$(mktemp -d)"
    # shellcheck disable=SC2064  # $tmp expanded now on purpose (local is gone at RETURN)
    trap "rm -rf '$tmp'" RETURN
    cp "$target" "$tmp/tampered.img"
    printf 'CORRUPTED-CONTENT\n' > "$tmp/bad.txt"
    # debugfs `write` refuses to overwrite an existing file, so remove
    # the original first, then write the corrupted content in its place.
    debugfs -w -R "rm readme.txt" "$tmp/tampered.img" >/dev/null 2>&1
    debugfs -w -R "write $tmp/bad.txt readme.txt" "$tmp/tampered.img" >/dev/null 2>&1
    if verify_files "$tmp/tampered.img" >/dev/null 2>&1; then
        echo "TAMPER-TEST: FAIL — verify did NOT catch the corruption (bug!)."
        return 1
    fi
    echo "TAMPER-TEST: PASS — verify correctly reported FAIL on the corrupted copy."
    return 0
}

main() {
    local action="" target=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h) usage; exit 0 ;;
            --version|-v) printf 'verify_integrity.sh %s\n' "$VERSION"; exit 0 ;;
            --write) action="write"; shift ;;
            --verify) action="verify"; shift ;;
            --tamper-test) action="tamper"; shift ;;
            --target) target="$2"; shift 2 ;;
            --checksums) CHECKSUM_FILE="$2"; shift 2 ;;
            *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
        esac
    done
    [[ -n "$action" ]] || { usage; exit 2; }
    [[ -n "$target" ]] || { echo "ERROR: --target is required." >&2; exit 2; }
    if is_image "$target"; then
        command -v debugfs >/dev/null 2>&1 || { echo "ERROR: debugfs is missing (install e2fsprogs)." >&2; exit 1; }
    else
        [[ -d "$target" ]] || { echo "ERROR: target '$target' is neither a file nor a directory." >&2; exit 1; }
    fi
    case "$action" in
        write) write_files "$target" ;;
        verify) verify_files "$target" ;;
        tamper) tamper_test "$target" ;;
    esac
}

main "$@"
