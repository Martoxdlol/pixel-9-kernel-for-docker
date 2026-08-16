# Native Docker on a Google Pixel 8

Running Docker **natively** on a Pixel 8 (`shiba`) — no VM, no AVF/Linux Terminal, no chroot, no proot. Real containers on the phone's own kernel.

This required compiling a custom GKI kernel, because Google's stock Pixel kernel ships with **PID namespaces compiled out**, which no amount of root can work around.

---

## Status: working ✅

```
$ adb shell docker run --rm --net=host alpine sh -c 'echo PID1=$(cat /proc/1/comm) kernel=$(uname -r)'
PID1=sh kernel=6.1.124-android14-11
```

| Milestone | State |
|---|---|
| Prove stock kernel cannot run Docker | ✅ [docs/01-kernel-analysis.md](docs/01-kernel-analysis.md) |
| Bootloader unlocked, recovery staged + checksum-verified | ✅ [docs/04-restore.md](docs/04-restore.md) |
| Custom kernel built, all 21 flags verified **in the built binary** | ✅ `6.1.124-android14-11` |
| Flashed, boots, 0 vendor-module ABI failures, 319 modules | ✅ slot `b` |
| `/proc/self/ns/pid` exists on the running device | ✅ |
| Root (Magisk 30.7, `init_boot` patched headlessly) | ✅ |
| **Docker 29.7.2 daemon running, real containers** | ✅ [docs/05-docker-userland.md](docs/05-docker-userland.md) |
| Survives reboot unattended | ✅ verified twice |
| `docker` usable as plain shell user | ✅ |
| **Remote access over SSH** (Dropbear, key-only, port 8022) | ✅ [docs/06-remote-ssh.md](docs/06-remote-ssh.md) |
| **Container bridge networking + internet** | ✅ needed Android policy-routing rules |
| **Docker Swarm** (overlay networks, services, **working VIPs**) | ✅ [docs/07-dokploy.md](docs/07-dokploy.md) §7 |
| **Dokploy PaaS** at `:3000` | ✅ [docs/07-dokploy.md](docs/07-dokploy.md) |
| **Desktop mode on an external monitor** (2560x1600, correct geometry) | ✅ [docs/08-desktop-display.md](docs/08-desktop-display.md) — output signal capped at 1080p by the link |
| **Linux desktop in Termux** (Plasma 6, virgl GPU bridge, hardware WebGL) | ✅ [docs/09-termux-desktop.md](docs/09-termux-desktop.md) |
| **Frigate reachable from the internet** (Cloudflare Tunnel, no port forwarding) | ✅ [docs/10-cloudflare-tunnel.md](docs/10-cloudflare-tunnel.md) — authenticated UI only, no inbound ports |

Real containerization, proven: container `PID 1 = sh` in `pid:[4026536998]` vs host `init` in `pid:[4026531836]`, both on the phone's own kernel.

Not working: container resource limits (`--memory`/`--cpus`) — Android keeps `cpu`/`cpuset`/`blkio` in cgroup v1, so the v2 root exposes only `pids`. Everything else, including bridge networking and Swarm VIPs, works.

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
  05-docker-userland.md    root, dockerd, and the 6 Android-specific fixes
  06-remote-ssh.md         Dropbear build + the authorized_keys path problem
  07-dokploy.md            Swarm on Android, policy routing, IPVS limits, Dokploy
  08-desktop-display.md    desktop mode on an external monitor; EDID, DSC, scaling
scripts/
  apply-docker-configs.sh  patch the GKI defconfig (idempotent, self-checking)
  build-pipeline.sh        gated build: config → verify → compile
  verify-build.sh          prove the BUILT kernel contains the flags
  flash-custom-kernel.sh   the flash sequence, in the safe order
  restore-tier1.sh         back to stock system partitions, keeps userdata
  patch-vbmeta-noverity.sh disable dm-verity by patching one AVB byte
  patch-run-paths.py       redirect hardcoded /run/* and /var/* in Docker binaries
  build-iptables-android.sh iptables with the ipvs match (Android's lacks it)
  diskguard.sh             abort a runaway sync before it fills the disk
  device/
    service.sh             Magisk late_start: SELinux, tmpfs dirs, dockerd + sshd
    docker                 /system/bin/docker wrapper (escalates, quotes args)
    dockerenv              env shim: socket + CA bundle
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

### Install Docker (after the kernel boots)

Full detail in [docs/05-docker-userland.md](docs/05-docker-userland.md). In outline:

```bash
# 1. root: patch init_boot (NOT boot) with Magisk, headlessly
#    then grant ADB root in the Magisk app (GUI, unavoidable) - §2.1

# 2. static aarch64 binaries, patched for Android's read-only /
curl -O https://download.docker.com/linux/static/stable/aarch64/docker-29.7.2.tgz
tar xzf docker-29.7.2.tgz
scripts/patch-run-paths.py docker/          # /run/* -> /tmp/*, same byte length
adb push docker/. /data/local/tmp/dockerbin/

# 3. install + persist via a Magisk module (DNS, CA bundle, autostart, wrapper)
#    see scripts/device/ and docs/05-docker-userland.md §7

# 4. prove it
adb shell docker run --rm --net=host hello-world
```

### Use it remotely

```bash
ssh pixelphone 'docker run --rm --net=host alpine uname -rm'
# 6.1.124-android14-11 aarch64
```

Dropbear on port 8022, key-only auth, autostarted by the same Magisk module.
Build and setup: [docs/06-remote-ssh.md](docs/06-remote-ssh.md).

### Dokploy (self-hosted PaaS)

Running at **http://192.168.68.67:3000**. It requires Docker Swarm, which needed
policy-routing rules, a `/var` patch and a writable `/etc/dokploy`.
Full write-up: [docs/07-dokploy.md](docs/07-dokploy.md).

### Restore to stock

```bash
scripts/restore-tier1.sh            # keeps data; see docs/04-restore.md for tiers 2-5
```

Tier 1 must reflash the **stock `vbmeta`** (the device runs one with verity disabled) *together with* the stock `vendor_dlkm`/`system_dlkm` — stock verity against custom modules will not boot. It does **not** remove `/data/docker`, `/data/ssh` or the Magisk module; those need Tier 3 or manual deletion.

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

- **Kernel patchlevel downgrade**, 6.1.145 → 6.1.124. Google builds shipping GKI separately and injects it as a prebuilt; the in-manifest source lags ~21 stable releases. Same `android14` KMI, all vendor modules rebuilt against it, so it is internally consistent (0 ABI failures measured). No newer shiba GKI source exists.
- **dm-verity and AVB verification disabled**, required because our `vendor_dlkm`/`system_dlkm` hashes cannot match the stock `vbmeta` descriptors.
- **SELinux permissive**, re-applied every boot by the Magisk module.
- **`vfs` storage driver, not `overlay2`** — overlayfs refuses FBE-encrypted `/data`. Every image layer is a full copy.
- **No container resource limits.** Android keeps `cpu`/`cpuset`/`blkio` in cgroup v1, so the v2 root exposes only `pids`. `--memory`/`--cpus` silently do nothing.
- **A custom `iptables` is required** for Swarm: Android's has no `libxt_ipvs`, without which the Swarm load balancer cannot be programmed.
- **`--net=host` only.** Bridge networking needs hand-written iptables rules.
- **Docker binaries are byte-patched** (`/run/*` → `/tmp/*`) and must be re-patched on upgrade. Stock copies kept as `/data/docker/bin/*.stock`.
- **Magisk default response set to Grant**, which auto-approves any root request. Consider reverting to *Ask* now that setup is done.
- **Play Integrity fails permanently** — banking apps, Wallet.
- **Every OTA breaks this** and requires a rebuild + reflash. Auto-update is disabled.

---

## Credits and sources

Built against Google's published kernel sources and Docker's own `contrib/check-config.sh`. Prior art for native Docker on Android (older, non-GKI kernels): [FreddieOliveira's gist](https://gist.github.com/FreddieOliveira/efe850df7ff3951cb62d74bd770dce27).
