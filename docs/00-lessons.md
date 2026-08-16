# Lessons learned

Everything here was learned the hard way, by reading the actual tree or the actual device rather than documentation. Each entry states the trap, the evidence, and the fix.

The recurring meta-lesson, stated once: **AOSP's public documentation and reasonable inference were both wrong repeatedly. Only the synced tree and the live device were reliable.** Three separate confident conclusions in this project turned out to be wrong, and each was caught only by going back to the source.

---

## A. Traps that silently produce a wrong result

These are the dangerous ones. They don't error — they succeed and give you something useless.

### A1. `--use_prebuilt_gki=true` is the default: your kernel config is silently discarded ⚠️ worst trap

`private/devices/google/common/device.bazelrc` line 14 applies to **every** build:

```
build --action_env=KLEAF_DOWNLOAD_BUILD_NUMBER_MAP="gki_prebuilts=13202960,…"
build --use_prebuilt_gki=true
build --use_signed_prebuilts=true
```

Run `./build_shusky.sh` as AOSP documents and the GKI kernel is **downloaded as a prebuilt binary from build 13202960**. Every defconfig change is ignored. The build succeeds. You flash a stock kernel and nothing in the log tells you. This is why the GKI targets are named `kernel_aarch64_download_or_build`.

**Fix** — `device.bazelrc` already defines the override (lines 48–50):

```
--config=use_source_tree_aosp   # = --kernel_package=@//aosp
                                #   --use_prebuilt_gki=false
                                #   --use_signed_prebuilts=false
```

**Detection**: never trust the defconfig. Extract the config from the built kernel binary (§C1).

### A2. `build_shusky.sh` silently ignores any flag you pass it

```bash
exec tools/bazel run --config=stamp --config=shusky TARGET "$@"
```

`"$@"` lands **after** the target, where bazel treats it as an argument to the run target, not a build flag. `./build_shusky.sh --config=no_download_gki_fips140` is accepted and does nothing.

**Fix**: invoke `tools/bazel` directly with all flags **before** the target.

### A3. `repo sync -c --no-tags` is overridden by the clone-bundle bootstrap

`repo` bootstraps large projects from a `clone.bundle`, which contains **all branches and all tags** regardless of `-c --no-tags`. Observed fetch:

```
git fetch --quiet .../clone.bundle +refs/heads/*:refs/remotes/aosp/* +refs/tags/*:refs/tags/*
```

For `platform/prebuilts/clang/host/linux-x86` that bundle was **64 GB**, unpacking toward another 64 GB — **128 GB peak** for one prebuilt repo. It consumed 180 GB of disk and would have failed anyway.

**Fix**: `repo sync --no-clone-bundle -c --no-tags`. The single-branch fetch was ~16–20 GB instead of 128 GB. Note `repo sync` has **no `--depth`** flag (only `repo init` does).

**Also**: run a disk guard during any large sync — see `scripts/diskguard.sh`. On a personal machine, filling the root filesystem is a worse outcome than a failed build.

### A4. `//common` is an alias package, not a kernel tree

`private/devices/google/shusky/BUILD.bazel` declares `base_kernel = "//common:kernel_aarch64"`, which strongly implies a `common/` source tree. There is a top-level `common/` directory. **It contains three symlinks and no source:**

```
common/BUILD.bazel            -> ../private/devices/google/common/kleaf/common.BUILD.bazel
common/build.config.constants -> ../aosp/build.config.constants
common/modules.bzl            -> ../aosp/modules.bzl
```

`repo list` shows exactly one kernel project: `aosp : kernel/common`. And `common/BUILD.bazel` says so itself:

> *"Defines kernel targets which are aliases of real kernel targets from the kernel package selected by `--kernel_package=<package>`."*

```python
_KERNEL_PACKAGES = ["@//aosp", "@//aosp-staging"]
string_flag(name = "kernel_package", build_setting_default = "@//aosp")
```

**The GKI source is `aosp/`.** Edit `aosp/arch/arm64/configs/gki_defconfig`.

I concluded the opposite mid-project and documented it confidently. The tell that should have caught it sooner: `du -sh common` returned **4.0K**.

### A5. AOSP's documented build script and target do not exist

[Build Pixel kernels](https://source.android.com/docs/setup/build/building-pixel-kernels) states `build_shiba.sh` and `//private/devices/google/shiba:shiba_dist`, output in `out/shiba/dist`. None exist. Reality:

| Documented | Actual |
|---|---|
| `build_shiba.sh` | `build_shusky.sh` |
| `//…/shiba:shiba_dist` | `//private/devices/google/shusky:zuma_shusky_dist` (an `alias` to `:dist`) |
| `out/shiba/dist` | `out/shusky/dist` |

There is no per-device kernel package at all — `private/devices/google/` contains `shusky/`, never `shiba/` or `husky/`.

### A6. `shiba` vs `shusky` is not an inconsistency

- `shiba` = the device (Pixel 8). `husky` = Pixel 8 Pro.
- `shusky` = **shi**ba + h**usky**, the shared kernel tree. Not a device.

One build emits 19 device-tree overlays covering both phones (nine `zuma-shiba-*.dtbo`, nine `zuma-husky-*.dtbo`, plus the `ripcurrent` reference board) into a single `dtbo.img`; the bootloader selects one at boot from the hardware ID. `ro.boot.hardware.revision = MP1.0` → `zuma-shiba-mp.dtbo`.

Similarly the bootloader self-reports as `ripcurrent-16.4-…` — `ripcurrent` is the `zuma` reference board, used for both phones. The factory zip's `bootloader-shiba-ripcurrent-16.4-….img` carries both names for that reason.

---

## B. Traps that fail loudly (but confusingly)

### B1. Kleaf rejects any defconfig that isn't `savedefconfig`-canonical

```
ERROR: savedefconfig does not match aosp/arch/arm64/configs/gki_defconfig
```

`build/kernel/_setup_env.sh:285-299` generates `.config`, runs `make savedefconfig`, and diffs the result against your checked-in defconfig. **Appending options at the end always fails** — savedefconfig emits them in Kconfig order.

Kleaf documents `tools/bazel run <kernel_build>_config -- savedefconfig` to fix this, but **that target fails the same check first** — a catch-22.

**Fix**: the check prints `diff -u <yours> <canonical>` to stderr, so the canonical form is *inside the error output*. Extract that hunk and apply it:

```bash
tools/bazel build --config=stamp --config=use_source_tree_aosp \
  //aosp:kernel_aarch64_config > /tmp/cfg.log 2>&1
awk '/^--- .*gki_defconfig/{if(!s){f=1;s=1}} /^ERROR: savedefconfig does not match/{f=0} f' \
  /tmp/cfg.log > /tmp/defconfig.patch
patch aosp/arch/arm64/configs/gki_defconfig < /tmp/defconfig.patch
```

The resulting file is saved here as `reference/gki_defconfig.docker.canonical` — start from it and skip this entirely.

### B2. `fastboot --disable-verity` fails on a perfectly valid vbmeta

```
fastboot: error: Failed to find AVB_MAGIC at offset: 0
```

The file *does* begin with `AVB0` (verified with `xxd`). fastboot 37.0.0 on macOS reports this spuriously.

**Fix**: patch the AVB flags field yourself. It's a big-endian `uint32` at **offset 120** of the vbmeta header; `1` = `HASHTREE_DISABLED`, `2` = `VERIFICATION_DISABLED`, so write `3`. Exactly one byte changes (offset 123). See `scripts/patch-vbmeta-noverity.sh`.

---

## C. Verification discipline

### C1. Verify the artifact you flash, not the source you edited

A correct defconfig can coexist with a stock kernel binary (§A1). The only trustworthy check reads the config **embedded in the built kernel** (`CONFIG_IKCONFIG=y`):

```bash
aosp/scripts/extract-ikconfig out/shusky/dist/Image | grep CONFIG_PID_NS
```

Full chain of custody used here:

1. `extract-ikconfig(Image)` → all 11 required flags `=y` (7,609-line config)
2. `lz4 -d Image.lz4` → **sha256 identical** to `Image`
3. `cmp -n <size> -i 4096:0 boot.img Image.lz4` → **byte-identical** payload

So the flashed `boot.img` provably contains the verified kernel. Note `extract-ikconfig` on `boot.img` directly yields **0 lines**, because the kernel inside is lz4-compressed and system `lz4` may be absent — the tree ships one at `prebuilts/kernel-build-tools/linux-x86/bin/lz4`.

### C2. After canonicalization, your flags may vanish from the defconfig — correctly

`savedefconfig` omits anything already at its Kconfig default. Once `# CONFIG_PID_NS is not set` is deleted, `PID_NS` defaults to `y` under `NAMESPACES=y`, so it disappears from the file. Same for `IPC_NS` under `SYSVIPC=y`.

**A defconfig grep for `CONFIG_PID_NS=y` therefore reports failure on a perfectly good config.** Verify the *generated* `.config` (`bazel-bin/aosp/kernel_aarch64_config/out_dir/.config`) and the built binary instead. Our canonical defconfig adds 19 lines for 21 requested flags — the two "missing" ones are these defaults.

### C3. `/proc/self/ns/` is the fastest Docker-capability probe

No root needed, no config file:

```bash
adb shell ls /proc/self/ns/
```

Stock Pixel 8 returned `cgroup mnt net time time_for_children uts` — **no `pid`, no `ipc`, no `user`**. That is the kernel confirming at runtime that Docker cannot work, independent of any config file.

### C4. Kernel gaps are not all created equal

Check dependencies before assuming a flag can just be flipped:

- `IPC_NS` cannot be enabled alone — it depends on `SYSVIPC`, which Android disables outright. Both are needed.
- `NETFILTER_XT_MATCH_IPVS` requires `IP_VS`.
- `POSIX_MQUEUE` was `=y` in the upstream `android14-6.1` GKI defconfig but **off on the actual device** — the Pixel build overrides it. Always read the device, not upstream.

### C5. A defconfig's silence is not a "no"

Defconfigs record only deviations from Kconfig defaults. `<absent>` may mean enabled-by-default. On the stock device, of the 11 required flags only `PID_NS` was explicitly `# is not set`; the other ten were simply absent — some genuinely off, some default-off. `/proc/config.gz` (`CONFIG_IKCONFIG_PROC=y` on Pixel) resolves it definitively.

---

## D. Device and flashing lessons

### D1. This device has no A/B rollback safety net

`fastboot getvar all` showed:

```
slot-unbootable:a: yes      slot-fastboot-ok:a: no
is-logical:vendor_dlkm_b: yes     (no _a logical partitions exist at all)
```

The standard "flash to the inactive slot and switch back on failure" strategy is **unavailable**. A downloaded factory image is the only recovery. Never `--set-active=a` — it would leave no bootable slot.

### D2. Why soft-bricks here are always recoverable

The work touches only `boot`, `dtbo`, `vendor_kernel_boot`, `vendor_dlkm`, `system_dlkm`, `init_boot`, `vbmeta`. **None affect the bootloader's ability to enter fastboot**, which lives in `abl`/`bl1`/`pbl`. A true hard brick requires corrupting those, and nothing here writes them. This is the fact that makes the whole project safe to attempt.

### D3. dm-verity must be disabled when replacing `vendor_dlkm`/`system_dlkm`

Custom-built images cannot match the hashtree descriptors in the stock `vbmeta`, and `veritymode=enforcing` then refuses to mount them. Disabling verity via the top-level vbmeta flag covers all partitions.

### D4. Flash logical partitions *before* the kernel

`fastboot reboot fastboot` boots **fastbootd**, a userspace service that runs on the *currently installed* kernel. Flash `vendor_dlkm`/`system_dlkm` first, while the known-good stock kernel is still in place; only then return to the bootloader for `boot`/`dtbo`/`vendor_kernel_boot`. Doing it the other way risks needing fastbootd from a kernel that may not boot.

Correct order:

```
1. fastboot reboot fastboot          # fastbootd on STOCK kernel
2. flash vendor_dlkm, system_dlkm    # logical partitions, auto-resized
3. fastboot reboot bootloader
4. flash vbmeta (verity off), boot, dtbo, vendor_kernel_boot
5. fastboot reboot
```

### D5. Unlocking wipes `/data`, which disables USB debugging

After `fastboot flashing unlock` — or any wiping restore — the device boots to the setup wizard with USB debugging **off**. `adb devices` may still list the device while `adb shell` returns `error: closed`. Everything downstream (verification, root, Docker) is blocked until Developer options and USB debugging are re-enabled by hand. Plan for this; it cannot be automated.

### D6. The published GKI source lags the shipped kernel

`aosp/` is pinned at **6.1.124, HEAD dated 2025-03-15**; the device shipped **6.1.145**. Google builds shipping GKI separately and injects it as the prebuilt from §A1, so in-manifest source is ~21 stable releases behind. Building from source **downgrades** the patchlevel. Acceptable: same `android14` KMI, and every vendor module is rebuilt against it (`vermagic: 6.1.124-android14-11`). There is no newer shiba GKI source.

### D7. Kernel source for a device may simply not exist

`kernel/devices/google/shusky` has branches only up to `android-gs-shusky-6.1-android16`. **No Android 17 branch.** Android 17's GKI is 6.18, and the only Tensor Android 17 branch published is `gs-android17-6.18-gs101` (Pixel 6). Taking the Android 17 OTA on this device would make a custom kernel impossible. Always check before updating:

```bash
curl -s "https://android.googlesource.com/kernel/devices/google/shusky/+refs?format=TEXT" | grep -i android17
```

### D8. Prebuilt `.ko` files break when you change the kernel ABI

The `dist` target pulls `@gki_prebuilt_fips140//fips140.ko`, enabled by default via `--download_prebuilt_gki_fips140=true`. Built against the *unmodified* GKI ABI, it will refuse to load once struct layouts change. Disable with `--config=no_download_gki_fips140`. It provides FIPS 140-3 certified crypto for compliance only; in-kernel crypto is unaffected.

Do not confuse it with `ufs-pixel-fips140.ko`, a different module built from source that legitimately remains.

### D9. KMI strict mode is computed, not a flag — and it may not fire

There is **no `--nokmi_symbol_list_strict_mode`** (an earlier draft of these notes invented one). In `common_kernels.bzl`:

```python
aarch64_trim_and_check = bool(aarch64_kmi_symbol_list) or len(aarch64_additional_kmi_symbol_lists) > 0
"trim_nonlisted_kmi":          aarch64_trim_and_check,
"kmi_symbol_list_strict_mode": aarch64_trim_and_check,
```

Derived from whether `aosp/android/abi_gki_aarch64*` exists — it does, so both are active. But `:dist` does **not** depend on `:kernel_abi`, so no full ABI/STG comparison runs. In practice the strict check **passed**: we only *added* configs, and trimming removes newly-exported-but-unlisted symbols, so the KMI still matched. If it ever fails, set `kmi_symbol_list_strict_mode: False` at both occurrences in `common_kernels.bzl` rather than deleting the symbol lists (which would also disable trimming).

### D10. Verify the factory image matches the device before trusting it

Google's filename hash is the **first 8 hex characters of the file's SHA-256**, which cross-confirms checksums scraped from the download page. Independently, the zip's `bootloader-shiba-ripcurrent-16.4-14097582.img` and `radio-shiba-g5300i-250909-251024-b-14326967.img` filenames matched the device's `version-bootloader` and `version-baseband` exactly.

The listing page needs a consent cookie or you get a 75 KB shell instead of the real 1.2 MB page:

```bash
curl -sL -b 'devsite_wall_acks=nexus-image-tos' \
  'https://developers.google.com/android/images?hl=en'
```

---

## E. Tooling gotchas that cost real time

### E1. zsh does not word-split unquoted variables

```bash
SET="a.img b.img"
shasum -a 256 $SET      # zsh: ONE argument "a.img b.img" → file-not-found
```

This silently broke two verification loops, producing an alarming `RE-COPY NEEDED` / `FAIL` for files that were actually byte-identical. **Wrap such scripts in `bash -c`**, or use `${=SET}` / arrays. Beware: a verification script that fails *because of its own quoting bug* is worse than no check, because it erodes trust in real results.

### E2. macOS `rsync` is ancient and lacks `--info=`

Use tar over ssh instead:

```bash
ssh host 'tar -C /src -cf - .' | tar -xf -
```

Expect benign `file changed as we read it` warnings if anything writes concurrently — confirm with checksums rather than assuming corruption.

### E3. Detach long remote jobs properly, and mind the completion marker

`nohup setsid ./job.sh </dev/null >/dev/null 2>&1 &` survives SSH drops. The SSH client may still hang until timeout; the job survives regardless.

A wrapper that ends with `touch done.marker` will fire that marker **even on failure** unless guarded — and downstream stages then proceed on a broken build. Two related bugs bit here:

```bash
# wrong: marker written regardless of outcome
cmd; touch chain.done
# right:
cmd; rc=$?; [ $rc -eq 0 ] && touch chain.done || touch chain.failed
```

And when killing a stalled pipeline, **kill the wrapper before the worker** — otherwise the wrapper proceeds to its `touch done.marker` and falsely signals success.

### E4. `curl` progress output floods logs

Use `-sS` or `--no-progress-meter` in any command whose output you'll read. One un-silenced 3.5 GB download produced thousands of progress lines.

---

## F. Docker userland on Android

The kernel was the hard *prerequisite*, but not the hard *work*. Six separate problems stood between a booted custom kernel and `docker run`.

### F1. Android has no `/run`, and Docker hardcodes it

```
failed to mkdir /run/docker/plugins: mkdir /run: read-only file system
```

`/` is `/dev/block/dm-0 ext4 ro`; `remount,rw` fails at the device-mapper level, so `/run` can never exist. There is **no flag** for the plugin dir, and `--exec-root` does not cover it.

**`/tmp` *is* a writable tmpfs on Android** — and the replacements are byte-identical in length, so the strings can be patched in place:

| Literal | Replacement | Bytes |
|---|---|---|
| `/run/docker` | `/tmp/docker` | 11 |
| `/run/containerd` | `/tmp/containerd` | 15 |
| `/run/runc` | `/tmp/runc` | 9 |

Patch `containerd-shim-runc-v2` too — it fails *later*, at container creation, not at daemon start. Always assert the file size is unchanged before writing ([`scripts/patch-run-paths.py`](../scripts/patch-run-paths.py)).

### F2. overlayfs cannot use FBE-encrypted `/data`

`CONFIG_OVERLAY_FS=y` and `overlay` is in `/proc/filesystems`, yet: `failed to mount overlay: invalid argument`. The device uses file-based encryption, and overlayfs rejects an encrypted `upperdir`. Use `--storage-driver vfs` — correct, but every layer is a full copy.

**Kernel support present ≠ mount will succeed.** The filesystem underneath matters.

### F2a. Under `vfs`, a crash-looping container is a disk-space leak

"Every layer is a full copy" has a consequence that only shows up in production:
under `vfs` each **container** also gets a full copy of the image. A container
that crash-loops therefore rewrites the whole image to disk on every restart. A
misconfigured Frigate (image **4.57 GB**) restarting every ~4 minutes left five
dead containers behind at roughly 4.5 GB each.

Under `overlay2` that is free, so the instinct that a restart loop is merely
noisy does not transfer — here it is a slow `dd` to `/data`.

It is **bounded, not runaway**, and it is worth knowing why before you panic:
Swarm's `--task-history-limit` (default 5) caps retained task containers per
service and reaps the rest. Free space was observed *recovering* on its own
(74 → 79 GB) mid-loop. So the exposure is about `limit × image size` — ~22 GB
here — which matters on a phone but will not fill the disk unattended.

```sh
docker ps -a --filter status=exited -q | wc -l   # dead containers still on disk
df -h /data
```

### F3. Go binaries need `/etc/resolv.conf`, which Android lacks

`lookup … on [::1]:53: connection refused` — Go's resolver falls back to localhost. `--dns` configures *containers*, not the daemon's own image pulls. Fix with a **Magisk module** (`system/etc/resolv.conf`): magic mount is the correct way to add files to read-only `/system`, and it persists.

### F4. Go does not read Android's CA store

Android keeps 143 hash-named certs in `/system/etc/security/cacerts/`; Go's TLS stack ignores that layout, giving `x509: certificate signed by unknown authority`. Concatenate them into one PEM bundle — Android's files are PEM plus trailing human-readable text, which Go's PEM scanner skips — and export `SSL_CERT_FILE`.

### F5. MagiskSU parses leading options, breaking argument passthrough

`su 0 docker ps --format '{{.Names}}'` → `su: unrecognized option '--format'`. MagiskSU only accepts a command via `-c`, so a wrapper must shell-quote every argument into a single string. Prefer this over relaxing the API socket to 0666.

### F6. Magisk denies root and records the denial

Default response is *Preguntar* with a **10-second** timeout. Unanswered prompts deny — and the denial is written as a **persistent per-uid policy** that overrides the default you set afterwards. So fixing *Respuesta predeterminada → Conceder* is not enough; the stale `[SharedUID] Shell` entry in the **Superusuario** tab must also be re-enabled or deleted. `su` also lives at `/debug_ramdisk/su` and is not on `PATH`.

### F7. Resource limits are unavailable, and that is not worth fixing

Android keeps `cpu`, `cpuset` and `blkio` in cgroup **v1**, so the v2 root exposes only `pids` and Docker warns about every limit. Containers run; `--memory`/`--cpus` do nothing. Moving Android's controllers to v2 would fight `system_server` — crashing the phone to gain `--memory` is a bad trade.

`CONFIG_CGROUP_PIDS=y` from our kernel is why `pids` appears at all; on stock, `cgroup.controllers` was **empty**.

### F8. Enabling a kernel option is not the same as enabling the feature

`CONFIG_IP_VS=y` was set because Docker's `check-config.sh` asks for
`NETFILTER_XT_MATCH_IPVS`. But the IPVS **sub-options are separate and default
to off**:

```
CONFIG_IP_VS=y                          <- core present, /proc/net/ip_vs exists
# CONFIG_IP_VS_PROTO_TCP is not set     <- cannot handle TCP
# CONFIG_IP_VS_RR is not set            <- no scheduler
```

The result is worse than the feature being absent: everything *looks* enabled,
`/proc/net/ip_vs` exists, and Docker Swarm happily assigns virtual IPs that
silently never forward. Symptom: DNS resolves the service name, the container is
healthy, the overlay data plane works by direct container IP — but TCP to the VIP
is refused.

**When enabling a kernel subsystem, enable its protocol and algorithm
sub-options too, then verify the feature end to end rather than grepping for the
parent symbol.** Fixed by adding `IP_VS_PROTO_TCP/UDP`, `IP_VS_RR`, `IP_VS_WRR`,
`IP_VS_SH`, `IP_VS_LC`, `IP_VS_NFCT`.

### F8a. Fixing the kernel only moved the error — check userspace too

After the rebuild the failure changed rather than disappeared:

```
before: open /proc/sys/net/ipv4/vs/conntrack: no such file or directory   (kernel)
after:  iptables: Couldn't find match `ipvs'                              (userspace)
```

**Android's `iptables` is built with a reduced extension set** and ships no
`libxt_ipvs`, so Docker could not install the SNAT rule its load balancer needs
no matter how capable the kernel was. A kernel feature is only usable if the
userspace tool that programs it was built with the matching extension.

Fixed by cross-compiling iptables 1.8.11 and putting it ahead of Android's in
dockerd's `PATH` only — `netd` calls `/system/bin/iptables` by absolute path, so
the system is unaffected. See `scripts/build-iptables-android.sh`.

### F8b. Porting C to bionic: three recurring collisions

From the iptables build, all likely to recur in any GNU-ish source:

| Symptom | Cause | Fix |
|---|---|---|
| `use of undeclared identifier 'prioritynames'` | glibc's `SYSLOG_NAMES` tables; bionic has none | supply a compat header with `CODE prioritynames[]`/`facilitynames[]` |
| `error: expected identifier` on an `enum` | bionic defines `O_PATH` as a macro in `<fcntl.h>`; the source uses it as an enum member | `#undef O_PATH` before the enum |
| tool exits **status 4**, no useful message | upstream hardcodes `/run/xtables.lock`; Android has no `/run` | `--with-xt-lock-name=/tmp/xtables.lock` |

The third is the `/run` theme again (§F1): **any Linux program with a hardcoded
`/run` or `/var` path will fail on Android**, and the failure is usually an
unhelpful exit code rather than a message naming the path.

### F9. Android policy routing silently drops container traffic

Docker's iptables can be entirely correct — `ip_forward=1`, MASQUERADE counters
incrementing, `DOCKER-FORWARD` showing `ACCEPT` — and containers still have no
network. Android has **no default route in the main table** (it lives in
`table wlan0`) and its rule list ends in `32000: from all unreachable`.
Forwarded packets (`iif docker0`, not `iif lo`) match nothing.

Needs a rule in **each direction**:

```bash
ip rule add from <subnet> lookup wlan0 priority 15000   # egress
ip rule add to   <subnet> lookup main  priority 14999   # replies
```

Diagnose with `ip route get <dst> from <container-ip> iif docker0` rather than
reading iptables counters — the counters look healthy either way.

### F10. `--mount-add` and `--mount-rm` for the same target cancel out

`docker service update --mount-rm X --mount-add ...target=X` applies the **add
first and the remove second**, leaving no mount at all — silently. Do them in
separate commands.

### F11. `pkill -f <name>` kills your own shell

`pkill -f dockerd` matched the `su -c` command line that *contained* the word and killed the session — output was a bare `Terminated`. Use `pkill -x` (exact process name) inside scripts that mention the process they are killing.

### F12. Do not nest heredocs inside `su -c`

An early boot script came out as `[ \"$(getprop sys.boot_completed)\" = 1 ]` with literal backslash-quotes. It is *syntactically valid*, so `sh -n` reported OK, but it compares `"1"` to `1` and loops forever. Write the script locally, `adb push` it, then `cp` it into place.

### F13. Verify GUI taps against a fresh screenshot of the current screen

Reusing coordinates from an earlier screen turned on Magisk's "Restrict root capabilities" — the Magisk settings screen has no bottom navigation bar, so a tap aimed at a tab landed on a toggle. Screenshot, locate, tap, then screenshot again to confirm. Better still, hand GUI steps to the human.

### F14. ⚠️ A container that does not run as root has no network on Android

`cloudflare/cloudflared` is distroless and runs as uid 65532. Every outbound
packet died at `send`, and the error reads like a broken resolver:

```
ERR edge discovery: error looking up Cloudflare edge IPs: the DNS query failed
    error="lookup _v2-origintunneld._tcp.argotunnel.com on 1.1.1.1:53:
    write udp 192.168.68.67:39168->1.1.1.1:53: write: operation not permitted"
```

It is not DNS. Android gates outbound traffic **per UID**, and a UID that
belongs to no Android app is refused. Measured with `nslookup cloudflare.com
1.1.1.1` inside `alpine`:

| container UID | extra groups | `--net=host` | default bridge |
|---|---|---|---|
| 65532 (image default) | — | **FAIL** | **FAIL** |
| 65532 | `--group-add 3003` (`AID_INET`) | **FAIL** | — |
| 10297 (Termux's app uid) | — | OK | — |
| 0 | — | OK | OK |

Two non-obvious results. **`--group-add 3003` does not help**, even though
granting the `inet` group is exactly what makes an Android-side `su` command
work (`/debug_ramdisk/su -g 10297 -G 3003 …` in `desktop-start`) — the two paths
are gated differently, so the habit transfers wrongly. And **the bridge network
is not an escape hatch**: NAT does not launder the socket's UID.

Fix: `--user 0:0`. Worth checking against any distroless or hardened image —
they are increasingly non-root by default, and the failure never says "uid".

---

## G. Cross-compiling for Android (Dropbear/SSH)

### G1. Do not link statically against bionic

`LDFLAGS="-static -fPIE -pie"` builds and links without complaint, then the binary dies instantly with **`Segmentation fault`**. Static linking against bionic is not a supported configuration. Link **dynamically** — Android binaries normally use the on-device bionic via `interpreter /system/bin/linker64`, and the NDK does this by default.

### G2. `configure` bakes `LDFLAGS` into the Makefile

Changing the environment and re-running `make` is **not enough**. After switching away from `-static`, `file` still reported `static-pie linked` because the flags were captured in the generated `Makefile` at configure time. Re-run `configure`.

Corollary: after any toolchain/flag change, check what you actually produced (`file`, `ldd`, `strings`) rather than trusting that the build "picked it up".

### G3. bionic has no `crypt()`

Dropbear fails to compile with `DROPBEAR_SVR_PASSWORD_AUTH requires crypt()`. Turn password auth off in `localoptions.h`. This is a **feature**: it makes key-only authentication a property of the binary rather than a setting someone can flip.

### G4. Dropbear validates the *entire parent chain* of `authorized_keys`

```
/data must be owned by user or root, and not writable by group or others
```

Every directory from the key file up to `/` must be root-owned (or owned by the login user) and not group/other writable. On Android:

| Path | Owner | Mode | |
|---|---|---|---|
| `/` | root:root | `drwxr-xr-x` | ✅ |
| `/data` | **system:system** | `drwxrwx--x` | ❌ |
| `/tmp` | **shell:shell** | `drwxrwx--x` | ❌ |
| `/debug_ramdisk` | root:root | `drwx--x--x` | ✅ |

**Nothing under `/data` can ever satisfy this**, no matter how you chmod the leaf directory — the parent disqualifies it. `/debug_ramdisk` is the only writable root-owned directory directly under `/`, and it is tmpfs, so the file must be recreated from a persistent copy on every boot.

Newer Dropbear has **`-D <dir>`** to relocate `authorized_keys`, so no source patching is needed — but check for it before assuming you must patch.

### G5. A missing flag looks like a crash

Dropbear compiled without syslog has **no `-E`**. Passing it makes Dropbear print its usage and exit — in a log tail that reads as a crash, not as "bad argument". When a daemon dies instantly and the log ends in usage text, suspect an unsupported option before suspecting the binary.

---

## H. Boot persistence on Android

Found by rebooting repeatedly to validate a fix. Each was silent and
intermittent — exactly the kind that looks fine until it doesn't.

### H1. Runtime state on persistent storage breaks restarts

Docker's `--exec-root` was pointed at `/data`, but on a normal Linux it lives in
`/var/run` — **a tmpfs cleared at every boot**. So pidfiles and containerd state
survived reboots and dockerd refused to start:

```
failed to start daemon: process with PID 4519 is still running
failed to start containerd: timeout waiting for containerd to start
```

Nothing was actually running; the recorded PIDs had simply been **reused** by
unrelated processes. This is intermittent by nature — several earlier reboots
were fine purely because those PIDs happened not to be reused. Clear
`docker.pid`, every `*.pid` under the exec-root, and `run/containerd` at boot.

**Generalisation:** when a Linux daemon expects part of its state on tmpfs and
you relocate it to persistent storage, you inherit a stale-state bug that only
appears sometimes.

### H1a. The same bug again, one directory over — and this time silent ⚠️

The H1 fix cleared `docker.pid`, `*.pid` and `run/containerd`. It missed
`run/runtime-runc/`, which is where containerd's runc shim keeps per-container
state. On the next reboot `dokploy-traefik` died instantly and stayed dead:

```
failed to create shim task: OCI runtime create failed:
runc create failed: container with given ID already exists
```

What makes this one nastier than H1 is that **the daemon is fine**. dockerd
starts, `docker ps` looks healthy, the other services come up, the boot script
reports success. Only one container is missing. Traefik had been down for
**15 hours** — ports 80/443 dead — and nothing surfaced it; it was found only
while debugging an unrelated problem. H1 announced itself by refusing to boot;
H1a just quietly removes a container from your stack.

Second-order effect worth noting: Docker's `restart: always` **gives up** after
its retry budget. The stale directory only has to win the race at boot; once
Docker stops retrying, the container stays down for good even though a manual
`docker start` succeeds immediately. That is why the recorded `State.Error`
looked current but was actually a fossil from boot — starting it by hand worked
on the first try, with no cleanup at all.

The fix is to stop patching individual subdirectories and reproduce what a
tmpfs `/var/run` actually gives you — an **empty exec-root**:

```sh
if ! pgrep -x dockerd > /dev/null 2>&1; then   # -x, see H4
  rm -f /data/docker/docker.pid
  rm -rf /data/docker/run
fi
mkdir -p /data/docker/run
```

**Generalisation:** when you find stale-state corruption in a relocated runtime
directory, do not delete the subdirectory that happened to break. Clear the
whole thing, because you have almost certainly only found the first of several
— we shipped a partial fix and it cost a silent 15-hour outage.

### H2. `nohup` is not enough; use `setsid`

A daemon started with `nohup … &` from an `adb shell su -c` session was
terminated when the session ended. `setsid` detaches it properly.

### H3. Magisk kills backgrounded subshells when `service.sh` returns

The routing rules were applied by a `( … ) &` subshell inside the Magisk boot
script that polls for `table wlan0`. When `service.sh` returns, that subshell is
killed — so on a real boot the rules were **never applied** and containers had
no network, while a manual test of the same code always worked.

Anything in a Magisk boot script that must outlive the script needs its own
`setsid`-launched helper.

### H4. `pgrep -f <name>` matches far more than you think

`pgrep -f service.sh` reported the boot script still running. It was matching
`com.shannon.rcsservice` — an unrelated Android process whose command line
contains that substring. It sent the diagnosis in the wrong direction for a
while. Prefer `pgrep -x`, or match on something distinctive.

---

## I. Desktop mode on an external display

Full write-up with evidence: [08-desktop-display.md](08-desktop-display.md).
These are the transferable parts.

### I1. Decode the EDID before believing a mode list

The monitor advertised `2560x1600@60` and `2560x1440@60` in its EDID; Android's
mode list contained neither, topping out at `2560x1080`. Only decoding
`/sys/class/drm/card0-DP-1/edid` distinguishes **"the sink can't"** from
**"the source won't"** — and here the source was right to refuse: every
surviving mode was ≤205 MHz pixel clock, the dropped ones were 241.5 and
267.8 MHz, and `fec_dsc_not_supported` confirmed no DSC to compress them.

### I2. Test the obvious hypothesis before spending money on it

"It's the cheap cable" is the reflex diagnosis for a display running below its
rated resolution. A cable swap produced a byte-identical mode list. It was a
genuine re-negotiation — every `hwcId` changed — and `fec_dsc_not_supported`
incremented, proving DSC was re-tested. The driver's own counters
(`link_negotiation_failures`, `edid_read_failures`, both 0) had already said the
link was healthy. **Read the counters before buying hardware.**

### I3. ⚠️ Ephemeral IDs make "persistent" settings silently useless

The external display's ID changed on every reconnect: **2 → 4 → 5 → 8**, same
physical monitor. The user-preferred display mode is keyed to that ID *and* is
only consumed at display-connect — so a persisted preference is **orphaned by
the very replug intended to apply it**. Querying a dead ID returns `null` rather
than erroring, so it reads as "never set".

**Generalisation:** when a setting is keyed to a handle that is regenerated by
the same event that applies the setting, it can never take effect. Resolve the
handle at use time; never store it.

### I4. Success return values that change nothing

Three commands in a row reported success and did nothing:

- `set-user-preferred-display-mode … <id> true` — stored, read back correctly,
  `activeMode` never moved (applies at connect only).
- the same command **without** an ID, documented as applying globally — stored
  `null`, no error. Validated against the default display, which had no
  matching mode.
- `wm user-rotation lock 1` on a display already at rotation 1 — a no-op, while
  the actual fault was the *natural-orientation* size (J5).

Verify state, never a return code. `dumpsys` before and after.

### I5. ⚠️ `wm size` takes the natural orientation, so pass the transpose

```
wm size 2560x1440  ->  logical 1440x2560   (portrait — wrong)
wm size 1440x2560  ->  logical 2560x1440   (landscape — right)
```

The phone's natural orientation is portrait, so a landscape target must be
entered transposed. Rotating afterwards does not fix it; the rotation is already
applied and the natural size was simply wrong.

### I6. Two dumpsys views disagree, and only one is authoritative

After hiding the display cutout, `dumpsys display` still reported
`insets=Rect(0, 132 - 0, 0)` — permanently — while `dumpsys window displays`
reported `Rect(0,0-0,0)` with an empty `cutoutSpec`. The first describes the
**physical panel**, which really does still have a hole; the second is what apps
lay out against. I nearly reported the change as failed off the wrong one.

### I7. The same symptom, two unrelated causes, in sequence

Fixing "image stretched, no bars" produced "correct shapes, bars top and
bottom". Different cause, and the second was *created* by the first fix:

| Symptom | Cause |
|---|---|
| Fills screen, circles too tall | Monitor stretching a 16:9 signal onto a 16:10 panel |
| Correct circles, bars appear | Mirror preserving aspect: 16:9 source into 16:10 logical frame |

Both ends of the chain had to be 16:10. Also worth knowing: size overrides
**letterbox** on the internal display but **stretch to fill** on the external —
an undocumented asymmetry, and the only reason pre-compensation works at all.

### I8. Correlation is not causation, and the kernel log settles it

A `wm size` change coincided exactly with the monitor disconnecting. The kernel
log showed `ONLINE:0`, `sink_enabled: N`, `USB bus 2 deregistered`,
`role switched from host to none` — power delivery dropping and XHCI
deregistering, i.e. a **physical** link loss. A framework call cannot do that.
Without checking, this would have been recorded as a self-inflicted bug.

---

## K. A Linux desktop in Termux (X11, GPU, input)

### K1. The ABI wall decides where the GPU lives

The Mali blob is a Bionic library; a glibc container can never `dlopen` it —
that is an ABI wall, not permissions (`/dev/mali0` is world-writable). So the
GPU belongs to whatever runs as a **native Android process**: Termux got
`Accelerated: yes` through virgl/ANGLE, Docker never can without a patched
Mesa. Pick the runtime by asking *which libc can load the driver*, not which
environment is nicer.

### K2. Mesa deadlocks when the Vulkan loader finds zero ICDs

In a container with `libvulkan` but no ICD installed, Mesa's zink probe makes
the Vulkan loader deadlock in a single-thread futex — every GTK/GL app hangs
**silently**, no stderr, while `xclock`/`xeyes` (no GL) run fine. It reads as
"GTK is broken", and only an strace showing `.../vulkan/icd.d` enumeration
followed by `futex(...)` gives it away. Fix: delete `zink_dri.so` and
`libvulkan.so.1*` from the image.

### K3. Exporting Termux's `LD_LIBRARY_PATH` poisons system libraries

Termux's `liblzma` shadows the system one; `libunwindstack` then fails to
resolve `Xzs_Construct`, `libEGL.so` never loads, and the virgl server runs
*apparently healthy* — socket up, log empty — while dropping every GL client
with `ECONNRESET`. For any process that must load `/system` libraries,
`unset LD_LIBRARY_PATH`. The failure hides on the server side; the client
error says nothing about the cause.

### K4. `app_process` under the wrong context exits 0, silently

Termux:X11's loader run via Magisk `su` produces no output, no error, exit 0
— even for `--help`. Only Termux's `RunCommandService` (real app context,
`allow-external-apps=true` + `RUN_COMMAND` permission) works. When a binary
does absolutely nothing, suspect *who is running it* before *what it does*.
(Same family as I4: success signals that signal nothing.)

### K5. Termux wipes `$TMPDIR` on app start — start order is load-bearing

Sockets created before the Termux app launches are silently destroyed by its
tmp-wipe. Order: Termux app → X server → virgl → desktop. Related:
`am force-stop com.termux.x11` kills the X server too (same package) — to
bounce only the frontend, kill the activity PID.

### K6. SharedPreferences rewrites your XML edits; the broadcast lies by type

Editing an Android app's `shared_prefs/*.xml` on disk gets reverted from the
in-memory cache — it *looks* applied until the app syncs. Termux:X11's real
API is the `LoriePreferences$Receiver` broadcast, and there `--ez` (boolean)
replies `"Done"` while changing **nothing**; only `--es name value` applies.
Verify by reading back (`--es list dummy`), never by the success reply.

### K7. A GL version override above the backend ceiling renders tofu

virgl/ANGLE tops out at desktop GL 2.1 / GLSL 1.20 (GLES 3.1 native).
`MESA_GL_VERSION_OVERRIDE=4.0` makes Mesa advertise what the backend can't
compile (`GLSL 4.00 is not supported`) and every glyph becomes a grey box
while images render fine — it presents as a *font* bug. GPU-rasterised text
needs the GL pipeline; images don't. Remove the override; for Chromium keep
raster and compositing on the CPU (`--disable-gpu-rasterization
--disable-gpu-compositing`) — **not** `--disable-gpu`, which beheads WebGL
(K11).

### K8. "Mouse works, typing dead" is a protocol signature

Chromium ≥140 reads keyboards via XInput2 key events; termux-x11 sends XI2
for the **pointer only**. GTK/Qt/xev use core key events — all fine. So:
clicks work everywhere, typing fails in exactly one app family → suspect the
input *protocol*, not focus or the IME. The matrix that isolates it in four
commands: `input text` (Android-side) and `xdotool type` (X-side, XTEST)
against xev (core), a GTK app, a Qt app, and the suspect. Fix here: Chromium
133 (pre-migration) from TUR, apt-pinned.

### K9. Fifteen characters of `comm` will sabotage your guards

`pgrep -x virgl_test_server_android` never matches — the kernel truncates
`comm` to 15 chars (`virgl_test_serv`). A guard that can never fire spawned
five duplicate GPU servers without one error. The reverse bit too: Chromium's
processes are named `chrome`, so counting `chromium` reported a running
browser as dead — twice. Check `ps -o comm` output before writing any
name-based guard. (Extends H4/F11.)

### K10. Processes running ≠ pixels on screen

Three separate times a "working" desktop was declared from process lists and
tool exit codes while the monitor showed black: XFCE processes alive but
connected to a dead X server instance; `xdpyinfo` succeeding because it opens
its *own* connection; `xclock` exit 124 read as success when it was a hang.
The only evidence that survived every one of these was a screenshot
(`screencap`) — when the deliverable is pixels, verify pixels.

### K11. `--disable-gpu` is not Chromium's safe mode — it beheads WebGL

A blank grey game canvas while the DOM around it renders fine looks like a
site bug; the log knew better: `GPU process exited unexpectedly:
exit_code=11`. With `--disable-gpu`, WebGL falls to software and this
build's SwiftShader segfaults. The working needle: `--use-angle=gl` +
`GALLIUM_DRIVER=virpipe` hands WebGL the real Mali through virgl, while
`--disable-gpu-rasterization --disable-gpu-compositing` keeps text CPU-side
so K7's tofu stays gone. The leftover `ES3 is blocklisted/unsupported` error
is honest — ANGLE-on-GL over virpipe's GL 2.1 cannot emulate ES3, so WebGL1
only (untested WebGL2 candidate: `--use-angle=gles` on Mesa's native
GLES 3.1). Budget ~2 minutes for a heavy game's first load: shaders compile
over the vtest socket, and an *animating* spinner is progress, not a hang —
K10 cuts both ways.

How the flag got there is its own lesson: it was the biggest hammer within
reach during an unrelated emergency (the keyboard crisis — the bar that day
was "text renders and typing works"), and nobody asked what else it turned
off. A kill-switch applied under pressure needs its cost written down *at
the time*, because the amputated feature stays invisible until someone
opens the first page that needs it — and by then it looks like a site bug,
in a project whose entire point was the GPU.

### K12. `device_config` is a synced cache, not a setting

`device_config put activity_manager max_phantom_processes …` was found back
at `null` after ~43 h **with no reboot** — DeviceConfig is server-synced
(Phenotype), so any sync silently discards local writes. The consequence is
delayed and looks unrelated: the phantom-process killer returns and culls a
long-running desktop hours later, with the logcat evidence already rotated
away. `settings put global` (a real persisted setting) survived the same
window untouched. Treat `device_config` as a *hint with a lifetime*: never a
prerequisite you set once, always something re-applied at session start —
and the first thing to check when a session dies for no visible reason.
(Same family as I3: a "persistent" setting that quietly isn't.)

### K13. A cached process satisfies a process check but not a foreground rule

`desktop-start` skipped launching Termux whenever a `com.termux` process
existed — reasonable, since starting it wipes `$TMPDIR`. But Android keeps
*cached* background processes: the PID was there while the app was invisible,
so `RunCommandService` was refused (background-start restriction, K4) and the
X server silently never launched. Recovery printed `X: DOWN` with no error
anywhere to explain it. **A PID says nothing about whether the app may start
a service.** Gate such a step on the thing actually needed — here "is X
down?" — instead of a proxy; that also made the wipe harmless, because a dead
X has no socket left to lose. Third variant of one family: K9 (name
matching), K10 (processes ≠ pixels), K13 (process ≠ state).

---

## J. What was cheap and what was expensive

| Phase | Wall time | Note |
|---|---|---|
| Device survey + gap analysis | ~15 min | `/proc/config.gz` is world-readable; no root needed |
| Restore image staging | ~12 min | do this **first** |
| `repo sync` | **~1 h 50 m** | ~50 min wasted on the 64 GB clone bundle (§A3) |
| Config canonicalization fight | ~10 min | 2 failed attempts |
| **Kernel compile** | **~5 min** | Ryzen 7 7700X, 16 threads — far cheaper than expected |
| Flash + boot | ~5 min | booted first try |
| Root (Magisk) | ~25 min | headless patch was quick; the su-policy fight was not (§F6) |
| Docker userland | ~35 min | six distinct problems (§F1–F7) |

Two things are worth internalizing:

**The kernel compile was the cheapest step of the whole project.** Time went to the source sync and to build-system traps, not compilation. Optimize for that: use `--no-clone-bundle`, and verify the built artifact early so a wasted cycle costs 5 minutes instead of an hour.

**The kernel was the hard prerequisite, not the hard work.** Getting `PID_NS` compiled in was one config line once the build system was understood. Making Docker actually *run* took six independent fixes — read-only `/`, FBE vs overlayfs, missing `resolv.conf`, an unreadable CA store, argument-mangling `su`, and cgroup v1/v2 split. None are documented anywhere as an Android/Docker issue; all are consequences of Android not being a normal Linux distribution.
