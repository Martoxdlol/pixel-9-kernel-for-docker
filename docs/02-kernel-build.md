# Building a Docker-capable kernel for Pixel 8 (`shiba`)

Result achieved: `6.1.124-android14-11` with all 21 Docker flags, 0 vendor-module ABI failures, boots on the device.

**Compile time was ~5 minutes** on a Ryzen 7 7700X. Essentially all the difficulty is in the build system's traps, not the compilation.

---

## 1. Build host requirements

- **Linux x86_64.** The toolchain prebuilts in this manifest are x86_64 only; macOS cannot build this.
- **~150 GB free.** 100 GB is the floor. Peak observed: 130 GB.
- **16 GB RAM minimum**, 32 GB comfortable (Bazel).
- No root needed. Kleaf is hermetic — Clang, bison, flex, lz4 all come from `prebuilts/`. `repo` installs to `~/bin`.

Reference host used: Zorin OS 17.3 (Ubuntu 22.04 base), Ryzen 7 7700X / 16 threads, 30 GB RAM.

---

## 2. Sync the source

```bash
mkdir shusky-kernel && cd shusky-kernel
repo init -u https://android.googlesource.com/kernel/manifest \
          -b android-gs-shusky-6.1-android16
repo sync --no-clone-bundle -c --no-tags -j8
```

### ⚠️ `--no-clone-bundle` is not optional

Without it, `repo` bootstraps from `clone.bundle` files containing **all branches and all tags**, overriding `-c --no-tags`. For `platform/prebuilts/clang/host/linux-x86` that bundle is **64 GB**, unpacking toward a **128 GB peak** — for one prebuilt repo. With the flag, the same project fetches ~16–20 GB.

`repo sync` has no `--depth` flag; only `repo init` does.

Run a disk guard during the sync ([`scripts/diskguard.sh`](../scripts/diskguard.sh)) — filling the root filesystem of a workstation is worse than a failed build.

Expect the sync to dominate wall-clock: **~1 h 50 m** here, versus 5 minutes to compile.

---

## 3. Apply the kernel configs

**Fastest path — use the known-good canonical defconfig from this repo:**

```bash
cp reference/gki_defconfig.docker.canonical aosp/arch/arm64/configs/gki_defconfig
```

That file is already `savedefconfig`-canonical, so it passes Kleaf's check (§5.2) on the first try.

### 3.1 The tree to edit is `aosp/`, not `common/`

`private/devices/google/shusky/BUILD.bazel` declares `base_kernel = "//common:kernel_aarch64"`, and a top-level `common/` directory exists — but it holds **three symlinks and no source**. `//common` is an alias package resolving to `@//aosp` via a `kernel_package` string flag. `repo list` shows exactly one kernel project: `aosp : kernel/common`. Details in [lessons A4](00-lessons.md#a4-common-is-an-alias-package-not-a-kernel-tree).

### 3.2 The flags

Required (all measured missing on stock — see [01-kernel-analysis.md](01-kernel-analysis.md)):

```
CONFIG_PID_NS=y
CONFIG_SYSVIPC=y                    # prerequisite for IPC_NS
CONFIG_IPC_NS=y
CONFIG_CGROUP_DEVICE=y
CONFIG_BRIDGE_NETFILTER=y
CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y
CONFIG_IP_VS=y                      # prerequisite for XT_MATCH_IPVS
CONFIG_NETFILTER_XT_MATCH_IPVS=y
CONFIG_IP6_NF_NAT=y
CONFIG_IP6_NF_TARGET_MASQUERADE=y
CONFIG_POSIX_MQUEUE=y
```

Recommended:

```
CONFIG_CGROUP_PIDS=y        # pids controller under cgroup v2
CONFIG_CFS_BANDWIDTH=y      # required for --cpus / cpu quota
CONFIG_USER_NS=y            # userns-remap, rootless
CONFIG_NET_CLS_CGROUP=y
CONFIG_VXLAN=y              # overlay networks
CONFIG_MACVLAN=y
CONFIG_IPVLAN=y
CONFIG_BRIDGE_VLAN_FILTERING=y
CONFIG_HUGETLBFS=y
CONFIG_CHECKPOINT_RESTORE=y # docker checkpoint
```

**Docker Swarm additionally needs the IPVS sub-options** (added in a second
build — see [07-dokploy.md](07-dokploy.md) §7). `CONFIG_IP_VS=y` alone is a trap:
the core compiles in and `/proc/net/ip_vs` appears, but it cannot handle TCP or
schedule anything, so Swarm virtual IPs resolve and then refuse connections.

```
CONFIG_IP_VS_PROTO_TCP=y
CONFIG_IP_VS_PROTO_UDP=y
CONFIG_IP_VS_RR=y          # the scheduler Swarm actually uses
CONFIG_IP_VS_WRR=y
CONFIG_IP_VS_SH=y
CONFIG_IP_VS_LC=y
CONFIG_IP_VS_NFCT=y        # provides /proc/sys/net/ipv4/vs/conntrack
```

`reference/gki_defconfig.docker.canonical` already contains all of these.

To regenerate from scratch instead, [`scripts/apply-docker-configs.sh`](../scripts/apply-docker-configs.sh) strips any prior definition, appends all 21, and self-checks — then canonicalize per §5.2.

---

## 4. Build

```bash
tools/bazel run \
  --config=stamp \
  --config=shusky \
  --config=use_source_tree_aosp \
  --config=no_download_gki_fips140 \
  //private/devices/google/shusky:zuma_shusky_dist
```

Output: `out/shusky/dist/`. Or use [`scripts/build-pipeline.sh`](../scripts/build-pipeline.sh), which gates on the generated `.config` before compiling.

### Do NOT use `build_shusky.sh`

Two independent reasons:

1. It omits `--config=use_source_tree_aosp` (§5.1) — fatal.
2. It ends in `exec tools/bazel run … TARGET "$@"`, so any flag you pass the *script* lands **after** the target, where bazel treats it as a run argument and silently ignores it as a build flag.

---

## 5. The six traps

### 5.1 ⚠️ `--use_prebuilt_gki=true` is the global default

`private/devices/google/common/device.bazelrc:14` sets it for **every** build, so the GKI kernel is downloaded as a stock prebuilt (build `13202960`) and your defconfig is silently discarded. The build succeeds and nothing warns you. Hence `--config=use_source_tree_aosp`, which sets `--kernel_package=@//aosp`, `--use_prebuilt_gki=false`, `--use_signed_prebuilts=false`.

### 5.2 Kleaf requires a canonical defconfig

```
ERROR: savedefconfig does not match aosp/arch/arm64/configs/gki_defconfig
```

`build/kernel/_setup_env.sh:285-299` generates `.config`, runs `make savedefconfig`, and diffs. Appending at the end always fails. The documented fix (`tools/bazel run <build>_config -- savedefconfig`) **fails the same check first**.

Escape: the check prints the canonical form as a diff to stderr. Extract and apply it —

```bash
tools/bazel build --config=stamp --config=use_source_tree_aosp \
  //aosp:kernel_aarch64_config > /tmp/cfg.log 2>&1
awk '/^--- .*gki_defconfig/{if(!s){f=1;s=1}} /^ERROR: savedefconfig does not match/{f=0} f' \
  /tmp/cfg.log > /tmp/defconfig.patch
patch aosp/arch/arm64/configs/gki_defconfig < /tmp/defconfig.patch
```

Preserved here as [`reference/savedefconfig-canonicalization.patch`](../reference/savedefconfig-canonicalization.patch).

### 5.3 `PID_NS` and `IPC_NS` vanish from the canonical defconfig — correctly

`savedefconfig` omits anything at its Kconfig default. Deleting `# CONFIG_PID_NS is not set` makes `PID_NS` default to `y` under `NAMESPACES=y`; same for `IPC_NS` under `SYSVIPC=y`. So 21 requested flags produce only 19 lines.

**Never validate by grepping the defconfig.** Validate the generated config:

```bash
grep -E '^CONFIG_(PID_NS|IPC_NS|SYSVIPC)=' \
  bazel-bin/aosp/kernel_aarch64_config/out_dir/.config
```

### 5.4 Prebuilt `fips140.ko` breaks against a changed ABI

`--download_prebuilt_gki_fips140=true` is the default and pulls `@gki_prebuilt_fips140//fips140.ko`, built against the *unmodified* GKI ABI. Disable with `--config=no_download_gki_fips140`. It supplies FIPS 140-3 certified crypto for compliance only; in-kernel crypto is unaffected. (`ufs-pixel-fips140.ko` is a different, source-built module and legitimately stays.)

### 5.5 KMI strict mode — active, but it passed

`kmi_symbol_list_strict_mode` is **computed** in `common_kernels.bzl` from whether `aosp/android/abi_gki_aarch64*` exists (it does), not settable from the command line. There is no `--nokmi_symbol_list_strict_mode`.

It passed here: we only *add* configs, and `trim_nonlisted_kmi` removes newly-exported-but-unlisted symbols, so the KMI still matched 1-to-1. Also, `:dist` does not depend on `:kernel_abi`, so no full ABI/STG comparison runs at all.

If it ever fails, set `"kmi_symbol_list_strict_mode": False` at both occurrences (~line 163 and ~line 440) in `build/kernel/kleaf/common_kernels.bzl`, rather than deleting the symbol lists (which would also disable trimming).

### 5.6 The published source is older than the shipped kernel

`aosp/` is pinned at **6.1.124, HEAD 2025-03-15**; the device shipped **6.1.145**. Google builds shipping GKI separately and injects it as the §5.1 prebuilt, so in-manifest source lags ~21 stable releases. Building from source **downgrades** the patchlevel.

Accepted: same `android14` KMI, and every vendor module is rebuilt against it (`vermagic: 6.1.124-android14-11`). Measured outcome — **0 ABI failures, 319 modules loaded**. No newer shiba GKI source exists.

---

## 6. Verify the build before flashing

Never trust the defconfig or the build log; read the config embedded in the **built kernel** (`CONFIG_IKCONFIG=y`).

```bash
aosp/scripts/extract-ikconfig out/shusky/dist/Image | grep CONFIG_PID_NS
```

[`scripts/verify-build.sh`](../scripts/verify-build.sh) automates this and writes `verify.pass` / `verify.fail`.

Full chain of custody proving the flashed `boot.img` contains the verified kernel:

```bash
export PATH="$PWD/prebuilts/kernel-build-tools/linux-x86/bin:$PATH"   # hermetic lz4

# 1. the Image carries the flags
aosp/scripts/extract-ikconfig out/shusky/dist/Image | grep -c '^CONFIG_PID_NS=y'

# 2. Image.lz4 decompresses to exactly that Image
lz4 -d -f out/shusky/dist/Image.lz4 /tmp/Image.chk
sha256sum out/shusky/dist/Image /tmp/Image.chk

# 3. boot.img embeds Image.lz4 verbatim at offset 4096
cmp -n "$(stat -c%s out/shusky/dist/Image.lz4)" -i 4096:0 \
    out/shusky/dist/boot.img out/shusky/dist/Image.lz4 && echo "payload identical"
```

`extract-ikconfig` on `boot.img` directly returns 0 lines — its kernel is lz4-compressed and system `lz4` is often absent. Use `Image`, or the hermetic `lz4` above.

Also confirm module/kernel consistency and that the prebuilt was excluded:

```bash
modinfo out/shusky/dist/logbuffer.ko | grep vermagic   # 6.1.124-android14-11
ls out/shusky/dist/ | grep -x 'fips140.ko'             # expect no match
```

Then flash: [03-flashing.md](03-flashing.md).
