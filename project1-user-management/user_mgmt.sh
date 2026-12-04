#!/usr/bin/env bash
# ============================================================================
# user_mgmt.sh — User & Group Management Automation
# ----------------------------------------------------------------------------
# Course   : L&T EduTech — Linux Administration, Module-10: Shell Scripting
# Activity : 2. Shell Scripting - Part 2
# Project  : 1. Automate User and Group Management in Linux
# Author   : Vaibhav Bharadwaj (Group G10)
# Version  : 1.0.0
# ----------------------------------------------------------------------------
# WHAT IT DOES
#   Automates the day-to-day user/group administration tasks of a Linux
#   system administrator: create/modify/delete users and groups, manage
#   passwords and password policies, set file permissions, and keep an
#   audit trail (syslog + local log file) with on-demand activity reports.
#
# HOW TO USE IT
#   Interactive menu :  sudo ./user_mgmt.sh
#   One-off command  :  sudo ./user_mgmt.sh --create-user alice
#   Safe preview     :  ./user_mgmt.sh --demo        (changes NOTHING)
#   Self-check       :  ./user_mgmt.sh --self-test   (non-destructive)
#   Full help        :  ./user_mgmt.sh --help
#
# DESIGN NOTES (why it is written this way)
#   * `set -euo pipefail` — fail fast on errors, unset variables and broken
#     pipes, instead of silently continuing after a half-finished change.
#   * Every mutating step goes through run_cmd(), so --dry-run/--demo can
#     preview exactly what would execute without touching the system.
#   * Every action is logged twice (syslog via `logger` + local log file)
#     so the audit trail survives even if one log destination is lost.
#   * Passwords are NEVER echoed, NEVER stored in a variable longer than
#     needed, NEVER written to any log, and NEVER hard-coded anywhere.
#   * All input is validated BEFORE any system command runs, so a typo
#     cannot create a broken account or chmod the wrong directory.
# ============================================================================

set -euo pipefail

VERSION="1.0.0"
SCRIPT_NAME="$(basename "$0")"

# --- Configuration (safe defaults; overridable by flags / environment) -------
# Default log file. If /var/log is not writable (non-root run), we fall back
# to ./logs/user_mgmt.log next to the script so logging never crashes the run.
DEFAULT_LOG_FILE="/var/log/user_mgmt.log"
LOG_FILE="${USER_MGMT_LOG:-$DEFAULT_LOG_FILE}"
REPORT_DIR="${USER_MGMT_REPORT_DIR:-./reports}"
DRY_RUN=0        # 1 = print commands instead of running them
ADMIN_EMAIL="${USER_MGMT_ADMIN_EMAIL:-root@localhost}"

# --- Colours (disabled automatically when output is not a terminal) -----------
if [[ -t 1 ]]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
    CYAN='\033[0;36m'; NC='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; CYAN=''; NC=''
fi

# ============================================================================
# LOGGING
# ============================================================================

# Pick a writable log file. Called once at start-up.
init_log_file() {
    # Try locations in order until one is writable; if none is, log to
    # /dev/null so logging stays silent instead of printing errors.
    #   1. configured location (default /var/log/user_mgmt.log)
    #   2. ./logs/ next to the script (non-root demo runs)
    #   3. the user's temporary directory (read-only working directory)
    local dir
    for candidate in "$LOG_FILE" "./logs/user_mgmt.log" "${TMPDIR:-/tmp}/user_mgmt.log"; do
        dir="$(dirname "$candidate")"
        if mkdir -p "$dir" 2>/dev/null && touch "$candidate" 2>/dev/null; then
            LOG_FILE="$candidate"
            return 0
        fi
    done
    LOG_FILE="/dev/null"
}

# log_action ACTION TARGET RESULT [DETAILS]
# Writes one audit line to BOTH the local log file and syslog.
# Format: 2026-12-03 21:30:00 | actor=root | action=CREATE_USER |
#         target=alice | result=SUCCESS | details=...
# `logger` failures are ignored (|| true) — a broken syslog must never
# stop an admin task from completing.
log_action() {
    local action="$1" target="${2:-}" result="${3:-INFO}" details="${4:-}"
    local ts actor line
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    actor="$(whoami 2>/dev/null || echo unknown)"
    line="$ts | actor=$actor | action=$action | target=$target | result=$result | details=$details"
    # Local file (best effort — never fatal). The braces matter: a failed
    # >> redirection is reported by the shell itself, so plain 2>/dev/null
    # on the echo would NOT hide it; redirecting the whole block does.
    { echo "$line" >> "$LOG_FILE"; } 2>/dev/null || true
    # Syslog, tagged so it can be found with: journalctl -t user_mgmt
    if command -v logger >/dev/null 2>&1; then
        logger -t user_mgmt "$line" 2>/dev/null || true
    fi
    # In dry-run mode also show the audit line on screen, so a demo
    # visibly proves that logging happens for every action.
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '%b[LOG]%b %s\n' "$CYAN" "$NC" "$line"
    fi
}

# notify_admin SUBJECT BODY
# Tries to email the admin. If no mail agent exists (common on a fresh
# VM), it logs "EMAIL_SKIPPED" and carries on — notification is a
# nice-to-have, never a reason to fail an admin task.
notify_admin() {
    local subject="$1" body="$2"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_action "EMAIL_SKIPPED" "$ADMIN_EMAIL" "DRY-RUN" "dry-run: $subject"
        return 0
    fi
    if command -v mail >/dev/null 2>&1; then
        echo "$body" | mail -s "$subject" "$ADMIN_EMAIL" 2>/dev/null \
            && log_action "EMAIL_SENT" "$ADMIN_EMAIL" "SUCCESS" "$subject" \
            || log_action "EMAIL_FAILED" "$ADMIN_EMAIL" "FAILURE" "$subject"
    elif command -v sendmail >/dev/null 2>&1; then
        { echo "Subject: $subject"; echo; echo "$body"; } \
            | sendmail "$ADMIN_EMAIL" 2>/dev/null \
            && log_action "EMAIL_SENT" "$ADMIN_EMAIL" "SUCCESS" "$subject" \
            || log_action "EMAIL_FAILED" "$ADMIN_EMAIL" "FAILURE" "$subject"
    else
        log_action "EMAIL_SKIPPED" "$ADMIN_EMAIL" "SKIPPED" \
            "no mail/sendmail installed; $subject"
    fi
}

# ============================================================================
# HELPERS — output, validation, safe execution
# ============================================================================

info()    { printf '%b[INFO]%b %s\n' "$CYAN" "$NC" "$*"; }
success() { printf '%b[OK]%b %s\n' "$GREEN" "$NC" "$*"; }
warn()    { printf '%b[WARN]%b %s\n' "$YELLOW" "$NC" "$*" >&2; }
error()   { printf '%b[ERROR]%b %s\n' "$RED" "$NC" "$*" >&2; }

# die MESSAGE — print an error, log it, exit non-zero.
die() {
    error "$*"
    log_action "ERROR" "-" "FAILURE" "$*"
    exit 1
}

# require_root — mutating commands need admin privileges. Read-only
# commands (list/report/demo/self-test) are allowed without root.
require_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        die "This operation needs administrator (root) privileges. Re-run with sudo: sudo $SCRIPT_NAME --help"
    fi
}

# run_cmd DESCRIPTION COMMAND...
# The single choke-point for every system-changing command.
# In dry-run mode it prints what WOULD run; otherwise it runs it and
# reports success/failure. This is what makes --demo trustworthy:
# the demo shows the exact commands, not a paraphrase of them.
run_cmd() {
    local desc="$1"; shift
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '%b[DRY-RUN]%b %s — would run: %s\n' \
            "$YELLOW" "$NC" "$desc" "$*"
        return 0
    fi
    info "$desc ..."
    if "$@"; then
        success "$desc — done."
        return 0
    else
        local rc=$?
        error "$desc — failed (exit code $rc)."
        return $rc
    fi
}


# must_exist_user / must_exist_group — existence checks that are skipped in
# dry-run mode. Reason: in a demo, user X is "created" by an earlier
# dry-run step, so it does not really exist yet; demanding it would make
# every demo after the first step fail. In real mode the check is strict.
must_exist_user() {
    [[ "$DRY_RUN" -eq 1 ]] && return 0
    user_exists "$1" || die "User '$1' does not exist."
}
must_exist_group() {
    [[ "$DRY_RUN" -eq 1 ]] && return 0
    group_exists "$1" || die "Group '$1' does not exist."
}

# result_status — logs say DRY-RUN instead of SUCCESS in demo mode, so the
# audit trail never claims something happened when it only was previewed.
result_status() {
    if [[ "$DRY_RUN" -eq 1 ]]; then echo "DRY-RUN"; else echo "SUCCESS"; fi
}

# done_msg — success message that is honest in dry-run mode.
done_msg() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        success "$* (dry-run preview — not actually done)"
    else
        success "$*"
    fi
}

# valid_username NAME — Linux usernames: start with a lowercase letter or
# underscore, then lowercase letters, digits, underscore or hyphen;
# max 32 characters; must not end with a hyphen. Rejects anything else
# BEFORE it reaches useradd, so shell metacharacters can never sneak in.
valid_username() {
    local name="$1"
    [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] && [[ "$name" != *- ]]
}

# valid_groupname — same rules as usernames (Linux uses the same namespace).
valid_groupname() { valid_username "$1"; }

# valid_octal MODE — chmod modes are 3 or 4 octal digits, e.g. 755 or 0755.
valid_octal() { [[ "$1" =~ ^0?[0-7]{3,4}$ ]]; }

# is_number N — positive integer (used for chage day counts).
is_number() { [[ "$1" =~ ^[0-9]+$ ]]; }

user_exists()  { id "$1" >/dev/null 2>&1; }
group_exists() { getent group "$1" >/dev/null 2>&1; }

# prompt_value PROMPT [DEFAULT] — read one line of input in the menu.
prompt_value() {
    local prompt="$1" default="${2:-}" value=""
    if [[ -n "$default" ]]; then
        printf '%s [%s]: ' "$prompt" "$default"
    else
        printf '%s: ' "$prompt"
    fi
    read -r value || true
    [[ -z "$value" ]] && value="$default"
    printf '%s' "$value"
}

# prompt_yes_no PROMPT [DEFAULT y/n] — returns 0 for yes, 1 for no.
prompt_yes_no() {
    local prompt="$1" default="${2:-n}" answer=""
    printf '%s (y/n) [%s]: ' "$prompt" "$default"
    read -r answer || true
    [[ -z "$answer" ]] && answer="$default"
    [[ "$answer" =~ ^[Yy] ]]
}

# read_password_twice — reads a password twice (input hidden), returns 0
# only if both entries match and are non-empty. The password is held in
# local variables and never echoed or logged.
read_password_twice() {
    local p1="" p2=""
    printf 'Enter new password: '
    read -rs p1; echo
    [[ -z "$p1" ]] && { error "Password cannot be empty."; return 1; }
    printf 'Confirm new password: '
    read -rs p2; echo
    if [[ "$p1" != "$p2" ]]; then
        error "Passwords do not match. Try again."
        return 1
    fi
    # Hand the password to the caller through the global (cleared after use).
    NEW_PASSWORD="$p1"
    p1=""; p2=""
    return 0
}
NEW_PASSWORD=""

# ============================================================================
# CORE OPERATIONS — one function per admin task.
# Each function: validate input -> run the command -> log the outcome ->
# notify the admin. Validation always happens BEFORE the system changes.
# ============================================================================

# create_user USERNAME [FULL_NAME] [SHELL]
create_user() {
    local username="${1:?username required}"
    local fullname="${2:-}" shell="${3:-/bin/bash}"
    require_root
    valid_username "$username" || die "Invalid username '$username'. Use lowercase letters, digits, '_' or '-', starting with a letter or '_'."
    if user_exists "$username"; then
        warn "User '$username' already exists — nothing to do (idempotent)."
        log_action "CREATE_USER" "$username" "SKIPPED" "user already exists"
        return 0
    fi
    [[ -x "$shell" ]] || die "Shell '$shell' does not exist or is not executable."
    # -m creates a home directory, -s sets the login shell, -c is the
    # full-name comment field. No password is set here on purpose:
    # a new account must stay locked until set_password gives it one.
    if run_cmd "Creating user '$username'" useradd -m -s "$shell" ${fullname:+-c "$fullname"} "$username"; then
        log_action "CREATE_USER" "$username" "$(result_status)" "shell=$shell"
        notify_admin "User created: $username" "User '$username' was created on $(hostname) by $(whoami)."
        done_msg "User '$username' created (account locked until a password is set)."
    else
        log_action "CREATE_USER" "$username" "FAILURE" "useradd failed"
        return 1
    fi
}

# create_group GROUPNAME
create_group() {
    local groupname="${1:?group name required}"
    require_root
    valid_groupname "$groupname" || die "Invalid group name '$groupname'."
    if group_exists "$groupname"; then
        warn "Group '$groupname' already exists — nothing to do (idempotent)."
        log_action "CREATE_GROUP" "$groupname" "SKIPPED" "group already exists"
        return 0
    fi
    if run_cmd "Creating group '$groupname'" groupadd "$groupname"; then
        log_action "CREATE_GROUP" "$groupname" "$(result_status)" ""
        notify_admin "Group created: $groupname" "Group '$groupname' was created on $(hostname) by $(whoami)."
        done_msg "Group '$groupname' created."
    else
        log_action "CREATE_GROUP" "$groupname" "FAILURE" "groupadd failed"
        return 1
    fi
}

# add_user_to_group USERNAME GROUPNAME
add_user_to_group() {
    local username="${1:?username required}" groupname="${2:?group name required}"
    require_root
    must_exist_user "$username"
    must_exist_group "$groupname"
    # -aG appends the group without removing the user's other groups.
    # (Plain -G without -a would silently wipe existing memberships.)
    if run_cmd "Adding user '$username' to group '$groupname'" usermod -aG "$groupname" "$username"; then
        log_action "ADD_TO_GROUP" "$username" "$(result_status)" "group=$groupname"
        done_msg "User '$username' added to group '$groupname'."
    else
        log_action "ADD_TO_GROUP" "$username" "FAILURE" "group=$groupname"
        return 1
    fi
}

# modify_user USERNAME NEW_SHELL [NEW_FULLNAME]
# Changes the login shell (and optionally the full-name comment).
modify_user() {
    local username="${1:?username required}" new_shell="${2:-}" new_name="${3:-}"
    require_root
    must_exist_user "$username"
    [[ -n "$new_shell" ]] && [[ ! -x "$new_shell" ]] && die "Shell '$new_shell' does not exist or is not executable."
    [[ -z "$new_shell" && -z "$new_name" ]] && die "Nothing to modify — give a new shell and/or a new full name."
    local ok=0
    if [[ -n "$new_shell" ]]; then
        run_cmd "Changing shell of '$username' to $new_shell" usermod -s "$new_shell" "$username" && ok=1 || ok=0
        [[ "$ok" -eq 1 ]] && log_action "MODIFY_USER" "$username" "$(result_status)" "shell=$new_shell"
    fi
    if [[ -n "$new_name" ]]; then
        run_cmd "Changing full name of '$username'" usermod -c "$new_name" "$username" && ok=1 || ok=0
        [[ "$ok" -eq 1 ]] && log_action "MODIFY_USER" "$username" "$(result_status)" "fullname=$new_name"
    fi
    [[ "$ok" -eq 1 ]] && done_msg "User '$username' modified." \
        || { log_action "MODIFY_USER" "$username" "FAILURE" "usermod failed"; return 1; }
}

# delete_user USERNAME [remove_home: 0|1]
# Refuses to delete root or the currently logged-in admin (a classic
# foot-gun). -r removes the home directory only when explicitly asked.
delete_user() {
    local username="${1:?username required}" remove_home="${2:-0}"
    require_root
    [[ "$username" == "root" ]] && die "Refusing to delete the root account."
    [[ "$username" == "$(whoami)" ]] && die "Refusing to delete your own account ('$username')."
    if [[ "$DRY_RUN" -eq 0 ]] && ! user_exists "$username"; then
        warn "User '$username' does not exist — nothing to do."
        log_action "DELETE_USER" "$username" "SKIPPED" "user does not exist"
        return 0
    fi
    if [[ "$remove_home" -eq 1 ]]; then
        run_cmd "Deleting user '$username' and home directory" userdel -r "$username"
    else
        run_cmd "Deleting user '$username' (keeping home directory)" userdel "$username"
    fi
    local rc=$?
    if [[ "$rc" -eq 0 ]]; then
        log_action "DELETE_USER" "$username" "$(result_status)" "remove_home=$remove_home"
        notify_admin "User deleted: $username" "User '$username' was deleted on $(hostname) by $(whoami). Home removed: $remove_home."
        done_msg "User '$username' deleted."
    else
        log_action "DELETE_USER" "$username" "FAILURE" "userdel exit=$rc"
        return 1
    fi
}

# lock_user USERNAME / unlock_user USERNAME
lock_user() {
    local username="${1:?username required}"
    require_root
    must_exist_user "$username"
    if run_cmd "Locking account '$username'" usermod -L "$username"; then
        log_action "LOCK_USER" "$username" "$(result_status)" ""
        done_msg "Account '$username' locked."
    else log_action "LOCK_USER" "$username" "FAILURE" ""; return 1; fi
}

unlock_user() {
    local username="${1:?username required}"
    require_root
    must_exist_user "$username"
    if run_cmd "Unlocking account '$username'" usermod -U "$username"; then
        log_action "UNLOCK_USER" "$username" "$(result_status)" ""
        done_msg "Account '$username' unlocked."
    else log_action "UNLOCK_USER" "$username" "FAILURE" ""; return 1; fi
}

# set_password USERNAME
# Interactive only: reads the password twice with echo disabled and
# feeds it to chpasswd over stdin. The password never appears in the
# command line (visible in `ps`), in a variable dump, or in any log.
set_password() {
    local username="${1:?username required}"
    require_root
    must_exist_user "$username"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '%b[DRY-RUN]%b Set password for %s — would run: echo "%s:********" | chpasswd (password never shown)\n' \
            "$YELLOW" "$NC" "$username" "$username"
        log_action "SET_PASSWORD" "$username" "DRY-RUN" "password change previewed, not applied"
        return 0
    fi
    read_password_twice || { log_action "SET_PASSWORD" "$username" "FAILURE" "password entry mismatch/empty"; return 1; }
    # chpasswd reads user:password pairs from stdin; the password is
    # never part of the command line, so it cannot leak via `ps`.
    if printf '%s:%s\n' "$username" "$NEW_PASSWORD" | chpasswd 2>/dev/null; then
        NEW_PASSWORD=""
        log_action "SET_PASSWORD" "$username" "SUCCESS" "password changed (value not logged)"
        notify_admin "Password changed: $username" "The password for user '$username' was changed on $(hostname)."
        success "Password for '$username' set."
    else
        NEW_PASSWORD=""
        log_action "SET_PASSWORD" "$username" "FAILURE" "chpasswd failed"
        error "Failed to set the password for '$username'."
        return 1
    fi
}

# set_password_policy USERNAME MIN_DAYS MAX_DAYS WARN_DAYS INACTIVE_DAYS
# Enforces password ageing with chage:
#   -m MIN : minimum days between password changes
#   -M MAX : maximum days a password stays valid (forces rotation)
#   -W WARN: days of warning before expiry
#   -I INACTIVE: days after expiry before the account is disabled
set_password_policy() {
    local username="$1" min_days="$2" max_days="$3" warn_days="$4" inactive_days="$5"
    require_root
    must_exist_user "$username"
    for v in "$min_days" "$max_days" "$warn_days" "$inactive_days"; do
        is_number "$v" || die "Password-policy values must be whole numbers (got '$v')."
    done
    [[ "$max_days" -gt 0 && "$min_days" -gt "$max_days" ]] \
        && die "Minimum days ($min_days) cannot exceed maximum days ($max_days)."
    if run_cmd "Setting password policy for '$username' (min=$min_days max=$max_days warn=$warn_days inactive=$inactive_days)" \
            chage -m "$min_days" -M "$max_days" -W "$warn_days" -I "$inactive_days" "$username"; then
        log_action "SET_POLICY" "$username" "$(result_status)" "min=$min_days max=$max_days warn=$warn_days inactive=$inactive_days"
        done_msg "Password policy applied to '$username'."
    else
        log_action "SET_POLICY" "$username" "FAILURE" "chage failed"
        return 1
    fi
}

# set_permissions PATH MODE [OWNER] [GROUP]
# Validates the path exists and the mode is octal BEFORE running chmod,
# and refuses to operate on / or on system directories — a wrong chmod
# on /etc or / can break the whole system.
set_permissions() {
    local path="$1" mode="$2" owner="${3:-}" group="${4:-}"
    require_root
    if [[ "$DRY_RUN" -eq 0 ]]; then
        [[ -e "$path" ]] || die "Path '$path' does not exist."
    fi
    case "$path" in
        "/"|"/etc"|"/etc/"*|"/bin"|"/sbin"|"/usr"|"/usr/"*|"/boot"|"/boot/"*)
            die "Refusing to change permissions on system path '$path' — too dangerous." ;;
    esac
    valid_octal "$mode" || die "Invalid permission mode '$mode'. Use octal, e.g. 755 or 640."
    if [[ -n "$owner" ]]; then
        if [[ "$DRY_RUN" -eq 0 ]]; then
            user_exists "$owner" || die "Owner user '$owner' does not exist."
        fi
        if [[ -n "$group" ]]; then
            if [[ "$DRY_RUN" -eq 0 ]]; then
                group_exists "$group" || die "Group '$group' does not exist."
            fi
            run_cmd "Changing owner of '$path' to $owner:$group" chown "$owner:$group" "$path" \
                || { log_action "SET_PERMISSIONS" "$path" "FAILURE" "chown failed"; return 1; }
        else
            run_cmd "Changing owner of '$path' to $owner" chown "$owner" "$path" \
                || { log_action "SET_PERMISSIONS" "$path" "FAILURE" "chown failed"; return 1; }
        fi
    fi
    if run_cmd "Setting permissions of '$path' to $mode" chmod "$mode" "$path"; then
        log_action "SET_PERMISSIONS" "$path" "$(result_status)" "mode=$mode owner=${owner:-unchanged} group=${group:-unchanged}"
        done_msg "Permissions of '$path' set to $mode."
    else
        log_action "SET_PERMISSIONS" "$path" "FAILURE" "chmod failed"
        return 1
    fi
}

# ============================================================================
# READ-ONLY OPERATIONS — safe for any user, no root needed.
# ============================================================================

list_users() {
    info "System users (from /etc/passwd):"
    printf '%-20s %-6s %-6s %-30s %s\n' "USERNAME" "UID" "GID" "HOME" "SHELL"
    printf '%-20s %-6s %-6s %-30s %s\n' "--------" "---" "---" "----" "-----"
    # -F: splits on ':'; $3>=1000 shows real human accounts, $3==0 is root.
    awk -F: '($3 >= 1000 || $3 == 0) { printf "%-20s %-6s %-6s %-30s %s\n", $1, $3, $4, $6, $7 }' /etc/passwd
    log_action "LIST_USERS" "-" "SUCCESS" "listed users"
}

list_groups() {
    info "System groups (from /etc/group):"
    printf '%-25s %-6s %s\n' "GROUP" "GID" "MEMBERS"
    printf '%-25s %-6s %s\n' "-----" "---" "-------"
    awk -F: '{ printf "%-25s %-6s %s\n", $1, $3, $4 }' /etc/group
    log_action "LIST_GROUPS" "-" "SUCCESS" "listed groups"
}

# generate_report [OUTPUT_DIR]
# Builds a text report AND a CSV from live system data:
#   who (currently logged in), last (recent logins), chage -l (expiry),
#   passwd -S (locked accounts), group membership, and this script's log.
# Reports are written to $REPORT_DIR (default ./reports).
generate_report() {
    local out_dir="${1:-$REPORT_DIR}"
    mkdir -p "$out_dir" || die "Cannot create report directory '$out_dir'."
    local stamp txt csv
    stamp="$(date '+%Y%m%d_%H%M%S')"
    txt="$out_dir/user_activity_report_$stamp.txt"
    csv="$out_dir/user_activity_report_$stamp.csv"

    {
        echo "============================================================"
        echo "  USER ACTIVITY REPORT"
        echo "============================================================"
        echo "Generated : $(date '+%Y-%m-%d %H:%M:%S %Z')"
        echo "Host      : $(hostname)"
        echo "Generated by: $(whoami) via $SCRIPT_NAME v$VERSION"
        echo "Log file  : $LOG_FILE"
        echo
        echo "--- 1. Users on this system --------------------------------"
        awk -F: '($3 >= 1000 || $3 == 0) { printf "%-20s UID=%-6s GID=%-6s home=%s shell=%s\n", $1, $3, $4, $6, $7 }' /etc/passwd
        echo
        echo "--- 2. Group membership ------------------------------------"
        awk -F: '{ printf "%-20s GID=%-6s members: %s\n", $1, $3, ($4 == "" ? "(none)" : $4) }' /etc/group
        echo
        echo "--- 3. Locked / passwordless accounts (passwd -S) ----------"
        while IFS=: read -r u _ uid _; do
            if [[ "$uid" -ge 1000 || "$uid" -eq 0 ]]; then
                passwd -S "$u" 2>/dev/null || echo "$u: (status unavailable)"
            fi
        done < /etc/passwd
        echo
        echo "--- 4. Password expiry (chage -l) --------------------------"
        while IFS=: read -r u _ uid _; do
            if [[ "$uid" -ge 1000 || "$uid" -eq 0 ]]; then
                echo ">> $u"
                chage -l "$u" 2>/dev/null | sed 's/^/   /' || echo "   (unavailable)"
            fi
        done < /etc/passwd
        echo
        echo "--- 5. Currently logged-in users (who) ---------------------"
        who 2>/dev/null || echo "(no sessions / who unavailable)"
        echo
        echo "--- 6. Recent logins (last, most recent 20) ----------------"
        last -n 20 2>/dev/null || echo "(last unavailable)"
        echo
        echo "--- 7. Recent actions from this script's log ---------------"
        if [[ -f "$LOG_FILE" ]]; then tail -n 30 "$LOG_FILE"; else echo "(log file not found: $LOG_FILE)"; fi
        echo
        echo "--- End of report ------------------------------------------"
    } > "$txt"

    {
        echo "username,uid,gid,home,shell,groups,account_status,password_expires"
        while IFS=: read -r u _ uid gid _ home shell; do
            if [[ "$uid" -ge 1000 || "$uid" -eq 0 ]]; then
                local groups status expiry
                groups="$(id -nG "$u" 2>/dev/null | tr ' ' ';')"
                status="$(passwd -S "$u" 2>/dev/null | awk '{print $2}')"
                expiry="$(chage -l "$u" 2>/dev/null | awk -F': ' '/Password expires/{print $2}' | tr -d ' ')"
                printf '%s,%s,%s,%s,%s,%s,%s,%s\n' \
                    "$u" "$uid" "$gid" "$home" "$shell" "${groups:-}" "${status:-unknown}" "${expiry:-unknown}"
            fi
        done < /etc/passwd
    } > "$csv"

    log_action "GENERATE_REPORT" "$out_dir" "SUCCESS" "txt=$txt csv=$csv"
    success "Report written:"
    echo "  Text: $txt"
    echo "  CSV : $csv"
    # Remember the paths for --demo / callers that need them.
    LAST_REPORT_TXT="$txt"
    LAST_REPORT_CSV="$csv"
}
LAST_REPORT_TXT=""
LAST_REPORT_CSV=""

# ============================================================================
# DEMO & SELF-TEST — safe to run anywhere, change nothing.
# ============================================================================

# run_demo — walks through a full admin scenario in dry-run mode so the
# script can be demonstrated (and marked) without root and without
# creating or deleting any real account.
run_demo() {
    DRY_RUN=1
    echo "============================================================"
    echo "  DEMO MODE — nothing on this system will be changed."
    echo "  Every line below shows the exact command that WOULD run."
    echo "============================================================"
    log_action "DEMO_START" "-" "SUCCESS" "dry-run demonstration"
    create_group "devteam"
    create_user "demo_user" "Demo User" "/bin/bash"
    add_user_to_group "demo_user" "devteam"
    set_password_policy "demo_user" 1 90 7 30
    set_password "demo_user"
    set_permissions "/tmp/demo_project" "750" "demo_user" "devteam"
    lock_user "demo_user"
    unlock_user "demo_user"
    delete_user "demo_user" 1
    echo
    info "Demo scenario complete. Generating a (real, read-only) report from live data:"
    DRY_RUN=0
    generate_report "./reports"
    DRY_RUN=1
    log_action "DEMO_END" "-" "SUCCESS" "dry-run demonstration finished"
    echo "============================================================"
    success "Demo finished — no users, groups or files were changed."
}

# run_self_test — non-destructive checks. Each check prints PASS/FAIL and
# the function exits non-zero if any check fails, so it works in CI too.
run_self_test() {
    local failures=0
    echo "Running self-test (non-destructive) ..."
    echo "----------------------------------------"

    check() { # check DESCRIPTION COMMAND...
        local desc="$1"; shift
        if "$@" >/dev/null 2>&1; then
            printf '%bPASS%b %s\n' "$GREEN" "$NC" "$desc"
        else
            printf '%bFAIL%b %s\n' "$RED" "$NC" "$desc"
            failures=$((failures + 1))
        fi
    }
    check_not() { # check_not DESCRIPTION COMMAND... (passes when cmd fails)
        local desc="$1"; shift
        if "$@" >/dev/null 2>&1; then
            printf '%bFAIL%b %s\n' "$RED" "$NC" "$desc"
            failures=$((failures + 1))
        else
            printf '%bPASS%b %s\n' "$GREEN" "$NC" "$desc"
        fi
    }

    check "bash version >= 4" bash -c '[[ "${BASH_VERSINFO[0]}" -ge 4 ]]'
    check "required command: useradd" command -v useradd
    check "required command: groupadd" command -v groupadd
    check "required command: usermod" command -v usermod
    check "required command: userdel" command -v userdel
    check "required command: chage" command -v chage
    check "required command: logger" command -v logger
    check "required command: passwd" command -v passwd
    check "required command: chpasswd" command -v chpasswd
    check "required command: who" command -v who
    check "required command: last" command -v last
    check "valid username accepted: alice" valid_username "alice"
    check "valid username accepted: user_01" valid_username "user_01"
    check_not "invalid username rejected: Alice (uppercase)" valid_username "Alice"
    check_not "invalid username rejected: 1bob (starts with digit)" valid_username "1bob"
    check_not "invalid username rejected: 'bob; rm -rf /' (injection)" valid_username "bob; rm -rf /"
    check_not "invalid username rejected: empty" valid_username ""
    check "valid octal accepted: 755" valid_octal "755"
    check "valid octal accepted: 0640" valid_octal "0640"
    check_not "invalid octal rejected: 888" valid_octal "888"
    check_not "invalid octal rejected: abc" valid_octal "abc"
    check "number check accepts 90" is_number "90"
    check_not "number check rejects 9x" is_number "9x"
    check "root account exists" user_exists "root"
    check_not "nonsense user does not exist" user_exists "no_such_user_xyz_123"
    check "root group exists" group_exists "root"
    check_not "nonsense group does not exist" group_exists "no_such_group_xyz_123"

    # Log file must be writable and a line must actually land in it.
    local before after
    before="$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)"
    log_action "SELF_TEST" "-" "SUCCESS" "self-test log write probe"
    after="$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)"
    if [[ "$after" -gt "$before" ]]; then
        printf '%bPASS%b log file is writable (%s)\n' "$GREEN" "$NC" "$LOG_FILE"
    else
        printf '%bFAIL%b log file is not writable (%s)\n' "$RED" "$NC" "$LOG_FILE"
        failures=$((failures + 1))
    fi

    # Report generation must work and produce non-empty files.
    local tmpdir
    tmpdir="$(mktemp -d)"
    if generate_report "$tmpdir" >/dev/null 2>&1 \
        && [[ -s "$LAST_REPORT_TXT" && -s "$LAST_REPORT_CSV" ]]; then
        printf '%bPASS%b report generation produces non-empty .txt and .csv\n' "$GREEN" "$NC"
    else
        printf '%bFAIL%b report generation\n' "$RED" "$NC"
        failures=$((failures + 1))
    fi
    rm -rf "$tmpdir"

    # Dry-run must not create anything: run a demo create in dry-run and
    # confirm the user still does not exist afterwards.
    DRY_RUN=1
    create_user "selftest_dummy_user" "" "/bin/bash" >/dev/null 2>&1 || true
    DRY_RUN=0
    if user_exists "selftest_dummy_user"; then
        printf '%bFAIL%b dry-run created a real user (cleaning up)\n' "$RED" "$NC"
        userdel "selftest_dummy_user" 2>/dev/null || true
        failures=$((failures + 1))
    else
        printf '%bPASS%b dry-run creates nothing on the system\n' "$GREEN" "$NC"
    fi

    echo "----------------------------------------"
    if [[ "$failures" -eq 0 ]]; then
        success "Self-test passed: all checks OK."
        log_action "SELF_TEST" "-" "SUCCESS" "all checks passed"
        return 0
    else
        error "Self-test FAILED: $failures check(s) failed."
        log_action "SELF_TEST" "-" "FAILURE" "$failures check(s) failed"
        return 1
    fi
}

# ============================================================================
# INTERACTIVE MENU
# ============================================================================

show_menu() {
    cat <<'EOF'

============================================================
  USER & GROUP MANAGEMENT  —  v1.0.0
============================================================
  1) Create user
  2) Create group
  3) Add user to group
  4) Modify user (shell / full name)
  5) Delete user
  6) Lock user account
  7) Unlock user account
  8) Set / change user password
  9) Set password policy (expiry)
 10) Set file permissions (chmod / chown)
 11) List users
 12) List groups
 13) Generate user activity report
 14) Run self-test (non-destructive)
 15) Demo mode (dry-run, changes nothing)
  0) Exit
============================================================
EOF
}

menu_loop() {
    local choice=""
    while true; do
        show_menu
        printf 'Enter your choice [0-15]: '
        read -r choice || break
        case "$choice" in
            1) create_user "$(prompt_value 'Username')" \
                            "$(prompt_value 'Full name (optional)')" \
                            "$(prompt_value 'Login shell' '/bin/bash')" ;;
            2) create_group "$(prompt_value 'Group name')" ;;
            3) add_user_to_group "$(prompt_value 'Username')" "$(prompt_value 'Group name')" ;;
            4) modify_user "$(prompt_value 'Username')" \
                            "$(prompt_value 'New shell (blank to keep)')" \
                            "$(prompt_value 'New full name (blank to keep)')" ;;
            5) { u="$(prompt_value 'Username to delete')"
                 rh=0; prompt_yes_no 'Also delete the home directory?' 'n' && rh=1
                 delete_user "$u" "$rh"; } ;;
            6) lock_user "$(prompt_value 'Username to lock')" ;;
            7) unlock_user "$(prompt_value 'Username to unlock')" ;;
            8) set_password "$(prompt_value 'Username')" ;;
            9) { u="$(prompt_value 'Username')"
                 set_password_policy "$u" \
                    "$(prompt_value 'Minimum days between changes' '0')" \
                    "$(prompt_value 'Maximum days password is valid' '90')" \
                    "$(prompt_value 'Warning days before expiry' '7')" \
                    "$(prompt_value 'Days after expiry before disable' '30')"; } ;;
            10) set_permissions "$(prompt_value 'File/directory path')" \
                                "$(prompt_value 'Permission mode (octal, e.g. 750)')" \
                                "$(prompt_value 'Owner user (blank to keep)')" \
                                "$(prompt_value 'Owner group (blank to keep)')" ;;
            11) list_users ;;
            12) list_groups ;;
            13) generate_report ;;
            14) run_self_test || true ;;
            15) run_demo ;;
            0) info "Goodbye."; log_action "EXIT" "-" "SUCCESS" "menu session ended"; exit 0 ;;
            *) warn "Invalid choice '$choice' — please enter 0-15." ;;
        esac
        echo
        printf 'Press Enter to continue...'
        read -r _ || true
    done
}

# ============================================================================
# HELP / CLI
# ============================================================================

print_help() {
    cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS]

Interactive mode (no options):
  sudo ./$SCRIPT_NAME            Open the menu-driven interface.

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

Options:
  --log-file PATH                Log file (default: $DEFAULT_LOG_FILE,
                                 falls back to ./logs/user_mgmt.log).
  --admin-email EMAIL            Address for notifications
                                 (default: $ADMIN_EMAIL).

Examples:
  sudo ./$SCRIPT_NAME --create-user alice --fullname "Alice Sharma"
  sudo ./$SCRIPT_NAME --create-group devteam
  sudo ./$SCRIPT_NAME --add-to-group alice devteam
  sudo ./$SCRIPT_NAME --set-policy alice --min-days 1 --max-days 90 --warn-days 7 --inactive-days 30
  sudo ./$SCRIPT_NAME --set-permissions /srv/shared --mode 770 --owner alice --group devteam
  sudo ./$SCRIPT_NAME --report
  ./$SCRIPT_NAME --demo

Logs: every action is written to \$LOG_FILE and to syslog
      (view with: journalctl -t user_mgmt  OR  tail -f $DEFAULT_LOG_FILE).
EOF
}

# ============================================================================
# MAIN — argument parsing (long options, parsed manually for portability).
# All flags are collected first and the action is dispatched AFTER the
# loop, so option order does not matter, e.g. both of these work:
#   --set-policy alice --min-days 1 --max-days 90 ...
#   --min-days 1 --max-days 90 ... --set-policy alice
# ============================================================================

main() {
    init_log_file

    # No arguments at all -> interactive menu.
    if [[ $# -eq 0 ]]; then
        menu_loop
        exit 0
    fi

    # Collected flag values (defaults where the project statement implies one).
    local action="" arg1="" arg2=""
    local fullname="" shell="/bin/bash" new_shell="" new_name=""
    local remove_home=0 output_dir="$REPORT_DIR"
    local min_days="" max_days="" warn_days="" inactive_days=""
    local mode="" owner="" group=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help)        print_help; exit 0 ;;
            --version)     echo "$SCRIPT_NAME version $VERSION"; exit 0 ;;
            --demo)        run_demo; exit 0 ;;
            --self-test)   run_self_test; exit $? ;;
            --dry-run)     DRY_RUN=1; shift ;;
            --log-file)    LOG_FILE="$2"; init_log_file; shift 2 ;;
            --admin-email) ADMIN_EMAIL="$2"; shift 2 ;;
            --output-dir)  output_dir="$2"; shift 2 ;;
            --fullname)    fullname="$2"; shift 2 ;;
            --shell)       shell="$2"; shift 2 ;;
            --new-shell)   new_shell="$2"; shift 2 ;;
            --new-name)    new_name="$2"; shift 2 ;;
            --remove-home) remove_home=1; shift ;;
            --min-days)    min_days="$2"; shift 2 ;;
            --max-days)    max_days="$2"; shift 2 ;;
            --warn-days)   warn_days="$2"; shift 2 ;;
            --inactive-days) inactive_days="$2"; shift 2 ;;
            --mode)        mode="$2"; shift 2 ;;
            --owner)       owner="$2"; shift 2 ;;
            --group)       group="$2"; shift 2 ;;
            --create-user)   action="create_user";   arg1="${2:?--create-user needs a username}";   shift 2 ;;
            --create-group)  action="create_group";  arg1="${2:?--create-group needs a group name}"; shift 2 ;;
            --add-to-group)  action="add_to_group";  arg1="${2:?--add-to-group needs USER}"; arg2="${3:?--add-to-group needs GROUP}"; shift 3 ;;
            --modify-user)   action="modify_user";   arg1="${2:?--modify-user needs a username}";   shift 2 ;;
            --delete-user)   action="delete_user";   arg1="${2:?--delete-user needs a username}";   shift 2 ;;
            --lock-user)     action="lock_user";     arg1="${2:?--lock-user needs a username}";     shift 2 ;;
            --unlock-user)   action="unlock_user";   arg1="${2:?--unlock-user needs a username}";   shift 2 ;;
            --set-password)  action="set_password";  arg1="${2:?--set-password needs a username}";  shift 2 ;;
            --set-policy)    action="set_policy";    arg1="${2:?--set-policy needs a username}";    shift 2 ;;
            --set-permissions) action="set_permissions"; arg1="${2:?--set-permissions needs a path}"; shift 2 ;;
            --list-users)    action="list_users";    shift ;;
            --list-groups)   action="list_groups";   shift ;;
            --report)        action="report";        shift ;;
            *) die "Unknown option: $1 (try --help)." ;;
        esac
    done

    # Dispatch the one action that was requested.
    case "$action" in
        create_user)     create_user "$arg1" "$fullname" "$shell" ;;
        create_group)    create_group "$arg1" ;;
        add_to_group)    add_user_to_group "$arg1" "$arg2" ;;
        modify_user)     modify_user "$arg1" "$new_shell" "$new_name" ;;
        delete_user)     delete_user "$arg1" "$remove_home" ;;
        lock_user)       lock_user "$arg1" ;;
        unlock_user)     unlock_user "$arg1" ;;
        set_password)    set_password "$arg1" ;;
        set_policy)
            [[ -n "$min_days" && -n "$max_days" && -n "$warn_days" && -n "$inactive_days" ]] \
                || die "--set-policy needs --min-days, --max-days, --warn-days and --inactive-days."
            set_password_policy "$arg1" "$min_days" "$max_days" "$warn_days" "$inactive_days" ;;
        set_permissions)
            [[ -n "$mode" ]] || die "--set-permissions needs --mode (octal, e.g. 750)."
            set_permissions "$arg1" "$mode" "$owner" "$group" ;;
        list_users)      list_users ;;
        list_groups)     list_groups ;;
        report)          generate_report "$output_dir" ;;
        "") # Only modifiers like --dry-run were given: open the menu.
            menu_loop ;;
    esac
}

main "$@"
