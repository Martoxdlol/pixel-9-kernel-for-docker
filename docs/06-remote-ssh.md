# Remote access over SSH

**Status: working and persistent.** Dropbear listens on port 8022 with key-only authentication; Docker is usable from any machine on the LAN with no `adb` and no cable.

```
$ ssh pixelphone 'docker run --rm --net=host alpine uname -rm'
6.1.124-android14-11 aarch64
```

---

## 1. Why Dropbear rather than OpenSSH

- Single ~1.2 MB binary, cross-compiles cleanly with the NDK already present in the kernel tree.
- No OpenSSL, PAM or glibc dependencies — OpenSSH needs porting work on bionic.
- `dropbearmulti` also provides `scp` and `dbclient`.

Password authentication is **compiled out**, not merely disabled: bionic has no `crypt()`, so the build fails with `DROPBEAR_SVR_PASSWORD_AUTH requires crypt()` until it is turned off. The result is key-only auth by construction, which is what you want on a device reachable over the LAN.

---

## 2. Building it

On the Linux build host, reusing `prebuilts/ndk-r23` from the kernel tree:

```bash
curl -O https://matt.ucc.asn.au/dropbear/releases/dropbear-2026.94.tar.bz2
tar xjf dropbear-2026.94.tar.bz2 && cd dropbear-2026.94

cat > localoptions.h <<'EOF'
/* bionic has no crypt(); key-only auth, which is what we want anyway */
#define DROPBEAR_SVR_PASSWORD_AUTH 0
#define DROPBEAR_SVR_PAM_AUTH 0
#define DROPBEAR_CLI_PASSWORD_AUTH 0
EOF

NDK=~/shusky-kernel/prebuilts/ndk-r23
TC=$NDK/toolchains/llvm/prebuilt/linux-x86_64
export CC=$TC/bin/aarch64-linux-android29-clang
export AR=$TC/bin/llvm-ar RANLIB=$TC/bin/llvm-ranlib STRIP=$TC/bin/llvm-strip
export CFLAGS="-Os"
unset LDFLAGS                       # see §5.1

./configure --host=aarch64-linux-android \
  --disable-zlib --disable-syslog --disable-lastlog \
  --disable-utmp --disable-utmpx --disable-wtmp --disable-wtmpx \
  --disable-pututline --disable-pututxline --disable-loginfunc

make -j"$(nproc)" PROGRAMS="dropbear dropbearkey dbclient scp" MULTI=1
$STRIP dropbearmulti
```

Expected result — note **dynamically linked**, not static:

```
dropbearmulti: ELF 64-bit LSB pie executable, ARM aarch64, dynamically linked,
               interpreter /system/bin/linker64, stripped        (1.2 MB)
```

---

## 3. Installing on the device

```bash
adb push dropbearmulti /data/local/tmp/
cat ~/.ssh/id_ed25519_pixelbuild.pub ~/.ssh/id_ed25519.pub > authorized_keys
adb push authorized_keys /data/local/tmp/

adb shell su -c '
  mkdir -p /data/ssh/bin
  cp /data/local/tmp/dropbearmulti /data/ssh/bin/ && chmod 755 /data/ssh/bin/dropbearmulti
  cd /data/ssh/bin && for l in dropbear dropbearkey dbclient scp; do ln -sf dropbearmulti $l; done
  cp /data/local/tmp/authorized_keys /data/ssh/authorized_keys
  chown -R 0:0 /data/ssh; chmod 700 /data/ssh /data/ssh/bin; chmod 600 /data/ssh/authorized_keys
  /data/ssh/bin/dropbearkey -t ed25519 -f /data/ssh/dropbear_ed25519_host_key
'
```

Layout:

| Path | Purpose | Persistent |
|---|---|---|
| `/data/ssh/bin/dropbearmulti` | the binary (+ symlinks) | yes |
| `/data/ssh/dropbear_ed25519_host_key` | host key | yes |
| `/data/ssh/authorized_keys` | master copy | yes |
| `/data/ssh/dropbear.log` | log | yes |
| **`/debug_ramdisk/ssh/authorized_keys`** | the copy Dropbear actually reads | **no — tmpfs, recreated each boot** |

---

## 4. ⚠️ The authorized_keys location problem

The obvious setup fails:

```
/data must be owned by user or root, and not writable by group or others
Exit before auth: (user 'root', 0 fails)
```

Dropbear walks **up the whole parent chain** of the `authorized_keys` file and requires every directory to be owned by root (or the login user) and not group/other writable. Android's directories:

| Path | Owner | Mode | Usable |
|---|---|---|---|
| `/` | root:root | `drwxr-xr-x` | ✅ |
| `/data` | **system:system** | `drwxrwx--x` | ❌ owner not root, group-writable |
| `/tmp` | **shell:shell** | `drwxrwx--x` | ❌ |
| `/data/adb`, `/data/ssh` | root:root | `drwx------` | ❌ — parent `/data` still fails |
| **`/debug_ramdisk`** | root:root | `drwx--x--x` | ✅ |

**Nothing under `/data` can ever work**, regardless of its own permissions. The only writable root-owned directory directly beneath `/` is `/debug_ramdisk` (Magisk's tmpfs).

So the runtime copy lives at `/debug_ramdisk/ssh/authorized_keys` and is recreated from `/data/ssh/authorized_keys` on every boot by the module's `service.sh`. Dropbear is pointed at it with **`-D /debug_ramdisk/ssh`** (`-D` = "Directory containing authorized_keys file", available since the option was added upstream — no source patching needed).

**To add or revoke a key**, edit `/data/ssh/authorized_keys` and either reboot or re-copy it to `/debug_ramdisk/ssh/` and restart Dropbear.

---

## 5. Other gotchas

### 5.1 `-static` produces a binary that segfaults

`LDFLAGS="-static -fPIE -pie"` builds and links fine, but `dropbearkey` dies instantly with **`Segmentation fault`**. Static linking against bionic is not the supported path on Android — link **dynamically** against the on-device bionic (`interpreter /system/bin/linker64`), which is how Android binaries normally work.

Also: `configure` bakes `LDFLAGS` into the generated `Makefile`. Changing the environment and re-running `make` is **not** enough — `file` still reported `static-pie linked` until `configure` was re-run with `LDFLAGS` unset.

### 5.2 There is no `-E` flag

Syslog is compiled out, so Dropbear always logs to stderr and `-E` does not exist. Passing it makes Dropbear print its usage and exit — which looks like a crash in a log tail. Redirect stderr to a file instead.

### 5.3 Port and root login

Port **8022** rather than 22 — arbitrary but conventional on Android and avoids colliding with anything privileged. Root login is allowed (that is the point; Docker needs root). `-w` would disallow it.

---

## 6. Persistence

Handled by the same Magisk module as Docker, `/data/adb/modules/dockerhost/service.sh` ([`scripts/device/service.sh`](../scripts/device/service.sh)):

```sh
if [ -x /data/ssh/bin/dropbear ]; then
  mkdir -p /debug_ramdisk/ssh
  cp /data/ssh/authorized_keys /debug_ramdisk/ssh/authorized_keys
  chown -R 0:0 /debug_ramdisk/ssh
  chmod 700 /debug_ramdisk/ssh
  chmod 600 /debug_ramdisk/ssh/authorized_keys
  /data/ssh/bin/dropbear -p 8022 \
    -r /data/ssh/dropbear_ed25519_host_key \
    -D /debug_ramdisk/ssh \
    -P /data/ssh/dropbear.pid >> /data/ssh/dropbear.log 2>&1 &
fi
```

Verified after a reboot with nothing run by hand.

---

## 7. Client setup

`~/.ssh/config` on the Mac:

```
Host pixelphone
  HostName 192.168.68.67
  User root
  Port 8022
  IdentityFile ~/.ssh/id_ed25519_pixelbuild
  IdentitiesOnly yes
  ServerAliveInterval 30
```

Then:

```bash
ssh pixelphone
ssh pixelphone 'docker ps'
ssh pixelphone 'docker run --rm --net=host alpine uname -rm'
```

Verified remotely after reboot:

```
host    : Pixel 8 (shiba)      user   : root
kernel  : 6.1.124-android14-11 selinux: Permissive
docker  : 29.7.2               images : alpine:latest hello-world:latest
in-container: PID1=sh pidns=pid:[4026536998] kernel=6.1.124-android14-11
```

### 7.1 The IP address will change

`192.168.68.67` came from DHCP. Give the phone a **static DHCP lease** on the router, or find it again with:

```bash
adb shell ip -4 addr show wlan0 | grep inet
```

### 7.2 Wi-Fi sleep

Android may drop Wi-Fi when the screen is off and the device is idle, which kills long-lived SSH sessions. Keep the phone on the charger (it stays associated while charging), or set **Developer options → Stay awake**. `ServerAliveInterval 30` in the client config helps sessions survive brief interruptions.

---

## 8. Security notes

- **Key-only auth**, enforced at compile time — passwords are not merely disabled, the code is absent.
- **Root login over the LAN.** Anyone with a key gets full root on the phone. Keep `authorized_keys` tight.
- **SELinux is permissive** on this device for Docker, so SSH sessions run unconfined.
- Port 8022 is exposed to the whole LAN. Restrict at the router if the network is not trusted; Dropbear's `-l <interface>` can bind to a single interface.
