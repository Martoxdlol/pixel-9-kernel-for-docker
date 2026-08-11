# Pixel 8 (`shiba`) — restore-to-stock plan

**Purpose:** get the device back to unmodified Google firmware from any failure state reachable by the work in [02-kernel-build.md](02-kernel-build.md).
**Written:** 2026-08-11, from the device's own `fastboot getvar all` output. Not generic advice — the tier ordering below is dictated by this device's measured state.

---

## 1. Device state at time of writing (measured in fastboot)

| Property | Value |
|---|---|
| Serial | `44011FDJH003UF` |
| Product | `shiba` |
| **Bootloader** | **`unlocked: yes`** ✅ |
| Secure boot | `PRODUCTION`, `secure: yes` |
| Current slot | `b` |
| **Slot A** | **`slot-unbootable:a = yes`, `slot-fastboot-ok:a = no`** |
| Slot B | `slot-unbootable:b = no`, `slot-successful:b = yes` |
| Logical partitions in `super` | **only `_b` copies exist** (`system_b`, `vendor_b`, `vendor_dlkm_b`, `system_dlkm_b`, `product_b`, `system_ext_b`) |
| Snapshot/merge state | `snapshot-update-status: none` (clean — no pending virtual A/B merge) |
| Bootloader version | `ripcurrent-16.4-14097582` |
| Baseband | `g5300i-250909-251024-B-14326967` |
| Build being restored to | `BP4A.260105.004.E1` (Android 16) |
| Storage | 256 GB KIOXIA `THGJFJT1E45BATPC` |
| Battery | **27%**, charging at 1435 mA |
| `max-download-size` | `0xf900000` (261 MB — larger images are auto-sparse-split by `fastboot`) |

### 1.1 The two findings that shape everything below

**Slot A is unbootable and effectively empty.** `slot-unbootable:a = yes`, `slot-fastboot-ok:a = no`, and `super` contains *no* `_a` logical partitions at all. Consequences:

- **There is no A/B rollback safety net.** The usual "flash to the inactive slot, switch, and `set_active` back if it fails" strategy is **not available on this device**. Do not plan around it.
- Any `fastboot flash vendor_dlkm_a` / `system_dlkm_a` command **will fail** — those partitions do not exist.
- **Always target slot `b`.** Never `--set-active=a`; that would make the device unbootable with no working slot.

**The bootloader is never touched by our work, which is what makes this safe.** Phase 2 writes only `boot`, `dtbo`, `vendor_kernel_boot`, `vendor_dlkm`, `system_dlkm`, and `init_boot`. None of these are involved in the bootloader's ability to enter fastboot mode — that lives in `abl`/`bl1`/`pbl`, which we never write. Therefore **every failure mode from our work is a soft-brick, and every soft-brick is recoverable** via the tiers below. A true hard brick requires corrupting `abl`/`bl1`/`pbl`/`gsa`, and nothing in our plan writes to them.

---

## 2. Pre-staged restore artifacts

Verified against Google's official listing. Google's filename convention is that the hash in the filename is the **first 8 hex characters of the file's SHA-256**, which cross-confirms the checksums below.

| Artifact | File | SHA-256 |
|---|---|---|
| **Factory image** (primary restore) | `shiba-bp4a.260105.004.e1-factory-c7cb1ddd.zip` | `c7cb1dddab0b2766ce84ec85c753cb9939830fbbccf9cea189494f08ed2410c1` |
| **Full OTA** (sideload fallback) | `shiba-ota-bp4a.260105.004.e1-d9a1c2a5.zip` | `d9a1c2a58f42f0cab777a410b415765e4602fe7b28ab3b3ad207f14310f49df4` |

URLs:

```
https://dl.google.com/dl/android/aosp/shiba-bp4a.260105.004.e1-factory-c7cb1ddd.zip
https://dl.google.com/dl/android/aosp/shiba-ota-bp4a.260105.004.e1-d9a1c2a5.zip
```

**Status: both artifacts downloaded and SHA-256 verified ✅** (`SHA256 OK` for both, 2026-08-11 19:49 UTC).

**Master copies:** `tomas@192.168.68.54:~/pixel8-restore/` — factory zip (3.5 GB) + OTA zip (2.8 GB), plus the fully extracted factory image.

**Local copies (the machine the phone is attached to):** `/Users/tomas/projects/pixel-server/restore/` — the complete extracted factory image, so Tiers 1, 2 and 3 all work locally with no unpacking under pressure:

```
restore/flash-all.sh                                     # Tier 2 / Tier 3
restore/bootloader-shiba-ripcurrent-16.4-14097582.img    # matches device exactly
restore/radio-shiba-g5300i-250909-251024-b-14326967.img  # matches device exactly
restore/image-shiba-bp4a.260105.004.e1.zip               # 3.4 GB, sha256 44734b3f…24d2
restore/stock/*.img                                      # Tier 1 individual partitions
```

### 2.1 Tier 1 image checksums (verified byte-identical on both machines)

```
77e14d362bb5b5590c782bc9c892bcf08ea908a27e70f63c2dd93fbe8b9a5e5f  boot.img
24bf7ea7383e37c65a2f4dbf8988c97728ccf5bdf501b1f8eb00a35fbb3a624a  init_boot.img
80986710df4bf1e91944c7287ffa39677d1179d1d1be79305d52ac21f7857cd2  dtbo.img
aa5dd8a72a1c4488e055b0ebe1e4252f5b2b1e471857c59d81a4f7fdb238b01b  vendor_kernel_boot.img
de828bb544231a48904c86b254ce121e820587d72b1fd5781b37ee30f42b92e0  vendor_dlkm.img
f449c6a3f6c2f98fdca437cb47d94b86b8583dde12c2799b2187790a64e4e7c0  system_dlkm.img
27ffa863590aa6e6fea42d04b8f3aea4af8ce843f350bbd832a1b104bde02107  vbmeta.img
```

Re-verify before trusting the local copy:

```bash
cd /Users/tomas/projects/pixel-server/restore/stock && shasum -a 256 *.img
```

**Cross-check that proves this is the right factory image:** the zip's bootloader (`ripcurrent-16.4-14097582`) and radio (`g5300i-250909-251024-b-14326967`) filenames match the device's reported `version-bootloader` and `version-baseband` exactly.

### 2.1 Build-availability context (checked against Google's listing)

- Final Android 16 build for `shiba`: **`bp4a.260205.001`**.
- Android 17 for `shiba` begins at `cp1a.260305.018`; latest is `cp2a.260805.005`.
- This confirms §4.2 of the main document: staying on Android 16 keeps you aligned with the only published `shusky` kernel sources. All historical factory images remain downloadable, so restoring to `BP4A.260105.004.E1` will stay possible.

---

## 3. Getting into fastboot when the device won't boot

**Requires physical buttons — I cannot do this remotely.**

- From powered off: hold **Power + Volume Down** until the bootloader screen appears.
- From a bootloop: hold **Power** ~10 s to force off, then Power + Volume Down.
- Already in fastboot: `fastboot reboot bootloader` re-enters it; `fastboot reboot fastboot` enters **fastbootd** (userspace fastboot, required for logical partitions).
- To reach recovery for sideload: `fastboot reboot recovery`, then on-device select **Apply update from ADB**.

Confirm the host sees it before doing anything: `fastboot devices -l`.

---

## 4. Restore tiers — try in order

### Tier 0 — Slot rollback: ❌ NOT AVAILABLE

Documented only so it isn't attempted. Slot A is unbootable and has no logical partitions (§1.1). Skip to Tier 1.

### Tier 1 — Granular restore (fast, keeps data)

Use when the device soft-bricks after our kernel flash and still reaches fastboot. Reflashes *only* what Phase 2 overwrote, with stock images from the factory zip.

Images are **already staged and verified** — no unpacking required:

```bash
cd /Users/tomas/projects/pixel-server/restore/stock

fastboot devices -l
fastboot --set-active=b                      # never 'a'

fastboot flash vbmeta              vbmeta.img             # re-enables dm-verity
fastboot flash boot                boot.img
fastboot flash dtbo                dtbo.img
fastboot flash vendor_kernel_boot  vendor_kernel_boot.img
fastboot flash init_boot           init_boot.img          # also removes Magisk

fastboot reboot fastboot                     # into fastbootd for logical partitions
fastboot flash vendor_dlkm         vendor_dlkm.img
fastboot flash system_dlkm         system_dlkm.img
fastboot reboot
```

**`vbmeta` must be reflashed and must be the *stock* image**, not `built/vbmeta_noverity.img`. The device currently runs a vbmeta with `flags=3` (`HASHTREE_DISABLED|VERIFICATION_DISABLED`), set to allow our custom `vendor_dlkm`/`system_dlkm` ([03-flashing.md](03-flashing.md) §4). Flashing the stock `vbmeta.img` restores verity — and it must be flashed **together with** the stock `vendor_dlkm`/`system_dlkm` above, since verity will then be enforced against their hashes.

Order matters: flash `vbmeta` before rebooting into `fastbootd`, and do the logical partitions in the same session. A device left with stock verity but custom `vendor_dlkm` will not boot.

**What Tier 1 does *not* undo:** the Magisk module at `/data/adb/modules/dockerhost`, `/data/docker`, and `/data/ssh` all live in userdata and survive. They become inert once `init_boot` is stock (no Magisk, so no `service.sh`, no magic mount), but they still occupy space. Remove them by hand, or use Tier 3 which wipes userdata.

If this restores boot, you are done — SELinux returns to enforcing and the stock kernel is back.

### Tier 2 — Full factory flash, **keeping** user data

Use when Tier 1 doesn't boot, or when several partitions are in unknown states. Restores bootloader and radio as well, so it fixes more than Tier 1.

The shipped `flash-all.sh` ends with `fastboot -w update image-shiba-bp4a.260105.004.e1.zip` (confirmed by inspection). Removing `-w` preserves userdata. Write a copy rather than editing the original, so Tier 3 stays intact:

```bash
cd /Users/tomas/projects/pixel-server/restore
sed 's/ -w update / update /' flash-all.sh > flash-all-keepdata.sh
chmod +x flash-all-keepdata.sh
./flash-all-keepdata.sh
```

Do not interrupt this. It flashes `bootloader` and `radio` and reboots the bootloader between steps.

### Tier 3 — Full factory flash, wiping (nuclear, always works)

The definitive restore. Unlocking already wiped this device, so there is nothing further to lose.

```bash
cd /Users/tomas/projects/pixel-server/restore
./flash-all.sh            # unmodified; includes -w
```

### Tier 4 — OTA sideload via recovery

Use when fastboot flashing fails or errors persist but recovery still loads.

The OTA zip (2.8 GB) lives on the build host only — fetch it first if needed:

```bash
scp pixelbuild:'~/pixel8-restore/shiba-ota-bp4a.260105.004.e1-d9a1c2a5.zip' .
shasum -a 256 shiba-ota-bp4a.260105.004.e1-d9a1c2a5.zip   # d9a1c2a58f42…9df4

fastboot reboot recovery
# on device: Apply update from ADB
adb devices                       # should show 'sideload'
adb sideload shiba-ota-bp4a.260105.004.e1-d9a1c2a5.zip
```

The full OTA rewrites all OS partitions. It does **not** restore `bootloader`/`radio` — if those are suspect, use Tier 2/3.

### Tier 5 — Android Flash Tool (no local artifacts needed)

If the staged files are lost or corrupt: **https://flash.android.com** in Chrome/Edge (WebUSB). It downloads images itself and can force a specific build. Requires physical presence to authorize the USB device and confirm prompts. Good last resort with zero prerequisites beyond a browser and cable.

---

## 5. Hard-brick avoidance — non-negotiable rules

1. **NEVER run `fastboot flashing lock` while custom images are on the device.** This is the single most common way Pixels are permanently bricked: the locked bootloader refuses to boot unsigned images, and you cannot re-enable OEM unlocking because that requires a booted OS. If you ever want to relock, do a **complete Tier 3 stock restore first**, boot it, verify, and only then relock.
2. **Never `--set-active=a`.** Slot A is unbootable with no logical partitions (§1.1).
3. **Never flash `bootloader`, `radio`, `abl`, `bl1`, `bl2`, `bl31`, `pbl`, `gsa`, `tzsw`, `ldfw`, or `pvmfw` from a different build** than the OS being installed. Mismatched bootloader/TEE images are the genuine hard-brick risk. Our plan never touches these; only `flash-all.sh` does, and it uses the matched set.
4. **Battery above 50% before any flashing session.** Currently **27%** — charge first. Fastboot mode charges slowly; consider booting the OS to charge, or leave it on the cable.
5. **Do not interrupt** `flash-all.sh` or any bootloader/radio write. A cable yank mid-write to `abl` is the one action here that can truly kill the device.
6. **Verify SHA-256 before flashing** any zip. A truncated factory image flashed via `flash-all` is far worse than no restore attempt.
7. **Do not erase or flash** `persist`, `efs`, `mfg_data`, or `modem_userdata`. These hold per-unit calibration and IMEI data and are not in any factory image. Losing them permanently breaks Wi-Fi/Bluetooth/cellular. Nothing in our plan touches them; never add them to a command line.

---

## 6. Failure-mode → tier lookup

| Symptom | Action |
|---|---|
| Boots, but Wi-Fi/camera/modem broken after custom kernel | Vendor module ABI mismatch (§6.4 of main doc). Check `dmesg \| grep -i "disagrees about version"`. Tier 1. |
| Bootloops at Google logo | Bad kernel/dtbo. Power+VolDown → fastboot → Tier 1. |
| Boots to recovery only | Tier 4, or fastboot → Tier 2. |
| Black screen, but host sees `fastboot devices` | Tier 2, then Tier 3. |
| Black screen, host sees nothing at all | Try both USB ports/cables and a different host; hold Power 10–15 s then Power+VolDown. If fastboot never appears, `abl` is damaged — but nothing in our plan writes it, so suspect hardware. |
| Stuck in fastbootd | `fastboot reboot bootloader` to get back to the normal bootloader. |
| "No valid slot to boot" | `fastboot --set-active=b`, then Tier 2. |
| Everything works, want stock permanently | Tier 3, boot, verify, **then** optionally relock (§5.1). |

---

## 7. Verifying a successful restore

```bash
adb shell getprop ro.build.fingerprint
# expect: google/shiba/shiba:16/BP4A.260105.004.E1/14587043:user/release-keys
adb shell getenforce                  # expect: Enforcing
adb shell su -c id                    # expect: failure — no root
adb shell ls /proc/self/ns/           # expect: NO 'pid' entry = stock kernel back
adb shell uname -r                    # expect: 6.1.145-android14-11-gc1de4747ac59-ab14219743
```

The bootloader stays unlocked after any restore (that is intentional — it keeps every tier above available). The boot screen will still show the unlocked-bootloader warning.

---

## 8. Status of this plan

| Item | State |
|---|---|
| Bootloader unlocked | ✅ done by you |
| Exact factory image located + checksum known | ✅ |
| Factory zip downloaded + SHA-256 verified on build host | ✅ `SHA256 OK` |
| Full OTA downloaded + SHA-256 verified on build host | ✅ `SHA256 OK` |
| Factory image extracted; bootloader/radio confirmed to match device | ✅ |
| Stock partition images pre-extracted for Tier 1 | ✅ 7/7 |
| Restore set staged on the Mac (where the phone is attached) | ✅ Tiers 1–3 available locally |
| Tier 1 images verified byte-identical across both machines | ✅ 7/7 |
| Battery | ✅ was 90% at flash time; keep ≥50% for any future session |

**Recovery capability is in place and was never needed** — the custom kernel booted on the first attempt, so no tier has been exercised on this device.

### 8.1 What the device now differs from stock in

Anything restoring it to stock must account for all of these:

| Partition / location | Current state | Restored by |
|---|---|---|
| `boot` | custom kernel `6.1.124-android14-11` | Tier 1+ |
| `dtbo`, `vendor_kernel_boot` | our build | Tier 1+ |
| `vendor_dlkm`, `system_dlkm` | our modules | Tier 1+ (fastbootd) |
| `init_boot` | **Magisk 30.7 patched** | Tier 1+ |
| `vbmeta` | **verity + verification disabled** (`flags=3`) | Tier 1+ — must use the *stock* image |
| `/data/adb/modules/dockerhost` | Magisk module (Docker + SSH autostart) | **Tier 3 only** (or delete by hand) |
| `/data/docker`, `/data/ssh` | ~5 GB binaries, images, keys | **Tier 3 only** (or delete by hand) |
| SELinux | permissive at runtime | any reboot to stock |
| `ota_disable_automatic_update` | `1` | survives Tier 1/2; reset by hand |

Tiers 1 and 2 return the *system* to stock but leave userdata untouched. Only Tier 3 (`flash-all.sh` with `-w`) removes the on-device Docker and SSH installations.
