# Current status

**Last updated:** 2026-08-11, after the custom kernel booted and was verified on the device.

---

## Done ✅

| Milestone | Evidence |
|---|---|
| Proved stock kernel cannot run Docker | `# CONFIG_PID_NS is not set`; `/proc/self/ns/` had no `pid`/`ipc`/`user` |
| Bootloader unlocked | `fastboot getvar unlocked` → `yes` |
| Recovery staged + verified | factory + OTA `SHA256 OK`; 7/7 Tier 1 images byte-identical across machines |
| Kernel source synced | `android-gs-shusky-6.1-android16`, 82/82 projects |
| Configs applied | 21 flags; canonical defconfig in `reference/gki_defconfig.docker.canonical` |
| Kernel built | `6.1.124-android14-11`, compile time ~5 min |
| Built artifact verified pre-flash | `extract-ikconfig(Image)` → 11/11 flags; `boot.img[4096:]` byte-identical to `Image.lz4` |
| Flashed | slot `b`: `vbmeta` (verity off), `boot`, `dtbo`, `vendor_kernel_boot`, `vendor_dlkm`, `system_dlkm` |
| **Device boots on the custom kernel** | first attempt, no rollback needed |
| **Docker prerequisites verified on the live device** | see below |
| Automatic OTA disabled | `settings get global ota_disable_automatic_update` → `1` |

### The decisive before/after

```
stock 6.1.145   /proc/self/ns/ = cgroup mnt net time time_for_children uts
custom 6.1.124  /proc/self/ns/ = cgroup ipc mnt net pid pid_for_children
                                 time time_for_children user uts
```

All 11 Docker-required flags `=y` in the running kernel. **0** vendor-module ABI failures in `dmesg`. **319** modules loaded. `sys.boot_completed = 1`.

---

## Remaining ⏳

1. **Root** — Magisk v30.7 staged in `restore/`; patch `init_boot`. [docs/05-docker-userland.md](docs/05-docker-userland.md) §1
2. **SELinux permissive** + a **separate cgroup v2 hierarchy** (Android's v2 root exposes no controllers). §2–3
3. **`dockerd`** static aarch64 binaries, `--data-root /data/docker`, `--iptables=false`, `--net=host`. §4–5
4. **Prove it** — `docker run hello-world` + Docker's `check-config.sh`. §6

---

## Worth confirming by hand

**Wi-Fi, Bluetooth, camera, cellular.** These are what a vendor-module mismatch would break. `dmesg` shows zero ABI errors and 319 modules loaded, so they are expected to work — but the kernel patchlevel did move 6.1.145 → 6.1.124, so it deserves a real check rather than an inference.

---

## Standing hazards

1. **Never `fastboot flashing lock`** with custom images installed — permanent brick.
2. **Never take the Android 17 OTA.** No `shusky` kernel source exists for it (Android 17 GKI is 6.18). Auto-update is disabled; do not override manually.
3. **No A/B rollback.** `slot-unbootable:a = yes`, no `_a` logical partitions. The staged factory image is the only recovery. Never `--set-active=a`.
4. **SELinux + cgroups reset on every boot** once Docker is set up — needs a boot hook.

---

## Environment

| | |
|---|---|
| Device | Pixel 8 `shiba`, serial `44011FDJH003UF`, slot `b` |
| Build host | `tomas@192.168.68.54` (`tomas-z`), key `~/.ssh/id_ed25519_pixelbuild`, alias `pixelbuild` |
| Kernel tree | `~/shusky-kernel` on the build host |
| Restore images | `~/pixel8-restore/` on the build host; `restore/` locally (gitignored) |
| Built images | `built/` locally (gitignored) |

**Delete the plaintext SSH password file** at the repo root if it still exists — key auth replaced it and `.gitignore` excludes it, but it should not persist on disk.
