# Why the stock Pixel 8 kernel cannot run Docker

Every value here was measured on the device, not inferred. Reproduce any of it with the commands in §5.

---

## 1. The device as shipped

| Property | Value |
|---|---|
| Model / codename | Pixel 8 / `shiba` (kernel tree `shusky`, SoC platform `zuma`) |
| Android | 16 (SDK 36) |
| Build | `BP4A.260105.004.E1`, security patch 2026-01-05 |
| Fingerprint | `google/shiba/shiba:16/BP4A.260105.004.E1/14587043:user/release-keys` |
| Stock kernel | `6.1.145-android14-11-gc1de4747ac59-ab14219743` |
| Bootloader | `ripcurrent-16.4-14097582` |
| Baseband | `g5300i-250909-251024-B-14326967` |
| Active slot | `b` |
| Encryption | FBE (`ro.crypto.type=file`) |
| ABI | `arm64-v8a` |
| `/data` free | 189 GB of 229 GB |
| Storage | 256 GB KIOXIA `THGJFJT1E45BATPC` |
| First API level | 34 (shipped on Android 14) |

Already present on the device, so no need to supply them: `/system/bin/iptables`, `ip6tables`, `ip`, `unshare`, `nsenter`, `mount`, `losetup`, `tc`, `toybox`.

---

## 2. The gap: Docker's requirements vs the stock kernel

Requirements taken from Docker's own [`moby/contrib/check-config.sh`](https://raw.githubusercontent.com/moby/moby/master/contrib/check-config.sh); the kernel state read from `/proc/config.gz` on the device (`CONFIG_IKCONFIG_PROC=y`, so it is world-readable — no root needed). Full capture: [`reference/device-stock-6.1.145.config`](../reference/device-stock-6.1.145.config) (7,551 lines).

| Flag | Stock | Note |
|---|---|---|
| **`PID_NS`** | **`# is not set`** | **The blocker.** Compiled-in only. |
| **`IPC_NS`** | **absent** | Cannot be enabled alone — depends on `SYSVIPC`, also off |
| **`SYSVIPC`** | **`# is not set`** | Android uses Binder, not SysV IPC |
| **`CGROUP_DEVICE`** | `# is not set` | |
| **`BRIDGE_NETFILTER`** | `# is not set` | |
| **`NETFILTER_XT_MATCH_ADDRTYPE`** | `# is not set` | |
| **`NETFILTER_XT_MATCH_IPVS`** | absent | needs `IP_VS`, also off |
| **`IP6_NF_NAT`** | `# is not set` | |
| **`IP6_NF_TARGET_MASQUERADE`** | absent | |
| **`POSIX_MQUEUE`** | `# is not set` | needed to bind-mount `/dev/mqueue` |
| `NAMESPACES`, `NET_NS`, `UTS_NS` | `y` | |
| `VETH`, `BRIDGE` | `y` | already on — Android needs them for tethering |
| `OVERLAY_FS` | `y` | `overlay2` storage driver viable |
| `IP_NF_NAT`, `NF_NAT`, `IP_NF_TARGET_MASQUERADE`, `IP_NF_FILTER`, `IP_NF_MANGLE`, `IP_NF_RAW` | `y` | |
| `NF_CONNTRACK`, `NETFILTER_XT_MATCH_CONNTRACK`, `NETFILTER_XT_MARK` | `y` | |
| `CGROUPS`, `MEMCG`, `CPUSETS`, `CGROUP_FREEZER`, `CGROUP_SCHED`, `CGROUP_CPUACCT` | `y` | |
| `KEYS`, `SECCOMP`, `SECCOMP_FILTER` | `y` | |

**Only ten flags were missing, and nearly everything hard was already enabled.** `PID_NS` is simply the one that cannot be added at runtime — there is no module, no sysctl, and no root trick. `runc` cannot create a container without it.

### 2.1 Runtime proof, independent of any config file

```
$ adb shell ls /proc/self/ns/
cgroup  mnt  net  time  time_for_children  uts
```

No `pid`, no `ipc`, no `user`. That is the kernel itself confirming the config table above.

---

## 3. After the custom kernel — verified on the same device

```
$ adb shell uname -r
6.1.124-android14-11

$ adb shell ls /proc/self/ns/
cgroup  ipc  mnt  net  pid  pid_for_children  time  time_for_children  user  uts
```

| | Stock 6.1.145 | Custom 6.1.124 |
|---|---|---|
| `/proc/self/ns/pid` | ✗ | **✓** |
| `/proc/self/ns/ipc` | ✗ | **✓** |
| `/proc/self/ns/user` | ✗ | **✓** |
| All 11 required flags `=y` | ✗ (10 missing) | **✓** |
| Vendor-module ABI failures | — | **0** |
| Modules loaded | — | 319 |

Full capture of the built kernel's config: [`reference/built-kernel-6.1.124.config`](../reference/built-kernel-6.1.124.config).

---

## 4. Other measured facts that shape the userland work

| Finding | Measured | Consequence |
|---|---|---|
| cgroup layout | v2 at `/sys/fs/cgroup`, but `cgroup.controllers` is **empty**; v1 controllers live at `/dev/cpuctl`, `/dev/cpuset`, `/dev/blkio` | Docker's v2 driver finds no controllers. Mount a **separate** hierarchy — never remount Android's, which crashes `system_server`. |
| SELinux runtime toggle | `SECURITY_SELINUX_DEVELOP=y` | `setenforce 0` works |
| SELinux boot param | `SECURITY_SELINUX_BOOTPARAM` off | cannot disable from cmdline; runtime only |
| nftables | `NF_TABLES` off | Docker must use iptables-**legacy**, which is what `/system/bin/iptables` already is |
| Shell cgroups | `3:cpuset:/ 2:cpu:/ 1:blkio:/ 0::/system/uid_0/pid_7008` | confirms hybrid v1/v2 |
| `MEMCG_SWAP` | absent | **not** a gap — folded into `MEMCG` in kernel 6.1 |
| `xt_qtaguid` reboot bug | n/a | affects ≤ 4.9 kernels only; removed in 6.1 |

---

## 5. Reproducing this

```bash
# device identity
adb shell getprop ro.build.fingerprint
adb shell uname -a

# the two decisive checks — neither needs root
adb shell ls /proc/self/ns/
adb shell 'zcat /proc/config.gz' > device.config

# diff against Docker's own requirements
curl -sSO https://raw.githubusercontent.com/moby/moby/master/contrib/check-config.sh
grep -A20 'check_flags' check-config.sh        # the authoritative required list

# cgroup reality
adb shell cat /proc/mounts | grep cgroup
adb shell cat /sys/fs/cgroup/cgroup.controllers   # empty on stock Pixel
```

Beware: a defconfig recording nothing for a flag does **not** mean disabled — defconfigs only list deviations from Kconfig defaults. `/proc/config.gz` is the authority. See [lessons C5](00-lessons.md#c5-a-defconfigs-silence-is-not-a-no).
