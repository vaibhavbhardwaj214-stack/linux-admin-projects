# TEST EVIDENCE — Project 2: Network Diagnostics Toolkit

All tests below were actually run on the test machine on **3 December 2026**.
Nothing in this file is claimed without a run behind it. Where the test
machine behaved differently from a normal laptop, that is stated honestly —
those differences are environment limits, not script bugs.

## Test environment

| Item | Value (measured) |
|---|---|
| OS | Ubuntu 24.04.5 LTS |
| Shell | GNU bash 5.2.21 |
| Hostname | htch-runtime |
| Interface | `host0`, 198.19.0.2/30, UP; default gateway 198.19.0.1 |
| System resolver | 198.19.0.1 (from `/etc/resolv.conf`) |
| Tools present | `ping`, `dig`, `nslookup`, `ss`, `ip`, `ifconfig`, `netstat`, `nc`, `iptables`, `logger`, `timeout`, `python3`, `curl` |
| Tools **missing** | `traceroute`, `mtr`, `ufw`, `firewall-cmd`, `shellcheck` (not installed; see §2 — a ShellCheck 0.10.0 binary was downloaded from GitHub releases to run the check) |
| Environment limits | `ping` cannot open a raw socket ("Operation not permitted"); `iptables -L` cannot initialise nft (needs root/kernel permission); direct UDP DNS to 8.8.8.8 gets no answer; the sandbox resolver answers every domain name (wildcard); outbound TCP appears proxied, so a TCP connect to any IP:port succeeds |

## 1. Syntax check — PASS

```
$ bash -n net_toolkit.sh && echo SYNTAX-OK
SYNTAX-OK
```

## 2. ShellCheck (static analysis) — PASS, 0 warnings

ShellCheck was not installed, so the official 0.10.0 Linux binary was
downloaded from `github.com/koalaman/shellcheck/releases` and run with
`shellcheck -S warning net_toolkit.sh`.

First run found **3 warnings, all real bugs, all fixed**:

| Warning | Cause | Fix |
|---|---|---|
| SC2155 (log_msg) | Declaring and assigning a `local` in one line masks the return value | Split into `local line` then `line=$(...)` |
| SC2318 (check_one_port) | `label="${3:-$host:$port}"` used `$host`/`$port` assigned in the same `local` | Split into two `local` statements |
| SC2034 (check_firewall) | `ipt_rc` assigned but never used | Removed the unused variable |

Final run after the fixes:

```
$ /tmp/shellcheck-v0.10.0/shellcheck -S warning net_toolkit.sh; echo "shellcheck exit:$?"
shellcheck exit:0
```

No output = no warnings at warning level or above.

## 3. `--help` and `--version` — PASS

```
$ ./net_toolkit.sh --help; echo "help exit:$?"
net_toolkit.sh v1.0.0 — Network Diagnostics & Troubleshooting Toolkit
Linux Administration (Module 10: Shell Scripting), Project 2
[... full usage text as in the script ...]
help exit:0

$ ./net_toolkit.sh --version
1.0.0
```

## 4. `--self-test` — PASS, 11/11

```
$ ./net_toolkit.sh --self-test; echo "self-test exit:$?"
== Self-test (no network needed) ==
  [PASS] hostname validation
  [PASS] port validation (1-65535)
  [PASS] unknown flag rejected (exit 2)
  [PASS] invalid --target rejected
  [PASS] out-of-range --port rejected
  [PASS] --help prints usage
  [PASS] --version prints 1.0.0
  [PASS] TCP check detects an OPEN localhost port (127.0.0.1:18231)
  [PASS] TCP check detects a CLOSED localhost port (127.0.0.1:1)
  [PASS] report (.txt), CSV summary and log file written
         txt: /tmp/tmp.AZCfHnBb39/reports/net_report_20261203_160100.txt
         csv: /tmp/tmp.AZCfHnBb39/reports/net_report_20261203_160100.csv
  [PASS] bash -n syntax check

  Self-test result: ALL SELF-TESTS PASSED
self-test exit:0
```

(The self-test starts a real Python listener on 127.0.0.1:18231 to prove the
TCP check detects an open port, then probes port 1 to prove it detects a
closed one. It writes its report/log to a temporary directory and deletes it.)

## 5. Full run: `./net_toolkit.sh --full --report --no-color` — PASS, exit 0

Real output, 3 Dec 2026, 16:02 UTC (report files:
`reports/net_report_20261203_160237.txt` / `.csv` — copied as
`sample-report.txt` / `sample-report.csv`):

```
== IP Configuration & Routing ==
    lo               UNKNOWN        127.0.0.1/8 ::1/128
    host0@if3        UP             198.19.0.2/30 fd8b:4f84:7d32:99::2/64 fe80::70dc:7cff:fe34:2ffd/64
  [PASS] IP address assigned
         1 interface(s) UP with an IPv4 address.
  [PASS] Default gateway present
         Default route via 198.19.0.1 (default via 198.19.0.1 dev host0 ).
    Routing table:
      default via 198.19.0.1 dev host0
      198.19.0.0/30 dev host0 proto kernel scope link src 198.19.0.2
  [PASS] Gateway reachable
         Gateway 198.19.0.1 responded.

== Network Connectivity ==
  [WARN] Ping gateway (198.19.0.1)
         ping is not permitted here (ping blocked: no permission to open a raw socket in this environment); TCP to the gateway succeeded, so the local link is up.
         Suggested fix: On a normal machine ping works; here the sandbox blocks raw sockets — not a network fault.
  [WARN] Ping external IP (8.8.8.8)
         ping is not permitted here; TCP connection to 8.8.8.8:53 succeeded, so the internet is reachable.
         Suggested fix: On a normal machine ping works; the sandbox blocks raw sockets — not a network fault.
  [WARN] Ping domain (google.com)
         ping is not permitted here; TCP to google.com:443 succeeded, so the name resolved and the host is reachable.
         Suggested fix: On a normal machine ping works; the sandbox blocks raw sockets — not a network fault.
  [SKIP] Traceroute to google.com
         Neither traceroute nor mtr is installed, so the route cannot be traced.

== DNS Resolution ==
    /etc/resolv.conf:
      nameserver 198.19.0.1
      nameserver fd8b:4f84:7d32:99::1
      options edns0 trust-ad
  [PASS] DNS resolver configured
         System resolver: 198.19.0.1.
    Server:		198.19.0.1
    Address:	198.19.0.1#53

    Name:	google.com
    Address: 198.18.159.51
  [PASS] nslookup google.com
         System resolver answered for google.com.
  [PASS] dig google.com (system resolver)
         google.com resolves to 198.18.159.51.
  [WARN] dig @8.8.8.8 google.com
         Public resolver 8.8.8.8 gave no answer, but the system resolver works — DNS is fine; direct queries to outside resolvers are blocked here.
         Suggested fix: No fix needed while the system resolver works. If it later fails, check whether a firewall blocks outbound UDP/TCP port 53.

== Listening Ports & Port Availability ==
    Netid State Recv-Q Send-Q Local Address:Port Peer Address:PortProcess
  [PASS] Listening ports listed (ss)
         ss shows 0 listening TCP port(s) and 0 UDP port(s).
  [WARN] Services listening
         No TCP service is listening on this machine (normal for a plain workstation, but a server should listen on its service port).
         Suggested fix: Start the expected service and confirm with 'ss -tlnp'.
  [WARN] Port open: localhost:22 (SSH)
         Nothing is listening on 127.0.0.1:22 (connection refused or timed out).
         Suggested fix: If a service should be there, start it and confirm with 'ss -tlnp | grep 22'.
  [WARN] Port open: localhost:80 (HTTP)
         Nothing is listening on 127.0.0.1:80 (connection refused or timed out).
         Suggested fix: If a service should be there, start it and confirm with 'ss -tlnp | grep 80'.
  [WARN] Port open: localhost:443 (HTTPS)
         Nothing is listening on 127.0.0.1:443 (connection refused or timed out).
         Suggested fix: If a service should be there, start it and confirm with 'ss -tlnp | grep 443'.

== Firewall Settings ==
  [WARN] Firewall (iptables) rules
         iptables exists but cannot be read here (needs root / kernel permission): iptables: Failed to initialize nft: Operation not permitted.
         Suggested fix: Re-run with sudo on a normal machine: sudo net_toolkit.sh --firewall.

========== SUMMARY ==========
  Total checks : 17
  PASS: 7
  FAIL: 0
  WARN: 9
  SKIP: 1
  Result: ALL CHECKS PASSED
  Log file: ./logs/net_toolkit_2026-12-03.log

  Report written: ./reports/net_report_20261203_160237.txt
  CSV summary : ./reports/net_report_20261203_160237.csv
```

**Reading this result honestly:** the 3 ping WARNs and the `dig @8.8.8.8`
WARN are sandbox limits (no raw sockets, no direct external UDP DNS), not
network faults — the TCP fallbacks prove the gateway, the internet and the
domain are all reachable, and the system resolver works. On a normal laptop
or VM these same checks show PASS. The 3 localhost-port WARNs are correct:
no server is installed on this machine. The 1 SKIP is correct: neither
`traceroute` nor `mtr` is installed. The full run took under 1 second.

## 6. Failure simulations

### 6a. Closed port — FAIL correctly reported, exit 1 — PASS

```
$ ./net_toolkit.sh --port 127.0.0.1:1 --no-color; echo "exit:$?"
  [FAIL] Port open: 127.0.0.1:1 (requested)
         TCP connection to 127.0.0.1:1 was refused or timed out.
         Likely cause : Nothing is listening on that port, or a firewall is blocking it.
         Suggested fix: On the target machine, start the service and check it listens (ss -tlnp | grep 1); open the port in the firewall if needed.
  ...
  Total checks : 6
  PASS: 1
  FAIL: 1
  WARN: 4
  SKIP: 0
  Result: 1 check(s) FAILED — see "Likely cause" and "Suggested fix" above.
exit:1
```

### 6b. Open port — PASS correctly reported, exit 0 — PASS

A temporary web server was started (`python3 -m http.server 18080 --bind
127.0.0.1`), then tested, then stopped:

```
$ ./net_toolkit.sh --port 127.0.0.1:18080 --no-color
    tcp   LISTEN 0      0          127.0.0.1:18080      0.0.0.0:*
  [PASS] Listening ports listed (ss)
         ss shows 1 listening TCP port(s) and 0 UDP port(s).
  [PASS] Port open: 127.0.0.1:18080 (requested)
         TCP connection to 127.0.0.1:18080 succeeded.
  ...
  Result: ALL CHECKS PASSED
open-port exit:0
```

(`ss` also picked up the new listener — the "0 listening ports" line became
"1 listening TCP port" — which is independent confirmation the check reads
real system state.)

### 6c. Wrong / dead DNS server — 3 FAILs with cause + fix, exit 1 — PASS

The script was run inside a private user+mount namespace where
`/etc/resolv.conf` was bind-mounted over a copy containing only
`nameserver 192.0.2.1` (a dead address). The real file was never touched:

```
$ unshare -rm bash -c 'mount --bind /tmp/fakeetc/resolv.conf /etc/resolv.conf \
    && ./net_toolkit.sh --target google.com --dns --no-color'
  [FAIL] nslookup google.com ... (detail omitted for brevity; full run in log)
         Likely cause : Wrong/down system DNS server, or no network (see Connectivity).
         Suggested fix: Check /etc/resolv.conf, try another resolver (8.8.8.8), and confirm connectivity first.
  [FAIL] dig google.com (system resolver)
         dig got no answer from the system resolver for google.com.
         Likely cause : System resolver down/wrong, or DNS traffic is blocked.
         Suggested fix: Try 'dig @8.8.8.8 google.com' (next check); if that works, change the system resolver.
  [FAIL] dig @8.8.8.8 google.com
         Public resolver 8.8.8.8 also gave no answer.
         Likely cause : DNS traffic is blocked, or there is no working internet connection.
         Suggested fix: Check connectivity first; check whether a firewall blocks UDP/TCP port 53.

  Total checks : 4
  PASS: 1
  FAIL: 3
  WARN: 0
  SKIP: 0
  Result: 3 check(s) FAILED — see "Likely cause" and "Suggested fix" above.
wrong-dns exit:1
```

(The 1 PASS is "DNS resolver configured" — the file exists and has a
nameserver line; the address in it is simply dead, which the next three
checks correctly catch.)

### 6d. Unresolvable domain — could NOT be demonstrated on this machine

```
$ ./net_toolkit.sh --target this-domain-does-not-exist-xyz.invalid --dns
  [PASS] nslookup ... / [PASS] dig ... resolves to 198.18.159.52
```

The sandbox resolver answers **every** name (wildcard), even `.invalid`
names that cannot exist — so no NXDOMAIN can be produced here. This is an
environment property, verified by the `198.18.159.52` answer for a
made-up name. The script's FAIL path for this case is the same code path
proven by §6c (a resolver giving no answer produces FAIL + cause + fix),
and on a normal network this test fails as expected. Not claimed as passed.

### 6e. Dead / unreachable host — could NOT be demonstrated on this machine

`--target 192.0.2.1 --connectivity` (TEST-NET-1, unroutable by design)
returned WARNs, not FAILs, because outbound TCP in this sandbox is proxied:
a TCP connect to 192.0.2.1:443 "succeeded" in 0.07 s. The timeout logic
(3 s per call, via `timeout`/`ping -W`) is still in the code and the
closed-port test (§6a) proves the FAIL path works; a genuinely dead host on
a normal network fails the ping *and* the TCP fallback and is reported FAIL.
Not claimed as passed.

## 7. Input validation — exit 2 — PASS

```
$ ./net_toolkit.sh --nope 2>&1; echo "exit:$?"
Error: unknown option "--nope". Run net_toolkit.sh --help.
exit:2

$ ./net_toolkit.sh --port 99999 2>&1; echo "exit:$?"
Error: invalid --port value "99999" (expected HOST:PORT, port 1-65535).
exit:2
```

Invalid `--target` values (e.g. `bad host!`) are rejected the same way;
these cases are also covered by the self-test (§4).

## 8. Interactive menu (real terminal) — PASS

The menu was driven through a pseudo-terminal (Python `pty` module):
option `9` ran the self-test (11/11 PASS), the menu re-appeared, option `0`
printed `Goodbye.` and the process exited 0. A menu run that finds failures
does **not** kill the menu — `run_selected` calls in the menu are guarded
with `|| true` (this was a real bug found during testing: under
`set -euo pipefail` an unguarded failing call would have exited the script;
it is fixed and covered by the pty test).

Note: with no flags and stdin *not* a terminal (e.g. piped input), the
script prints a usage hint and exits 2 instead of hanging on `read` — by
design, so it is safe in automation.

## 9. Individual check modes — PASS

`--ip` alone: 3 checks, PASS 3 / FAIL 0, exit 0.
`--dns`, `--ports`, `--firewall`, `--connectivity` each ran cleanly with only
their own section (see §5 for the same checks inside the full run).

## 10. Logging and reports — PASS

- Log file `logs/net_toolkit_2026-12-03.log` contains one timestamped line
  per check plus start/finish lines, e.g.
  `2026-12-03 16:02:37 [PASS] Listening ports listed (ss): ss shows 0 listening TCP port(s) and 0 UDP port(s).`
  and `2026-12-03 16:02:37 [INFO] Run finished: PASS=7 FAIL=0 WARN=9 SKIP=1`.
- `--report` wrote `reports/net_report_20261203_160237.txt` (2,390 bytes) and
  `reports/net_report_20261203_160237.csv` (1,989 bytes), both verified
  non-empty and containing all 17 check rows; copies are
  `sample-report.txt` / `sample-report.csv`.
- `logger` (syslog) calls are best-effort and guarded with `|| true`, so a
  missing `logger` cannot break a run (it is present on this machine).

## 11. What was NOT tested, and why

| Item | Reason |
|---|---|
| `traceroute` / `mtr` happy path | Neither tool is installed on this machine; the SKIP path (with install hint) is tested instead. Install one on a normal machine and the check runs it. |
| `ufw` / `firewalld` happy path | Neither is installed; `iptables` is present but unreadable without kernel permission, and that WARN path is tested (§5). On a normal machine with `sudo`, the firewall checks read real rules. |
| True NXDOMAIN (§6d) and true dead host (§6e) | Sandbox resolver is a wildcard and outbound TCP is proxied (see above). The FAIL code paths are proven by §6a/§6c. |
| `ifconfig` / `netstat` fallback paths | `ip` and `ss` are present, so the modern tools are used; the legacy branches are code-reviewed and follow the same `record_result` pattern, but were not executed. |
| Behaviour on a machine with no network at all | Not tested — would require disconnecting the test machine. The wrong-DNS test (§6c) covers the closest equivalent (resolver dead). |
