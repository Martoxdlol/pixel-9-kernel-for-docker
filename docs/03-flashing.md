# Flashing the custom kernel

This is the sequence actually performed on `44011FDJH003UF`, in the order it was performed, with the reasoning. Automated as [`scripts/flash-custom-kernel.sh`](../scripts/flash-custom-kernel.sh).

**Outcome: booted successfully on the first attempt.**

---

## 1. Preconditions

| Requirement | How to check |
|---|---|
| Bootloader unlocked | `fastboot getvar unlocked` → `yes` |
| Battery ≥ 50% | `fastboot getvar battery-soc` (flashed at 90%) |
| Restore images staged and verified | [04-restore.md](04-restore.md) §2 |
| Built kernel verified | [02-kernel-build.md](02-kernel-build.md) §6 — `verify.pass` |
| Active slot is `b` | `fastboot getvar current-slot` |

**Unlocking wipes `/data`.** Back up first. It also turns USB debugging off, which blocks all post-boot verification until you re-enable it by hand (§5).

---

## 2. Why this order

Two constraints dictate it:

**`fastbootd` runs on the currently-installed kernel.** `fastboot reboot fastboot` boots a userspace service needed to write logical partitions (`vendor_dlkm`, `system_dlkm` live inside `super`). Flash those *first*, while the known-good stock kernel is still installed. Replacing the kernel first would mean depending on fastbootd from a kernel that might not boot.

**dm-verity must be disabled before booting.** Our `vendor_dlkm`/`system_dlkm` can never match the hashtree descriptors in the stock `vbmeta`, and `veritymode=enforcing` would refuse to mount them. Disabling the flag in the top-level vbmeta covers all partitions.

---

## 3. The sequence

```bash
# --- 0. slot. NEVER 'a': slot a is unbootable here and has no logical
#        partitions in super. See 04-restore.md §1.1
fastboot --set-active=b

# --- 1. fastbootd, still running the STOCK kernel
fastboot reboot fastboot
fastboot getvar is-userspace          # must be: yes

# --- 2. logical partitions (auto-resized by fastbootd)
fastboot flash vendor_dlkm  out/shusky/dist/vendor_dlkm.img
fastboot flash system_dlkm  out/shusky/dist/system_dlkm.img

# --- 3. back to the bootloader for physical partitions
fastboot reboot bootloader

# --- 4. verity off, then the kernel
scripts/patch-vbmeta-noverity.sh restore/stock/vbmeta.img /tmp/vbmeta_noverity.img
fastboot flash vbmeta             /tmp/vbmeta_noverity.img
fastboot flash boot               out/shusky/dist/boot.img
fastboot flash dtbo               out/shusky/dist/dtbo.img
fastboot flash vendor_kernel_boot out/shusky/dist/vendor_kernel_boot.img

# --- 5. go
fastboot reboot
```

Observed output, for reference:

```
Resizing 'vendor_dlkm_b'            OKAY
Sending 'vendor_dlkm_b' (47328 KB)  OKAY
Sending 'system_dlkm_b' (11848 KB)  OKAY
Sending 'vbmeta_b' (12 KB)          OKAY
Sending 'boot_b' (65536 KB)         OKAY
Sending 'dtbo_b' (2081 KB)          OKAY
Sending 'vendor_kernel_boot_b' (8490 KB) OKAY
```

`vendor_dlkm.img` is 47 MB against a stock logical partition of ~25 MB; fastbootd resizes automatically, and `super` has room.

---

## 4. Disabling dm-verity

The documented approach fails:

```
$ fastboot --disable-verity --disable-verification flash vbmeta restore/stock/vbmeta.img
fastboot: error: Failed to find AVB_MAGIC at offset: 0
```

The file *does* start with `AVB0` (`xxd -l 4` confirms). This is spurious on fastboot 37.0.0 / macOS.

Patch the flags field directly instead. In the AVB vbmeta header, `flags` is a **big-endian `uint32` at offset 120**:

- bit 0 (`1`) = `HASHTREE_DISABLED`
- bit 1 (`2`) = `VERIFICATION_DISABLED`

Writing `3` sets both. Exactly **one byte** changes, at offset 123:

```
$ cmp -l restore/stock/vbmeta.img built/vbmeta_noverity.img
   124   0   3          # cmp is 1-indexed
```

Verify the header is otherwise untouched — the release string should still read `avbtool 1.3.0`. [`scripts/patch-vbmeta-noverity.sh`](../scripts/patch-vbmeta-noverity.sh) does this and asserts the one-byte delta.

This is reversible: any restore tier reflashes the stock `vbmeta`.

---

## 5. Post-boot verification

`/data` was wiped by the unlock, so the device boots to the setup wizard with USB debugging **off**. `adb devices` may list the device while `adb shell` returns `error: closed`. Complete setup, enable Developer options → USB debugging, and authorize the host.

Then:

```bash
adb shell uname -r
# 6.1.124-android14-11

adb shell ls /proc/self/ns/
# cgroup ipc mnt net pid pid_for_children time time_for_children user uts
#             ^^^          ^^^                              ^^^^  all new

adb shell 'zcat /proc/config.gz' | grep -E '^CONFIG_(PID_NS|SYSVIPC|IPC_NS)='

# vendor-module ABI breakage — the main risk of a kernel patchlevel change
adb shell 'dmesg | grep -icE "disagrees about version|version magic|Unknown symbol"'
# 0

adb shell 'lsmod | wc -l'          # 319
adb shell getprop sys.boot_completed   # 1
```

Then immediately prevent the Android 17 OTA from undoing everything:

```bash
adb shell settings put global ota_disable_automatic_update 1
```

Also confirm by hand that **Wi-Fi, Bluetooth, camera and cellular** work. Those are what a vendor-module mismatch would break, and the 6.1.145 → 6.1.124 patchlevel change makes it worth a look even with 0 dmesg errors.

---

## 6. If it does not boot

Every failure mode here is a soft-brick: this procedure writes only `boot`, `dtbo`, `vendor_kernel_boot`, `vendor_dlkm`, `system_dlkm`, `vbmeta`. **None affect the bootloader's ability to enter fastboot** (that is `abl`/`bl1`/`pbl`, never touched).

1. Hold **Power + Volume Down** to reach the bootloader.
2. Run [04-restore.md](04-restore.md) **Tier 1** — reflashes the seven verified stock images.

There is no A/B fallback on this device (`slot-unbootable:a = yes`), so the staged factory image is the only recovery. Stage it before flashing, not after.

**Never `fastboot flashing lock` with custom images installed** — that is the permanent brick.
