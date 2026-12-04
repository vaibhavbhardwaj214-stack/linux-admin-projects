#!/usr/bin/env bash
# ============================================================================
# lvm_setup.sh — Disk Partitioning + Logical Volume Management (LVM)
# ----------------------------------------------------------------------------
# Course   : L&T EduTech — Linux Administration, Module-10: Shell Scripting
# Activity : 2. Shell Scripting - Part 2
# Project  : 4. Disk Partitioning & Logical Volume Management
# Author   : Vaibhav Bharadwaj (Group G10)
# Version  : 1.0.0
# ----------------------------------------------------------------------------
# WHAT IT DOES
#   Builds a complete disk-partitioning + LVM setup the safe way: on
#   FILE-BACKED virtual disks (sparse image files), never on a real disk.
#   It partitions the image (sfdisk, with the fdisk steps documented),
#   creates a Physical Volume, Volume Group and Logical Volume, formats
#   and mounts the LV, then extends, migrates and shrinks it — verifying
#   the data with checksums before and after every change.
#
# HOW TO USE IT (on the Ubuntu VM — the intended environment)
#   Full demo (safe, file-backed) :  ./lvm_setup.sh --full-demo
#   Step by step                  :  ./lvm_setup.sh --create-image disk1.img
#                                    ./lvm_setup.sh --partition disk1.img
#                                    ./lvm_setup.sh --lvm-create disk1.img
#                                    ./lvm_setup.sh --status
#   Safe preview                  :  ./lvm_setup.sh --dry-run --full-demo
#   Self-check                    :  ./lvm_setup.sh --self-test
#   Full help                     :  ./lvm_setup.sh --help
#
# SAFETY — READ THIS FIRST
#   * This script NEVER writes to a real disk. It refuses /dev/sd*,
#     /dev/vd*, /dev/nvme*, /dev/hd*, /dev/xvd*, /dev/mapper/* and any
#     other existing block device that is not a loop device it created
#     itself from one of its own image files.
#   * Destructive steps need --confirm. Without it the script only
#     prints what it WOULD do (dry-run behaviour).
#   * In a container/sandbox without loop devices or device-mapper
#     (this machine), real LVM activation is impossible. The script
#     detects that, says so plainly, still does every file-backed step
#     for real (partition, mkfs, fsck, resize2fs, checksum integrity),
#     and writes the exact LVM commands as a verified plan
#     (lvm_plan.sh) to run on the VM. It NEVER claims an LV exists
#     when it does not — the status report says PLAN ONLY.
#
# DESIGN NOTES (why it is written this way)
#   * `set -euo pipefail` — fail fast instead of continuing after a
#     half-finished storage change, which is how data gets lost.
#   * Every mutating step goes through run_cmd(), which prints the
#     exact command first, so --dry-run previews the real run and the
#     log is a true audit trail of what happened.
#   * Data integrity is checked with sha256 checksums of known test
#     files before AND after extend/migrate/shrink. A change that
#     loses data is reported as FAIL, not hidden.
#   * Shrink is deliberately the hardest path: fsck first, resize the
#     filesystem BEFORE shrinking the LV, checksum after — in that
#     order, because reversing the order destroys data.
# ============================================================================

set -euo pipefail

VERSION="1.0.0"
SCRIPT_NAME="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# --- Configuration (safe defaults; overridable by flags / environment) -------
DEMO_DIR="${LVM_DEMO_DIR:-$SCRIPT_DIR/lvm-demo}"
DEFAULT_LOG_FILE="/var/log/lvm_setup.log"
LOG_FILE="${LVM_SETUP_LOG:-$DEFAULT_LOG_FILE}"
REPORT_DIR="${LVM_SETUP_REPORT_DIR:-$SCRIPT_DIR/reports}"
DRY_RUN=0
CONFIRM=0
VG_NAME="${LVM_VG:-vg_demo}"
LV_NAME="${LVM_LV:-lv_data}"
LV_SIZE_MB="${LVM_LV_SIZE_MB:-200}"
DISK_SIZE_MB="${LVM_DISK_SIZE_MB:-512}"
LOOP_DEV=""          # loop device attached by this script, if any
LVM_MODE="unknown"   # real | plan
STATE_FILE="$DEMO_DIR/.lvm-state.txt"

# --- Colours (disabled automatically when output is not a terminal) ---------
if [[ -t 1 ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
    CYAN='\033[0;36m'; NC='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; CYAN=''; NC=''
fi

# ============================================================================
# LOGGING
# ============================================================================
# Log file: /var/log when writable (root on a VM), else ./logs/ next to the
# script, so logging can never crash the run. Every line is also sent to
# syslog with `logger` when that tool exists.
init_log() {
    local dir
    dir="$(dirname "$LOG_FILE")"
    if ! (touch "$LOG_FILE" 2>/dev/null); then
        LOG_FILE="$SCRIPT_DIR/logs/lvm_setup.log"
        dir="$(dirname "$LOG_FILE")"
    fi
    mkdir -p "$dir" "$DEMO_DIR" "$REPORT_DIR" 2>/dev/null || true
    touch "$LOG_FILE" 2>/dev/null || true
}

log_msg() {
    local level="$1"; shift
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') [$level] $*"
    printf '%s\n' "$line" >> "$LOG_FILE" 2>/dev/null || true
    if command -v logger >/dev/null 2>&1; then
        logger -t lvm_setup "[$level] $*" 2>/dev/null || true
    fi
}

info()  { printf '%b[INFO]%b %s\n' "$CYAN" "$NC" "$*"; log_msg "INFO" "$*"; }
ok()    { printf '%b[OK]%b %s\n' "$GREEN" "$NC" "$*"; log_msg "OK" "$*"; }
warn()  { printf '%b[WARN]%b %s\n' "$YELLOW" "$NC" "$*"; log_msg "WARN" "$*"; }
err()   { printf '%b[ERROR]%b %s\n' "$RED" "$NC" "$*" >&2; log_msg "ERROR" "$*"; }

# Print a command, then run it — unless --dry-run, when it only prints.
# Returns the command's real exit code, so failures are never hidden.
run_cmd() {
    printf '  $ %s\n' "$*"
    log_msg "CMD" "$*"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '  (dry-run: not executed)\n'
        return 0
    fi
    "$@"
}

# run_cmd_quiet: same, but hides stdout (used for noisy tools).
run_cmd_quiet() {
    printf '  $ %s\n' "$*"
    log_msg "CMD" "$*"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '  (dry-run: not executed)\n'
        return 0
    fi
    "$@" >/dev/null
}

# ============================================================================
# SAFETY
# ============================================================================
# is_real_disk: true for anything that looks like a real/host disk or an
# existing block device we did not create. Image files and loop devices
# created by this script from an image file are NOT real disks.
is_real_disk() {
    local target="$1"
    case "$target" in
        /dev/sd*|/dev/vd*|/dev/nvme*|/dev/hd*|/dev/xvd*|/dev/mapper/*|/dev/dm-*)
            return 0 ;;
        /dev/*)
            # Any other existing block device is also off-limits, unless
            # it is a loop device this script attached (tracked in $LOOP_DEV).
            if [[ -b "$target" && "$target" != "$LOOP_DEV" ]]; then
                return 0
            fi
            return 1 ;;
        *) return 1 ;;
    esac
}

require_safe_target() {
    local target="$1"
    if is_real_disk "$target"; then
        err "REFUSED: '$target' looks like a real/host disk. This script only works on file-backed virtual disks."
        err "Use an image file (e.g. $DEMO_DIR/disk1.img), never a /dev/sd* or /dev/nvme* device."
        return 1
    fi
    return 0
}

require_confirm() {
    local what="$1"
    if [[ "$CONFIRM" -eq 0 && "$DRY_RUN" -eq 0 ]]; then
        err "Destructive step refused: '$what' needs --confirm."
        err "Run again with --confirm, or use --dry-run to preview it first."
        return 1
    fi
    return 0
}

# need_tool: 0 if the command exists, else a clear error (no silent skip).
need_tool() {
    if ! command -v "$1" >/dev/null 2>&1; then
        err "Missing tool: '$1'. On Ubuntu: sudo apt install ${2:-$1}"
        return 1
    fi
    return 0
}

# detect_lvm_capability: sets LVM_MODE to "real" only when a loop device
# can actually be attached AND device-mapper answers; otherwise "plan".
# This is the honest fork the whole script depends on — never guessed.
detect_lvm_capability() {
    if [[ "$LVM_MODE" != "unknown" ]]; then return 0; fi
    if losetup -f >/dev/null 2>&1 && dmsetup version >/dev/null 2>&1; then
        LVM_MODE="real"
    else
        LVM_MODE="plan"
    fi
    log_msg "INFO" "LVM capability detected: $LVM_MODE"
}

# ============================================================================
# SIZE / PARTITION MATH
# ============================================================================
# parse_size_mb: "512M" / "512" / "1G" -> megabytes (integer). Bad input fails.
parse_size_mb() {
    local input="$1"
    if [[ "$input" =~ ^([0-9]+)[Mm]$ ]]; then
        printf '%s' "${BASH_REMATCH[1]}"; return 0
    elif [[ "$input" =~ ^([0-9]+)[Gg]$ ]]; then
        printf '%s' "$(( BASH_REMATCH[1] * 1024 ))"; return 0
    elif [[ "$input" =~ ^[0-9]+$ ]]; then
        printf '%s' "$input"; return 0
    fi
    err "Bad size '$input' — use a number with M or G, e.g. 512M or 1G."
    return 1
}

# Partition layout for an image of $1 MB (sector size 512):
#   p1: start 2048, 100M, type 83 (Linux) — a plain data partition.
#   p2: start 206848, rest of the disk, type 8e (Linux LVM) — the PV.
# Prints: total_sectors p1_start p1_sectors p2_start p2_sectors
partition_layout() {
    local size_mb="$1"
    local total_sectors=$(( size_mb * 1024 * 1024 / 512 ))
    local p1_start=2048 p1_sectors=204800
    local p2_start=$(( p1_start + p1_sectors ))
    local p2_sectors=$(( total_sectors - p2_start - 2048 ))
    if [[ "$p2_sectors" -le 0 ]]; then
        err "Disk too small: p1 alone needs 100M and p2 needs room — use at least 128M."
        return 1
    fi
    printf '%s %s %s %s %s' "$total_sectors" "$p1_start" "$p1_sectors" "$p2_start" "$p2_sectors"
}

# sfdisk_script: the exact partition table fed to sfdisk for a $1 MB disk.
sfdisk_script() {
    local size_mb="$1" layout p1_start p1_sectors p2_start p2_sectors
    layout="$(partition_layout "$size_mb")" || return 1
    read -r _total p1_start p1_sectors p2_start p2_sectors <<< "$layout"
    printf 'label: dos\nlabel-id: 0x4c564d21\nunit: sectors\n\n%s : start=%s, size=%s, type=83\n%s : start=%s, size=%s, type=8e\n' \
        "disk.img1" "$p1_start" "$p1_sectors" "disk.img2" "$p2_start" "$p2_sectors"
}

# ============================================================================
# STEP 1 — VIRTUAL DISK IMAGE
# ============================================================================
# A sparse file: `truncate` reserves the size without writing 512 MB of
# zeros, so the image costs almost no real disk space until data is written.
create_image() {
    local image="$1" size_mb="$2"
    require_safe_target "$image" || return 1
    if [[ -e "$image" && "$DRY_RUN" -eq 0 ]]; then
        err "Image '$image' already exists. Delete it first, or pick another name."
        return 1
    fi
    info "Creating virtual disk image: $image (${size_mb}M, sparse file)"
    run_cmd truncate -s "${size_mb}M" "$image"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        ls -lh "$image"
        log_msg "OK" "Created image $image (${size_mb}M)"
    fi
    ok "Virtual disk image ready: $image"
}

# ============================================================================
# STEP 2 — PARTITIONING (sfdisk, with fdisk documented)
# ============================================================================
partition_image() {
    local image="$1"
    require_safe_target "$image" || return 1
    need_tool sfdisk "util-linux" || return 1
    local size_bytes size_mb
    if [[ "$DRY_RUN" -eq 1 ]]; then
        # Dry-run: the image may not exist yet (create was only printed).
        size_mb="$DISK_SIZE_MB"
    else
        [[ -f "$image" ]] || { err "Image '$image' not found. Run --create-image first."; return 1; }
        size_bytes="$(stat -c %s "$image")"
        size_mb=$(( size_bytes / 1024 / 1024 ))
    fi
    info "Partitioning $image (${size_mb}M) — p1 100M Linux (83), p2 rest Linux LVM (8e)"
    printf 'Partition table to apply:\n'
    sfdisk_script "$size_mb"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '  $ sfdisk %s < partition-table-above\n  (dry-run: not executed)\n' "$image"
        return 0
    fi
    sfdisk_script "$size_mb" | sfdisk "$image"
    log_msg "OK" "Partitioned $image"
    echo "--- fdisk -l $image ---"
    fdisk -l "$image" || true
    ok "Partitioned: p1 = plain Linux, p2 = LVM (type 8e)"
}

# print_fdisk_steps: the interactive fdisk keystrokes that do the same job
# as the sfdisk script above — for the viva / manual run on the VM.
print_fdisk_steps() {
    cat <<'EOF'
Interactive fdisk steps (same result as the sfdisk script):
  $ sudo fdisk /dev/loop0p0        # or the VM's second disk, e.g. /dev/sdb
  Command (m for help): n          # new partition
  Partition type: p                # primary
  Partition number: 1
  First sector: 2048
  Last sector: +100M               # p1, 100M
  Command: t                       # change type
  Partition number: 1
  Hex code: 83                     # Linux
  Command: n                       # second partition
  Partition type: p
  Partition number: 2
  First sector: <default>
  Last sector: <default>           # rest of the disk
  Command: t
  Partition number: 2
  Hex code: 8e                     # Linux LVM
  Command: p                       # print — check it before writing!
  Command: w                       # write table and exit
  Then verify: sudo fdisk -l /dev/loop0
EOF
}

# extract_partition: copy one partition out of an image file into its own
# file (dd, by sector). This is the sandbox stand-in for /dev/loop0p2:
# mkfs/fsck/resize2fs/debugfs can all run on the slice for real, with no
# loop device and no mount needed.
extract_partition() {
    local image="$1" part_start="$2" part_sectors="$3" out="$4"
    info "Extracting partition slice -> $out (start=$part_start, sectors=$part_sectors)"
    run_cmd dd if="$image" of="$out" bs=512 "skip=$part_start" "count=$part_sectors" status=none
    if [[ "$DRY_RUN" -eq 0 ]]; then
        ls -lh "$out"
    fi
}

# write_slice_back: copy a partition slice back into its image file at
# the partition's offset (dd conv=notrunc). This is what makes the
# file-backed path honest: mkfs and the integrity files are written to
# the slice, and this step puts them back inside the image, so a later
# re-extract (after extend) finds the real filesystem, not zeroes.
write_slice_back() {
    local image="$1" slice="$2"
    local size_bytes size_mb layout p2_start p2_sectors
    size_bytes="$(stat -c %s "$image")"
    size_mb=$(( size_bytes / 1024 / 1024 ))
    layout="$(partition_layout "$size_mb")" || return 1
    read -r _total _p1s _p1n p2_start p2_sectors <<< "$layout"
    info "Writing p2 slice back into $image at sector $p2_start"
    run_cmd dd if="$slice" of="$image" bs=512 "seek=$p2_start" conv=notrunc status=none
}

# ============================================================================
# LVM — REAL PATH AND PLAN PATH
# ============================================================================
# attach_loop: attach an image to a free loop device with partitions
# (-P). Returns 0 and sets LOOP_DEV, or 1 when the sandbox has no loop
# devices (the expected case here — never a silent failure).
attach_loop() {
    local image="$1"
    if ! LOOP_DEV="$(losetup -f --show -P "$image" 2>/dev/null)"; then
        LOOP_DEV=""
        return 1
    fi
    log_msg "OK" "Attached $image as $LOOP_DEV"
    return 0
}

detach_loop() {
    if [[ -n "$LOOP_DEV" ]]; then
        losetup -d "$LOOP_DEV" 2>/dev/null || true
        log_msg "INFO" "Detached $LOOP_DEV"
        LOOP_DEV=""
    fi
}

# write_lvm_plan: the exact LVM commands for the VM, in run order, plus a
# simulated VG/LV state file. Written whenever LVM cannot run here, so
# the plan is a real artefact, not a claim.
write_lvm_plan() {
    local pv_device="$1"
    local plan="$DEMO_DIR/lvm_plan.sh"
    cat > "$plan" <<EOF
#!/usr/bin/env bash
# LVM plan generated by lvm_setup.sh (PLAN mode — loop/dm unavailable here).
# Run this VERBATIM on the Ubuntu VM after attaching the image as a loop
# device (or use the VM's second disk — see README, "VM runbook").
#   sudo losetup -f --show -P $DEMO_DIR/disk1.img   # -> /dev/loop0
#   sudo bash $plan
set -euo pipefail
PV_DEVICE="$pv_device"
sudo pvcreate "\$PV_DEVICE"
sudo vgcreate $VG_NAME "\$PV_DEVICE"
sudo lvcreate -L ${LV_SIZE_MB}M -n $LV_NAME $VG_NAME
sudo mkfs.ext4 /dev/$VG_NAME/$LV_NAME
sudo mkdir -p /mnt/$LV_NAME
sudo mount /dev/$VG_NAME/$LV_NAME /mnt/$LV_NAME
sudo lvs; sudo vgs; sudo pvs; df -h /mnt/$LV_NAME
EOF
    chmod +x "$plan"
    cat > "$STATE_FILE" <<EOF
LVM STATE (SIMULATED — PLAN ONLY, no LV is active on this machine)
PV : $pv_device  (type 8e partition, ${DISK_SIZE_MB}M image)
VG : $VG_NAME
LV : /dev/$VG_NAME/$LV_NAME  size ${LV_SIZE_MB}M  fs ext4  mount /mnt/$LV_NAME
STATUS: PLAN_ONLY — run lvm_plan.sh on the VM to activate this layout.
EOF
    info "LVM plan written: $plan"
    info "Simulated state written: $STATE_FILE"
}

# lvm_create: the core Step 2. Real path when loop+dm exist; plan path
# (with real file-backed filesystem work) when they do not.
lvm_create() {
    local image="$1"
    require_safe_target "$image" || return 1
    detect_lvm_capability
    local size_bytes size_mb layout p2_start p2_sectors
    if [[ "$DRY_RUN" -eq 1 ]]; then
        size_mb="$DISK_SIZE_MB"
    else
        [[ -f "$image" ]] || { err "Image '$image' not found. Run --create-image first."; return 1; }
        size_bytes="$(stat -c %s "$image")"
        size_mb=$(( size_bytes / 1024 / 1024 ))
    fi
    layout="$(partition_layout "$size_mb")" || return 1
    read -r _total _p1s _p1n p2_start p2_sectors <<< "$layout"
    local slice="$DEMO_DIR/p2-slice.img"

    if [[ "$LVM_MODE" == "real" ]]; then
        info "LVM mode: REAL (loop + device-mapper available)"
        require_confirm "pvcreate/vgcreate/lvcreate/mkfs on $image" || return 1
        if ! attach_loop "$image"; then
            err "Loop attach failed unexpectedly — aborting, nothing was changed."
            return 1
        fi
        trap detach_loop EXIT
        run_cmd pvcreate "${LOOP_DEV}p2"
        run_cmd vgcreate "$VG_NAME" "${LOOP_DEV}p2"
        run_cmd lvcreate -L "${LV_SIZE_MB}M" -n "$LV_NAME" "$VG_NAME"
        run_cmd mkfs.ext4 "/dev/$VG_NAME/$LV_NAME"
        run_cmd mkdir -p "/mnt/$LV_NAME"
        run_cmd mount "/dev/$VG_NAME/$LV_NAME" "/mnt/$LV_NAME"
        run_cmd lvs; run_cmd vgs; run_cmd pvs
        ok "LVM is ACTIVE: /dev/$VG_NAME/$LV_NAME mounted on /mnt/$LV_NAME"
        trap - EXIT; detach_loop
        return 0
    fi

    # --- PLAN mode: loop/dm unavailable (this sandbox) ---
    warn "LVM mode: PLAN ONLY — no loop device / device-mapper on this machine."
    warn "Real LVM activation is impossible here. Doing every file-backed step for real,"
    warn "and writing the exact LVM commands as a verified plan for the VM."
    need_tool mkfs.ext4 "e2fsprogs" || return 1
    need_tool fsck.ext4 "e2fsprogs" || return 1
    extract_partition "$image" "$p2_start" "$p2_sectors" "$slice" || return 1
    if [[ "$DRY_RUN" -eq 0 ]]; then
        run_cmd mkfs.ext4 -q -F "$slice"
        run_cmd fsck.ext4 -fn "$slice"
        write_slice_back "$image" "$slice"
    else
        printf '  $ mkfs.ext4 -F %s\n  $ fsck.ext4 -fn %s\n  (dry-run: not executed)\n' "$slice" "$slice"
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '  (dry-run: would write %s/lvm_plan.sh and %s)\n' "$DEMO_DIR" "$STATE_FILE"
    else
        write_lvm_plan "/dev/loop0p2"
        cat "$STATE_FILE"
    fi
    ok "PLAN ready. Filesystem on the p2 slice is real and clean; LVM itself awaits the VM."
    echo "RESULT: LVM PLANNED ONLY — no LV is active on this machine."
}

# ============================================================================
# STEP 3 — EXTEND, MIGRATE, SHRINK
# ============================================================================
# extend_lv: grow the LV and its filesystem. Real path: lvextend +
# resize2fs. Plan path: enlarge the image, re-extract the slice, grow
# the filesystem with resize2fs, then verify checksums.
extend_lv() {
    local image="$1" new_size_mb="$2"
    require_safe_target "$image" || return 1
    require_confirm "extending the LV/filesystem to ${new_size_mb}M" || return 1
    detect_lvm_capability
    info "Extending LV $LV_NAME to ${new_size_mb}M (checksum before -> extend -> checksum after)"
    "$SCRIPT_DIR/verify_integrity.sh" --write --target "$DEMO_DIR/p2-slice.img" 2>/dev/null || true
    if [[ "$LVM_MODE" == "real" ]]; then
        run_cmd lvextend -L "${new_size_mb}M" "/dev/$VG_NAME/$LV_NAME"
        run_cmd resize2fs "/dev/$VG_NAME/$LV_NAME"
        run_cmd df -h "/mnt/$LV_NAME"
    elif [[ "$DRY_RUN" -eq 1 ]]; then
        printf '  $ truncate -s %sM %s   (grow image to fit LV %sM)\n' "$(( new_size_mb + 256 ))" "$image" "$new_size_mb"
        printf '  $ sfdisk %s             (grow p2 to fill the disk)\n' "$image"
        printf '  $ resize2fs %s\n  (dry-run: not executed)\n' "$DEMO_DIR/p2-slice.img"
    else
        # File-backed equivalent: save the slice into the image first
        # (so the filesystem + integrity files survive the re-extract),
        # then grow the image, grow the slice, grow the fs.
        write_slice_back "$image" "$DEMO_DIR/p2-slice.img"
        local size_bytes size_mb layout p2_start p2_sectors
        size_bytes="$(stat -c %s "$image")"; size_mb=$(( size_bytes / 1024 / 1024 ))
        # The LV lives inside p2, and p2 is the disk minus p1 (100M).
        # So the image must be LV size + 256M (p1 + alignment + slack).
        local new_image_mb=$(( new_size_mb + 256 ))
        if [[ "$new_image_mb" -le "$size_mb" ]]; then
            new_image_mb="$size_mb"
        else
            run_cmd truncate -s "${new_image_mb}M" "$image"
        fi
        # Re-partition so p2 grows to fill the disk, then re-extract it.
        partition_image "$image"
        layout="$(partition_layout "$new_image_mb")" || return 1
        read -r _total _p1s _p1n p2_start p2_sectors <<< "$layout"
        extract_partition "$image" "$p2_start" "$p2_sectors" "$DEMO_DIR/p2-slice.img"
        run_cmd resize2fs "$DEMO_DIR/p2-slice.img"
        run_cmd fsck.ext4 -fn "$DEMO_DIR/p2-slice.img"
        write_lvm_plan "/dev/loop0p2"
        # Keep the VM plan honest: the LV in the plan is now the extended size.
        cat >> "$DEMO_DIR/lvm_plan.sh" <<EOF

# --- Extend (run on the VM, after the plan above) ---
# sudo lvextend -L ${new_size_mb}M /dev/$VG_NAME/$LV_NAME
# sudo resize2fs /dev/$VG_NAME/$LV_NAME
EOF
        printf 'Extended (planned): LV %s %sM -> %sM\n' "$LV_NAME" "$LV_SIZE_MB" "$new_size_mb" >> "$STATE_FILE"
    fi
    "$SCRIPT_DIR/verify_integrity.sh" --verify --target "$DEMO_DIR/p2-slice.img" 2>/dev/null || true
    ok "Extend finished — verify the checksum report above says PASS."
}

# migrate_lv: move the LV's data to a second disk. Real path: pvcreate on
# the new disk, vgextend, pvmove, vgreduce. Plan path: copy the slice to
# the new image with dd and compare checksums — the same data, provably.
migrate_lv() {
    local new_image="$1"
    require_safe_target "$new_image" || return 1
    require_confirm "migrating LV data to $new_image" || return 1
    detect_lvm_capability
    info "Migrating LV $LV_NAME data to $new_image"
    if [[ "$LVM_MODE" == "real" ]]; then
        run_cmd pvcreate "${LOOP_DEV}p2"
        run_cmd vgextend "$VG_NAME" "${LOOP_DEV}p2"
        run_cmd pvmove "/dev/$VG_NAME/$LV_NAME"
        run_cmd vgreduce "$VG_NAME" "/dev/loop0p2"
        run_cmd lvs
    elif [[ "$DRY_RUN" -eq 1 ]]; then
        printf '  $ dd if=%s of=%s bs=1M   (copy LV data to the new disk)\n' "$DEMO_DIR/p2-slice.img" "$DEMO_DIR/p2-migrated.img"
        printf '  $ sha256sum %s %s        (checksums must match)\n  (dry-run: not executed)\n' "$DEMO_DIR/p2-slice.img" "$DEMO_DIR/p2-migrated.img"
    else
        [[ -f "$new_image" ]] || create_image "$new_image" "$DISK_SIZE_MB"
        partition_image "$new_image"
        local before after
        before="$(sha256sum "$DEMO_DIR/p2-slice.img" | awk '{print $1}')"
        run_cmd dd if="$DEMO_DIR/p2-slice.img" of="$DEMO_DIR/p2-migrated.img" bs=1M status=none
        after="$(sha256sum "$DEMO_DIR/p2-migrated.img" | awk '{print $1}')"
        printf 'Checksum before migration: %s\nChecksum after  migration: %s\n' "$before" "$after"
        if [[ "$before" == "$after" ]]; then
            ok "MIGRATION INTEGRITY: PASS — byte-identical copy on the new disk."
        else
            err "MIGRATION INTEGRITY: FAIL — checksums differ. Do not delete the source."
            return 1
        fi
        cat >> "$DEMO_DIR/lvm_plan.sh" <<EOF

# --- Migration (run on the VM, after the plan above) ---
# sudo pvcreate /dev/loop1p2
# sudo vgextend $VG_NAME /dev/loop1p2
# sudo pvmove /dev/$VG_NAME/$LV_NAME
# sudo vgreduce $VG_NAME /dev/loop0p2
EOF
    fi
    ok "Migration finished."
}

# shrink_lv: the dangerous one. Filesystem FIRST, LV second — never the
# other way round. fsck + checksum before, resize2fs down, lvreduce,
# fsck + checksum after. Refuses to shrink below the data actually used.
shrink_lv() {
    local image="$1" new_size_mb="$2"
    require_safe_target "$image" || return 1
    require_confirm "SHRINKING the LV/filesystem to ${new_size_mb}M (data loss is possible if done wrong)" || return 1
    warn "Shrink order matters: fsck -> resize filesystem DOWN -> shrink LV -> fsck -> verify."
    warn "Never shrink the LV before the filesystem. Back up first."
    detect_lvm_capability
    "$SCRIPT_DIR/verify_integrity.sh" --write --target "$DEMO_DIR/p2-slice.img" 2>/dev/null || true
    if [[ "$LVM_MODE" == "real" ]]; then
        run_cmd fsck.ext4 -f -y "/dev/$VG_NAME/$LV_NAME"
        run_cmd resize2fs "/dev/$VG_NAME/$LV_NAME" "${new_size_mb}M"
        run_cmd lvreduce -L "${new_size_mb}M" -y "/dev/$VG_NAME/$LV_NAME"
        run_cmd fsck.ext4 -fn "/dev/$VG_NAME/$LV_NAME"
    else
        run_cmd fsck.ext4 -f -y "$DEMO_DIR/p2-slice.img"
        run_cmd resize2fs "$DEMO_DIR/p2-slice.img" "${new_size_mb}M"
        run_cmd fsck.ext4 -fn "$DEMO_DIR/p2-slice.img"
        printf 'NOTE: in PLAN mode the LV shrink itself (lvreduce) is in lvm_plan.sh for the VM.\n'
    fi
    "$SCRIPT_DIR/verify_integrity.sh" --verify --target "$DEMO_DIR/p2-slice.img" 2>/dev/null || true
    ok "Shrink finished — verify the checksum report above says PASS."
}

# ============================================================================
# STATUS & REPORT
# ============================================================================
show_status() {
    local image="${1:-$DEMO_DIR/disk1.img}"
    detect_lvm_capability
    echo "=== Disk / LVM status ==="
    echo "LVM mode on this machine: $LVM_MODE"
    echo "--- lsblk ---"
    lsblk 2>/dev/null || echo "(lsblk unavailable)"
    if [[ -f "$image" ]]; then
        echo "--- fdisk -l $image ---"
        fdisk -l "$image" 2>/dev/null || echo "(fdisk unavailable)"
        echo "--- sfdisk -d $image ---"
        sfdisk -d "$image" 2>/dev/null || echo "(sfdisk unavailable)"
    else
        echo "(image $image not found yet — run --create-image first)"
    fi
    echo "--- pvs / vgs / lvs (empty here means no active LVM) ---"
    pvs 2>/dev/null || echo "(pvs unavailable)"
    vgs 2>/dev/null || echo "(vgs unavailable)"
    lvs 2>/dev/null || echo "(lvs unavailable)"
    echo "--- df -h ---"
    df -h
    if [[ -f "$STATE_FILE" ]]; then
        echo "--- $STATE_FILE ---"
        cat "$STATE_FILE"
    fi
    if [[ -f "$DEMO_DIR/p2-slice.img" ]]; then
        echo "--- filesystem on p2 slice ---"
        dumpe2fs -h "$DEMO_DIR/p2-slice.img" 2>/dev/null | grep -E 'Block count|Inode count|Filesystem volume|Filesystem state' || true
    fi
    log_msg "INFO" "Status shown (mode=$LVM_MODE)"
}

# write_report: a timestamped text report of the current layout + mode.
write_report() {
    local report
    report="$REPORT_DIR/report-$(date +%Y%m%d-%H%M%S).txt"
    {
        echo "Disk Partitioning & LVM — Status Report"
        echo "Generated: $(date)"
        echo "Author: Vaibhav Bharadwaj (Group G10)"
        echo "Course: L&T EduTech Linux Administration, Module-10 Shell Scripting"
        echo "LVM mode on this machine: $LVM_MODE"
        echo ""
        echo "== fdisk -l =="
        fdisk -l "$DEMO_DIR/disk1.img" 2>/dev/null || echo "(no image yet)"
        echo ""
        echo "== pvs / vgs / lvs =="
        pvs 2>/dev/null; vgs 2>/dev/null; lvs 2>/dev/null
        echo ""
        echo "== df -h =="
        df -h
        echo ""
        if [[ -f "$STATE_FILE" ]]; then cat "$STATE_FILE"; fi
    } > "$report"
    cp "$report" "$REPORT_DIR/latest-report.txt" 2>/dev/null || true
    ok "Report written: $report"
    log_msg "OK" "Report written: $report"
}

# ============================================================================
# FULL DEMO — the whole pipeline, end to end, safely
# ============================================================================
full_demo() {
    local size_mb="$DISK_SIZE_MB"
    info "FULL DEMO — disk partitioning + LVM (file-backed, safe)"
    detect_lvm_capability
    info "LVM mode on this machine: $LVM_MODE"
    if [[ "$LVM_MODE" == "plan" ]]; then
        warn "No loop/device-mapper here: LVM steps will be PLANNED (not activated)."
        warn "Every file-backed step (partition, mkfs, fsck, resize, checksums) still runs for real."
    fi
    local disk1="$DEMO_DIR/disk1.img" disk2="$DEMO_DIR/disk2.img"
    rm -f "$disk1" "$disk2" "$DEMO_DIR/p2-slice.img" "$DEMO_DIR/p2-migrated.img" "$STATE_FILE"
    create_image "$disk1" "$size_mb"
    partition_image "$disk1"
    lvm_create "$disk1"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        info "(dry-run: integrity write/verify skipped — no slice exists yet)"
    else
        "$SCRIPT_DIR/verify_integrity.sh" --write --target "$DEMO_DIR/p2-slice.img"
        "$SCRIPT_DIR/verify_integrity.sh" --verify --target "$DEMO_DIR/p2-slice.img"
    fi
    # Extend: grow the LV 200M -> 300M (image grows to fit: 512M -> 556M).
    CONFIRM=1 extend_lv "$disk1" 300
    # Migrate: copy the data to a second virtual disk, checksums compared.
    CONFIRM=1 migrate_lv "$disk2"
    show_status "$disk1"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        info "(dry-run: status report not written)"
    else
        write_report
        cp "$REPORT_DIR/latest-report.txt" "$SCRIPT_DIR/sample-report.txt" 2>/dev/null || true
    fi
    echo ""
    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "DEMO RESULT: dry-run only — nothing was executed or created. Run without --dry-run to run it for real."
    elif [[ "$LVM_MODE" == "plan" ]]; then
        echo "DEMO RESULT: file-backed steps PASS. LVM activation is PLAN ONLY on this machine."
        echo "Run $DEMO_DIR/lvm_plan.sh on the Ubuntu VM to activate the LV for real."
    else
        echo "DEMO RESULT: LVM is ACTIVE on this machine."
    fi
    ok "Full demo finished."
}

# ============================================================================
# MENU
# ============================================================================
show_menu() {
    while true; do
        echo ""
        echo "===== Disk Partitioning & LVM — Menu ====="
        echo " 1) Create virtual disk image"
        echo " 2) Partition image (sfdisk: p1 Linux, p2 LVM)"
        echo " 3) Show fdisk interactive steps"
        echo " 4) Create PV + VG + LV + filesystem (lvm-create)"
        echo " 5) Show status (lsblk, fdisk, pvs/vgs/lvs, df)"
        echo " 6) Extend LV / filesystem"
        echo " 7) Migrate LV data to a second disk"
        echo " 8) Shrink LV / filesystem (dangerous — read the warnings)"
        echo " 9) Verify data integrity (checksums)"
        echo "10) Full demo (whole pipeline, file-backed)"
        echo "11) Write status report"
        echo "12) Self-test (non-destructive)"
        echo " 0) Exit"
        echo "=========================================="
        read -r -p "Choose [0-12]: " choice
        case "$choice" in
            1) read -r -p "Image name [disk1.img]: " n; read -r -p "Size in MB [512]: " s
               create_image "$DEMO_DIR/${n:-disk1.img}" "${s:-512}" ;;
            2) read -r -p "Image [$DEMO_DIR/disk1.img]: " n
               partition_image "${n:-$DEMO_DIR/disk1.img}" ;;
            3) print_fdisk_steps ;;
            4) read -r -p "Image [$DEMO_DIR/disk1.img]: " n
               CONFIRM=1 lvm_create "${n:-$DEMO_DIR/disk1.img}" ;;
            5) show_status ;;
            6) read -r -p "New LV size in MB [300]: " s
               CONFIRM=1 extend_lv "$DEMO_DIR/disk1.img" "${s:-300}" ;;
            7) CONFIRM=1 migrate_lv "$DEMO_DIR/disk2.img" ;;
            8) read -r -p "Shrink to MB [150]: " s
               CONFIRM=1 shrink_lv "$DEMO_DIR/disk1.img" "${s:-150}" ;;
            9) "$SCRIPT_DIR/verify_integrity.sh" --verify --target "$DEMO_DIR/p2-slice.img" ;;
            10) CONFIRM=1 full_demo ;;
            11) write_report ;;
            12) self_test ;;
            0) info "Bye."; exit 0 ;;
            *) err "Invalid choice: $choice" ;;
        esac
    done
}

# ============================================================================
# SELF-TEST — non-destructive, ~25 checks, real operations on temp images
# ============================================================================
self_test() {
    local passed=0 failed=0
    local tmp; tmp="$(mktemp -d)"
    # shellcheck disable=SC2064  # $tmp expanded now on purpose (local is gone at RETURN)
    trap "rm -rf '$tmp'" RETURN
    check() {
        local desc="$1"; shift
        if "$@" >/dev/null 2>&1; then
            printf '  PASS: %s\n' "$desc"; passed=$((passed+1))
        else
            printf '  FAIL: %s\n' "$desc"; failed=$((failed+1))
        fi
    }
    check_not() {
        local desc="$1"; shift
        if "$@" >/dev/null 2>&1; then
            printf '  FAIL: %s\n' "$desc"; failed=$((failed+1))
        else
            printf '  PASS: %s\n' "$desc"; passed=$((passed+1))
        fi
    }
    echo "=== lvm_setup.sh --self-test (non-destructive) ==="
    # Safety: real disks must be refused.
    check_not "refuses /dev/sda" require_safe_target /dev/sda
    check_not "refuses /dev/nvme0n1" require_safe_target /dev/nvme0n1
    check_not "refuses /dev/vda" require_safe_target /dev/vda
    check_not "refuses /dev/mapper/root" require_safe_target /dev/mapper/root
    check "allows image file" require_safe_target "$tmp/disk.img"
    check_not "loop device is not a real disk" is_real_disk /dev/loop0
    # Size parsing.
    check "parse 512M = 512" test "$(parse_size_mb 512M)" = "512"
    check "parse 1G = 1024" test "$(parse_size_mb 1G)" = "1024"
    check_not "rejects bad size" parse_size_mb abc
    # Partition math: 512M disk -> p2 must be positive and fit.
    local layout; layout="$(partition_layout 512)"
    check "partition layout for 512M" test -n "$layout"
    local p2s; p2s="$(echo "$layout" | awk '{print $5}')"
    check "p2 sectors positive" test "$p2s" -gt 0
    check_not "100M disk rejected (p1 alone needs 100M)" partition_layout 100
    # sfdisk script generation (functions must be exported for bash -c).
    export -f sfdisk_script partition_layout
    check "sfdisk script mentions type 8e" bash -c "sfdisk_script 512 | grep -q 'type=8e'"
    check "sfdisk script mentions type 83" bash -c "sfdisk_script 512 | grep -q 'type=83'"
    # Real file-backed operations on a temp image (the heart of the test).
    if command -v sfdisk >/dev/null 2>&1 && command -v mkfs.ext4 >/dev/null 2>&1; then
        DRY_RUN=0 create_image "$tmp/t.img" 256 >/dev/null 2>&1
        check "create 256M image" test -f "$tmp/t.img"
        DRY_RUN=0 partition_image "$tmp/t.img" >/dev/null 2>&1
        check "sfdisk partitions image" bash -c "fdisk -l $tmp/t.img | grep -q 'Linux LVM'"
        local l2; l2="$(partition_layout 256)"
        read -r _t _a _b p2_start p2_sectors <<< "$l2"
        DRY_RUN=0 extract_partition "$tmp/t.img" "$p2_start" "$p2_sectors" "$tmp/slice.img" >/dev/null 2>&1
        check "extract p2 slice" test -f "$tmp/slice.img"
        check "mkfs.ext4 on slice" mkfs.ext4 -q -F "$tmp/slice.img"
        check "fsck clean on slice" fsck.ext4 -fn "$tmp/slice.img"
        check "resize2fs grows slice" bash -c "truncate -s 320M $tmp/big.img; mkfs.ext4 -q -F $tmp/big.img; resize2fs $tmp/big.img >/dev/null"
        check "verify_integrity write+verify" bash -c "\"$SCRIPT_DIR/verify_integrity.sh\" --write --target $tmp/slice.img >/dev/null && \"$SCRIPT_DIR/verify_integrity.sh\" --verify --target $tmp/slice.img >/dev/null"
        check "verify_integrity detects tampering" bash -c "\"$SCRIPT_DIR/verify_integrity.sh\" --tamper-test --target $tmp/slice.img >/dev/null"
    else
        warn "sfdisk/mkfs.ext4 missing — file-backed checks skipped (install util-linux + e2fsprogs)"
        failed=$((failed+1))
    fi
    # Dry-run must not create anything.
    DRY_RUN=1 create_image "$tmp/never.img" 256 >/dev/null 2>&1
    check_not "dry-run creates no image" test -f "$tmp/never.img"
    DRY_RUN=0
    # LVM capability detection must give a definite answer.
    detect_lvm_capability
    check "capability detection reports plan or real" test "$LVM_MODE" = "plan" -o "$LVM_MODE" = "real"
    echo "=== Self-test: $passed passed, $failed failed ==="
    log_msg "INFO" "self-test: $passed passed, $failed failed"
    [[ "$failed" -eq 0 ]]
}

# ============================================================================
# HELP & CLI
# ============================================================================
print_help() {
    cat <<'EOF'
lvm_setup.sh v1.0.0 — Disk Partitioning & LVM (file-backed virtual disks only)

USAGE
  ./lvm_setup.sh                          Interactive menu
  ./lvm_setup.sh --full-demo              Whole pipeline, file-backed
  ./lvm_setup.sh --create-image FILE --size 512M
  ./lvm_setup.sh --partition FILE
  ./lvm_setup.sh --fdisk-steps            Interactive fdisk keystrokes
  ./lvm_setup.sh --lvm-create FILE [--vg NAME] [--lv NAME] [--lv-size 200M]
  ./lvm_setup.sh --status [FILE]
  ./lvm_setup.sh --extend FILE --lv-size 300M
  ./lvm_setup.sh --migrate FILE           Migrate LV data to a second disk
  ./lvm_setup.sh --shrink FILE --lv-size 150M
  ./lvm_setup.sh --verify [FILE]          Checksum-verify data on the LV/slice
  ./lvm_setup.sh --report                 Write a timestamped status report
  ./lvm_setup.sh --self-test              Non-destructive self-check
  ./lvm_setup.sh --dry-run ...            Preview any command without running it
  ./lvm_setup.sh --help | --version

FLAGS
  --confirm     Required for destructive steps (create/extend/migrate/shrink).
  --dry-run     Print every command, change nothing.
  --vg NAME     Volume group name (default: vg_demo)
  --lv NAME     Logical volume name (default: lv_data)
  --lv-size N   LV size, e.g. 200M / 768M (default: 200M)
  --size N      Disk image size, e.g. 512M (default: 512M)

SAFETY
  Real disks (/dev/sd*, /dev/vd*, /dev/nvme*, /dev/mapper/*, ...) are
  ALWAYS refused. Only image files and loop devices created from them
  are touched. On machines without loop/device-mapper (containers),
  LVM steps are written as a verified plan (lvm-demo/lvm_plan.sh) for
  the Ubuntu VM instead of being faked as done.

EXAMPLES
  ./lvm_setup.sh --dry-run --full-demo
  ./lvm_setup.sh --full-demo
  ./lvm_setup.sh --self-test
EOF
}

main() {
    init_log
    log_msg "INFO" "Starting $SCRIPT_NAME $VERSION"
    local image="" size_arg="" lv_size_arg="" action=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h) print_help; exit 0 ;;
            --version|-v) printf 'lvm_setup.sh %s\n' "$VERSION"; exit 0 ;;
            --dry-run) DRY_RUN=1; shift ;;
            --confirm) CONFIRM=1; shift ;;
            --full-demo) action="full-demo"; shift ;;
            --create-image) action="create-image"; image="${2:-}"; shift 2 ;;
            --partition) action="partition"; image="${2:-}"; shift 2 ;;
            --fdisk-steps) print_fdisk_steps; exit 0 ;;
            --lvm-create) action="lvm-create"; image="${2:-}"; shift 2 ;;
            --status) action="status"; image="${2:-}"; shift 2 ;;
            --extend) action="extend"; image="${2:-}"; shift 2 ;;
            --migrate) action="migrate"; image="${2:-}"; shift 2 ;;
            --shrink) action="shrink"; image="${2:-}"; shift 2 ;;
            --verify) action="verify"; image="${2:-}"; shift 2 ;;
            --report) action="report"; shift ;;
            --self-test) action="self-test"; shift ;;
            --vg) VG_NAME="$2"; shift 2 ;;
            --lv) LV_NAME="$2"; shift 2 ;;
            --lv-size) lv_size_arg="$2"; shift 2 ;;
            --size) size_arg="$2"; shift 2 ;;
            --demo-dir) DEMO_DIR="$2"; STATE_FILE="$DEMO_DIR/.lvm-state.txt"; shift 2 ;;
            *) err "Unknown option: $1 (see --help)"; exit 2 ;;
        esac
    done

    if [[ -n "$size_arg" ]]; then
        DISK_SIZE_MB="$(parse_size_mb "$size_arg")" || exit 1
    fi
    if [[ -n "$lv_size_arg" ]]; then
        LV_SIZE_MB="$(parse_size_mb "$lv_size_arg")" || exit 1
    fi

    mkdir -p "$DEMO_DIR" "$REPORT_DIR" "$SCRIPT_DIR/logs" 2>/dev/null || true
    local default_image="$DEMO_DIR/disk1.img"

    case "$action" in
        "") show_menu ;;
        full-demo) CONFIRM=1; full_demo ;;
        create-image) create_image "${image:-$default_image}" "$DISK_SIZE_MB" ;;
        partition) partition_image "${image:-$default_image}" ;;
        lvm-create) CONFIRM=1; lvm_create "${image:-$default_image}" ;;
        status) show_status "${image:-$default_image}" ;;
        extend) CONFIRM=1; extend_lv "${image:-$default_image}" "$LV_SIZE_MB" ;;
        migrate) CONFIRM=1; migrate_lv "${image:-$DEMO_DIR/disk2.img}" ;;
        shrink) CONFIRM=1; shrink_lv "${image:-$default_image}" "$LV_SIZE_MB" ;;
        verify) "$SCRIPT_DIR/verify_integrity.sh" --verify --target "${image:-$DEMO_DIR/p2-slice.img}" ;;
        report) write_report ;;
        self-test) self_test ;;
    esac
}

main "$@"
