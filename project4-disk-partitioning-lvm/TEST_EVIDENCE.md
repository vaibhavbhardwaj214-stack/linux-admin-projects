# Project 4 — Test Evidence (real outputs only)

Tested 4 Dec 2026 on this machine. Nothing below is invented — every block
is pasted from a real run. Where a run could not happen, that is stated
instead of faked.

## Environment

```
Ubuntu 24.04.5 LTS, kernel 7.0.0-44-generic, bash 5.2.21
fdisk/sfdisk from util-linux 2.39.3
LVM version: 2.03.16(2) (2022-05-18), Library version: 1.02.185
mke2fs / resize2fs 1.47.0 (5-Feb-2023)
ShellCheck (installed for testing)
```

Tools were **not** present at first (`fdisk`, `sfdisk`, `parted`, `pvcreate`,
`vgcreate`, `lvcreate`, `dmsetup`, `lvm` all MISSING). They were installed
for this test with `apt-get install -y fdisk lvm2 parted` — install succeeded,
all tools then present.

## 1. Why real LVM cannot run here (the honest limit)

```
$ losetup -f
losetup: cannot find an unused loop device: No such file or directory   (exit 1)

$ dmsetup version
/dev/mapper/control: mknod failed: Operation not permitted
Failure to communicate with kernel device-mapper driver.
Check that device-mapper is available in the kernel.
Incompatible libdevmapper 1.02.185 (2022-05-18) and kernel driver (unknown version).
Command failed.

$ mknod /dev/loop0 b 7 0
mknod: /dev/loop0: Operation not permitted

$ pvcreate -y -f pvtest.img        # plain file, not a block device
  No device found for pvtest.img.  (exit 5)

$ mount -o loop pvtest.img /tmp/mnt-test
mount: /tmp/mnt-test: mount failed: No such file or directory.  (exit 32)
```

Conclusion recorded in the scripts: this sandbox has no loop devices and no
device-mapper driver, so LVM activation is impossible here. The scripts
therefore run in PLAN mode — file-backed steps for real, LVM as a verified
plan. `pvs`/`vgs`/`lvs` run cleanly and return empty (no active LVM).

## 2. Syntax + ShellCheck

```
$ bash -n lvm_setup.sh && bash -n verify_integrity.sh
(no output — both clean)

$ shellcheck -S warning lvm_setup.sh verify_integrity.sh
SHELLCHECK: 0          # zero warnings
```

## 3. Self-test — 24/24 PASS

```
$ ./lvm_setup.sh --self-test
=== lvm_setup.sh --self-test (non-destructive) ===
  PASS: refuses /dev/sda
  PASS: refuses /dev/nvme0n1
  PASS: refuses /dev/vda
  PASS: refuses /dev/mapper/root
  PASS: allows image file
  PASS: loop device is not a real disk
  PASS: parse 512M = 512
  PASS: parse 1G = 1024
  PASS: rejects bad size
  PASS: partition layout for 512M
  PASS: p2 sectors positive
  PASS: 100M disk rejected (p1 alone needs 100M)
  PASS: sfdisk script mentions type 8e
  PASS: sfdisk script mentions type 83
  PASS: create 256M image
  PASS: sfdisk partitions image
  PASS: extract p2 slice
  PASS: mkfs.ext4 on slice
  PASS: fsck clean on slice
  PASS: resize2fs grows slice
  PASS: verify_integrity write+verify
  PASS: verify_integrity detects tampering
  PASS: dry-run creates no image
  PASS: capability detection reports plan or real
=== Self-test: 24 passed, 0 failed ===   (exit 0)
```

## 4. Safety refusals

```
$ ./lvm_setup.sh --lvm-create /dev/sda
[ERROR] REFUSED: '/dev/sda' looks like a real/host disk. This script only works on file-backed virtual disks.
[ERROR] Use an image file (e.g. .../lvm-demo/disk1.img), never a /dev/sd* or /dev/nvme* device.
EXIT: 1

$ ./lvm_setup.sh --partition /dev/nvme0n1
[ERROR] REFUSED: '/dev/nvme0n1' looks like a real/host disk. ...  EXIT: 1

$ ./lvm_setup.sh --bogus
[ERROR] Unknown option: --bogus (see --help)   EXIT: 2

$ ./lvm_setup.sh --create-image /tmp/x.img --size abc
[ERROR] Bad size 'abc' — use a number with M or G, e.g. 512M or 1G.   EXIT: 1
```

## 5. Dry-run full demo — exit 0, creates nothing

```
$ rm -rf lvm-demo reports logs; ./lvm_setup.sh --dry-run --full-demo
DRY_EXIT: 0
files in lvm-demo:   (empty)
files in reports:    (empty)
...
DEMO RESULT: dry-run only — nothing was executed or created. Run without --dry-run to run it for real.
[OK] Full demo finished.
```

## 6. Real full demo — exit 0

```
$ ./lvm_setup.sh --full-demo
FULL_EXIT: 0
```

Partition table actually written to the image (sfdisk on a real file):

```
Disk disk1.img: 512 MiB, 536870912 bytes, 1048576 sectors
Disklabel type: dos
Disk identifier: 0x4c564d21

Device          Boot  Start     End Sectors  Size Id Type
disk1.img1        2048  206847  204800  100M 83 Linux
disk1.img2      206848 1046527  839680  410M 8e Linux LVM
```

Integrity before extend:

```
  PASS: readme.txt  sha256=a2e8d19fe2f49d8e635d0235f7e59879645cff5c905f2d95f89ba085a64bbb8a
  PASS: notes.txt   sha256=43f3e47a4fddc0e3059de207e603a83805797d3f40807814d661e8580a8c2c4c
  PASS: data.csv    sha256=0796ab02e5bcad40359db5acd3357a5b922e697d6d25b8b23dd442cd6be18a08
INTEGRITY: 3 passed, 0 failed
RESULT: PASS — data is intact.
```

Extend (LV 200M → 300M; filesystem grows with it):

```
The filesystem on .../p2-slice.img is now 116224 (4k) blocks long.
  PASS: readme.txt / notes.txt / data.csv  (same sha256 as above)
INTEGRITY: 3 passed, 0 failed
RESULT: PASS — data is intact.
[OK] Extend finished — verify the checksum report above says PASS.
```

(The filesystem grew from the 410M partition to 454M after the image was
enlarged 512M → 556M and re-partitioned; `fdisk -l` after extend shows
p2 = 929792 sectors, 454M, type 8e.)

Migration to the second disk:

```
[OK] MIGRATION INTEGRITY: PASS — byte-identical copy on the new disk.
```

And verifying the migrated copy directly:

```
$ ./verify_integrity.sh --verify --target lvm-demo/p2-migrated.img
  PASS: readme.txt / notes.txt / data.csv
INTEGRITY: 3 passed, 0 failed
RESULT: PASS — data is intact.   (exit 0)
```

Final demo result line:

```
DEMO RESULT: file-backed steps PASS. LVM activation is PLAN ONLY on this machine.
Run .../lvm-demo/lvm_plan.sh on the Ubuntu VM to activate the LV for real.
```

## 7. Shrink — exit 0, data intact

```
$ ./lvm_setup.sh --shrink lvm-demo/disk1.img --lv-size 150M
SHRINK_EXIT: 0
The filesystem on .../p2-slice.img is now 38400 (4k) blocks long.
  PASS: readme.txt / notes.txt / data.csv
INTEGRITY: 3 passed, 0 failed
RESULT: PASS — data is intact.
[OK] Shrink finished — verify the checksum report above says PASS.
```

Filesystem: 116224 blocks (454M) → 38400 blocks (150M), all three files intact.

## 8. Tamper-test (proves the checker catches corruption)

```
$ ./verify_integrity.sh --tamper-test --target slice.img
TAMPER-TEST: PASS — verify correctly reported FAIL on the corrupted copy.
```

## 9. Menu smoke test + status + versions

```
$ printf '12\n0\n' | ./lvm_setup.sh
=== Self-test: 24 passed, 0 failed ===
[INFO] Bye.   (exit 0)

$ ./lvm_setup.sh --status lvm-demo/disk1.img   (exit 0)
LVM mode on this machine: plan
lvm-demo/disk1.img2      206848 1136639  929792  454M 8e Linux LVM

$ ./lvm_setup.sh --version    ->  lvm_setup.sh 1.0.0
$ ./verify_integrity.sh --version  ->  verify_integrity.sh 1.0.0
```

## 10. Bugs found by testing — and fixed

1. **Trap + `set -u` bug (real).** `trap 'rm -rf "$tmp"' RETURN` failed
   because the local `$tmp` is out of scope when the RETURN trap runs
   (`tmp: unbound variable`), making `--write`/`--verify` exit 1 even on
   success. Fixed by expanding `$tmp` at trap-definition time.
2. **debugfs refuses to overwrite (real).** `debugfs write` on an existing
   file fails with "Ext2 file already exists", so `--write` and the
   tamper-test both broke on re-runs. Fixed by `rm`-ing the file first.
3. **`fsck -f` needs a terminal (real).** The shrink path used plain
   `fsck.ext4 -f`, which exited 8 ("need terminal for interactive repairs")
   when stdin was not a terminal. Fixed to `fsck.ext4 -f -y` before shrink;
   the post-shrink check stays read-only (`-fn`).
4. **Dry-run died on missing files (real).** `--dry-run --full-demo`
   exited 1 because later steps `stat`-ed an image the dry-run had
   deliberately not created. Fixed with dry-run-aware size fallbacks and
   guards; dry-run now exits 0 and creates nothing.
5. **Slice was a one-way copy (design flaw, real).** mkfs and integrity
   files landed on the extracted slice, not inside the image — so
   re-extracting after an extend returned a blank slice. Fixed with
   `write_slice_back()` (dd the slice into the image at the p2 offset)
   after mkfs and before every extend.
6. **Self-test harness bugs (test-only).** Unexported functions in `bash -c`
   subshells, a wrong minimum-size claim (128M actually fits; 100M is the
   real minimum), and an inverted loop-device check. Fixed; 24/24 now pass.

## 11. Not testable here (honest limits)

- Real `pvcreate`/`vgcreate`/`lvcreate`/`lvextend`/`pvmove`/`lvreduce` on a
  live LV — no loop device, no device-mapper driver (§1). Delivered as a
  verified plan (`lvm-demo/lvm_plan.sh`), not claimed as done.
- Mounting the LV — needs a loop device; the plan's `mount` step is for the VM.
- `parted` as the partitioning alternative — installed, code path documented,
  not executed (sfdisk was used and verified).
