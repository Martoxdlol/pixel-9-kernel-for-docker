# A Linux desktop on the phone — Termux:X11, virgl GPU, Plasma 6, Chromium

The goal: run desktop Linux software on the Pixel 8, displayed on the external
monitor, with GPU acceleration. The result: **KDE Plasma 6.7.4 and Chromium
133 running natively under Termux, drawn through Termux:X11, with OpenGL
accelerated on the Mali-G715** via a virgl/ANGLE bridge. Docker was tried
first and retired for this job — see §1 for why.

Daily driver command (everything below §3 is one-time setup):

```bash
ssh pixelphone /data/local/tmp/desktop-start
```

---

## 1. Why Termux and not Docker

The GPU decides. Android's userspace is **Bionic**; every Docker container is
**glibc**. The Mali driver blob (`/vendor/lib64/egl/libGLES_mali.so`) is a
Bionic library — a glibc process cannot load it, ever. That is an ABI wall,
not a permissions problem (`/dev/mali0` is even world-writable).

| | Termux | Docker |
|---|---|---|
| libc | Bionic (native Android process) | glibc |
| GPU | **yes** — virgl bridge works | no — needs a patched Mesa nobody ships |
| Isolation | none (ordinary app, uid 10297) | real namespaces |
| Package universe | Termux repos (surprisingly good: Plasma 6.7, Chromium, MATE, LXQt) | all of Debian/Ubuntu |

The bridge: `virgl_test_server_android` runs as a **native Android process**
(where the Mali blob loads happily, via ANGLE) and listens on a Unix socket.
Linux GL clients use Mesa's `virpipe` Gallium driver and send GL commands over
that socket. No kernel changes — the vtest transport is pure userspace, so
`CONFIG_DRM_VIRTIO_GPU` being absent does not matter.

Verified result:

```
$ GALLIUM_DRIVER=virpipe glxinfo -B
Device: virgl (ANGLE (ARM, Mali-G715, OpenGL ES 3.2 v1.r54p1...))
Accelerated: yes
```

**Ceiling** (measured with `glxinfo -B`, 2026-08-14): desktop **GL 2.1 /
GLSL 1.20**, native **GLES 3.1**. Never set `MESA_GL_VERSION_OVERRIDE` —
Mesa then advertises what the backend cannot compile and every GTK/Chromium
glyph renders as a grey box (tofu), while images stay fine. It looks like a
font problem; it is a GL problem.

A Docker desktop *does* work software-rendered (Debian + XFCE was verified
end-to-end) and is not documented further here; the two traps it exposed are
recorded in [00-lessons §K](00-lessons.md) (the Vulkan-loader deadlock, and
Android having no `/dev/shm`, which `--ipc=host` requires).

## 2. One-time install

### 2.1 The two APKs

Both from GitHub (Play Store has neither), installed over SSH. The
**sharedUid** X11 variant is required — both apps must share uid 10297.

```bash
# on the workstation
curl -sLo termux.apk 'https://github.com/termux/termux-app/releases/download/v0.118.3/termux-app_v0.118.3%2Bgithub-debug_arm64-v8a.apk'
curl -sLo termux-x11.apk 'https://github.com/termux/termux-x11/releases/download/nightly/termux-x11-universal-sharedUid-debug.apk'
ssh pixelphone 'cat > /data/local/tmp/termux.apk'      < termux.apk
ssh pixelphone 'cat > /data/local/tmp/termux-x11.apk'  < termux-x11.apk
```

Play Protect blocks sideloads (`INSTALL_FAILED_VERIFICATION_FAILURE`).
Disable, install, **restore**:

```bash
settings put global package_verifier_user_consent -1
pm install -r /data/local/tmp/termux.apk        # Success
pm install -r /data/local/tmp/termux-x11.apk    # Success
settings put global package_verifier_user_consent 1
```

⚠️ `scp` does not work against Dropbear (no sftp-server) — pipe through
`ssh 'cat > file'` instead.

### 2.2 First launch — the screen must be awake

Termux extracts its bootstrap on first launch. If the device is dozing,
Android classifies the app as background, refuses its `startService()`, and
it crashes before extracting anything
(`BackgroundServiceStartNotAllowedException`):

```bash
input keyevent KEYCODE_WAKEUP
am start -n com.termux/.app.TermuxActivity     # wait ~15 s; then
ls /data/data/com.termux/files/usr/bin | wc -l # ~389 = bootstrap done
```

Also disable the phantom-process killer or Android culls desktop sessions:

```bash
settings put global settings_enable_monitor_phantom_procs false
device_config put activity_manager max_phantom_processes 2147483647
```

`settings` persists across reboots. **`device_config` does not persist at
all** — it was found back at `null` after ~43 h of uptime *with no reboot*,
because DeviceConfig is server-synced (Phenotype) and any sync resets it.
When it reverts the phantom-process killer returns and starts culling the
desktop. `desktop-start` re-applies it on every run, so a session that dies
for no visible reason is worth checking against:

```bash
ssh pixelphone 'device_config get activity_manager max_phantom_processes'
```

`null` means the guard is gone. Re-running `desktop-start` restores both the
guard and the session.

### 2.3 Running Termux commands as root: the `tmx` wrapper

Termux binaries must run as uid 10297 **with supplementary group 3003
(inet)** — without it, DNS fails (`Something wicked happened resolving`).
MagiskSU supports `-G`:

```sh
# /data/local/tmp/tmx
#!/system/bin/sh
P=/data/data/com.termux/files/usr
exec /debug_ramdisk/su -g 10297 -G 3003 10297 -c "export PREFIX=$P HOME=$P/../home PATH=$P/bin:/system/bin LD_LIBRARY_PATH=$P/lib TMPDIR=$P/tmp LANG=en_US.UTF-8 DEBIAN_FRONTEND=noninteractive; $*"
```

Termux's `apt` refuses to run as root outright — the uid drop is mandatory,
not cosmetic.

### 2.4 Packages

```bash
/data/local/tmp/tmx "apt-get update && apt-get install -y x11-repo tur-repo"
/data/local/tmp/tmx "apt-get update && apt-get install -y \
  termux-x11-nightly virglrenderer-android \
  plasma-desktop plasma-workspace konsole dolphin \
  xorg-setxkbmap xkeyboard-config wmctrl xdotool xorg-xprop xorg-xev"
/data/local/tmp/tmx "apt-get install -y --allow-downgrades chromium=133.0.6943.141"
```

Chromium **must** be 133 from TUR, pinned — see §5. The pin lives at
`$PREFIX/etc/apt/preferences.d/chromium-pin` (`Pin: version 133.*`,
priority 1001).

Chromium's GPU flags are a needle threaded twice — every launch path must
carry exactly:

```
--no-sandbox --disable-dev-shm-usage \
--use-angle=gl --disable-gpu-rasterization --disable-gpu-compositing
```

- `--use-angle=gl` + `GALLIUM_DRIVER=virpipe` in the environment → WebGL
  runs on the real Mali through virgl. **Never `--disable-gpu`**: it kills
  WebGL outright — the GPU process segfaults (`exit_code=11`, software
  SwiftShader crash) and game canvases render blank grey while the DOM
  around them is fine (krunker.io was the reproducer).
- `--disable-gpu-rasterization --disable-gpu-compositing` → page text stays
  CPU-rendered; GPU raster through virgl is the tofu bug (§1).

The three `Exec=` lines in `$PREFIX/share/applications/chromium.desktop`
must carry the same flags, or panel/krunner launches regress — verify with
`grep '^Exec' $PREFIX/share/applications/chromium.desktop` and re-patch
after **any** chromium reinstall (dpkg rewrites the file; the env var comes
free there because Plasma's own environment exports `GALLIUM_DRIVER`).

If a fresh install hits `dpkg` errors on ffmpeg/pipewire with
`cannot locate symbol` — that is package skew between install batches; the
fix is Termux's own: `apt-get upgrade -y`.

GNOME does not exist in Termux (needs systemd/logind). Plasma 6.7,
Cinnamon 6.6, MATE 1.28, LXQt 2.3 and XFCE 4.20 all do.

### 2.5 Termux:X11 configuration — use the broadcast receiver

Two settings matter, and **how** they are set matters more:

```bash
# allow-external-apps, needed for RunCommandService
echo "allow-external-apps=true" > /data/data/com.termux/files/home/.termux/termux.properties
pm grant com.termux com.termux.permission.RUN_COMMAND
pm grant com.termux    android.permission.POST_NOTIFICATIONS
pm grant com.termux.x11 android.permission.POST_NOTIFICATIONS

# Gboard sends composing text, not key events; this forces char-based input
am broadcast -n com.termux.x11/.LoriePreferences\$Receiver --es enforceCharBasedInput true
# list all preferences and current values:
am broadcast -n com.termux.x11/.LoriePreferences\$Receiver --es list dummy
```

Three traps, all verified the hard way:

1. **Editing `shared_prefs/*.xml` directly does not stick** — Android's
   SharedPreferences cache rewrites the file from memory. The receiver is
   the real API.
2. **`--ez` (boolean extra) replies `result=2, "Done"` and changes
   nothing.** Only the string form `--es <name> <value>` applies. A success
   message that isn't one.
3. **`am force-stop com.termux.x11` kills the X server too** (same package),
   taking the whole session down. To restart just the frontend, kill the
   activity PID: `ps -A -o PID,NAME | awk '$2=="com.termux.x11"{print $1}'`.
   Preference changes need a frontend restart to rebuild the input
   connection.

## 3. Daily start and reboot recovery

Everything below survives a reboot: packages, the apt pin, `settings`
globals, Termux:X11 preferences, granted permissions, launcher patches.
What does not: every process, every socket in `$PREFIX/tmp`, and
`device_config` — the last of which can lapse *without* a reboot (§2.2),
taking the running session with it. So after a reboot, **or any time the
desktop is gone**:

```bash
ssh pixelphone /data/local/tmp/desktop-start
```

(repo copy: [scripts/device/desktop-start](../scripts/device/desktop-start) —
reinstall with the one-liner in its header if `/data/local/tmp` was wiped).
It is idempotent and prints five UP/DOWN lines. The ordering inside it is
load-bearing:

1. **Wake the screen** (dozing = background = Termux dies on launch)
2. **Termux app first** — it wipes `$PREFIX/tmp` on start, destroying any
   sockets created earlier
3. **X server via `RunCommandService`** — `app_process` under Magisk `su`
   exits 0 silently (wrong context), even for `--help`; only the real app
   context works
4. **virgl after the tmp wipe, without Termux's `LD_LIBRARY_PATH`** — its
   `liblzma` shadows the system one, `libunwindstack` fails to resolve
   `Xzs_Construct`, `libEGL.so` never loads, and the server then accepts and
   drops every GL client (`ECONNRESET`). The fatal log signature is
   `Couldn't open libEGL.so`; a healthy log still chatters (client
   connects, ANGLE warnings)
5. **Plasma, then `kwin_x11 --replace` with `KWIN_COMPOSE=N`** — KWin cannot
   get a GL context through virgl (`Invalid QOpenGLContext`), and if left to
   fail on its own it half-lives: panel draws, but windows are unmanaged, so
   focus breaks and every keyboard looks dead
6. **Chromium 133** with `GALLIUM_DRIVER=virpipe` and the flag needle from
   §2: `--use-angle=gl` (hardware WebGL) plus `--disable-gpu-rasterization
   --disable-gpu-compositing` (no tofu) — never `--disable-gpu` (dead WebGL)
   and no GL version override

Docker, Dokploy, Frigate and Traefik are entirely independent of all of
this — their boot path is `service.sh` (Magisk), and none of the desktop
work touches it.

## 4. Input: what was actually wrong

The on-screen keyboard produced nothing, in anything. The final diagnosis
was **two independent problems stacked**, and the debugging matrix that
separated them is worth keeping:

| Test | Path exercised | Result |
|---|---|---|
| `xev` + `input text` | Android → frontend → X → core client | ✅ correct keysyms |
| `xdotool type` → xev | XTEST inside X → core client | ✅ |
| `xdotool type` → xfce4-terminal | XTEST → GTK3 client | ✅ |
| `xdotool type` → Konsole | XTEST → Qt6 client | ✅ |
| `xdotool type` → Chromium 149 | XTEST → XI2-keyboard client | ❌ nothing, focus verified |
| `xdotool type` → Chromium 133 | XTEST → core-keyboard client | ✅ **typed** |

Problem 1 — **Gboard composes instead of committing**: keystrokes pile up in
the suggestion strip, nothing reaches X. Fix: `enforceCharBasedInput=true`
(§2.5), which makes the app request character events.

Problem 2 — **Chromium ≥140 reads the keyboard via XInput2 key events**
([chromium #412608405](https://issues.chromium.org/issues/412608405));
termux-x11's X server delivers XI2 for the **pointer only**. Signature:
mouse works everywhere, typing dead only in Chromium, while GTK/Qt (core
key events) are fine. No Chromium flag disables it in 149 (no feature-name
string in the binary). Fix: **Chromium 133 from TUR + apt pin**.

Unpin when termux-x11 ships XI2 keyboard events — test with
`xdotool type` into a newer Chromium's omnibox before trusting it.

## 5. Current state, limits, rollback

| Component | State |
|---|---|
| Desktop | Plasma 6.7.4, native Termux, on the monitor |
| GPU | `Accelerated: yes` (Mali-G715) for GL apps; ceiling GL 2.1/GLSL 1.20, GLES 3.1 |
| KWin compositing | software (`KWIN_COMPOSE=N`) — cosmetic loss only |
| Chromium | 133 pinned; CPU raster/compositing + hardware WebGL1 (`--use-angle=gl`); typing verified via XTEST injection |
| WebGL | krunker.io renders (WebGL1, hardware); first heavy load ≈2 min — shaders compile over the vtest socket, a moving spinner is progress |
| Gboard | default IME restored; char-based input on |
| Unexpected Keyboard | installed but disabled (`pm uninstall juloo.keyboard2` to remove) |
| Mouse speed | `settings put system pointer_speed -6` (range -7…7, system-wide) |
| Old Chromium 149 profile | `~/.config/chromium-149.bak` (was empty of user data) |

Open items: user-typed Gboard input awaits final confirmation (every
injected path passes); real Google Chrome exists for ARM64 Linux since
Aug 2026 but is glibc-only → container-only → no GPU and no reason while
Chromium works; Widevine DRM is absent from Termux Chromium; **WebGL2 is
unavailable** — Chromium logs `ES3 is blocklisted/disabled/unsupported by
driver` because ANGLE-on-GL over virpipe's GL 2.1 cannot emulate ES3; the
untested candidate is `--use-angle=gles` against Mesa's native GLES 3.1.

The phone runs all of this **plus** the Docker/Frigate stack at load ~3.
Expect occasional SSH timeouts while the desktop is busy; the session
survives them.
