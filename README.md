# Native Docker on a Google Pixel 8

Running Docker **natively** on a Pixel 8 (`shiba`) — no VM, no AVF/Linux Terminal, no chroot, no proot. Real containers on the phone's own kernel.

This required compiling a custom GKI kernel, because Google's stock Pixel kernel ships with **PID namespaces compiled out**, which no amount of root can work around.

---

## Status

| Milestone | State |
|---|---|
| Prove stock kernel cannot run Docker | ✅ evidence in [docs/01-kernel-analysis.md](docs/01-kernel-analysis.md) |
| Bootloader unlocked | ✅ |
| Recovery images staged + checksum-verified | ✅ [docs/04-restore.md](docs/04-restore.md) |
| Custom kernel built with all Docker prerequisites | ✅ `6.1.124-android14-11`, all 21 flags verified in the built binary |
| Flashed to device | ✅ slot `b` |
| **Device boots on the custom kernel** | ✅ |
| Verify `/proc/self/ns/pid` on the running device | ⏳ blocked on re-enabling USB debugging (unlock wiped `/data`) |
| Root (Magisk) | ⏳ |
| Docker daemon running | ⏳ [docs/05-docker-userland.md](docs/05-docker-userland.md) |

Live detail: [STATUS.md](STATUS.md)

---

## The one-paragraph version

Docker needs PID namespaces. Google's GKI `arm64` defconfig contains the line `# CONFIG_PID_NS is not set`, and the running device confirms it — `/proc/self/ns/` has no `pid` entry. PID namespaces are compiled-in-or-nothing: no module, no sysctl, no root trick reaches them. So the only path is building a replacement kernel. Encouragingly, almost everything else Docker needs (`VETH`, `BRIDGE`, `OVERLAY_FS`, NAT, masquerade, conntrack, `SECCOMP`, `MEMCG`, `CPUSETS`) is *already* enabled, because Android needs it for tethering. The gap is small in count — `PID_NS`, `SYSVIPC`/`IPC_NS`, `POSIX_MQUEUE`, `CGROUP_DEVICE` and four netfilter matches — it's just that `PID_NS` happens to be the one requiring a compiler.

---

## Device and toolchain facts

| | |
|---|---|
| Device | Pixel 8, codename **`shiba`** (Pixel 8 Pro is `husky`) |
| Kernel tree | **`shusky`** — one shared tree for shiba + husky. Not a device name. |
| SoC platform | `zuma` (Tensor G3) |
| Stock build | `BP4A.260105.004.E1`, Android 16, kernel `6.1.145-android14-11` |
| Built kernel | `6.1.124-android14-11` (source lags shipped — see [lessons](docs/00-lessons.md)) |
| Kernel manifest | `android-gs-shusky-6.1-android16` |
| Build host | Linux x86_64, ~150 GB free, 16+ threads. **Cannot build on macOS.** |

---

## Repo layout

```
README.md                  you are here
STATUS.md                  current state of the live device
docs/
  00-lessons.md            ← the most valuable file. Every trap, with evidence.
  01-kernel-analysis.md    why the stock kernel cannot run Docker (measured)
  02-kernel-build.md       how to build a Docker-capable kernel, and the 6 traps
  03-flashing.md           the exact flash sequence performed, incl. dm-verity
  04-restore.md            restore-to-stock plan, 5 tiers
  05-docker-userland.md    remaining work: cgroups, SELinux, dockerd
scripts/
  apply-docker-configs.sh  patch the GKI defconfig (idempotent, self-checking)
  build-pipeline.sh        gated build: config → verify → compile
  verify-build.sh          prove the BUILT kernel contains the flags
  flash-custom-kernel.sh   the flash sequence, in the safe order
  patch-vbmeta-noverity.sh disable dm-verity by patching one AVB byte
  diskguard.sh             abort a runaway sync before it fills the disk
reference/
  device-stock-6.1.145.config      config pulled from the device, pre-change
  built-kernel-6.1.124.config      config extracted from our built kernel
  gki_defconfig.stock              upstream GKI defconfig
  gki_defconfig.docker.canonical   ours, savedefconfig-canonical (use this)
  savedefconfig-canonicalization.patch
```

`restore/` (~10 GB factory + OTA images) and `built/` (~120 MB kernel images) are **gitignored**. Regenerate with `scripts/build-pipeline.sh`, or re-download per [docs/04-restore.md](docs/04-restore.md).

---

## Quickstart

### Rebuild the kernel

```bash
mkdir shusky-kernel && cd shusky-kernel
repo init -u https://android.googlesource.com/kernel/manifest \
          -b android-gs-shusky-6.1-android16
repo sync --no-clone-bundle -c --no-tags -j8      # --no-clone-bundle is NOT optional

cp /path/to/reference/gki_defconfig.docker.canonical \
   aosp/arch/arm64/configs/gki_defconfig

tools/bazel run --config=stamp --config=shusky \
  --config=use_source_tree_aosp \
  --config=no_download_gki_fips140 \
  //private/devices/google/shusky:zuma_shusky_dist
```

Three of those details are load-bearing and none are in AOSP's documentation. See [docs/02-kernel-build.md](docs/02-kernel-build.md).

### Flash

```bash
scripts/flash-custom-kernel.sh /path/to/out/shusky/dist
```

### Restore to stock

```bash
# Tier 1, fastest, keeps data — see docs/04-restore.md for tiers 2-5
cd restore/stock && fastboot --set-active=b
fastboot flash boot boot.img && fastboot flash dtbo dtbo.img
fastboot flash vendor_kernel_boot vendor_kernel_boot.img
fastboot flash init_boot init_boot.img
fastboot reboot fastboot
fastboot flash vendor_dlkm vendor_dlkm.img
fastboot flash system_dlkm system_dlkm.img
fastboot reboot
```

---

## Read this before touching the device

1. **Never run `fastboot flashing lock`** while custom images are installed. The locked bootloader refuses unsigned images and OEM unlocking cannot be re-enabled without a booted OS. This is the classic permanent brick.
2. **Do not take the Android 17 OTA.** Google has published **no** `shusky` kernel source for Android 17 (its GKI is 6.18) — verify before ever updating:
   ```bash
   curl -s "https://android.googlesource.com/kernel/devices/google/shusky/+refs?format=TEXT" | grep -i android17
   ```
3. **This device has no A/B rollback.** `slot-unbootable:a = yes` and `super` holds no `_a` logical partitions. A downloaded factory image is the only recovery. Never `--set-active=a`.
4. **Never flash or erase** `persist`, `efs`, `mfg_data`, `modem_userdata`. They hold per-unit calibration and IMEI and are in no factory image.
5. **Bootloader unlock wipes `/data`**, which turns USB debugging off. Expect to re-enable it after any unlock or full restore.

---

## Accepted trade-offs

- **Kernel patchlevel downgrade**, 6.1.145 → 6.1.124. Google builds shipping GKI separately and injects it as a prebuilt; the in-manifest source lags ~21 stable releases. Same `android14` KMI, all vendor modules rebuilt against it, so it is internally consistent. No newer shiba GKI source exists.
- **dm-verity and AVB verification disabled**, required because our `vendor_dlkm`/`system_dlkm` hashes cannot match the stock `vbmeta` descriptors.
- **SELinux must be permissive** for Docker, re-applied every boot.
- **Play Integrity fails permanently** — banking apps, Wallet.
- **Every OTA breaks this** and requires a rebuild + reflash.

---

## Credits and sources

Built against Google's published kernel sources and Docker's own `contrib/check-config.sh`. Prior art for native Docker on Android (older, non-GKI kernels): [FreddieOliveira's gist](https://gist.github.com/FreddieOliveira/efe850df7ff3951cb62d74bd770dce27).
