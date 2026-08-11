# Docker userland setup

**Status: DONE and verified.** Docker 29.7.2 runs natively on the Pixel 8, survives reboots, and is usable as plain `docker` from a normal shell.

This is a record of what actually worked, including six problems that had to be solved after the kernel was in place. The kernel work is [02-kernel-build.md](02-kernel-build.md); this document assumes a booted custom kernel with `PID_NS`.

---

## 1. Final result

```
$ adb shell docker version --format "server={{.Server.Version}} client={{.Client.Version}}"
server=29.7.2 client=29.7.2

$ adb shell docker run --rm --net=host alpine sh -c 'echo PID1=$(cat /proc/1/comm) kernel=$(uname -r)'
PID1=sh kernel=6.1.124-android14-11
```

Real containerization, proven:

| | Host | Container |
|---|---|---|
| PID namespace | `pid:[4026531836]` | `pid:[4026536998]` |
| PID 1 | `init` | `sh` |
| Kernel | `6.1.124-android14-11` | same — it *is* the phone's kernel |

`docker info` reports: Server 29.7.2, storage driver `vfs`, cgroup driver `cgroupfs`, **cgroup version 2**, runtimes `runc io.containerd.runc.v2`, 9 CPUs, 7.395 GiB, kernel `6.1.124-android14-11`, arch `aarch64`.

---

## 2. Root (Magisk) — done

Pixel 8 is a GKI device, so the ramdisk lives in **`init_boot`**, not `boot`. Patched **headlessly**, no GUI taps: the Magisk APK contains everything `boot_patch.sh` needs.

```bash
adb install Magisk-v30.7.apk
unzip -o Magisk-v30.7.apk -d apk
mkdir stage
cp apk/lib/arm64-v8a/libmagiskboot.so   stage/magiskboot
cp apk/lib/arm64-v8a/libmagiskinit.so   stage/magiskinit
cp apk/lib/arm64-v8a/libmagisk.so       stage/magisk
cp apk/lib/arm64-v8a/libinit-ld.so      stage/init-ld
cp apk/lib/arm64-v8a/libmagiskpolicy.so stage/magiskpolicy
cp apk/lib/arm64-v8a/libbusybox.so      stage/busybox
cp apk/assets/{boot_patch.sh,util_functions.sh,stub.apk} stage/
cp restore/stock/init_boot.img stage/

adb push stage/. /data/local/tmp/magisk/
adb shell 'cd /data/local/tmp/magisk && chmod 755 magisk* init-ld busybox && \
  KEEPVERITY=true KEEPFORCEENCRYPT=true PATCHVBMETAFLAG=false RECOVERYMODE=false \
  sh boot_patch.sh init_boot.img'
adb pull /data/local/tmp/magisk/new-boot.img
adb reboot bootloader
fastboot flash init_boot new-boot.img
fastboot reboot
```

`KEEPVERITY=true` because verity was already disabled at the vbmeta level ([03-flashing.md](03-flashing.md) §4) — letting Magisk also strip fstab flags would be redundant.

Patch `init_boot`, **not** `boot`. `boot` holds our custom kernel; overwriting it would undo the kernel work.

### 2.1 The root request kept being rejected

`su` lives at **`/debug_ramdisk/su`** and is not on `PATH`. Even by full path it failed:

```
W Magisk: su: request rejected (2000)      # uid 2000 = shell
```

Two settings and one stale policy had to be fixed, all in the Magisk app (**GUI, unavoidable**):

1. **Settings → Acceso de superusuario** → *Apps and ADB* (was already correct).
2. **Settings → Respuesta predeterminada** → **Conceder** (Grant). It was *Preguntar* with a **10-second** request timeout, so unanswered prompts timed out and denied — matching the log timing exactly.
3. **Superusuario tab → `[SharedUID] Shell` (`com.android.shell`) → toggle ON.** The timeouts had recorded a *persistent deny policy* for uid 2000 that overrode the new default.

Then:

```
$ adb shell /debug_ramdisk/su -c id
uid=0(root) gid=0(root) groups=0(root) context=u:r:magisk:s0
```

⚠️ *Respuesta predeterminada = Conceder* auto-grants root to any requester without asking. It is what makes unattended automation possible, but it is a genuine security loosening — consider setting it back to *Preguntar* now that setup is complete.

---

## 3. SELinux

```bash
setenforce 0
```

Works because `SECURITY_SELINUX_DEVELOP=y`. `SECURITY_SELINUX_BOOTPARAM` is off, so it cannot be set from the kernel cmdline — it is runtime-only and **must be re-applied every boot** (handled by the boot script, §7).

---

## 4. Binaries

Static aarch64 bundle: `docker-29.7.2.tgz` from `download.docker.com/linux/static/stable/aarch64/` — contains `dockerd`, `docker`, `containerd`, `containerd-shim-runc-v2`, `ctr`, `runc`, `docker-init`, `docker-proxy`.

Installed to `/data/docker/bin/`. All run natively:

```
Docker version 29.7.2   runc 1.4.3   containerd v2.3.3
```

No chroot, no proot, no VM.

---

## 5. ⚠️ The six problems, and their fixes

### 5.1 `/run` does not exist and cannot be created

```
failed to start daemon: couldn't create plugin manager:
  failed to mkdir /run/docker/plugins: mkdir /run: read-only file system
```

Android's `/` is `/dev/block/dm-0 ext4 ro` — `remount,rw` fails at the device-mapper level, so `/run` can never be created. Docker exposes **no flag** for the plugin directory, and `--exec-root` does not cover it. The paths are hardcoded in the binaries.

**Fix — byte-patch the binaries.** `/tmp` *is* a writable tmpfs on Android, and every replacement is the same byte length, so the strings can be patched in place with no relocation:

| Literal | Replacement | Bytes |
|---|---|---|
| `/run/docker` | `/tmp/docker` | 11 |
| `/run/containerd` | `/tmp/containerd` | 15 |
| `/run/runc` | `/tmp/runc` | 9 |

Occurrences found: `dockerd` 10, `containerd` 3, `containerd-shim-runc-v2` 2, `runc` 2, `docker` 2. File sizes unchanged; `--version` still works. Use [`scripts/patch-run-paths.py`](../scripts/patch-run-paths.py), which asserts the size is unchanged before writing.

`containerd-shim-runc-v2` must be patched too — it fails *later*, at container creation:

```
failed to start shim: create new shim socket:
  mkdir failed for /run/containerd/s/<hash>: mkdir /run: read-only file system
```

### 5.2 overlayfs does not work on `/data`

```
level=error msg="failed to mount overlay: invalid argument" storage-driver=overlay2
failed to start daemon: error initializing graphdriver: driver not supported: overlay2
```

`CONFIG_OVERLAY_FS=y` and `overlay` is in `/proc/filesystems`, but the mount is refused — `/data` uses **FBE (file-based encryption)**, and overlayfs rejects an encrypted directory as `upperdir`.

**Fix: `--storage-driver vfs`.** Reliable, but every layer is a full copy, so images use more space and pulls are slower. With 223 GB free that is an acceptable trade. `fuse-overlayfs` would be the faster alternative if it were built for Android.

### 5.3 No DNS

```
Get "https://registry-1.docker.io/v2/": dial tcp: lookup registry-1.docker.io
  on [::1]:53: read: connection refused
```

Android has **no `/etc/resolv.conf`** (`/etc` is a symlink to the read-only `/system/etc`), so Go's resolver fell back to localhost. `--dns` only affects *containers*, not the daemon's own pulls.

**Fix: a Magisk module.** Magic mount can add new files to `/system`, which is the correct Android mechanism and survives reboots:

```
/data/adb/modules/dockerhost/system/etc/resolv.conf
    nameserver 8.8.8.8
    nameserver 1.1.1.1
    options timeout:2 attempts:2
```

### 5.4 TLS: unknown certificate authority

```
tls: failed to verify certificate: x509: certificate signed by unknown authority
```

Android keeps CA certs as 143 hash-named files in `/system/etc/security/cacerts/`; Go's TLS stack does not read that layout.

**Fix: build a single PEM bundle and point Go at it.** Android's files are PEM followed by human-readable text, which Go's PEM scanner ignores, so plain concatenation works:

```bash
cat /system/etc/security/cacerts/* > /data/docker/ca-certificates.crt   # 143 certs, ~747 KB
export SSL_CERT_FILE=/data/docker/ca-certificates.crt
export SSL_CERT_DIR=/system/etc/security/cacerts
```

### 5.5 The API socket is root-only

`/data/docker/docker.sock` is `srw-rw---- root root`, and Android has no `docker` group (`could not change group /data/docker/docker.sock to docker: group docker not found`). A plain shell gets `permission denied`.

**Fix: a `docker` wrapper on `PATH` that escalates.** Installed to `/system/bin/docker` via the same Magisk module. It keeps the socket root-only rather than loosening it to 0666.

**MagiskSU parses leading options itself**, so `su 0 docker ps --format '{{.Names}}'` fails with `su: unrecognized option '--format'`. The wrapper therefore shell-quotes every argument and passes one string to `su -c`:

```sh
cmd=/data/docker/bin/dockerenv
for a in "$@"; do
  esc=$(printf '%s' "$a" | sed "s/'/'\\\\''/g")
  cmd="$cmd '$esc'"
done
exec /debug_ramdisk/su -c "$cmd"
```

### 5.6 No cgroup resource controllers

`docker info` warns:

```
WARNING: No memory limit support        WARNING: No cpu shares support
WARNING: No swap limit support          WARNING: No cpuset support
WARNING: No cpu cfs quota/period support WARNING: No io.weight / io.max support
```

Android keeps `cpu`, `cpuset` and `blkio` in **cgroup v1** hierarchies (`/dev/cpuctl`, `/dev/cpuset`, `/dev/blkio`), so the cgroup **v2** root at `/sys/fs/cgroup` exposes only `pids`:

```
$ cat /sys/fs/cgroup/cgroup.controllers
pids
```

Containers run fine; **resource limits (`--memory`, `--cpus`) do not apply.** `CONFIG_CGROUP_PIDS=y` from our kernel is why `pids` appears at all — on the stock kernel this file was empty.

Fixing this properly means moving Android's controllers to v2, which would fight `system_server`. Not attempted: crashing the phone to gain `--memory` is a bad trade. Do **not** remount Android's v1 controllers.

---

## 6. Daemon invocation

```bash
dockerd \
  --data-root /data/docker/data \
  --exec-root /data/docker/run \
  --host unix:///data/docker/docker.sock \
  --pidfile /data/docker/docker.pid \
  --iptables=false --ip6tables=false \
  --bridge=none \
  --storage-driver vfs
```

- `--data-root /data/docker/data` — never under `/data/data`, whose mount options break graphdrivers. Wiped by a factory reset.
- `--iptables=false --bridge=none` — Android's chain policy differs from a distro's. Use `--net=host` for now; bridge networking needs hand-written rules.
- iptables is `v1.8.11 (legacy)`, which matches `NF_TABLES=off` in the kernel — no nft/legacy mismatch.

---

## 7. Persistence — verified across two reboots

A single Magisk module handles everything:

```
/data/adb/modules/dockerhost/
├── module.prop
├── auto_mount
├── service.sh                  # late_start: setenforce 0, tmpfs dirs, start dockerd
├── system/etc/resolv.conf      # §5.3 DNS
└── system/bin/docker           # §5.5 wrapper, lands on PATH
```

Sources: [`scripts/device/service.sh`](../scripts/device/service.sh), [`scripts/device/docker`](../scripts/device/docker), [`scripts/device/dockerenv`](../scripts/device/dockerenv).

`service.sh` must recreate `/tmp/docker`, `/tmp/containerd` and `/tmp/runc` on every boot — `/tmp` is a tmpfs and is cleared each time. It also re-applies `setenforce 0` and exports `SSL_CERT_FILE`.

Verified after reboot with nothing run by hand: `/etc/resolv.conf` present, `dockerd` running, SELinux permissive, images (`alpine`, `hello-world`) intact, and `docker run` working as the shell user.

⚠️ `service.sh` waits for `sys.boot_completed`. An early draft used `[ \"$(getprop sys.boot_completed)\" = 1 ]` with literal backslash-quotes — syntactically valid, so `sh -n` passed, but it compares `"1"` against `1` and loops forever. Write such scripts locally and `adb push` them instead of nesting heredocs inside `su -c`.

---

## 8. Remaining limitations

- **No resource limits** — §5.6.
- **`vfs` storage driver** — correct but space-hungry and slow; every layer is a full copy.
- **`--net=host` only.** Bridge networking needs manual iptables rules. `VXLAN`, `MACVLAN`, `IPVLAN` and `BRIDGE_NETFILTER` are compiled in, so it is achievable.
- **SELinux permissive**, permanently.
- **Bind-mounted volumes will show garbled filenames** — FBE file-name encryption is not transparent to container processes. *(Not yet tested.)*
- **Play Integrity fails** — banking apps, Wallet.
- **Every OTA breaks this.** Auto-update is disabled (`ota_disable_automatic_update=1`); the Android 17 OTA is specifically unrecoverable ([00-lessons.md](00-lessons.md) D7).
- **Patched binaries are not upgradable in place.** A new Docker release must be re-patched with `scripts/patch-run-paths.py`. Stock copies are kept as `/data/docker/bin/*.stock`.
