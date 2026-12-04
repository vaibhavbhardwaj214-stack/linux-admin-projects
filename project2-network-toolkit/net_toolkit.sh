#!/usr/bin/env bash
#
# net_toolkit.sh — Network Diagnostics & Troubleshooting Toolkit
# ============================================================================
# Course : L&T EduTech — Linux Administration, Module 10: Shell Scripting
# Activity: 2. Shell Scripting – Part 2  (Project 2)
# Author : Vaibhav Bharadwaj, Group G10, B.Tech CSE, Galgotias University
# Version: 1.0.0
#
# WHAT IT DOES
#   Checks a Linux system's network health in five areas and, for every
#   failed check, prints the likely cause and a suggested fix in plain
#   English — so the output is a troubleshooting guide, not just raw data:
#     1. Connectivity — ping the gateway, an external IP and a domain name,
#                       plus a TCP fallback (ICMP is often blocked).
#     2. DNS         — nslookup + dig, /etc/resolv.conf, resolver comparison.
#     3. IP config   — ip addr / ip route, interfaces up?, default gateway?
#     4. Ports       — listening ports (ss / netstat) and host:port checks.
#     5. Firewall    — ufw / firewalld / iptables status, if installed.
#
# WHY IT IS WRITTEN THIS WAY
#   * `set -euo pipefail` catches typos and failed pipelines early — but a
#     *failed network check* must never kill the script, so every check runs
#     inside an `if` test or with `|| true` and records PASS/FAIL itself.
#   * Every network call has a timeout. A dead host must produce a FAIL in
#     seconds, never hang the script (or a viva demo) for minutes.
#   * Every external tool is probed with `command -v` first. If a tool is
#     missing the script says so, uses the modern replacement (ip instead
#     of ifconfig, ss instead of netstat) and keeps going — it never crashes.
#   * Exit code is meaningful: 0 = every check passed, 1 = something
#     failed, 2 = bad usage. Automation (and a marker) can rely on it.
#
# USAGE
#   ./net_toolkit.sh                     interactive menu
#   ./net_toolkit.sh --full              run every check, print summary
#   ./net_toolkit.sh --connectivity --dns
#   ./net_toolkit.sh --target example.com --full
#   ./net_toolkit.sh --port 127.0.0.1:8080
#   ./net_toolkit.sh --report            full run + timestamped report files
#   ./net_toolkit.sh --self-test         validate the script, no network needed
#   ./net_toolkit.sh --help
#
set -euo pipefail

VERSION="1.0.0"
SCRIPT_NAME="$(basename "$0")"

# ---------------------------------------------------------------- defaults --
TARGET_HOST="google.com"      # domain used for ping/DNS checks
DNS_SERVER="8.8.8.8"          # public resolver used as a comparison point
PING_COUNT=2                  # packets per ping test (kept small: fast)
TIMEOUT_SEC=3                 # seconds allowed for any single network call
LOG_DIR="./logs"              # run logs go here (override: --log-dir)
REPORT_DIR="./reports"        # --report output goes here
PORT_TO_CHECK=""              # host:port from --port (empty = not requested)
RUN_MODE=""                   # set by CLI flags; empty = interactive menu
DO_REPORT=0                   # 1 when --report was given
NO_COLOR=0                    # 1 when --no-color given or output is not a tty

# Counters and the rows of the CSV summary. A row is:
#   "check name","PASS|FAIL|WARN|SKIP","detail"
PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0
SKIP_COUNT=0
declare -a CSV_ROWS=()

# ------------------------------------------------------------------ colour --
# Colour only when stdout is a terminal and the user has not disabled it.
# Piping output to a file (or into a report) must stay clean, plain text.
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_RESET='\033[0m' C_GREEN='\033[0;32m' C_RED='\033[0;31m'
    C_YELLOW='\033[0;33m' C_CYAN='\033[0;36m' C_BOLD='\033[1m'
else
    C_RESET='' C_GREEN='' C_RED='' C_YELLOW='' C_CYAN='' C_BOLD=''
fi

# ------------------------------------------------------------------ logging --
# Every run is logged with a timestamp. `logger` (syslog) is used as well
# when it exists, so the run also appears in the system journal — but the
# script works fine without it.
LOG_FILE=""
init_logging() {
    mkdir -p "$LOG_DIR"
    LOG_FILE="${LOG_DIR}/net_toolkit_$(date +%Y-%m-%d).log"
    log_msg "INFO" "net_toolkit v${VERSION} started (mode: ${RUN_MODE:-menu}, target: ${TARGET_HOST})"
}

log_msg() { # log_msg LEVEL MESSAGE
    local level="$1"; shift
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') [${level}] $*"
    [[ -n "$LOG_FILE" ]] && printf '%s\n' "$line" >> "$LOG_FILE"
    if command -v logger >/dev/null 2>&1; then
        logger -t net_toolkit "[$level] $*" 2>/dev/null || true
    fi
}

# ------------------------------------------------------------- result store --
# record_result is the ONE place a verdict is created. That keeps the
# counters, the CSV rows, the log and the screen output always in sync.
record_result() { # record_result CHECK VERDICT DETAIL [CAUSE] [FIX]
    local check="$1" verdict="$2" detail="$3"
    local cause="${4:-}" fix="${5:-}"
    case "$verdict" in
        PASS) PASS_COUNT=$((PASS_COUNT + 1)) ;;
        FAIL) FAIL_COUNT=$((FAIL_COUNT + 1)) ;;
        WARN) WARN_COUNT=$((WARN_COUNT + 1)) ;;
        SKIP) SKIP_COUNT=$((SKIP_COUNT + 1)) ;;
    esac
    CSV_ROWS+=("\"${check}\",\"${verdict}\",\"${detail//\"/\"\"}\"")
    log_msg "$verdict" "${check}: ${detail}"
    local colour="$C_RESET"
    case "$verdict" in
        PASS) colour="$C_GREEN" ;; FAIL) colour="$C_RED" ;;
        WARN) colour="$C_YELLOW" ;; SKIP) colour="$C_CYAN" ;;
    esac
    printf '  [%s%s%s] %s\n' "$colour" "$verdict" "$C_RESET" "$check"
    printf '         %s\n' "$detail"
    if [[ "$verdict" == "FAIL" ]]; then
        [[ -n "$cause" ]] && printf '         Likely cause : %s\n' "$cause"
        [[ -n "$fix"   ]] && printf '         Suggested fix: %s\n' "$fix"
    elif [[ "$verdict" == "WARN" && -n "$fix" ]]; then
        printf '         Suggested fix: %s\n' "$fix"
    fi
}

# has_cmd CMD — true when a tool is installed. All tool use goes through it.
has_cmd() { command -v "$1" >/dev/null 2>&1; }

# run_timeout SECONDS COMMAND... — runs a command with a hard time limit.
# `timeout` (coreutils) is standard; if it is somehow missing we run the
# command directly rather than failing the whole check.
run_timeout() {
    local secs="$1"; shift
    if has_cmd timeout; then timeout "$secs" "$@"; else "$@"; fi
}

# section TITLE — prints a readable heading for one group of checks.
section() { printf '\n%s== %s ==%s\n' "$C_BOLD" "$1" "$C_RESET"; }

# ------------------------------------------------------------ input checks --
# A bad hostname/port must be rejected BEFORE any network call is made,
# with a clear message — never passed blindly to ping or dig.
valid_hostname() { # valid_hostname VALUE — letters, digits, dots, hyphens
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,253}[A-Za-z0-9])?$ ]]
}
valid_port() { # valid_port VALUE — integer 1..65535
    [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}
# tcp_check HOST PORT — succeeds when a TCP connection opens, within the
# timeout. Uses bash's built-in /dev/tcp, so it needs no extra program
# (nc is only a fallback). The subshell keeps the fd closed on exit.
tcp_check() { # tcp_check HOST PORT [TIMEOUT]
    local host="$1" port="$2" secs="${3:-$TIMEOUT_SEC}"
    timeout "$secs" bash -c "exec 3<>/dev/tcp/${host}/${port}" 2>/dev/null
}

# ============================================================ CHECK: IP =====
# IP configuration is checked FIRST in a full run: if there is no address
# or no default route, every later check is expected to fail, and the
# report should say that instead of blaming DNS or the firewall.
check_ip() {
    section "IP Configuration & Routing"
    local ip_out="" default_gw="" up_ifaces=0

    if has_cmd ip; then
        ip_out="$(ip -brief addr 2>/dev/null || true)"
        if [[ -z "$ip_out" ]]; then
            record_result "IP address assigned" "FAIL" "ip addr returned no interfaces." \
                "Network interface is down, or the system has no network device." \
                "Run 'ip link' and bring the interface up: sudo ip link set <iface> up; then request an address: sudo dhclient <iface>."
        else
            printf '%s\n' "$ip_out" | sed 's/^/    /'
            # An interface counts as usable when it is UP and has an IPv4 address.
            up_ifaces="$(printf '%s\n' "$ip_out" | awk '$2 == "UP" && $3 ~ /\./ {c++} END {print c+0}')"
            if (( up_ifaces >= 1 )); then
                record_result "IP address assigned" "PASS" "${up_ifaces} interface(s) UP with an IPv4 address."
            else
                record_result "IP address assigned" "FAIL" "No interface is UP with an IPv4 address (loopback only, or link down)." \
                    "Cable unplugged / Wi-Fi not connected / DHCP gave no address." \
                    "Check the cable or Wi-Fi, then renew DHCP: sudo dhclient -r && sudo dhclient <iface>."
            fi
        fi
        # Default route: without one, nothing leaves the local network.
        default_gw="$(ip route show default 2>/dev/null | awk '{print $3; exit}' || true)"
        if [[ -n "$default_gw" ]]; then
            record_result "Default gateway present" "PASS" "Default route via ${default_gw} ($(ip route show default 2>/dev/null | head -n1))."
        else
            record_result "Default gateway present" "FAIL" "No default route in the routing table." \
                "DHCP did not supply a gateway, or the route was deleted." \
                "Add one: sudo ip route add default via <gateway-ip> dev <iface> (find the gateway IP from your router/DHCP settings)."
        fi
        printf '    Routing table:\n'
        ip route 2>/dev/null | sed 's/^/      /' || true
    elif has_cmd ifconfig; then
        # Legacy fallback, kept only for very old systems without `ip`.
        record_result "IP tool available" "WARN" "'ip' is missing; falling back to legacy ifconfig." \
            "" "Install iproute2 for the modern 'ip' command."
        ifconfig 2>/dev/null | sed 's/^/    /' || true
        if ifconfig 2>/dev/null | grep -q "inet "; then
            record_result "IP address assigned" "PASS" "ifconfig shows an IPv4 address."
        else
            record_result "IP address assigned" "FAIL" "ifconfig shows no IPv4 address." \
                "Interface down or no DHCP lease." "Bring the interface up and renew DHCP."
        fi
        record_result "Default gateway present" "SKIP" "Cannot read the routing table without 'ip' or 'route'." "" ""
    else
        record_result "IP address assigned" "FAIL" "Neither 'ip' nor 'ifconfig' is installed — cannot inspect interfaces." \
            "iproute2 package is missing." "Install it: sudo apt install iproute2   (or: sudo yum install iproute)."
    fi

    # The gateway itself should answer. A silent gateway means the local
    # link (cable, switch, VM network) is the problem, not the internet.
    if [[ -n "$default_gw" ]]; then
        if tcp_check "$default_gw" 53 2 || ping_host "$default_gw" >/dev/null 2>&1; then
            record_result "Gateway reachable" "PASS" "Gateway ${default_gw} responded."
        else
            record_result "Gateway reachable" "WARN" "Gateway ${default_gw} did not respond to ping or TCP/53." \
                "Gateway may block ICMP, or the local link is down." \
                "If other devices reach the gateway, check this machine's cable/Wi-Fi; otherwise restart the router."
        fi
    fi
}

# ping_host HOST — one quiet ping, true on reply. Separated out because
# ping can fail for a reason that has nothing to do with the network:
# in containers/sandboxes ping often lacks permission to open a raw
# socket ("Operation not permitted"). Callers must not treat that as
# "the network is down" — they check the message and fall back to TCP.
ping_host() { # ping_host HOST — echoes a short reason on failure to stderr
    local host="$1"
    if ! has_cmd ping; then echo "ping not installed"; return 1; fi
    local out
    out="$(run_timeout "$TIMEOUT_SEC" ping -c "$PING_COUNT" -W "$TIMEOUT_SEC" "$host" 2>&1)" || {
        if printf '%s' "$out" | grep -qi "operation not permitted\|permission denied\|socket.*not permitted"; then
            echo "ping blocked: no permission to open a raw socket in this environment"
        else
            echo "no reply within ${TIMEOUT_SEC}s"
        fi
        return 1
    }
    return 0
}

# ==================================================== CHECK: CONNECTIVITY ==
check_connectivity() {
    section "Network Connectivity"
    local gw="" reason=""

    gw="$(ip route show default 2>/dev/null | awk '{print $3; exit}' || true)"
    if [[ -n "$gw" ]]; then
        if reason="$(ping_host "$gw" 2>&1)"; then
            record_result "Ping gateway (${gw})" "PASS" "Gateway replied to ping."
        elif [[ "$reason" == *"no permission"* ]]; then
            # ICMP is blocked by the environment, not by the network: try TCP.
            if tcp_check "$gw" 53 2; then
                record_result "Ping gateway (${gw})" "WARN" "ping is not permitted here (${reason}); TCP to the gateway succeeded, so the local link is up." \
                    "" "On a normal machine ping works; here the sandbox blocks raw sockets — not a network fault."
            else
                record_result "Ping gateway (${gw})" "FAIL" "ping not permitted and TCP to the gateway also failed." \
                    "Local link or gateway problem." "Check cable/Wi-Fi and restart the router."
            fi
        else
            record_result "Ping gateway (${gw})" "FAIL" "Gateway did not reply to ping (${reason})." \
                "Local link down, wrong gateway, or gateway blocks ICMP." \
                "Check the cable/Wi-Fi, confirm the gateway IP with 'ip route', and try another device on the same network."
        fi
    else
        record_result "Ping gateway" "SKIP" "No default gateway configured, so there is nothing to ping." "" "Fix the default route first (see IP Configuration)."
    fi

    # 8.8.8.8 is Google's public DNS address: pinging the IP (not a name)
    # tests internet reachability WITHOUT involving DNS at all.
    if reason="$(ping_host "$DNS_SERVER" 2>&1)"; then
        record_result "Ping external IP (${DNS_SERVER})" "PASS" "Internet reachable: ${DNS_SERVER} replied."
    elif [[ "$reason" == *"no permission"* ]]; then
        if tcp_check "$DNS_SERVER" 53; then
            record_result "Ping external IP (${DNS_SERVER})" "WARN" "ping is not permitted here; TCP connection to ${DNS_SERVER}:53 succeeded, so the internet is reachable." \
                "" "On a normal machine ping works; the sandbox blocks raw sockets — not a network fault."
        else
            record_result "Ping external IP (${DNS_SERVER})" "FAIL" "ping not permitted and TCP to ${DNS_SERVER}:53 failed." \
                "No route to the internet, or outbound traffic is blocked." \
                "Check the default route and whether a firewall/proxy blocks outbound traffic."
        fi
    else
        # Even when ping is allowed, one failed ping is not proof: try TCP
        # before declaring the internet down (some networks block ICMP).
        if tcp_check "$DNS_SERVER" 53; then
            record_result "Ping external IP (${DNS_SERVER})" "WARN" "No ping reply, but TCP to ${DNS_SERVER}:53 works — the network is up, ICMP is probably blocked." \
                "" "No fix needed if TCP works; ICMP blocking is a common firewall policy."
        else
            record_result "Ping external IP (${DNS_SERVER})" "FAIL" "No reply from ${DNS_SERVER} by ping or TCP (${reason})." \
                "No internet route, ISP outage, or outbound traffic blocked." \
                "Check 'ip route', restart the router, and confirm with another device."
        fi
    fi

    # Pinging a NAME tests ping + DNS together: if the IP test above passed
    # but this fails, the fault is DNS, not connectivity.
    if reason="$(ping_host "$TARGET_HOST" 2>&1)"; then
        record_result "Ping domain (${TARGET_HOST})" "PASS" "${TARGET_HOST} resolved and replied."
    elif [[ "$reason" == *"no permission"* ]]; then
        if tcp_check "$TARGET_HOST" 443; then
            record_result "Ping domain (${TARGET_HOST})" "WARN" "ping is not permitted here; TCP to ${TARGET_HOST}:443 succeeded, so the name resolved and the host is reachable." \
                "" "On a normal machine ping works; the sandbox blocks raw sockets — not a network fault."
        else
            record_result "Ping domain (${TARGET_HOST})" "FAIL" "ping not permitted and TCP to ${TARGET_HOST}:443 failed." \
                "DNS may have failed, or the host/port is unreachable." "Run the DNS checks below; if DNS passes, the host may block port 443."
        fi
    else
        record_result "Ping domain (${TARGET_HOST})" "FAIL" "No reply from ${TARGET_HOST} (${reason})." \
            "If the IP test above passed, DNS resolution is the likely fault; otherwise the host is down or blocks ICMP." \
            "Run the DNS checks. If DNS passes, the host may be down or blocking ICMP — try 'curl -I https://${TARGET_HOST}'."
    fi

    # Route tracing shows WHERE a connection stops. traceroute/mtr are
    # often not installed — that is a SKIP with an install hint, not a fail.
    if has_cmd traceroute; then
        local hops
        hops="$(run_timeout 10 traceroute -m 5 -w 2 "$TARGET_HOST" 2>&1 | tail -n +2 | wc -l || true)"
        record_result "Traceroute to ${TARGET_HOST}" "PASS" "traceroute completed (${hops} hop lines shown; full output in log)."
        run_timeout 10 traceroute -m 5 -w 2 "$TARGET_HOST" 2>&1 | sed 's/^/    /' || true
    elif has_cmd mtr; then
        record_result "Traceroute to ${TARGET_HOST}" "PASS" "mtr is available (traceroute not installed); route report mode used."
        run_timeout 10 mtr --report --report-cycles 1 "$TARGET_HOST" 2>&1 | sed 's/^/    /' || true
    else
        record_result "Traceroute to ${TARGET_HOST}" "SKIP" "Neither traceroute nor mtr is installed, so the route cannot be traced." \
            "" "Install one: sudo apt install traceroute   (or: sudo apt install mtr)."
    fi
}

# ============================================================== CHECK: DNS ==
check_dns() {
    section "DNS Resolution"
    local ns_out="" dig_out="" sys_resolver="" google_ip=""

    # /etc/resolv.conf lists the resolvers the system actually uses.
    if [[ -r /etc/resolv.conf ]]; then
        sys_resolver="$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf || true)"
        printf '    /etc/resolv.conf:\n'
        grep -v '^#' /etc/resolv.conf | grep -v '^$' | sed 's/^/      /' || true
        if [[ -n "$sys_resolver" ]]; then
            record_result "DNS resolver configured" "PASS" "System resolver: ${sys_resolver}."
        else
            record_result "DNS resolver configured" "FAIL" "/etc/resolv.conf contains no 'nameserver' line." \
                "DHCP did not supply a DNS server, or the file was edited badly." \
                "Add a resolver, e.g. 'nameserver 8.8.8.8' in /etc/resolv.conf (or fix DHCP / systemd-resolved settings)."
        fi
    else
        record_result "DNS resolver configured" "FAIL" "/etc/resolv.conf is missing or unreadable." \
            "Resolver configuration is absent." "Recreate it with a nameserver line, or restart systemd-resolved / NetworkManager."
    fi

    # nslookup uses the system resolver; dig can also query a named server,
    # so comparing the two separates "system resolver broken" from "DNS
    # itself broken".
    if has_cmd nslookup; then
        if ns_out="$(run_timeout 5 nslookup "$TARGET_HOST" 2>&1)"; then
            printf '%s\n' "$ns_out" | sed 's/^/    /'
            record_result "nslookup ${TARGET_HOST}" "PASS" "System resolver answered for ${TARGET_HOST}."
        else
            printf '%s\n' "$ns_out" | sed 's/^/    /'
            record_result "nslookup ${TARGET_HOST}" "FAIL" "System resolver could not resolve ${TARGET_HOST}." \
                "Wrong/down system DNS server, or no network (see Connectivity)." \
                "Check /etc/resolv.conf, try another resolver (8.8.8.8), and confirm connectivity first."
        fi
    else
        record_result "nslookup ${TARGET_HOST}" "SKIP" "nslookup is not installed." "" "Install it: sudo apt install dnsutils."
    fi

    if has_cmd dig; then
        local sys_dig_ok=0
        if dig_out="$(run_timeout 5 dig +time=3 +tries=1 +short "$TARGET_HOST" 2>&1)" && [[ -n "$dig_out" ]]; then
            sys_dig_ok=1
            google_ip="$(printf '%s\n' "$dig_out" | head -n1)"
            record_result "dig ${TARGET_HOST} (system resolver)" "PASS" "${TARGET_HOST} resolves to ${google_ip}."
        else
            record_result "dig ${TARGET_HOST} (system resolver)" "FAIL" "dig got no answer from the system resolver for ${TARGET_HOST}." \
                "System resolver down/wrong, or DNS traffic is blocked." \
                "Try 'dig @8.8.8.8 ${TARGET_HOST}' (next check); if that works, change the system resolver."
        fi
        # Same query, forced through Google's public resolver: if this works
        # while the system resolver fails, the system resolver is the fault.
        # If the system resolver works but this one does not, DNS itself is
        # fine — direct UDP/53 to an outside server is being blocked (some
        # networks and sandboxes only allow their own resolver). That is a
        # WARN, not a FAIL: the user's DNS is demonstrably working.
        if dig_out="$(run_timeout 5 dig +time=3 +tries=1 +short "@${DNS_SERVER}" "$TARGET_HOST" 2>&1)" && [[ -n "$dig_out" ]]; then
            record_result "dig @${DNS_SERVER} ${TARGET_HOST}" "PASS" "Public resolver ${DNS_SERVER} answers: ${TARGET_HOST} -> $(printf '%s\n' "$dig_out" | head -n1)."
        elif (( sys_dig_ok == 1 )); then
            record_result "dig @${DNS_SERVER} ${TARGET_HOST}" "WARN" "Public resolver ${DNS_SERVER} gave no answer, but the system resolver works — DNS is fine; direct queries to outside resolvers are blocked here." \
                "" "No fix needed while the system resolver works. If it later fails, check whether a firewall blocks outbound UDP/TCP port 53."
        else
            record_result "dig @${DNS_SERVER} ${TARGET_HOST}" "FAIL" "Public resolver ${DNS_SERVER} also gave no answer." \
                "DNS traffic is blocked, or there is no working internet connection." \
                "Check connectivity first; check whether a firewall blocks UDP/TCP port 53."
        fi
    else
        record_result "dig ${TARGET_HOST}" "SKIP" "dig is not installed." "" "Install it: sudo apt install dnsutils."
    fi

    if ! has_cmd nslookup && ! has_cmd dig; then
        record_result "DNS tools available" "FAIL" "Neither nslookup nor dig is installed — DNS cannot be tested." \
            "dnsutils package is missing." "Install it: sudo apt install dnsutils."
    fi
}

# ============================================================ CHECK: PORTS ==
# check_one_port HOST PORT LABEL [REQUIRED] — one TCP connect test.
# The three routine localhost probes (22/80/443) are reported as WARN when
# closed, not FAIL: on a machine where no such server was ever installed a
# closed port is expected, not a network fault. An explicitly requested
# --port check is different — the user asked about that service, so a
# closed port there is a FAIL.
check_one_port() {
    local host="$1" port="$2" required="${4:-0}"
    local label="${3:-$host:$port}"
    if tcp_check "$host" "$port"; then
        record_result "Port open: ${label}" "PASS" "TCP connection to ${host}:${port} succeeded."
    elif (( required == 1 )); then
        record_result "Port open: ${label}" "FAIL" "TCP connection to ${host}:${port} was refused or timed out." \
            "Nothing is listening on that port, or a firewall is blocking it." \
            "On the target machine, start the service and check it listens (ss -tlnp | grep ${port}); open the port in the firewall if needed."
    else
        record_result "Port open: ${label}" "WARN" "Nothing is listening on ${host}:${port} (connection refused or timed out)." \
            "No service installed/running on that port — expected on a plain workstation." \
            "If a service should be there, start it and confirm with 'ss -tlnp | grep ${port}'."
    fi
}

check_ports() {
    section "Listening Ports & Port Availability"
    local listen_out=""

    # What is THIS machine listening on? `ss` is the modern tool;
    # `netstat` is the legacy one — use whichever exists, say which.
    if has_cmd ss; then
        listen_out="$(ss -tuln 2>/dev/null || true)"
        printf '%s\n' "$listen_out" | sed 's/^/    /'
        local tcp_listen udp_listen
        tcp_listen="$(printf '%s\n' "$listen_out" | awk '$1 == "tcp" && $2 == "LISTEN" {c++} END {print c+0}')"
        udp_listen="$(printf '%s\n' "$listen_out" | awk '$1 == "udp" {c++} END {print c+0}')"
        record_result "Listening ports listed (ss)" "PASS" "ss shows ${tcp_listen} listening TCP port(s) and ${udp_listen} UDP port(s)."
        if (( tcp_listen == 0 )); then
            record_result "Services listening" "WARN" "No TCP service is listening on this machine (normal for a plain workstation, but a server should listen on its service port)." \
                "" "Start the expected service and confirm with 'ss -tlnp'."
        fi
    elif has_cmd netstat; then
        record_result "Listening ports listed (netstat)" "WARN" "'ss' is missing; falling back to legacy netstat." "" "Install iproute2 for 'ss'."
        netstat -tuln 2>/dev/null | sed 's/^/    /' || true
        record_result "Listening ports listed" "PASS" "netstat output shown above."
    else
        record_result "Listening ports listed" "FAIL" "Neither 'ss' nor 'netstat' is installed." \
            "iproute2 / net-tools missing." "Install one: sudo apt install iproute2   (or: sudo apt install net-tools)."
    fi

    # Common service ports on localhost: a quick sanity check that the
    # expected services are actually up on this machine.
    check_one_port "127.0.0.1" 22 "localhost:22 (SSH)"
    check_one_port "127.0.0.1" 80 "localhost:80 (HTTP)"
    check_one_port "127.0.0.1" 443 "localhost:443 (HTTPS)"

    # A specific host:port the user asked about with --port.
    if [[ -n "$PORT_TO_CHECK" ]]; then
        local ph="${PORT_TO_CHECK%%:*}" pp="${PORT_TO_CHECK##*:}"
        check_one_port "$ph" "$pp" "$PORT_TO_CHECK (requested)" 1
    fi
}

# ========================================================= CHECK: FIREWALL ==
check_firewall() {
    section "Firewall Settings"
    local found=0

    if has_cmd ufw; then
        found=1
        local ufw_out
        ufw_out="$(run_timeout 5 ufw status 2>&1 || true)"
        printf '%s\n' "$ufw_out" | sed 's/^/    /'
        if printf '%s' "$ufw_out" | grep -qi "Status: active"; then
            record_result "Firewall (ufw) status" "PASS" "ufw is active. Rules are listed above — check that needed ports are allowed."
        elif printf '%s' "$ufw_out" | grep -qi "Status: inactive"; then
            record_result "Firewall (ufw) status" "WARN" "ufw is installed but INACTIVE — the machine has no firewall protection." \
                "" "Enable it only if you mean to: sudo ufw enable (and allow SSH first: sudo ufw allow 22/tcp)."
        else
            record_result "Firewall (ufw) status" "WARN" "ufw status could not be read (it usually needs root): ${ufw_out}." \
                "" "Re-run with sudo to read the firewall state: sudo $SCRIPT_NAME --firewall."
        fi
    fi

    if has_cmd firewall-cmd; then
        found=1
        local fw_out
        fw_out="$(run_timeout 5 firewall-cmd --state 2>&1 || true)"
        printf '    firewalld state: %s\n' "$fw_out"
        if [[ "$fw_out" == "running" ]]; then
            record_result "Firewall (firewalld) status" "PASS" "firewalld is running."
            run_timeout 5 firewall-cmd --list-all 2>&1 | sed 's/^/    /' || true
        else
            record_result "Firewall (firewalld) status" "WARN" "firewalld is not running (${fw_out})." "" "Start it: sudo systemctl start firewalld."
        fi
    fi

    if has_cmd iptables; then
        found=1
        local ipt_out
        ipt_out="$(run_timeout 5 iptables -L -n 2>&1 || true)"
        if printf '%s' "$ipt_out" | grep -qi "operation not permitted\|permission denied\|can't initialize"; then
            record_result "Firewall (iptables) rules" "WARN" "iptables exists but cannot be read here (needs root / kernel permission): ${ipt_out}." \
                "" "Re-run with sudo on a normal machine: sudo $SCRIPT_NAME --firewall."
        elif [[ -n "$ipt_out" ]]; then
            printf '%s\n' "$ipt_out" | head -n 20 | sed 's/^/    /'
            record_result "Firewall (iptables) rules" "PASS" "iptables rules read successfully (first 20 lines shown)."
        else
            record_result "Firewall (iptables) rules" "WARN" "iptables returned no rules." "" "Check with sudo; an empty rule set means no packet filtering is active."
        fi
    fi

    if (( found == 0 )); then
        record_result "Firewall present" "WARN" "No firewall tool found (checked ufw, firewalld, iptables) — cannot verify firewall settings." \
            "" "Install one, e.g. sudo apt install ufw, then enable it."
    fi
}

# ============================================================== SUMMARY =====
print_summary() {
    local total=$((PASS_COUNT + FAIL_COUNT + WARN_COUNT + SKIP_COUNT))
    printf '\n%s========== SUMMARY ==========%s\n' "$C_BOLD" "$C_RESET"
    printf '  Total checks : %d\n' "$total"
    printf '  %sPASS: %d%s\n' "$C_GREEN" "$PASS_COUNT" "$C_RESET"
    printf '  %sFAIL: %d%s\n' "$C_RED" "$FAIL_COUNT" "$C_RESET"
    printf '  %sWARN: %d%s\n' "$C_YELLOW" "$WARN_COUNT" "$C_RESET"
    printf '  SKIP: %d\n' "$SKIP_COUNT"
    if (( FAIL_COUNT == 0 )); then
        printf '  %sResult: ALL CHECKS PASSED%s\n' "$C_GREEN" "$C_RESET"
    else
        printf '  %sResult: %d check(s) FAILED — see "Likely cause" and "Suggested fix" above.%s\n' \
            "$C_RED" "$FAIL_COUNT" "$C_RESET"
    fi
    printf '  Log file: %s\n' "$LOG_FILE"
    log_msg "INFO" "Run finished: PASS=${PASS_COUNT} FAIL=${FAIL_COUNT} WARN=${WARN_COUNT} SKIP=${SKIP_COUNT}"
}

# write_report — timestamped text report + CSV summary (for --report).
write_report() {
    mkdir -p "$REPORT_DIR"
    local stamp txt csv
    stamp="$(date +%Y%m%d_%H%M%S)"
    txt="${REPORT_DIR}/net_report_${stamp}.txt"
    csv="${REPORT_DIR}/net_report_${stamp}.csv"
    {
        printf 'Network Diagnostics Report — net_toolkit v%s\n' "$VERSION"
        printf 'Generated : %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
        printf 'Host      : %s\n' "$(hostname 2>/dev/null || echo unknown)"
        printf 'Target    : %s\n' "$TARGET_HOST"
        printf 'Log file  : %s\n' "$LOG_FILE"
        printf '============================================================\n'
        printf 'Check,Verdict,Detail\n'
        printf '%s\n' "${CSV_ROWS[@]}"
        printf '============================================================\n'
        printf 'Summary: PASS=%d FAIL=%d WARN=%d SKIP=%d\n' \
            "$PASS_COUNT" "$FAIL_COUNT" "$WARN_COUNT" "$SKIP_COUNT"
        printf 'Exit code meaning: 0 = all checks passed, 1 = failures found.\n'
    } > "$txt"
    {
        printf 'check,verdict,detail\n'
        printf '%s\n' "${CSV_ROWS[@]}"
    } > "$csv"
    printf '\n  Report written: %s\n  CSV summary : %s\n' "$txt" "$csv"
    log_msg "INFO" "Report written: ${txt} and ${csv}"
    REPORT_TXT="$txt"; REPORT_CSV="$csv"
}
REPORT_TXT=""; REPORT_CSV=""

# run_selected — runs whichever check groups the CLI/menu asked for.
run_selected() {
    local want_ip=0 want_conn=0 want_dns=0 want_ports=0 want_fw=0
    case "$RUN_MODE" in
        full) want_ip=1; want_conn=1; want_dns=1; want_ports=1; want_fw=1 ;;
        connectivity) want_conn=1 ;;
        dns) want_dns=1 ;;
        ip) want_ip=1 ;;
        ports) want_ports=1 ;;
        firewall) want_fw=1 ;;
        port-check) want_ports=1 ;;  # --port alone still shows listening ports
        *) want_ip=1; want_conn=1; want_dns=1; want_ports=1; want_fw=1 ;;
    esac
    (( want_ip   == 1 )) && check_ip
    (( want_conn == 1 )) && check_connectivity
    (( want_dns  == 1 )) && check_dns
    (( want_ports == 1 )) && check_ports
    (( want_fw   == 1 )) && check_firewall
    print_summary
    if (( DO_REPORT == 1 )); then write_report; fi
    if (( FAIL_COUNT > 0 )); then return 1; fi
    return 0
}

# ============================================================= SELF-TEST ===
# --self-test validates the script's own logic WITHOUT needing the network:
# argument parsing, validation, report/CSV writing, logging, and the TCP
# check against a real listener started on localhost (and a port that is
# known to be closed). A self-test failure means the script is broken,
# not the network.
self_test() {
    local failures=0
    printf '%s== Self-test (no network needed) ==%s\n' "$C_BOLD" "$C_RESET"

    # 1. Hostname / port validation must accept good input, reject bad.
    if valid_hostname "google.com" && valid_hostname "192.168.1.1" \
       && ! valid_hostname "bad host!" && ! valid_hostname "-bad" \
       && ! valid_hostname ""; then
        printf '  [PASS] hostname validation\n'
    else printf '  [FAIL] hostname validation\n'; failures=$((failures+1)); fi

    if valid_port 80 && valid_port 65535 \
       && ! valid_port 0 && ! valid_port 65536 && ! valid_port abc \
       && ! valid_port "80x"; then
        printf '  [PASS] port validation (1-65535)\n'
    else printf '  [FAIL] port validation\n'; failures=$((failures+1)); fi

    # 2. Unknown flags and bad values must be rejected with exit code 2.
    if ! bash "$0" --no-such-flag >/dev/null 2>&1; then
        printf '  [PASS] unknown flag rejected (exit 2)\n'
    else printf '  [FAIL] unknown flag was accepted\n'; failures=$((failures+1)); fi
    if ! bash "$0" --target 'bad host!' >/dev/null 2>&1; then
        printf '  [PASS] invalid --target rejected\n'
    else printf '  [FAIL] invalid --target was accepted\n'; failures=$((failures+1)); fi
    if ! bash "$0" --port '127.0.0.1:99999' >/dev/null 2>&1; then
        printf '  [PASS] out-of-range --port rejected\n'
    else printf '  [FAIL] out-of-range --port was accepted\n'; failures=$((failures+1)); fi

    # 3. --help and --version must work and mention the script.
    if bash "$0" --help 2>&1 | grep -q "net_toolkit"; then
        printf '  [PASS] --help prints usage\n'
    else printf '  [FAIL] --help output\n'; failures=$((failures+1)); fi
    if bash "$0" --version 2>&1 | grep -q "$VERSION"; then
        printf '  [PASS] --version prints %s\n' "$VERSION"
    else printf '  [FAIL] --version output\n'; failures=$((failures+1)); fi

    # 4. TCP check: open a real listener on localhost, expect success;
    #    then probe a port nothing listens on, expect failure.
    local test_port=18231 listener_pid=""
    if has_cmd python3; then
        python3 -c "import socket; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('127.0.0.1', $test_port)); s.listen(1); import time; time.sleep(15)" &
        listener_pid=$!
        sleep 1
        if tcp_check "127.0.0.1" "$test_port"; then
            printf '  [PASS] TCP check detects an OPEN localhost port (127.0.0.1:%s)\n' "$test_port"
        else printf '  [FAIL] TCP check missed an open localhost port\n'; failures=$((failures+1)); fi
        kill "$listener_pid" 2>/dev/null || true
        wait "$listener_pid" 2>/dev/null || true
    else
        printf '  [SKIP] open-port test (python3 not installed)\n'
    fi
    if ! tcp_check "127.0.0.1" 1; then
        printf '  [PASS] TCP check detects a CLOSED localhost port (127.0.0.1:1)\n'
    else printf '  [FAIL] TCP check reported closed port 1 as open\n'; failures=$((failures+1)); fi

    # 5. Logging + report writing must produce real files with real content.
    local tmpdir
    tmpdir="$(mktemp -d)"
    LOG_DIR="$tmpdir/logs" REPORT_DIR="$tmpdir/reports"
    init_logging
    CSV_ROWS=('\"Self-test check\",\"PASS\",\"self-test ran\"')
    PASS_COUNT=1; FAIL_COUNT=0; WARN_COUNT=0; SKIP_COUNT=0
    write_report >/dev/null
    if [[ -s "$REPORT_TXT" && -s "$REPORT_CSV" && -s "$LOG_FILE" ]] \
       && grep -q "Self-test check" "$REPORT_TXT" \
       && grep -q "Self-test check" "$REPORT_CSV"; then
        printf '  [PASS] report (.txt), CSV summary and log file written\n'
        printf '         txt: %s\n         csv: %s\n' "$REPORT_TXT" "$REPORT_CSV"
    else printf '  [FAIL] report/log files missing or empty\n'; failures=$((failures+1)); fi
    rm -rf "$tmpdir"

    # 6. The script must be syntactically valid.
    if bash -n "$0"; then
        printf '  [PASS] bash -n syntax check\n'
    else printf '  [FAIL] bash -n syntax check\n'; failures=$((failures+1)); fi

    printf '\n  Self-test result: '
    if (( failures == 0 )); then
        printf '%sALL SELF-TESTS PASSED%s\n' "$C_GREEN" "$C_RESET"
        return 0
    else
        printf '%s%d SELF-TEST(S) FAILED%s\n' "$C_RED" "$failures" "$C_RESET"
        return 1
    fi
}

# =================================================================== HELP ===
usage() {
    cat <<EOF
${SCRIPT_NAME} v${VERSION} — Network Diagnostics & Troubleshooting Toolkit
Linux Administration (Module 10: Shell Scripting), Project 2

USAGE:
  ${SCRIPT_NAME} [OPTIONS]

  With no options, an interactive menu is shown.

OPTIONS:
  --full                  Run all checks (IP, connectivity, DNS, ports, firewall)
  --connectivity          Ping / TCP connectivity tests only
  --dns                   DNS resolution tests only (nslookup, dig, resolv.conf)
  --ip                    IP configuration & routing only
  --ports                 Listening ports & port availability only
  --firewall              Firewall status only (ufw / firewalld / iptables)
  --target HOST           Host or domain to test (default: ${TARGET_HOST})
  --port HOST:PORT        Test one extra host:port, e.g. --port 192.168.1.10:22
  --report                Also write a timestamped text report + CSV summary
                          into ${REPORT_DIR}/
  --log-dir DIR           Where run logs are written (default: ${LOG_DIR})
  --self-test             Validate the script's own logic (no network needed)
  --no-color              Disable coloured output
  --help                  Show this help
  --version               Show the version number

EXAMPLES:
  ${SCRIPT_NAME} --full --report
  ${SCRIPT_NAME} --target example.com --dns
  ${SCRIPT_NAME} --port 127.0.0.1:8080
  ${SCRIPT_NAME} --connectivity --target 8.8.8.8

EXIT CODES:
  0  all checks passed (or --self-test passed)
  1  one or more checks failed (or --self-test failed)
  2  usage error (unknown option, invalid host/port)

NOTES:
  * Every network call has a ${TIMEOUT_SEC}s timeout, so a dead host fails fast.
  * Missing tools never crash the script: it reports SKIP/WARN and, where
    possible, uses the modern replacement (ip instead of ifconfig,
    ss instead of netstat).
  * In sandboxes/containers ping may be blocked ("Operation not permitted").
    The script detects that, falls back to a TCP connection test, and says
    so — that is an environment limit, not a network fault.
EOF
}

# ======================================================== INTERACTIVE MENU ==
show_menu() {
    while true; do
        printf '\n%s===== Network Diagnostics Toolkit v%s =====%s\n' "$C_BOLD" "$VERSION" "$C_RESET"
        printf '  Target host: %s\n' "$TARGET_HOST"
        printf '  1) Run FULL diagnostics (all checks)\n'
        printf '  2) Connectivity test (ping gateway / 8.8.8.8 / domain)\n'
        printf '  3) DNS resolution test (nslookup, dig, resolv.conf)\n'
        printf '  4) IP configuration & routing\n'
        printf '  5) Port availability & listening ports\n'
        printf '  6) Firewall status\n'
        printf '  7) Full diagnostics + save report (.txt + .csv)\n'
        printf '  8) Change target host\n'
        printf '  9) Self-test (validate the script, no network needed)\n'
        printf '  0) Exit\n'
        printf '  Choice [0-9]: '
        local choice
        read -r choice || { printf '\n'; break; }
        # NOTE: run_selected returns 1 when checks fail. Under
        # `set -euo pipefail` a bare failing call here would kill the
        # menu, so every call is guarded with `|| true` — the menu must
        # stay alive to let the user run another check.
        case "$choice" in
            1) RUN_MODE="full"; run_selected || true; ;;
            2) RUN_MODE="connectivity"; run_selected || true; ;;
            3) RUN_MODE="dns"; run_selected || true; ;;
            4) RUN_MODE="ip"; run_selected || true; ;;
            5) RUN_MODE="ports"; run_selected || true; ;;
            6) RUN_MODE="firewall"; run_selected || true; ;;
            7) RUN_MODE="full"; DO_REPORT=1; run_selected || true; DO_REPORT=0; ;;
            8) printf '  New target host: '; read -r TARGET_HOST || true
               if valid_hostname "$TARGET_HOST"; then
                   printf '  Target set to %s\n' "$TARGET_HOST"
               else
                   printf '  Invalid hostname — keeping previous target.\n'
                   TARGET_HOST="google.com"
               fi ;;
            9) self_test || true ;;
            0) printf 'Goodbye.\n'; break ;;
            *) printf 'Invalid choice. Enter a number 0-9.\n' ;;
        esac
        # Reset counters between menu runs so each run's summary is its own.
        PASS_COUNT=0; FAIL_COUNT=0; WARN_COUNT=0; SKIP_COUNT=0; CSV_ROWS=()
    done
}

# ============================================================== CLI PARSING ==
# Hand-rolled parsing (no getopt dependency): every option is validated
# here, before any check runs, and an unknown option is a usage error.
parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            --full)         RUN_MODE="full" ;;
            --connectivity) RUN_MODE="connectivity" ;;
            --dns)          RUN_MODE="dns" ;;
            --ip)           RUN_MODE="ip" ;;
            --ports)        RUN_MODE="ports" ;;
            --firewall)     RUN_MODE="firewall" ;;
            --report)       DO_REPORT=1 ;;
            --no-color)     NO_COLOR=1; C_RESET=''; C_GREEN=''; C_RED=''; C_YELLOW=''; C_CYAN=''; C_BOLD='' ;;
            --self-test)    RUN_MODE="self-test" ;;
            --help)         usage; exit 0 ;;
            --version)      printf '%s\n' "$VERSION"; exit 0 ;;
            --target)
                [[ $# -ge 2 ]] || { printf 'Error: --target needs a host.\n' >&2; exit 2; }
                if valid_hostname "$2"; then TARGET_HOST="$2";
                else printf 'Error: invalid target host "%s".\n' "$2" >&2; exit 2; fi
                shift ;;
            --port)
                [[ $# -ge 2 ]] || { printf 'Error: --port needs HOST:PORT.\n' >&2; exit 2; }
                local ph="${2%%:*}" pp="${2##*:}"
                if valid_hostname "$ph" && valid_port "$pp"; then
                    PORT_TO_CHECK="$2"; RUN_MODE="port-check"
                else printf 'Error: invalid --port value "%s" (expected HOST:PORT, port 1-65535).\n' "$2" >&2; exit 2; fi
                shift ;;
            --log-dir)
                [[ $# -ge 2 ]] || { printf 'Error: --log-dir needs a directory.\n' >&2; exit 2; }
                LOG_DIR="$2"; shift ;;
            --) shift; break ;;
            -h) usage; exit 0 ;;
            *) printf 'Error: unknown option "%s". Run %s --help.\n' "$1" "$SCRIPT_NAME" >&2; exit 2 ;;
        esac
        shift
    done
    # --report on its own means a full run (there is nothing to report
    # from zero checks); --port on its own already set RUN_MODE=port-check.
    if (( DO_REPORT == 1 )) && [[ -z "$RUN_MODE" ]]; then RUN_MODE="full"; fi
}

# ==================================================================== MAIN ==
main() {
    parse_args "$@"
    init_logging

    if [[ "$RUN_MODE" == "self-test" ]]; then
        if self_test; then exit 0; else exit 1; fi
    fi

    if [[ -z "$RUN_MODE" ]]; then
        # No mode flags: interactive menu. (Needs a terminal; if stdin is
        # not a terminal, say so instead of waiting forever on read.)
        if [[ -t 0 ]]; then
            show_menu
            exit 0
        else
            printf 'No mode given and stdin is not a terminal.\n' >&2
            printf 'Run "%s --help" for options, e.g. %s --full\n' "$SCRIPT_NAME" "$SCRIPT_NAME" >&2
            exit 2
        fi
    fi

    if run_selected; then exit 0; else exit 1; fi
}

main "$@"
