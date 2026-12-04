# Project 2 — Network Diagnostics & Troubleshooting Toolkit

**Course:** L&T EduTech — Linux Administration, Module 10: Shell Scripting
**Activity:** 2. Shell Scripting – Part 2
**Student:** Vaibhav Bharadwaj (Group G10), B.Tech CSE, Galgotias University
**Submission deadline:** 14 December 2026
**Deliverable:** `net_toolkit.sh` (Bash v1.0.0) + `README.md` + `TEST_EVIDENCE.md`
+ sample reports

---

## 1. Aim

To build a script-based toolkit that automatically diagnoses and troubleshoots
network problems on a Linux system — checking connectivity, DNS resolution, IP
configuration and routing, port availability and firewall settings — and that
explains each problem in plain English with a likely cause and a suggested fix,
so that even a beginner can find and fix a network fault without guessing.

## 2. Objectives

1. Automate the connectivity tests a network engineer runs first (ping the
   gateway, ping an external IP, ping a domain name, trace the route).
2. Diagnose DNS problems by comparing the system resolver with a public
   resolver, so the fault can be pinned to the resolver, the DNS traffic, or
   the network itself.
3. Verify the IP configuration and routing table (address assigned, interface
   up, default gateway present and reachable).
4. Verify port availability — which ports the machine listens on, and whether
   a given service port answers — and report the firewall state.
5. Log every run with timestamps and produce a readable report plus a CSV
   summary that can be attached to a fault ticket.
6. Work on any normal Linux system: degrade gracefully when a tool is
   missing, never hang on a dead host, and be usable both from an interactive
   menu and from the command line (so it can be scripted).

## 3. Tools and commands used

| Command | Purpose (one line) |
|---|---|
| `ping` | Send ICMP echo requests to test whether a host answers |
| `traceroute` / `mtr` | Show each hop a packet takes, so you can see *where* a connection stops |
| `nslookup` | Ask the system DNS resolver to turn a name into an IP address |
| `dig` | Query a DNS server directly (system resolver, or a named one such as 8.8.8.8) |
| `ip addr` / `ip route` | Show assigned IP addresses, interface state, and the routing table |
| `ifconfig` | Legacy fallback for showing interfaces, used only if `ip` is missing |
| `ss` | Show listening TCP/UDP ports (modern replacement for `netstat`) |
| `netstat` | Legacy fallback for showing listening ports, used only if `ss` is missing |
| `nc` / bash `/dev/tcp` | Test whether a TCP connection to a host:port opens (port availability) |
| `ufw` / `firewall-cmd` / `iptables` | Show the firewall's status and rules |
| `timeout` | Put a hard time limit on every network call so a dead host fails fast |
| `logger` | Also send log lines to the system log (syslog/journal) |
| `bash -n`, `shellcheck` | Static checks used during development (syntax + best-practice lint) |

Supporting facts: the script needs nothing installed beyond a standard Linux
system. Bash 5.x, `coreutils` (`timeout`), `iproute2` (`ip`, `ss`) and
`dnsutils`/`bind-utils` (`dig`, `nslookup`) cover everything; the rest is
optional and handled by graceful fallbacks.

## 4. System design and flow

### 4.1 Design idea

The script is built around one rule: **one function creates every verdict**.
`record_result()` is the only place where PASS/FAIL/WARN/SKIP is decided, so
the on-screen output, the counters, the CSV rows and the log file can never
disagree. Each check is a separate function (`check_ip`, `check_connectivity`,
`check_dns`, `check_ports`, `check_firewall`) that only gathers facts and calls
`record_result()`. The menu and the CLI flags both end up calling the same
`run_selected()`, so the menu and the command line can never drift apart.

### 4.2 Flowchart

```
                    ┌─────────────────────┐
                    │  Start net_toolkit  │
                    │  set -euo pipefail  │
                    └─────────┬───────────┘
                              │ parse_args(): validate every flag
                              │ (bad flag/host/port -> exit 2)
                    ┌─────────▼───────────┐
                    │  init_logging()     │  logs/net_toolkit_<date>.log
                    │  (+ syslog logger)  │  (+ logger, if present)
                    └─────────┬───────────┘
                              │
              ┌───────────────┼────────────────┐
              │ --self-test   │ no flags       │ --full / --dns / ...
              ▼               ▼ (terminal?)    ▼
         self_test()     show_menu()     run_selected()
         11 checks,      1-9 loop,       runs the chosen
         no network      0 exits         check_* functions
              │               │                │
              └───────────────┴────────────────┘
                              │ each check_* function:
                              │   has_cmd? -> run with timeout
                              │   -> record_result(CHECK, VERDICT,
                              │        detail, cause, fix)
                              ▼
                    ┌─────────────────────┐
                    │  print_summary()    │  PASS / FAIL / WARN / SKIP
                    │  --report? ->       │  + timestamped .txt + .csv
                    │  write_report()     │
                    └─────────┬───────────┘
                              │ exit 0 = all passed
                              │ exit 1 = failures found
                              ▼
                             End
```

### 4.3 Order of checks (deliberate)

IP configuration runs **first** in a full run. If there is no address or no
default route, every later check is expected to fail — and the report should
point at the missing route instead of blaming DNS or the firewall. Likewise,
connectivity is tested with an **IP address** (8.8.8.8) before a **domain name**,
so a failure of the domain test with a passing IP test proves the fault is DNS,
not connectivity.

### 4.4 Key design decisions

- **Timeouts everywhere.** Every network call is wrapped in `timeout`
  (3 seconds; 5–10 for traceroute) or `ping -W`. A dead host produces a FAIL
  in seconds — a script that hangs cannot be demoed or automated.
- **Ping is not trusted blindly.** ICMP is often blocked, and in containers
  `ping` may not even be allowed to open a socket. The script detects the
  "Operation not permitted" case, falls back to a TCP connection test using
  bash's built-in `/dev/tcp` (no extra program needed), and reports WARN
  instead of FAIL — an environment limit is not a network fault.
- **Missing tools never crash the script.** Each tool is probed with
  `command -v` first; a missing tool becomes SKIP or WARN with an install
  hint, and the modern replacement is used where one exists (`ip` for
  `ifconfig`, `ss` for `netstat`).
- **DNS is tested twice on purpose.** If the system resolver fails but
  `dig @8.8.8.8` succeeds, the configured resolver is the fault — the
  comparison *is* the diagnosis. If the system resolver works but the direct
  query fails, DNS is fine and only direct outside queries are blocked, so
  that check is WARN, not FAIL.
- **A closed routine port is WARN; an explicitly requested closed port is
  FAIL.** No SSH server on a plain workstation is expected, not a fault — but
  if the user asked about `192.168.1.10:22`, a closed port is a real failure
  and earns exit code 1.
- **Colour only on a terminal.** Output piped to a file or into a report stays
  clean plain text; `--no-color` forces it off.

## 5. Module-wise explanation

| Module (function) | What it does, step by step |
|---|---|
| `check_ip()` | Runs `ip -brief addr`; counts interfaces that are UP with an IPv4 address. Reads the default route with `ip route show default`. Checks the gateway answers (TCP/53, then ping). Falls back to `ifconfig` if `ip` is missing. |
| `check_connectivity()` | Pings the gateway, then 8.8.8.8 (IP only — no DNS involved), then the target domain (ping + DNS together). On a ping-permission error it falls back to TCP and says so. Runs `traceroute` or `mtr` if installed, else SKIP with an install hint. |
| `check_dns()` | Reads `/etc/resolv.conf` for a `nameserver` line. Runs `nslookup` (system resolver), `dig` (system resolver), then `dig @8.8.8.8` (public resolver) and compares the two results to locate the fault. |
| `check_ports()` | Lists listening ports with `ss -tuln` (or `netstat`). Probes localhost 22/80/443, and any `--port host:port` the user asked for, with a TCP connect test. |
| `check_firewall()` | Checks `ufw status`, then `firewall-cmd --state`, then `iptables -L -n`, reporting whichever tools exist; if none exist it says so honestly instead of inventing a status. |
| `record_result()` | The single verdict function: updates counters, appends the CSV row, writes the log line, prints the coloured verdict and, on FAIL, the likely cause and suggested fix. |
| `log_msg()` / `init_logging()` | Creates `logs/` and the daily log file; every message also goes to syslog via `logger` when available (guarded so a missing `logger` cannot break a run). |
| `write_report()` | Writes the timestamped `.txt` report and `.csv` summary into `reports/`. |
| `self_test()` | Validates the script without needing the network: argument validation, `--help`/`--version`, a real open-port and closed-port TCP test on localhost, report/log writing, and `bash -n`. |
| `show_menu()` / `parse_args()` / `main()` | Menu loop (options 1–9, 0 exits); hand-rolled flag parsing with validation (unknown flag or bad host/port → exit 2); entry point that routes to menu, self-test, or the selected checks. |

## 6. Test cases — expected vs actual

Full raw outputs are in `TEST_EVIDENCE.md`. Summary:

| # | Test case | Expected | Actual | Result |
|---|---|---|---|---|
| 1 | `bash -n net_toolkit.sh` | No syntax errors | No output, exit 0 | PASS |
| 2 | ShellCheck `-S warning` | No warnings | 0 warnings after fixing the 3 found (SC2155, SC2318, SC2034) | PASS |
| 3 | `--help` / `--version` | Usage text; version `1.0.0` | As expected, exit 0 | PASS |
| 4 | `--self-test` | All 11 self-checks pass | 11/11 PASS, exit 0 | PASS |
| 5 | `--full --report` | 17 checks, report + CSV written | PASS 7, FAIL 0, WARN 9, SKIP 1, exit 0; `.txt` + `.csv` written | PASS |
| 6 | Closed port `--port 127.0.0.1:1` | FAIL + cause + fix, exit 1 | FAIL as expected, exit 1 | PASS |
| 7 | Open port `--port 127.0.0.1:18080` (temp. Python server) | PASS, exit 0; `ss` shows the listener | PASS as expected, exit 0 | PASS |
| 8 | Wrong DNS (dead resolver via namespace bind-mount) | FAIL on nslookup + both dig checks, exit 1 | 3 FAILs with cause + fix, exit 1 | PASS |
| 9 | Invalid flag `--nope` | Error message, exit 2 | Error + exit 2 | PASS |
| 10 | Invalid port `--port 99999` | Error message, exit 2 | Error + exit 2 | PASS |
| 11 | Interactive menu via pseudo-terminal | Menu → self-test → menu → exit 0 | Self-test 11/11, `Goodbye.`, exit 0 | PASS |
| 12 | `--ip` alone | Only IP section, exit 0 | 3 checks, PASS 3, exit 0 | PASS |
| 13 | Unresolvable domain `--target ....invalid --dns` | FAIL on DNS checks | Could not be demonstrated: sandbox resolver answers every name (wildcard). FAIL path proven by test 8 instead | NOT TESTABLE HERE |
| 14 | Dead host `--target 192.0.2.1 --connectivity` | FAIL on ping + TCP | Could not be demonstrated: sandbox proxies outbound TCP, so the connect "succeeds". Timeout logic present; FAIL path proven by test 6 | NOT TESTABLE HERE |
| 15 | `traceroute` happy path | Route hops shown | Not installed on test machine; SKIP path with install hint verified | NOT TESTABLE HERE |
| 16 | `ufw` / `firewalld` happy path | Firewall status shown | Not installed; `iptables` present but unreadable without kernel permission (WARN path verified) | NOT TESTABLE HERE |

## 7. Results and discussion

On the test machine (Ubuntu 24.04, sandbox) the full run reports
**7 PASS, 0 FAIL, 9 WARN, 1 SKIP, exit 0**. The WARNs are informative, not
faults: three are ping checks falling back to TCP because the sandbox blocks
raw sockets; one is a direct query to 8.8.8.8 being blocked while the system
resolver works; three are localhost ports with no server installed; one is
"no TCP service listening"; one is `iptables` needing kernel permission.
On a normal laptop or VM the same run shows PASS on the ping and DNS checks.
The important result is that **every simulated real fault was caught**:
a closed port (test 6), a dead DNS resolver (test 8), and bad input (tests
9–10) all produce the correct verdict, cause, fix and exit code — and the
script never hung (the full run takes under a second; every network call is
time-boxed to 3 seconds).

## 8. Conclusion

The toolkit meets all four Key Aspects of the project statement — automated
connectivity tests, DNS diagnosis, IP/routing checks, and port + firewall
verification — plus the required logging, reporting, failure simulation and
interactive menu. It is written defensively (`set -euo pipefail`, timeouts,
missing-tool fallbacks, input validation) and verified honestly: syntax,
ShellCheck, self-test, a real full run, failure simulations and a menu test
all pass, and the cases that could not be tested on the sandbox are listed
as such in `TEST_EVIDENCE.md` rather than claimed. A student can run it,
read its output, and explain every line of it in a viva.

## 9. Future scope

1. **JSON report output** (`--json`) for feeding results into monitoring tools.
2. **Continuous mode** (`--watch 60`): re-run every N minutes and alert (e.g.
   by mail) only when a check changes state.
3. **More checks**: packet loss / latency statistics from ping, MTU discovery,
   IPv6 connectivity, Wi-Fi signal strength (`iw`), and VPN interface checks.
4. **Config file** (`~/.net_toolkit.conf`) for a personal default target,
   ports and thresholds instead of flags every time.
5. **Speed test** (download throughput) as an optional module, kept separate
   so the core checks stay fast.
6. **HTML report** alongside the text/CSV reports for attaching to a ticket.

## 10. References

1. L&T EduTech — Linux Administration, Module 10: Shell Scripting,
   Activity "2. Shell Scripting – Part 2" (project statement).
2. `man bash`, `man ping`, `man ip`, `man ss`, `man dig`, `man nslookup`,
   `man traceroute`, `man iptables`, `man ufw` (Ubuntu 24.04).
3. ShellCheck — https://www.shellcheck.net (v0.10.0 used for static analysis).
4. Google Public DNS (8.8.8.8) — used as the reference resolver in tests.
5. Bash `/dev/tcp` — Bash manual, "Redirections" (used for the
   dependency-free TCP port check).

---

## Appendix — Likely viva Q&A

**Q1. What does the script do, in one line?**
It automatically checks a Linux machine's network — IP, connectivity, DNS,
ports and firewall — and for each failed check prints the likely cause and a
suggested fix.

**Q2. Why `set -euo pipefail`?**
It makes Bash exit on errors, treat unset variables as errors, and fail a
pipeline if any part fails — so typos and broken commands are caught early
instead of silently producing wrong results. Network check failures are kept
out of it (they run inside `if` / `|| true`) so a failed check is reported,
not fatal.

**Q3. How do you check connectivity without relying only on ping?**
Three pings (gateway, 8.8.8.8, domain) plus a TCP fallback: if ping is blocked
or gets no reply, the script tries a TCP connection (e.g. to 8.8.8.8:53 or the
domain:443) using bash's built-in `/dev/tcp`. ICMP is often blocked, so a
failed ping alone does not prove the network is down.

**Q4. How does the script tell a DNS problem apart from a connectivity problem?**
It pings 8.8.8.8 by IP first (no DNS involved). If that works but the domain
test fails, the fault is DNS. It also compares `dig` via the system resolver
with `dig @8.8.8.8`: if only the public one works, the configured resolver is
broken; if both fail, DNS traffic or the connection itself is the problem.

**Q5. What is `/etc/resolv.conf` and why check it?**
It lists the DNS servers the system uses. If it has no `nameserver` line (or
points at a dead address), every name lookup fails even though the network is
fine — so the script checks it before running `nslookup`/`dig`.

**Q6. `ip` vs `ifconfig`, `ss` vs `netstat` — which does the script use and why?**
`ip` and `ss` (modern, from `iproute2`); `ifconfig` and `netstat` are legacy
and may not be installed. The script uses the modern tool when present and
falls back to the legacy one otherwise, saying which one it used.

**Q7. How does a dead host not hang the script?**
Every network call has a timeout: `ping -W 3`, `dig +time=3`, and `timeout 3`
around the rest. A dead host fails in about 3 seconds instead of hanging.

**Q8. What do the exit codes mean?**
0 = all checks passed; 1 = at least one check failed; 2 = usage error (bad
flag, invalid host or port). That lets other scripts or automation act on the
result — e.g. only send an alert when the exit code is 1.

**Q9. How is logging done?**
Every run appends timestamped lines to `logs/net_toolkit_<date>.log`, and
`logger` also sends them to syslog when available. `--report` additionally
writes a timestamped `.txt` report and a `.csv` summary into `reports/`.

**Q10. How did you test it?**
`bash -n` for syntax; ShellCheck (3 real warnings found and fixed, then
clean); a built-in `--self-test` (11 checks, no network needed); a real
`--full` run; and failure simulations — a closed port, an open port, and a
dead DNS resolver — each producing the correct FAIL/PASS, cause, fix and exit
code. Full outputs are in `TEST_EVIDENCE.md`, including the cases that could
not be tested on the sandbox and why.

**Q11. Why is a closed localhost port a WARN but a closed `--port` a FAIL?**
No server installed on ports 22/80/443 of a workstation is normal, not a
network fault — so it is a warning. But if the user explicitly asked about a
port, a closed port means the service they expected is down, which is a real
failure and must affect the exit code.
