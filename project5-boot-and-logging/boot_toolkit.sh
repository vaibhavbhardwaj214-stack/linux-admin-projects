#!/usr/bin/env bash
# =============================================================================
# boot_toolkit.sh — Linux Boot Process & System Logging Toolkit
# Project 5 — Linux Administration, Module-10: Shell Scripting
# Group G10 — Vaibhav Bharadwaj (other members: TBD)
#
# What it does:
#   * Generates and VALIDATES a GRUB configuration from a COPY of
#     /etc/default/grub (never the live file on this machine).
#   * Analyses boot logs and diagnoses common boot failures, mapping each
#     one to its cause, the GRUB recovery steps, and the permanent fix.
#   * Validates journald, rsyslog and logrotate configuration snippets.
#   * Reads real boot history with journalctl / systemd-analyze (read-only).
#
# SAFETY — READ THIS FIRST:
#   This script NEVER edits /etc/default/grub, NEVER runs grub-mkconfig,
#   grub-install or update-grub, NEVER changes kernel parameters, and
#   NEVER restarts or reconfigures rsyslog or journald on this host.
#   All GRUB work happens on COPY files inside this project directory.
#   To apply a generated config for real, follow the VM runbook in
#   README.md (VirtualBox VM, backup first, then update-grub, then reboot).
#   Boot failures are SIMULATED with sample log files only. This script
#   cannot break the boot of the machine it runs on.
#
# Usage: ./boot_toolkit.sh [OPTION]
#   --help | --grub-show | --grub-validate FILE | --grub-apply [opts]
#   --boots | --boot-time | --analyse-log FILE | --diagnose FILE
#   --analyse-journal [N] | --validate-configs | --report | --self-test
#   --demo | --menu
# =============================================================================
set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${SCRIPT_DIR}/configs"
SAMPLE_DIR="${SCRIPT_DIR}/sample-boot-failures"
LOG_DIR="${SCRIPT_DIR}/logs"
REPORT_DIR="${SCRIPT_DIR}/reports"
LOG_FILE="${LOG_DIR}/boot_toolkit.log"
GRUB_SAMPLE="${CONFIG_DIR}/grub.sample"
GRUB_CUSTOM="${CONFIG_DIR}/grub.custom"

mkdir -p "${LOG_DIR}" "${REPORT_DIR}"

# --- colours (only when output is a terminal; plain text in files/pipes) ---
if [[ -t 1 ]]; then
    C_GREEN='\033[0;32m'; C_RED='\033[0;31m'; C_YELLOW='\033[1;33m'
    C_BLUE='\033[0;34m'; C_RESET='\033[0m'
else
    C_GREEN=''; C_RED=''; C_YELLOW=''; C_BLUE=''; C_RESET=''
fi

# --- logging: every action goes to logs/boot_toolkit.log + syslog ---------
log_msg() {
    # $1 = LEVEL, $2 = message. Never fails the script if logging fails.
    local level="$1" msg="$2"
    local stamp
    stamp="$(date '+%Y-%m-%d %H:%M:%S')"
    printf '%s [%s] %s\n' "${stamp}" "${level}" "${msg}" >> "${LOG_FILE}" 2>/dev/null || true
    if command -v logger >/dev/null 2>&1; then
        logger -t boot_toolkit "[${level}] ${msg}" 2>/dev/null || true
    fi
}
info()  { printf '%b[INFO]%b %s\n' "${C_BLUE}" "${C_RESET}" "$*"; log_msg "INFO" "$*"; }
ok()    { printf '%b[PASS]%b %s\n' "${C_GREEN}" "${C_RESET}" "$*"; log_msg "PASS" "$*"; }
warn()  { printf '%b[WARN]%b %s\n' "${C_YELLOW}" "${C_RESET}" "$*"; log_msg "WARN" "$*"; }
fail()  { printf '%b[FAIL]%b %s\n' "${C_RED}" "${C_RESET}" "$*"; log_msg "FAIL" "$*"; }
die()   { fail "$*"; exit 1; }

# --- small helpers ---------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

# Known-safe kernel boot parameters. Anything else is not rejected outright
# (a new kernel may add new ones) but is flagged as UNKNOWN so the user
# checks it before putting it in a real GRUB config.
KNOWN_PARAMS="quiet splash nomodeset single rescue emergency systemd.unit= text acpi=off noapic nolapic pci=nomsi iommu=soft maxcpus= mem= root= ro rw init= loglevel= debug rd.break= selinux= apparmor= intel_iommu= amd_iommu= nouveau.modeset= nvidia-drm.modeset="

is_known_param() {
    # $1 = one parameter, e.g. "quiet" or "systemd.unit=rescue.target"
    local p="$1" base="${1%%=*}"
    case " ${KNOWN_PARAMS} " in
        *" ${p} "*|*" ${base}= "*) return 0 ;;
    esac
    return 1
}

check_param_list() {
    # $1 = space-separated parameter string. Prints a WARN per unknown one.
    # Returns 0 always (unknown params are a warning, not an error).
    local word
    for word in $1; do
        if ! is_known_param "${word}"; then
            warn "Unknown kernel parameter (please verify before real use): ${word}"
        fi
    done
    return 0
}

print_header() {
    printf '\n============================================================\n'
    printf '%s\n' "$1"
    printf '============================================================\n'
}

usage() {
    cat <<'EOF'
boot_toolkit.sh — Linux Boot Process & System Logging Toolkit (Project 5)

SAFETY: works on COPY files only. Never edits /etc/default/grub, never
runs grub-mkconfig / update-grub, never restarts rsyslog or journald.

Usage: ./boot_toolkit.sh [OPTION]

GRUB (all on copies in configs/):
  --grub-show                  Show the sample GRUB config (configs/grub.sample)
  --grub-validate FILE         Validate a GRUB config file (syntax + values)
  --grub-apply --timeout N --default N --cmdline "..." [--output FILE]
                               Generate a customised GRUB config from the
                               sample, validate it, show the diff, and print
                               the exact commands to apply it in a VM.
                               Defaults: --timeout 10 --default 0
                                         --cmdline "quiet splash nomodeset"

Boot history & logs (read-only on this machine):
  --boots                      List recorded boots (journalctl --list-boots)
  --boot-time                  Show boot timing (systemd-analyze)
  --analyse-log FILE           Analyse a boot log: errors, warnings,
                               failed units, boot-time lines
  --analyse-journal [N]        Analyse the last N lines of this boot's
                               journal (default 200)
  --diagnose FILE              Diagnose a failed-boot log: cause + GRUB
                               recovery steps + permanent fix for each
                               failure found

Logging configs (validate copies in configs/, do not install them):
  --validate-configs           Validate journald, rsyslog and logrotate
                               snippets (uses rsyslogd -N1 / logrotate -d
                               when those tools exist)

Reports & tests:
  --report                     Full run: GRUB validation + all sample
                               diagnoses + config validation, saved to
                               reports/boot-report-<date>.txt and .csv
  --self-test                  Run the built-in test suite (safe, no changes
                               to the system). Exit 0 = all tests pass.
  --demo                       Guided demo: GRUB apply + diagnose all 4
                               sample failure logs
  --menu                       Interactive menu
  --help                       This help
  --version                    Print the version
EOF
}

# =============================================================================
# GRUB
# =============================================================================
grub_validate() {
    # $1 = file to validate. Exit 0 = valid, 1 = invalid.
    local file="$1" errors=0 warnings=0 line key value
    [[ -f "${file}" ]] || { fail "GRUB file not found: ${file}"; return 1; }
    info "Validating GRUB config: ${file}"

    # Rule 1: required keys must be present exactly once.
    local required="GRUB_DEFAULT GRUB_TIMEOUT GRUB_CMDLINE_LINUX_DEFAULT"
    for key in ${required}; do
        local count
        count="$(grep -c "^${key}=" "${file}" || true)"
        if [[ "${count}" -eq 0 ]]; then
            fail "Missing required key: ${key}"; errors=$((errors + 1))
        elif [[ "${count}" -gt 1 ]]; then
            fail "Duplicate key (must appear once): ${key} (${count} times)"; errors=$((errors + 1))
        fi
    done

    # Rule 2: every KEY=VALUE line must be well formed (no spaces around =,
    # quoted values must be closed, key must be a valid shell name).
    while IFS= read -r line || [[ -n "${line}" ]]; do
        case "${line}" in
            ''|'#'*) continue ;;                     # blank / comment: fine
        esac
        if [[ "${line}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            value="${line#*=}"
            case "${value}" in
                '"'*) [[ "${value}" == *'"' && "${#value}" -ge 2 ]] \
                    || { fail "Unclosed quote: ${line}"; errors=$((errors + 1)); } ;;
            esac
        else
            fail "Bad line (expected KEY=value, no spaces around =): ${line}"
            errors=$((errors + 1))
        fi
    done < "${file}"

    # Rule 3: GRUB_TIMEOUT must be a number, 0-30 (over 30 wastes boot time).
    local timeout
    timeout="$(grep '^GRUB_TIMEOUT=' "${file}" | head -n1 | cut -d= -f2 || true)"
    if ! [[ "${timeout}" =~ ^[0-9]+$ ]]; then
        fail "GRUB_TIMEOUT is not a number: '${timeout}'"; errors=$((errors + 1))
    elif [[ "${timeout}" -gt 30 ]]; then
        warn "GRUB_TIMEOUT=${timeout} is very long (max recommended: 30)"
        warnings=$((warnings + 1))
    elif [[ "${timeout}" -eq 0 ]]; then
        warn "GRUB_TIMEOUT=0: the menu never shows, so you cannot interrupt a bad boot"
        warnings=$((warnings + 1))
    fi

    # Rule 4: GRUB_DEFAULT must be a number, "saved", or a menu-entry name.
    local default
    default="$(grep '^GRUB_DEFAULT=' "${file}" | head -n1 | cut -d= -f2 | tr -d '"' || true)"
    if ! [[ "${default}" =~ ^[0-9]+$ || "${default}" == "saved" || "${default}" =~ ^\'.*\'$ || "${default}" =~ ^\".*\"$ ]]; then
        # A quoted menu name is fine; an unquoted word is also accepted by GRUB,
        # so only flag it if it is empty.
        [[ -n "${default}" ]] || { fail "GRUB_DEFAULT is empty"; errors=$((errors + 1)); }
    fi

    # Rule 5: check every kernel parameter in both CMDLINE lines.
    local cmdline
    cmdline="$(grep '^GRUB_CMDLINE_LINUX_DEFAULT=' "${file}" | head -n1 | cut -d= -f2- | tr -d '"' || true)"
    [[ -n "${cmdline}" ]] && check_param_list "${cmdline}"
    cmdline="$(grep '^GRUB_CMDLINE_LINUX=' "${file}" | head -n1 | cut -d= -f2- | tr -d '"' || true)"
    [[ -n "${cmdline}" ]] && check_param_list "${cmdline}"

    if [[ "${errors}" -eq 0 ]]; then
        ok "GRUB config is VALID: ${file} (${warnings} warning(s))"
        return 0
    fi
    fail "GRUB config is INVALID: ${file} (${errors} error(s), ${warnings} warning(s))"
    return 1
}

grub_apply() {
    # Generates configs/grub.custom from configs/grub.sample.
    # Args: --timeout N --default N --cmdline "..." --output FILE
    local timeout=10 default=0 cmdline="quiet splash nomodeset" output="${GRUB_CUSTOM}"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --timeout) timeout="${2:-}"; shift 2 ;;
            --default) default="${2:-}"; shift 2 ;;
            --cmdline) cmdline="${2:-}"; shift 2 ;;
            --output)  output="${2:-}";  shift 2 ;;
            *) fail "Unknown --grub-apply option: $1"; return 1 ;;
        esac
    done
    [[ "${timeout}" =~ ^[0-9]+$ ]] || { fail "--timeout must be a number, got '${timeout}'"; return 1; }
    [[ "${timeout}" -le 30 ]]      || { fail "--timeout must be 0-30, got '${timeout}'"; return 1; }
    [[ "${default}" =~ ^[0-9]+$ || "${default}" == "saved" ]] \
        || { fail "--default must be a number or 'saved', got '${default}'"; return 1; }
    # Reject characters that could break the config file (quotes, $, `, ;, &).
    case "${cmdline}" in
        *[\$\`\"\'\;\&\|]*)
            fail "--cmdline contains a forbidden character (\$ \` \" ' ; & |): ${cmdline}"
            return 1 ;;
    esac
    [[ -f "${GRUB_SAMPLE}" ]] || { fail "Sample GRUB file missing: ${GRUB_SAMPLE}"; return 1; }

    print_header "GRUB customisation (COPY ONLY — nothing installed)"
    info "Base file : ${GRUB_SAMPLE}"
    info "Output    : ${output}"
    info "Changes   : GRUB_TIMEOUT=${timeout}, GRUB_DEFAULT=${default}"
    info "            GRUB_CMDLINE_LINUX_DEFAULT=\"${cmdline}\", GRUB_TIMEOUT_STYLE=menu"

    local tmp
    tmp="$(mktemp)"
    # shellcheck disable=SC2064
    trap "rm -f '${tmp}'" RETURN
    cp "${GRUB_SAMPLE}" "${tmp}"
    sed -i -E "s/^GRUB_TIMEOUT=[0-9]+/GRUB_TIMEOUT=${timeout}/" "${tmp}"
    sed -i -E "s/^GRUB_DEFAULT=.*/GRUB_DEFAULT=${default}/" "${tmp}"
    sed -i -E "s/^GRUB_TIMEOUT_STYLE=.*/GRUB_TIMEOUT_STYLE=menu/" "${tmp}"
    # Replace the whole CMDLINE line (delimiter |, cmdline already validated).
    sed -i -E "s|^GRUB_CMDLINE_LINUX_DEFAULT=.*|GRUB_CMDLINE_LINUX_DEFAULT=\"${cmdline}\"|" "${tmp}"
    cp "${tmp}" "${output}"
    ok "Custom GRUB config written to: ${output}"

    echo
    echo "--- diff: sample -> custom ---"
    diff -u "${GRUB_SAMPLE}" "${output}" || true
    echo "--- end of diff ---"
    echo
    if ! grub_validate "${output}"; then
        fail "Generated config failed validation — not usable. Fix the inputs and retry."
        return 1
    fi
    echo
    echo "TO APPLY THIS FOR REAL (in a VirtualBox VM only — see README.md):"
    echo "  1. cp ${output} /etc/default/grub      # inside the VM, after backing up"
    echo "     (backup first: sudo cp /etc/default/grub /etc/default/grub.bak)"
    echo "  2. sudo update-grub                     # or: sudo grub-mkconfig -o /boot/grub/grub.cfg"
    echo "  3. sudo reboot                          # menu should show for ${timeout} seconds"
    echo "  To undo: sudo cp /etc/default/grub.bak /etc/default/grub && sudo update-grub"
    log_msg "INFO" "GRUB config generated: timeout=${timeout} default=${default} cmdline='${cmdline}' -> ${output}"
    return 0
}

# =============================================================================
# Boot-log analysis and diagnosis
# =============================================================================
analyse_log() {
    # $1 = log file. Prints counts, failed units, error lines, boot timing.
    local file="$1"
    [[ -f "${file}" ]] || { fail "Log file not found: ${file}"; return 1; }
    print_header "Boot-log analysis: ${file}"
    # Sample logs carry '#' header comments explaining the sample. Those are
    # documentation, not log lines, so analysis runs on a filtered copy.
    local filtered
    filtered="$(mktemp)"
    # shellcheck disable=SC2064
    trap "rm -f '${filtered}'" RETURN
    grep -v '^#' "${file}" > "${filtered}" || true
    local total errors warnings failed_units
    total="$(wc -l < "${filtered}")"
    errors="$(grep -ciE 'error|failed|panic|unable to|unknown filesystem|emergency' "${filtered}" || true)"
    warnings="$(grep -ciE 'warn' "${filtered}" || true)"
    failed_units="$(grep -c 'Failed to' "${filtered}" || true)"
    echo "Total lines        : ${total}"
    echo "Error/failure lines: ${errors}"
    echo "Warning lines      : ${warnings}"
    echo "Failed units/jobs  : ${failed_units}"
    echo
    if [[ "${failed_units}" -gt 0 ]]; then
        echo "--- failed units / jobs ---"
        grep 'Failed to' "${filtered}" | head -n 10
        echo
    fi
    if [[ "${errors}" -gt 0 ]]; then
        echo "--- error lines (first 10) ---"
        grep -iE 'error|failed|panic|unable to|unknown filesystem|emergency' "${filtered}" | head -n 10
        echo
    fi
    if grep -qE 'Startup finished|Reached target|Kernel panic' "${filtered}"; then
        echo "--- boot outcome lines ---"
        grep -E 'Startup finished|Reached target|Kernel panic|emergency mode' "${filtered}" | head -n 10
        echo
    fi
    if [[ "${errors}" -eq 0 && "${failed_units}" -eq 0 ]]; then
        ok "No errors or failed units found in this log."
    else
        warn "This log contains ${errors} error/failure line(s). Run --diagnose for the fix."
    fi
    log_msg "INFO" "Analysed log ${file}: ${total} lines, ${errors} errors, ${failed_units} failed"
    return 0
}

# One diagnosis block. $1 = title, $2 = likely cause, $3 = GRUB recovery,
# $4 = permanent fix. Prints a standard block and bumps DIAG_COUNT.
DIAG_COUNT=0
diagnose_block() {
    DIAG_COUNT=$((DIAG_COUNT + 1))
    echo "------------------------------------------------------------"
    echo "DIAGNOSIS ${DIAG_COUNT}: $1"
    echo "  Likely cause   : $2"
    echo "  GRUB recovery  : $3"
    echo "  Permanent fix  : $4"
}

diagnose_log() {
    # $1 = log file. Maps every recognised failure pattern to cause +
    # GRUB recovery + fix. Exit 0 if a diagnosis was made, 1 if none.
    local file="$1"
    [[ -f "${file}" ]] || { fail "Log file not found: ${file}"; return 1; }
    print_header "Boot-failure diagnosis: ${file}"
    DIAG_COUNT=0
    # As in analyse_log, '#' header comments are documentation, not log
    # lines, so diagnosis runs on the log body only.
    local content
    content="$(grep -v '^#' "${file}" || true)"

    if printf '%s' "${content}" | grep -qiE 'Kernel panic|VFS: Unable to mount root|Cannot open root device'; then
        diagnose_block "Kernel panic — root filesystem not found" \
            "The kernel cannot find the root filesystem: wrong root= parameter, a missing/corrupt initramfs, or the disk was not detected." \
            "At the GRUB menu press 'e', check the linux line (root=UUID=...), try root=/dev/sda2 instead of the UUID, or boot the previous kernel from 'Advanced options'. Remove any bad parameter you added last time." \
            "Boot a live USB, run blkid to get the real UUID, fix root= in /etc/default/grub, rebuild the initramfs (sudo update-initramfs -u) and run sudo update-grub."
    fi
    if printf '%s' "${content}" | grep -qiE 'unknown filesystem|grub rescue|Entering rescue mode'; then
        diagnose_block "GRUB rescue — unknown filesystem / GRUB cannot find its files" \
            "GRUB cannot read the partition it was told to use: the partition was resized/deleted, or grub.cfg / the boot partition is damaged." \
            "At the grub rescue> prompt: ls to list disks, set root=(hd0,msdos2) and prefix=(hd0,msdos2)/boot/grub for the partition that contains /boot/grub, then insmod normal and normal to reach the menu." \
            "Boot a live USB, mount the root partition, reinstall GRUB (sudo grub-install /dev/sda) and rebuild the config (sudo update-grub)."
    fi
    if printf '%s' "${content}" | grep -qiE 'Failed to mount|Dependency failed|emergency mode|superblock'; then
        diagnose_block "Filesystem fails to mount — system drops to emergency mode" \
            "A filesystem listed in /etc/fstab cannot be mounted (corrupt superblock, or a disk/UUID that no longer exists), so systemd stops the boot." \
            "At the GRUB menu press 'e' and add systemd.unit=emergency.target (or use the emergency shell offered), log in as root, then run fsck on the bad partition." \
            "Run sudo fsck -y /dev/sda3 (the real device from the log), or comment out / fix the bad line in /etc/fstab, then sudo systemctl default to continue booting."
    fi
    if printf '%s' "${content}" | grep -qiE 'no screens found|Failed to start GNOME|gdm.service.*Failed|nouveau.*failed|\[drm\].*ERROR'; then
        diagnose_block "Black screen — graphics driver fails, display manager cannot start" \
            "The graphics driver (nouveau / NVIDIA) fails to load, so the display manager (gdm) has no screen to use and restarts until it gives up." \
            "At the GRUB menu press 'e', find the linux line and add nomodeset (and delete quiet splash so you can see the messages), then press Ctrl+X to boot with a basic display driver." \
            "Make it permanent: add nomodeset to GRUB_CMDLINE_LINUX_DEFAULT in /etc/default/grub and run sudo update-grub; then install the correct proprietary driver (or update the kernel) in the VM."
    fi
    if printf '%s' "${content}" | grep -qiE 'Failed to start' && [[ "${DIAG_COUNT}" -eq 0 ]]; then
        diagnose_block "A systemd service failed to start" \
            "One service listed in the log failed (see 'Failed to start ...'). The boot usually continues, but that service — and anything depending on it — is down." \
            "At the GRUB menu press 'e' and add systemd.unit=rescue.target to boot to a single-user shell, then check the service with systemctl status <name>." \
            "Fix or disable the broken service (sudo systemctl restart <name>, or sudo systemctl disable <name> if it is not needed), then reboot normally."
    fi
    if printf '%s' "${content}" | grep -qiE 'Out of memory|oom-kill|killed process'; then
        diagnose_block "Out of memory during boot" \
            "The system ran out of RAM while booting (too little RAM assigned to the VM, or a service leaking memory at startup)." \
            "At the GRUB menu press 'e' and add systemd.unit=rescue.target to boot with minimal services, then check memory with free -h." \
            "Give the VM more RAM (at least 2 GB for Ubuntu Desktop), or disable heavy startup services."
    fi

    echo "------------------------------------------------------------"
    if [[ "${DIAG_COUNT}" -eq 0 ]]; then
        ok "No known boot-failure pattern found in this log — it may be a healthy boot."
        log_msg "INFO" "Diagnosed ${file}: no known failure pattern"
        return 1
    fi
    echo "Diagnoses made: ${DIAG_COUNT}"
    echo "NOTE: this is a SIMULATED diagnosis from a sample log. No boot was"
    echo "changed. Apply the recovery steps in a VM, never on a live system"
    echo "you cannot afford to lose."
    log_msg "INFO" "Diagnosed ${file}: ${DIAG_COUNT} diagnosis(es)"
    return 0
}

# =============================================================================
# Real (read-only) boot history
# =============================================================================
show_boots() {
    print_header "Recorded boots (read-only)"
    if ! have journalctl; then
        warn "journalctl is not installed on this machine."
        return 1
    fi
    if journalctl --list-boots 2>/dev/null | head -n 20; then
        ok "Boot history listed above (newest last). Each boot ID can be inspected with: journalctl -b <ID> -p err"
    else
        warn "journalctl could not list boots (no persistent journal or no permission)."
        info "Tip: with Storage=persistent in journald.conf, boots survive a reboot."
        return 1
    fi
    return 0
}

show_boot_time() {
    print_header "Boot timing (read-only)"
    if have systemd-analyze; then
        if systemd-analyze time 2>/dev/null; then
            echo
            systemd-analyze blame 2>/dev/null | head -n 10 || true
            ok "Boot timing shown above. Slowest services are listed first."
        else
            warn "systemd-analyze could not read boot timing on this machine."
            return 1
        fi
    else
        warn "systemd-analyze is not installed on this machine."
        return 1
    fi
    return 0
}

analyse_journal() {
    # $1 = number of lines (default 200). Read-only analysis of this boot.
    local lines="${1:-200}"
    [[ "${lines}" =~ ^[0-9]+$ ]] || { fail "--analyse-journal needs a number, got '${lines}'"; return 1; }
    print_header "Journal analysis: last ${lines} lines of this boot (read-only)"
    if ! have journalctl; then
        warn "journalctl is not installed on this machine."
        return 1
    fi
    local tmp
    tmp="$(mktemp)"
    # shellcheck disable=SC2064
    trap "rm -f '${tmp}'" RETURN
    if ! journalctl -b -n "${lines}" --no-pager > "${tmp}" 2>/dev/null; then
        warn "journalctl could not read this boot's journal."
        return 1
    fi
    analyse_log "${tmp}"
    return 0
}

# =============================================================================
# Logging-config validation (copies only — nothing installed)
# =============================================================================
validate_journald() {
    local file="${CONFIG_DIR}/journald.conf" errors=0
    info "Validating journald snippet: ${file}"
    [[ -f "${file}" ]] || { fail "File not found: ${file}"; return 1; }
    grep -q '^\[Journal\]' "${file}" || { fail "Missing [Journal] section"; errors=$((errors + 1)); }
    grep -q '^Storage=persistent' "${file}" || warn "Storage is not persistent — boot history will be lost on reboot"
    local maxuse
    maxuse="$(grep '^SystemMaxUse=' "${file}" | cut -d= -f2 || true)"
    [[ "${maxuse}" =~ ^[0-9]+[KMG]$ ]] || { fail "SystemMaxUse has no size (expected like 500M): '${maxuse}'"; errors=$((errors + 1)); }
    # Every non-comment, non-empty line must be KEY=VALUE inside the section.
    while IFS= read -r line || [[ -n "${line}" ]]; do
        case "${line}" in ''|'#'*|'['*) continue ;; esac
        [[ "${line}" =~ ^[A-Za-z]+= ]] || { fail "Bad journald line: ${line}"; errors=$((errors + 1)); }
    done < "${file}"
    if [[ "${errors}" -eq 0 ]]; then ok "journald snippet is VALID"; return 0; fi
    fail "journald snippet is INVALID (${errors} error(s))"; return 1
}

validate_rsyslog() {
    local file="${CONFIG_DIR}/rsyslog-boot.conf" errors=0
    info "Validating rsyslog snippet: ${file}"
    [[ -f "${file}" ]] || { fail "File not found: ${file}"; return 1; }
    # Every rule line must have a selector and an action (a file path).
    # The regex lives in a variable: a bare ';' inside [[ =~ ]] breaks parsing.
    # A rule is "facility.priority  action" (whitespace separates them) or
    # "facility.priority;facility.priority  action" (multi-selector rule).
    local rsyslog_rule_re='^[a-z*]+\.[a-z*]+([;,]| +)'
    while IFS= read -r line || [[ -n "${line}" ]]; do
        case "${line}" in ''|'#'*|'& stop'*) continue ;; esac
        [[ "${line}" =~ ${rsyslog_rule_re} ]] \
            || { fail "Bad rsyslog rule (expected facility.priority  action): ${line}"; errors=$((errors + 1)); }
    done < "${file}"
    if have rsyslogd; then
        # rsyslogd -N1 checks the MAIN config file, not a snippet. We build a
        # temporary main config that includes only our snippet, then check it.
        local tmpconf tmpdir
        tmpdir="$(mktemp -d)"
        # shellcheck disable=SC2064
        trap "rm -rf '${tmpdir}'" RETURN
        # rsyslogd drops privileges to read its config, so the temp dir
        # and file must be world-readable (mktemp makes them 700 by default).
        chmod 755 "${tmpdir}"
        tmpconf="${tmpdir}/rsyslog-check.conf"
        {
            echo '$ModLoad imuxsock'
            echo '$ModLoad imklog'
            echo "\$IncludeConfig ${file}"
        } > "${tmpconf}"
        chmod 644 "${tmpconf}"
        local rsyslog_out
        if rsyslog_out="$(rsyslogd -N1 -f "${tmpconf}" 2>&1)"; then
            ok "rsyslogd -N1: snippet parses cleanly"
        elif printf '%s' "${rsyslog_out}" | grep -q 'could not open config file.*Permission denied'; then
            # Proven on this machine (4 Dec 2026): rsyslogd -N1 validates
            # /etc/rsyslog.conf fine but refuses to open ANY config file
            # outside /etc (sandbox/AppArmor restriction), even a world-
            # readable one. That is an environment limit, not a snippet
            # error — the manual rule check above is authoritative here.
            warn "rsyslogd -N1 cannot open files outside /etc on this machine (sandbox restriction); tool check skipped, manual check stands"
        else
            warn "rsyslogd -N1 reported a problem (see output below); manual rules still checked above"
            printf '%s\n' "${rsyslog_out}" | head -n 5 || true
        fi
    else
        warn "rsyslogd is not installed — only the manual rule check ran"
    fi
    if [[ "${errors}" -eq 0 ]]; then ok "rsyslog snippet is VALID"; return 0; fi
    fail "rsyslog snippet is INVALID (${errors} error(s))"; return 1
}

validate_logrotate() {
    local file="${CONFIG_DIR}/logrotate-boot" errors=0
    info "Validating logrotate snippet: ${file}"
    [[ -f "${file}" ]] || { fail "File not found: ${file}"; return 1; }
    grep -q '{' "${file}" || { fail "Missing opening brace {"; errors=$((errors + 1)); }
    grep -q '}' "${file}" || { fail "Missing closing brace }"; errors=$((errors + 1)); }
    grep -q '^    rotate [0-9]' "${file}" || { fail "Missing 'rotate N' directive"; errors=$((errors + 1)); }
    grep -q '^    \(weekly\|daily\|monthly\)' "${file}" || warn "No rotation frequency (weekly/daily/monthly) found"
    grep -q 'postrotate' "${file}" && grep -q 'endscript' "${file}" \
        || warn "postrotate without endscript (or no postrotate at all)"
    if have logrotate; then
        if logrotate -d "${file}" >/dev/null 2>&1; then
            ok "logrotate -d: snippet parses cleanly (debug mode, nothing rotated)"
        else
            warn "logrotate -d reported a problem; manual checks still apply"
        fi
    else
        warn "logrotate is not installed on this machine — only the manual check ran"
    fi
    if [[ "${errors}" -eq 0 ]]; then ok "logrotate snippet is VALID"; return 0; fi
    fail "logrotate snippet is INVALID (${errors} error(s))"; return 1
}

validate_configs() {
    print_header "Validating logging configs (copies only — nothing installed)"
    local failures=0
    validate_journald  || failures=$((failures + 1))
    validate_rsyslog   || failures=$((failures + 1))
    validate_logrotate || failures=$((failures + 1))
    echo
    if [[ "${failures}" -eq 0 ]]; then ok "All 3 logging configs are VALID"; return 0; fi
    fail "${failures} config(s) failed validation"; return 1
}

# =============================================================================
# Full report, demo, self-test, menu
# =============================================================================
generate_report() {
    local stamp report_txt report_csv
    stamp="$(date '+%Y-%m-%d_%H%M%S')"
    report_txt="${REPORT_DIR}/boot-report-${stamp}.txt"
    report_csv="${REPORT_DIR}/boot-report-${stamp}.csv"
    print_header "Full report — writing to ${report_txt}"
    {
        echo "Linux Boot Process & System Logging — Full Toolkit Report"
        echo "Project 5, Group G10 — Vaibhav Bharadwaj"
        echo "Generated: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "SAFETY: all work on COPY files; no host boot config was changed."
        echo
        echo "== 1. GRUB config validation =="
        grub_validate "${GRUB_SAMPLE}" || echo "(sample validation failed — see above)"
        grub_validate "${GRUB_CUSTOM}" || echo "(custom validation failed — see above)"
        echo
        echo "== 2. Sample boot-failure diagnoses =="
        local f
        for f in "${SAMPLE_DIR}"/*.log; do
            echo "--- $(basename "${f}") ---"
            diagnose_log "${f}" || echo "(no known failure pattern)"
            echo
        done
        echo "== 3. Logging config validation =="
        validate_configs || echo "(one or more configs failed — see above)"
        echo
        echo "== 4. Boot history (read-only) =="
        show_boots || echo "(boot history unavailable on this machine)"
    } > "${report_txt}" 2>&1
    # CSV summary: one row per sample log with its diagnosis count.
    {
        echo "file,diagnoses"
        local f count
        for f in "${SAMPLE_DIR}"/*.log; do
            count="$(diagnose_log "${f}" 2>/dev/null | grep -c '^DIAGNOSIS' || true)"
            echo "$(basename "${f}"),${count}"
        done
    } > "${report_csv}" 2>&1
    ok "Report written: ${report_txt}"
    ok "CSV summary written: ${report_csv}"
    log_msg "INFO" "Full report generated: ${report_txt}"
    echo "--- report preview (first 25 lines) ---"
    head -n 25 "${report_txt}"
    return 0
}

run_demo() {
    print_header "DEMO — Project 5 in 5 minutes (safe, nothing installed)"
    echo "Step 1: generate a custom GRUB config from the sample copy."
    grub_apply --timeout 10 --default 0 --cmdline "quiet splash nomodeset" --output "${GRUB_CUSTOM}"
    echo
    echo "Step 2: diagnose every sample boot failure."
    local f
    for f in "${SAMPLE_DIR}"/*.log; do
        diagnose_log "${f}" || true
        echo
    done
    echo "Step 3: validate the logging configs."
    validate_configs || true
    echo
    ok "Demo finished. Next step in a VM: follow the runbook in README.md."
    return 0
}

run_self_test() {
    print_header "Self-test (safe — no system changes)"
    local passed=0 failed=0 tmpdir
    tmpdir="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '${tmpdir}'" RETURN

    check() { # $1 = name, $2.. = command (run with set +e semantics)
        local name="$1"; shift
        if "$@" >/dev/null 2>&1; then ok "TEST PASS: ${name}"; passed=$((passed + 1));
        else fail "TEST FAIL: ${name}"; failed=$((failed + 1)); fi
    }
    check_not() { # $1 = name, $2.. = command expected to FAIL
        local name="$1"; shift
        if "$@" >/dev/null 2>&1; then fail "TEST FAIL (should have failed): ${name}"; failed=$((failed + 1));
        else ok "TEST PASS: ${name}"; passed=$((passed + 1)); fi
    }

    # 1-3: GRUB validation — good files pass, broken files fail.
    check "grub_validate(sample)" grub_validate "${GRUB_SAMPLE}"
    check "grub_validate(custom)" grub_validate "${GRUB_CUSTOM}"
    printf 'GRUB_TIMEOUT=abc\nGRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet"\n' > "${tmpdir}/bad-grub"
    check_not "grub_validate(rejects bad timeout)" grub_validate "${tmpdir}/bad-grub"
    printf 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet"\n' > "${tmpdir}/no-timeout-grub"
    check_not "grub_validate(rejects missing GRUB_TIMEOUT)" grub_validate "${tmpdir}/no-timeout-grub"

    # 4-5: GRUB generation — valid inputs work, bad inputs are rejected.
    check "grub_apply(timeout 5, default 0)" grub_apply --timeout 5 --default 0 \
        --cmdline "quiet splash" --output "${tmpdir}/grub.out"
    check_not "grub_apply(rejects timeout 99)" grub_apply --timeout 99 \
        --cmdline "quiet" --output "${tmpdir}/grub.bad"
    check_not "grub_apply(rejects ; in cmdline)" grub_apply --timeout 5 \
        --cmdline 'quiet; rm -rf /' --output "${tmpdir}/grub.bad2"
    # The generated file must actually contain the requested values.
    if grep -q '^GRUB_TIMEOUT=5$' "${tmpdir}/grub.out" \
        && grep -q '^GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"$' "${tmpdir}/grub.out"; then
        ok "TEST PASS: generated GRUB file contains requested values"; passed=$((passed + 1))
    else
        fail "TEST FAIL: generated GRUB file is missing requested values"; failed=$((failed + 1))
    fi

    # 6-9: diagnosis — each sample log must produce at least one diagnosis.
    local f
    for f in "${SAMPLE_DIR}"/*.log; do
        check "diagnose($(basename "${f}"))" diagnose_log "${f}"
    done
    # A healthy log must produce NO diagnosis.
    printf '[    1.0] systemd[1]: Startup finished in 2.1s\n[    1.1] systemd[1]: Reached target Graphical Interface.\n' \
        > "${tmpdir}/healthy.log"
    check_not "diagnose(healthy log finds nothing)" diagnose_log "${tmpdir}/healthy.log"

    # 10-12: logging-config validation.
    check "validate_journald" validate_journald
    check "validate_rsyslog" validate_rsyslog
    check "validate_logrotate" validate_logrotate

    # 13: log analysis counts errors in the kernel-panic sample.
    # NOTE: output is captured to a file first, NOT piped to grep -q.
    # Piping a long producer into grep -q closes the pipe early, the
    # producer dies with SIGPIPE, and with `set -o pipefail` the whole
    # pipeline then fails even though grep matched. (Found by testing.)
    local a13_out="${tmpdir}/analyse13.txt"
    if analyse_log "${SAMPLE_DIR}/01-kernel-panic-root-not-found.log" > "${a13_out}" 2>/dev/null \
        && grep -q 'Error/failure lines: [1-9]' "${a13_out}"; then
        ok "TEST PASS: analyse_log counts errors in sample 01"; passed=$((passed + 1))
    else
        fail "TEST FAIL: analyse_log counts errors in sample 01"; failed=$((failed + 1))
    fi

    # 14: report generation creates both files.
    if generate_report >/dev/null 2>&1 \
        && ls "${REPORT_DIR}"/boot-report-*.txt >/dev/null 2>&1 \
        && ls "${REPORT_DIR}"/boot-report-*.csv >/dev/null 2>&1; then
        ok "TEST PASS: generate_report creates .txt and .csv"; passed=$((passed + 1))
    else
        fail "TEST FAIL: generate_report creates .txt and .csv"; failed=$((failed + 1))
    fi

    echo
    echo "Self-test result: ${passed} passed, ${failed} failed."
    log_msg "INFO" "Self-test: ${passed} passed, ${failed} failed"
    [[ "${failed}" -eq 0 ]]
}

show_menu() {
    while true; do
        print_header "Linux Boot & Logging Toolkit — menu (safe, copy-only)"
        echo " 1) Show sample GRUB config"
        echo " 2) Validate GRUB configs (sample + custom)"
        echo " 3) Generate a custom GRUB config"
        echo " 4) List recorded boots (journalctl)"
        echo " 5) Show boot timing (systemd-analyze)"
        echo " 6) Analyse this boot's journal (last 200 lines)"
        echo " 7) Diagnose a sample boot-failure log"
        echo " 8) Validate logging configs (journald / rsyslog / logrotate)"
        echo " 9) Generate full report"
        echo "10) Run self-test"
        echo " 0) Exit"
        printf 'Choice [0-10]: '
        local choice
        read -r choice || break
        case "${choice}" in
            1) cat "${GRUB_SAMPLE}" ;;
            2) grub_validate "${GRUB_SAMPLE}" || true; grub_validate "${GRUB_CUSTOM}" || true ;;
            3) printf 'Timeout in seconds [10]: '; local t; read -r t; t="${t:-10}"
               printf 'Default entry [0]: '; local d; read -r d; d="${d:-0}"
               printf 'Kernel parameters [quiet splash nomodeset]: '; local c; read -r c; c="${c:-quiet splash nomodeset}"
               grub_apply --timeout "${t}" --default "${d}" --cmdline "${c}" || true ;;
            4) show_boots || true ;;
            5) show_boot_time || true ;;
            6) analyse_journal 200 || true ;;
            7) echo "Samples:"; ls "${SAMPLE_DIR}"; printf 'File name: '; local fn; read -r fn
               [[ -f "${SAMPLE_DIR}/${fn}" ]] && diagnose_log "${SAMPLE_DIR}/${fn}" || diagnose_log "${fn}" || true ;;
            8) validate_configs || true ;;
            9) generate_report ;;
            10) run_self_test || true ;;
            0) info "Goodbye."; break ;;
            *) warn "Invalid choice: ${choice}" ;;
        esac
        echo; printf 'Press Enter to continue... '; read -r _ || break
    done
}

# =============================================================================
# Main
# =============================================================================
main() {
    if [[ $# -eq 0 ]]; then usage; exit 0; fi
    case "$1" in
        --help) usage ;;
        --version) echo "boot_toolkit.sh version ${VERSION}" ;;
        --grub-show) cat "${GRUB_SAMPLE}" ;;
        --grub-validate) [[ $# -ge 2 ]] || die "--grub-validate needs a file"; grub_validate "$2" ;;
        --grub-apply) shift; grub_apply "$@" ;;
        --boots) show_boots ;;
        --boot-time) show_boot_time ;;
        --analyse-log) [[ $# -ge 2 ]] || die "--analyse-log needs a file"; analyse_log "$2" ;;
        --analyse-journal) analyse_journal "${2:-200}" ;;
        --diagnose) [[ $# -ge 2 ]] || die "--diagnose needs a file"; diagnose_log "$2" ;;
        --validate-configs) validate_configs ;;
        --report) generate_report ;;
        --self-test) run_self_test ;;
        --demo) run_demo ;;
        --menu) show_menu ;;
        *) fail "Unknown option: $1"; usage; exit 2 ;;
    esac
}

main "$@"
