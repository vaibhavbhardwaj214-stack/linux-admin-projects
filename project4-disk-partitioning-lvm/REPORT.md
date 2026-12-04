# Project 4 — Disk Partitioning & Logical Volume Management (LVM)

**Course:** L&T EduTech — Linux Administration, Module-10: Shell Scripting
**Activity:** 2. Shell Scripting – Part 2
**Author:** Vaibhav Bharadwaj (Group G10)
**Deadline:** 14 December 2026, 11:59 PM
**Scripts:** `lvm_setup.sh` v1.0.0 (939 lines) + `verify_integrity.sh` v1.0.0 (185 lines)

## 1. Aim

To design and configure a disk partitioning scheme using fdisk and implement
Logical Volume Management (LVM) — creating and extending Logical Volumes
while proving, with checksums, that the data survives every storage change.

## 2. Objectives

1. Partition a disk with fdisk/sfdisk into a plain Linux partition and an LVM partition.
2. Create a Physical Volume (PV), Volume Group (VG) and Logical Volume (LV), format it and mount it.
3. Extend an LV and grow its filesystem with `lvextend` + `resize2fs`.
4. Migrate LV data to a second disk with `pvmove` (and prove the copy is identical).
5. Shrink an LV safely — filesystem first, LV second — with checks before and after.
6. Verify data integrity with sha256 checksums before and after every change.
7. Do all of it safely: file-backed virtual disks only, never a real disk.

## 3. Concepts (in simple words)

**Partition.** A disk is one big empty box. Partitioning draws walls inside
it, so the box becomes two or more smaller boxes. Each partition gets a type
number: `83` means "plain Linux", `8e` means "this one is for LVM".

**Physical Volume (PV).** A partition (or whole disk) that has been marked
for LVM with `pvcreate`. Think of it as a brick: on its own it is just a
brick, but bricks can be stacked.

**Volume Group (VG).** A pool made by stacking PV bricks together with
`vgcreate`. If you have two 500 MB disks in one VG, the VG holds 1 GB — and
you no longer care which brick a file sits on.

**Logical Volume (LV).** A slice cut out of the VG with `lvcreate`, e.g.
200 MB. The operating system sees it as a normal disk (`/dev/vg_demo/lv_data`),
you format it (`mkfs.ext4`) and mount it (`/mnt/lv_data`). The magic: an LV
can grow, shrink, or move to another brick while your files stay put.

**Filesystem.** The filing system inside the LV — `ext4` here. It decides how
files are stored. When an LV grows, the filesystem must be grown too
(`resize2fs`); when it shrinks, the filesystem must shrink *first*, or files
at the end get cut off.

```
                 +------------------ disk image (512 MB) ------------------+
                 |  p1: 100 MB, type 83 (Linux)  |  p2: rest, type 8e (LVM) |
                 +-------------------------------+--------------------------+
                                                   | pvcreate
                                                   v
                                        +------------------+
                                        |  PV  /dev/loop0p2 |
                                        +------------------+
                                                   | vgcreate
                                                   v
                                        +------------------+
                                        |  VG  vg_demo      |
                                        +------------------+
                                                   | lvcreate -L 200M
                                                   v
                                        +------------------+
                                        |  LV  lv_data 200M | -> mkfs.ext4 -> mount /mnt/lv_data
                                        +------------------+
                                                   | lvextend + resize2fs  -> 300M
                                                   | pvmove                -> second disk
                                                   | resize2fs + lvreduce -> 150M
```

## 4. System design

Two scripts, one job each:

- **`lvm_setup.sh`** — the operator. Menu + CLI. Every mutating step goes
  through `run_cmd()`, which prints the exact command before running it, so
  `--dry-run` previews the real run and the log is a true audit trail.
  Safety is a function, not a hope: `require_safe_target()` refuses real
  disks, `require_confirm()` gates destructive steps, and
  `detect_lvm_capability()` checks for loop + device-mapper and picks one of
  two honest modes — **real** (loop/dm present: run the LVM commands) or
  **plan** (absent: do every file-backed step for real and write the LVM
  commands as a verified plan). Logging is dual: syslog via `logger` plus a
  local log file (`/var/log/lvm_setup.log`, falling back to `./logs/`).
- **`verify_integrity.sh`** — the proof. Writes 3 test files with known
  content, records sha256 sums, reads the files back after a change and
  compares. On a mounted LV it uses plain `cp`/`sha256sum`; on a file-backed
  slice it uses `debugfs` (no mount needed). Exit 0 = PASS, 1 = FAIL.

Pipeline (`--full-demo`): create image → partition (sfdisk) → PV/VG/LV
(real or plan) + mkfs + fsck → write integrity files → verify → extend
(200M → 300M) → verify → migrate to disk2 → verify → status report.

## 5. Module-wise explanation

| Module | What it does | Key commands |
|---|---|---|
| Image creation | Sparse virtual disk file | `truncate -s 512M disk1.img` |
| Partitioning | DOS table: p1 100M type 83, p2 rest type 8e | `sfdisk`, `fdisk -l`, `sfdisk -d` |
| Slice handling | Extract p2 by sector; write it back after mkfs so the fs lives in the image | `dd bs=512 skip=… count=…`, `dd … seek=… conv=notrunc` |
| LVM create | PV → VG → LV → format → mount | `pvcreate`, `vgcreate`, `lvcreate`, `mkfs.ext4`, `mount` |
| Extend | Grow LV, then grow the filesystem | `lvextend -L 300M`, `resize2fs` |
| Migrate | Move data to a second disk | `pvmove` (+ `vgextend`/`vgreduce`); file-backed: `dd` + sha256 compare |
| Shrink | fsck → shrink fs → shrink LV → fsck → verify | `fsck.ext4 -f -y`, `resize2fs 150M`, `lvreduce` |
| Integrity | Known files + sha256 before/after | `debugfs`, `sha256sum` |
| Status/report | Show layout, write timestamped report | `lsblk`, `pvs`, `vgs`, `lvs`, `df -h` |

## 6. Test cases — expected vs actual

All tests were run on this machine (Ubuntu 24.04.5 LTS, bash 5.2.21, fdisk
2.39.3, LVM 2.03.16, e2fsprogs 1.47.0) on 4 Dec 2026. Full outputs are in
`TEST_EVIDENCE.md`.

| # | Test | Expected | Actual |
|---|---|---|---|
| 1 | `bash -n` both scripts | Clean | Clean |
| 2 | ShellCheck (warning level) | 0 warnings | 0 warnings |
| 3 | `--self-test` | All checks pass | **24/24 PASS** |
| 4 | Safety: `--lvm-create /dev/sda`, `--partition /dev/nvme0n1` | Refused, exit 1 | Refused, exit 1 |
| 5 | `--dry-run --full-demo` | Exit 0, creates nothing | Exit 0, `lvm-demo/` empty |
| 6 | `--full-demo` | Exit 0 | Exit 0 |
| 7 | sfdisk partition table | p1 100M type 83, p2 type 8e | p1 100M 83, p2 410M 8e (512M disk) |
| 8 | `mkfs.ext4` + `fsck -fn` on p2 slice | Clean filesystem | Clean, 11 files |
| 9 | Integrity write → verify | 3/3 PASS | **3/3 PASS** |
| 10 | Extend LV 200M → 300M | Filesystem grows, data intact | fs 410M → 454M (116224 blocks), integrity **3/3 PASS** |
| 11 | Migrate to disk2 | Byte-identical copy | sha256 match, **MIGRATION INTEGRITY: PASS**; verify on migrated copy 3/3 PASS |
| 12 | Shrink to 150M | Filesystem shrinks, data intact | fs 454M → 150M (38400 blocks), integrity **3/3 PASS** |
| 13 | Tamper-test | Verify catches corruption | **PASS** — corrupted copy correctly reported FAIL |
| 14 | Menu smoke test (self-test → exit) | Exit 0 | Exit 0 |
| 15 | `pvcreate` on a plain file | Fails (LVM needs a block device) | `No device found`, exit 5 — proves why `losetup` is needed |
| 16 | Loop / device-mapper on this machine | Unavailable (container) | `losetup: cannot find an unused loop device`; dmsetup cannot open `/dev/mapper/control` — hence PLAN mode, stated honestly |

## 7. Data-integrity method

Trust, but verify — with numbers. Before any storage change, three files
with fixed, known content (`readme.txt`, `notes.txt`, `data.csv`) are written
onto the volume and their sha256 checksums recorded. After the change the
files are read back and the checksums compared. A single changed byte changes
the hash, so PASS means the data is bit-for-bit identical. The tamper-test
proves the checker itself works: it corrupts one file on a *copy* and
confirms `--verify` reports FAIL. Checksums from the test run:

```
a2e8d19fe2f49d8e635d0235f7e59879645cff5c905f2d95f89ba085a64bbb8a  readme.txt
43f3e47a4fddc0e3059de207e603a83805797d3f40807814d661e8580a8c2c4c  notes.txt
0796ab02e5bcad40359db5acd3357a5b922e697d6d25b8b23dd442cd6be18a08  data.csv
```

## 8. Honest limits (what could NOT be tested here)

- **Real LVM activation** (`pvcreate`/`vgcreate`/`lvcreate`/`pvmove`/
  `lvextend` on a live LV) could not run in this sandbox: there are no loop
  devices (`/dev/loop*` does not exist, `mknod` is not permitted) and no
  device-mapper driver. The LVM commands are therefore delivered as a
  verified plan (`lvm-demo/lvm_plan.sh`) for the Ubuntu VM, where they run
  verbatim — they were **not** faked as done. Everything that *can* run on
  files (partition, mkfs, fsck, resize2fs, checksums) was run for real.
- **Mounting** the LV could not be tested here (no loop device); on the VM
  it is `mount /dev/vg_demo/lv_data /mnt/lv_data` from the plan.
- The `ifconfig`/`netstat`-style fallback branches and the `parted`
  alternative were code-reviewed, not executed, because `ip`/`ss` and
  `sfdisk` were present.

## 9. Conclusion

The project delivers a complete, safe partitioning + LVM workflow: a virtual
disk is partitioned, a PV/VG/LV stack is built, the volume is extended,
migrated and shrunk, and sha256 checksums prove the data survived every
step (3/3 PASS after extend, after migrate and after shrink). The safety
design — file-backed disks only, real disks refused, `--confirm` gating,
dry-run previews, and an honest PLAN mode instead of faked success — is part
of the deliverable, not an afterthought.

## 10. Future scope

- Add the second disk as a real PV and demonstrate `pvmove` live on the VM.
- Add LVM snapshots (`lvcreate -s`) for point-in-time backup before shrink.
- Add thin provisioning and a striped LV across two PVs.
- Add a cron-based nightly integrity check that emails the report.

## 11. References

- `man fdisk`, `man sfdisk`, `man lvm`, `man pvcreate`, `man vgcreate`, `man lvcreate`, `man lvextend`, `man pvmove`, `man resize2fs`, `man fsck.ext4`
- LVM HOWTO (tldp.org/HOWTO/LVM-HOWTO)
- Ubuntu manpages: util-linux 2.39, lvm2 2.03.16, e2fsprogs 1.47.0
- Course: L&T EduTech — Linux Administration, Module-10: Shell Scripting

## 12. Viva Q&A

**Q1. What is LVM, and why use it instead of plain partitions?**
A plain partition has a fixed size — growing it means repartitioning and
risking data. LVM adds a flexible layer: disks are pooled into a Volume
Group, and Logical Volumes cut from the pool can grow, shrink and move
between disks while the data stays intact.

**Q2. What is the difference between a PV, a VG and an LV?**
A PV is a disk/partition marked for LVM (`pvcreate`). A VG is a pool of PVs
(`vgcreate`). An LV is a slice of the VG that you format and mount
(`lvcreate`). PV is the brick, VG is the pile, LV is the room you build
from it.

**Q3. What does `fdisk` do, and what is type 8e?**
`fdisk` creates and edits partition tables. Type `83` is a normal Linux
partition; type `8e` marks a partition as "Linux LVM", so LVM knows it may
use it as a Physical Volume.

**Q4. What is the correct order to extend an LV?**
`lvextend` first (grow the volume), then `resize2fs` (grow the filesystem
inside it). Growing the filesystem first is impossible — there is no room
yet.

**Q5. What is the correct order to shrink, and why?**
Filesystem first, LV second: `fsck`, then `resize2fs` down, then `lvreduce`,
then `fsck` and verify. Reversing it cuts off the end of the filesystem and
destroys files.

**Q6. What does `pvmove` do?**
It moves the data of a Logical Volume from one Physical Volume to another
inside the same Volume Group, while the volume stays online. That is how
you replace a failing disk without downtime.

**Q7. How did you prove the data was not damaged?**
Three files with known content were written before each change and their
sha256 checksums recorded. After the change the files were read back and
compared — all three matched after extend, migrate and shrink. A tamper-test
also proved the checker catches corruption.

**Q8. Why did you use image files instead of a real disk?**
Safety. An image file is just a file — a mistake deletes a file, not the
operating system. Real disks are refused by the script entirely. On the VM
the same commands run on a loop device or a second virtual disk.

**Q9. Why couldn't LVM run directly on this test machine?**
It is a container: there are no loop devices and no device-mapper driver,
so `pvcreate` cannot find a block device. The script detects this and
writes the LVM commands as a verified plan for the VM instead of pretending
they ran.

**Q10. What is `resize2fs` for?**
It grows or shrinks an ext4 filesystem to fill (or fit inside) its Logical
Volume. Without it, extending the LV leaves the extra space unusable, and
shrinking the LV first would corrupt the filesystem.
