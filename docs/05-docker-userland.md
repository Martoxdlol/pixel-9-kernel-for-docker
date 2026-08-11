# Docker userland setup

**Status: not yet done.** The kernel prerequisite is complete and verified ([01-kernel-analysis.md](01-kernel-analysis.md) §3); this is the remaining work.

Everything below is grounded in measurements from the device, but unlike the rest of this repo it has **not** been executed end-to-end yet. Treat it as a plan, not a record.

---

## 1. Root (Magisk)

Needed because `dockerd` requires real root, which Android does not otherwise provide.

`Magisk-v30.7.apk` is staged in `restore/` (sha256 `e0d32d21…9ebd5`).

Pixel 8 is a GKI device, so the ramdisk lives in **`init_boot`**, not `boot`:

```bash
adb install restore/Magisk-v30.7.apk
adb push <stock or built init_boot.img> /sdcard/Download/
# Magisk app -> Install -> Select and Patch a File -> init_boot.img
adb pull /sdcard/Download/magisk_patched-*.img
adb reboot bootloader
fastboot flash init_boot magisk_patched.img
fastboot reboot
adb shell su -c id        # expect uid=0(root)
```

A headless route exists (`magiskboot` from the APK's `lib/arm64-v8a/`) if GUI taps are unavailable, but the three taps are faster.

Since a custom kernel is being built anyway, **KernelSU** is arguably the more natural fit — it compiles into the kernel instead of patching a partition. Magisk was chosen here only because the kernel was already built and flashed.

Accepted cost: Play Integrity `DEVICE`/`STRONG` fail permanently (banking, Wallet).

---

## 2. SELinux

```bash
su -c 'setenforce 0'
```

Workable because `SECURITY_SELINUX_DEVELOP=y` (measured). `SECURITY_SELINUX_BOOTPARAM` is off, so this cannot be set from the kernel cmdline — it is runtime-only and **must be re-applied every boot**.

This is a real, permanent security downgrade. Docker's labeling expectations do not map onto Android's policy.

---

## 3. cgroups — mount a separate v2 hierarchy

The measured layout is hybrid and non-standard:

| Path | Type | Controllers |
|---|---|---|
| `/sys/fs/cgroup` | cgroup2 | **`cgroup.controllers` is empty** |
| `/dev/cpuctl` | cgroup v1 | `cpu` |
| `/dev/cpuset` | cgroup v1 | `cpuset` |
| `/dev/blkio` | cgroup v1 | `blkio` |

So Docker's v2 driver finds nothing to use.

**Do not remount Android's existing v1 controllers.** On modern kernels that crashes `system_server` and hard-reboots the phone. Mount a *separate* v2 hierarchy at a fresh mountpoint for `dockerd` and enable controllers in its `cgroup.subtree_control`, leaving Android's untouched.

The kernel now provides `CONFIG_CGROUP_PIDS=y`, `CGROUP_DEVICE=y`, `CFS_BANDWIDTH=y`, `MEMCG=y`, `CPUSETS=y`, so the controllers Docker wants are available once a hierarchy exposes them.

---

## 4. Binaries

Static aarch64 builds from `download.docker.com/linux/static/stable/aarch64/`: `dockerd`, `docker`, `containerd`, `containerd-shim-runc-v2`, `runc`.

These run **natively** — no chroot, no proot. proot cannot host Docker at all: it has no namespace privileges.

### ⚠️ Launch `dockerd` outside the app sandbox

Enabling `SYSVIPC` added the SysV IPC syscalls to the kernel, but Android's bionic **seccomp filter blocks them for app-sandboxed processes**. Termux is an app.

Start `dockerd` from a root shell spawned by the Magisk/su daemon (init context), **not** as a child of the Termux app process. Verify with a container that touches SysV IPC or `/dev/mqueue`. *(Unverified — this is the most likely surprise in this section.)*

---

## 5. Daemon and containers

```bash
dockerd --iptables=false --data-root /data/docker --storage-driver overlay2
docker run -ti --net=host --dns=8.8.8.8 alpine sh
```

- **`--data-root /data/docker`** — not under `/data/data`, whose mount options break overlayfs. Everything there is destroyed by a factory reset.
- **`--iptables=false` first.** Android's chain policy differs from a normal distro's; get `--net=host` working before attempting bridge networking, which needs hand-written rules.
- **iptables-legacy.** `NF_TABLES` is off in this kernel and `/system/bin/iptables` is already the legacy binary, so they match. (Enable `CONFIG_NF_TABLES` in a future build if nft is wanted.)
- **`overlay2`** should work (`OVERLAY_FS=y`, 189 GB free). On `invalid cross-device link`, fall back to `vfs` — reliable but slow.

---

## 6. Verification

```bash
# on-device, as root
wget https://raw.githubusercontent.com/moby/moby/master/contrib/check-config.sh
chmod +x check-config.sh
sed -i '1s_.*_#!/system/bin/sh_' check-config.sh
./check-config.sh          # every "Generally Necessary" entry should be green
docker run --rm hello-world
```

---

## 7. Expected limitations

- **Bind-mounted volumes show garbled filenames inside containers.** The device uses FBE (`ro.crypto.type=file`) and Android's file-name encryption is not transparent to container processes. Workaround: `cat` files from the host side.
- **Bridge networking needs manual iptables rules**; `--net=host` works out of the box.
- **SELinux permissive** and the cgroup hierarchy must be re-established **every boot**. Write a Magisk `service.d` script or a boot hook.
- **Resource limits need per-controller verification.** The hybrid v1/v2 layout means `--cpus` and `--memory` should be tested rather than assumed.
- **Every OTA breaks this** — it replaces `boot`, `init_boot`, `vendor_dlkm`, `system_dlkm`. Auto-updates were disabled (`ota_disable_automatic_update=1`); see [00-lessons.md](00-lessons.md) D7 on why the Android 17 OTA is specifically dangerous here.
