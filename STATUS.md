# Current status

**Last updated:** 2026-08-16, after publishing Frigate to the internet through a Cloudflare Tunnel — no port forwarding, authenticated origin only, and one Android trap on the way (a container running as a non-root uid has no network at all).

**Project goal achieved.** Docker 29.7.2 runs natively on the Pixel 8 with real containers on the phone's own kernel, and is driveable remotely over SSH.

---

## Verified end to end ✅

| Milestone | Evidence |
|---|---|
| Stock kernel proven incapable | `# CONFIG_PID_NS is not set`; `/proc/self/ns/` had no `pid`/`ipc`/`user` |
| Bootloader unlocked | `fastboot getvar unlocked` → `yes` |
| Recovery staged + verified | factory + OTA `SHA256 OK`; 7/7 Tier 1 images byte-identical |
| Kernel built | `6.1.124-android14-11`, compile ~5 min |
| Built artifact verified **before** flashing | `extract-ikconfig(Image)` 11/11 flags; `boot.img[4096:]` ≡ `Image.lz4` |
| Flashed and booted | slot `b`, first attempt, no rollback needed |
| Vendor modules intact | **0** ABI failures in `dmesg`, **319** modules loaded, Wi-Fi + cellular confirmed |
| Root | Magisk 30.7, `init_boot` patched headlessly, `uid=0(root) … context=u:r:magisk:s0` |
| **Docker daemon** | 29.7.2, `cgroupfs` driver, cgroup **v2**, 9 CPUs, 7.395 GiB |
| **Real containers** | container `PID1=sh` in `pid:[4026536998]` vs host `init` in `pid:[4026531836]` |
| Images pull over the network | `hello-world`, `alpine:3.24.1` |
| Survives reboot unattended | verified twice — DNS, autostart, SELinux, images all persist |
| `docker` as plain shell user | `server=29.7.2 client=29.7.2` with no `su` typed |
| Auto-OTA disabled | `ota_disable_automatic_update` → `1` |
| **SSH server** | Dropbear 2026.94, port 8022, key-only, autostarts |
| **Docker driven remotely over SSH** | verified after reboot, no adb/cable |
| **Container bridge networking** | full internet from containers (`apk add` works) |
| **Docker Swarm** | manager active, overlay networks, services schedule |
| **Dokploy** | `http://192.168.68.67:3000` → HTTP 200, container healthy |
| **Swarm VIPs** | working — IPVS `FWM … rr → Masq` programmed; needed a kernel rebuild **and** a custom iptables |
| **Whole stack after reboot** | unattended: `rules=6  dokploy:1/1  postgres:1/1  ui=200` in ~4 min |
| **Traefik** | `dokploy-traefik` on :80/:443 → 404 with no route, as expected (needed the socket-path fix) |
| **Exec-root cleared at boot** | whole `/data/docker/run` wiped, not just `containerd/` — stale `runtime-runc/` had been killing Traefik on every reboot, silently |
| **First app deployed** | Frigate 0.17 `healthy`, UI 200 on :5000 and :8971 — needed a `/config` volume ([07 §9a](docs/07-dokploy.md#9a-deploying-an-app-through-dokploy--worked-example-frigate)) |
| **Desktop mode on external monitor** | 2560x1600 workspace, correct aspect, cutout hidden, 3-button nav ([08](docs/08-desktop-display.md)) |
| **Recording to Android storage** | Frigate writes to `/storage/emulated/0/Frigate/recordings/…` via a bind mount of `/data/media/0/Frigate` — visible in Android, filenames intact, correct `media_rw` label ([07 §9a](docs/07-dokploy.md#9a-deploying-an-app-through-dokploy--worked-example-frigate)) |
| **Linux desktop on the monitor** | KDE Plasma 6.7.4 native in Termux via Termux:X11, one-command bring-up (`/data/local/tmp/desktop-start`) ([09](docs/09-termux-desktop.md)) |
| **GPU acceleration for Linux GL** | `glxinfo`: `virgl (ANGLE (ARM, Mali-G715…))`, `Accelerated: yes` — virgl vtest bridge, no kernel change ([09 §1](docs/09-termux-desktop.md#1-why-termux-and-not-docker)) |
| **Chromium typing on X11** | Chromium ≥140 reads keyboards via XI2 events termux-x11 never sends (mouse worked, typing dead); pinned to 133 from TUR, typed text verified on screen ([09 §4](docs/09-termux-desktop.md#4-input-what-was-actually-wrong)) |
| **Frigate published to the internet** | Cloudflare Tunnel, `cloudflared` container dialling out over QUIC (4 connections) — no port forwarding, no inbound listener. Origin is Frigate's **authenticated** `:8971` only; from outside, `/` → 200 and `/api/config` → **401** ([10](docs/10-cloudflare-tunnel.md)) |
| **Non-root containers on Android** | measured: uid 65532 has **no** network on host *or* bridge networking, `--group-add 3003` does not help, uid 0 works — `--user 0:0` required for distroless images ([lessons F14](docs/00-lessons.md)) |
| **WebGL in Chromium** | krunker.io canvas renders — hardware WebGL1 via ANGLE over virpipe (`--use-angle=gl`); `--disable-gpu` had been segfaulting the GPU process, leaving canvases blank grey ([09 §2](docs/09-termux-desktop.md#2-one-time-install), [§5](docs/09-termux-desktop.md#5-current-state-limits-rollback)) |

### The decisive before/after

```
stock  6.1.145   /proc/self/ns/ = cgroup mnt net time time_for_children uts
custom 6.1.124   /proc/self/ns/ = cgroup ipc mnt net pid pid_for_children
                                  time time_for_children user uts
```

---

## Known limitations (by design or accepted)

1. **No resource limits.** Android keeps `cpu`/`cpuset`/`blkio` in cgroup v1, so the v2 root exposes only `pids`. `--memory`/`--cpus` do nothing. Fixing it means fighting `system_server` — not worth it.
2. **`vfs` storage driver.** overlayfs refuses FBE-encrypted `/data`. Space-hungry and slow — Dokploy + Postgres alone took `/data/docker` from ~6 GB to **67 GB** (162 GB free). Each **container** is also a full copy of its image, so a crash-looping container costs ~1 image per restart (a 4.57 GB Frigate left 5 dead copies). Bounded by Swarm's `--task-history-limit` (default 5), so ~22 GB here rather than runaway — but watch `df -h /data` when a deploy misbehaves.
3. **Two custom binaries are load-bearing.** Swarm needs a kernel with the IPVS sub-options *and* an `iptables` built with `libxt_ipvs` (Android's lacks it, at `/data/docker/bin`). Both must be redone on any Docker or Android upgrade.
4. **Bind mounts into Android shared storage work.** Tested: `/data/media/0/<dir>` bind-mounted into a container produces files Android sees at `/storage/emulated/0/<dir>`, with group `media_rw` and label `u:object_r:media_rw_data_file:s0` — **filenames are not garbled**. Two caveats: keep the parent's setgid bit (`chown root:media_rw`, `chmod 2770`) since `cp -a` drops it, and MediaStore does not index dockerd-written files without a media scan ([07 §9a](docs/07-dokploy.md#9a-deploying-an-app-through-dokploy--worked-example-frigate)).
5. **Patched Docker binaries** must be re-patched on upgrade (`scripts/patch-run-paths.py`).
6. **External display signal is capped at 1920x1080.** The monitor advertises 2560x1600 and 2560x1440 in its EDID, but the link has no DSC (`fec_dsc_not_supported`), so the driver drops every mode above ~205 MHz pixel clock. A cable swap was tested and changed nothing. The 2560x1600 desktop is real workspace, not real sharpness ([08](docs/08-desktop-display.md) §2–4).
7. **Desktop geometry does not survive a reboot.** `wm size`, `wm density` and the rotation lock are runtime overrides; after a restart the monitor is back to a stretched 16:9 image. The cutout and navigation overlays *do* persist. Not yet folded into `service.sh` ([08](docs/08-desktop-display.md) §7).
8. **Chromium is pinned to 133.** Versions ≥140 read the keyboard via XInput2 key events, which termux-x11 delivers for the pointer only — mouse works, typing is dead. Pin at `$PREFIX/etc/apt/preferences.d/chromium-pin`; unpin only after termux-x11 ships XI2 keyboard events and `xdotool type` lands in a newer Chromium's omnibox ([09 §5](docs/09-termux-desktop.md#5-current-state-limits-rollback)).
9. **The Linux desktop is not persistent — and not only across reboots.** All of it (X server, virgl, Plasma, Chromium) is user-session software started by `/data/local/tmp/desktop-start`; nothing was added to `service.sh`. It also **dies on its own over long uptimes**: `device_config max_phantom_processes` is server-synced and reverts to `null` without a reboot (observed after ~43 h), which lets Android's phantom-process killer cull the session. Re-running `desktop-start` restores both the guard and the desktop ([09 §2.2](docs/09-termux-desktop.md#2-one-time-install), [lessons K12](docs/00-lessons.md)). KWin composites in software; Chromium rasterises/composites on CPU but gets hardware WebGL1 through virgl (`--use-angle=gl` — never `--disable-gpu`, it segfaults the GPU process and blanks every game canvas). WebGL2 is unavailable (ANGLE-on-GL over virpipe's GL 2.1 can't emulate ES3; untested candidate `--use-angle=gles` on native GLES 3.1). Measured ceiling: GL 2.1/GLSL 1.20, GLES 3.1 ([09](docs/09-termux-desktop.md)).

10. **The Cloudflare Tunnel is HTTP-only, and its persistence is unproven.** WebRTC (8555/UDP) and RTSP (8554) do not travel over it, so remote live view falls back to MSE/jsmpeg over WebSocket. The `cloudflared` container carries `--restart unless-stopped`, but that has **not** been through a reboot yet on this device — check it after the next one. Frigate's own login is currently the only gate on the public hostname; a Cloudflare Access policy in front of it is the obvious hardening and is not yet in place ([10](docs/10-cloudflare-tunnel.md)).

---

## Standing hazards

1. **Never `fastboot flashing lock`** with custom images installed — permanent brick.
2. **Never take the Android 17 OTA.** No `shusky` kernel source exists for it (Android 17 GKI is 6.18). Auto-update is off; do not override.
3. **No A/B rollback.** `slot-unbootable:a = yes`, no `_a` logical partitions. The staged factory image is the only recovery. Never `--set-active=a`.
4. **Magisk default response is Grant** — any root request is auto-approved. Consider reverting to *Ask* in Magisk → Settings → Respuesta predeterminada.

---

## Environment

| | |
|---|---|
| Device | Pixel 8 `shiba`, serial `44011FDJH003UF`, slot `b` |
| Build host | `tomas@192.168.68.54` (`tomas-z`), key `~/.ssh/id_ed25519_pixelbuild`, alias `pixelbuild` |
| Kernel tree | `~/shusky-kernel` on the build host |
| Restore images | `~/pixel8-restore/` on the build host; `restore/` locally (gitignored) |
| Built images | `built/` locally (gitignored) |
| On-device Docker | binaries `/data/docker/bin`, data `/data/docker/data`, socket `/data/docker/docker.sock` |
| On-device persistence | Magisk module `/data/adb/modules/dockerhost` |
| Daemon log | `/data/docker/dockerd.log` |
| Dokploy | UI `http://192.168.68.67:3000`, config `/data/dokploy` (bound at `/etc/dokploy`) |
| Custom iptables | `/data/docker/bin/xtables-legacy-multi` (+ symlinks), lock at `/tmp/xtables.lock` |
| SSH | `/data/ssh` (binary, host key, master authorized_keys), log `/data/ssh/dropbear.log` |
| SSH runtime keys | `/debug_ramdisk/ssh/authorized_keys` — tmpfs, recreated each boot |
| Phone IP | `192.168.68.67` (DHCP — set a static lease), alias `pixelphone` |
| External monitor | ViewSonic **TD1656-2K**, native 2560x1600 (16:10), USB-C DP alt mode |
| Desktop geometry | display 0 override `1600x2560` natural → **2560x1600** landscape, density 240, rotation locked |
| External frames | logical `1920x1200`, physical `1920x1080` — the 0.9 squish that cancels the panel's 1.111 stretch |
| Termux prefix | `/data/data/com.termux/files/usr` (uid 10297; run commands via `/data/local/tmp/tmx`, root apt is refused) |
| Linux desktop | Plasma 6.7.4 + Chromium 133 (pinned); bring-up `/data/local/tmp/desktop-start` (repo: `scripts/device/desktop-start`), logs in `$PREFIX/tmp/*.log` |
| Public access | Cloudflare Tunnel `frigate-home-pixel`, container `cloudflared` (`--net=host --user 0:0`), metrics `http://127.0.0.1:20241/ready`. Hostname and tunnel token deliberately not recorded here — **this repo is public** ([10](docs/10-cloudflare-tunnel.md)) |

### Quick health check

```bash
ssh pixelphone 'docker run --rm --net=host alpine uname -rm'
adb shell docker version --format '{{.Server.Version}}'
adb shell docker run --rm --net=host alpine uname -rm
adb shell /debug_ramdisk/su -c 'getenforce; pgrep -x dockerd >/dev/null && echo dockerd running'

# Check the reverse proxy too -- a dead Traefik is invisible to everything above
curl -s -o /dev/null -w 'traefik=%{http_code}\n' http://192.168.68.67:80/    # 404 = healthy
curl -s -o /dev/null -w 'dokploy=%{http_code}\n' http://192.168.68.67:3000/  # 200
ssh pixelphone 'docker ps --format "{{.Names}}\t{{.Status}}"'                # nothing missing?

# Linux desktop (independent of Docker) -- five UP lines, or run it to repair
ssh pixelphone /data/local/tmp/desktop-start

# Cloudflare Tunnel: connector ready, and the public side still authenticating
ssh pixelphone 'docker logs --tail 3 cloudflared 2>&1'                       # "Registered tunnel connection"
curl -s -o /dev/null -w 'public=%{http_code}\n' https://<hostname>/          # 200
curl -s -o /dev/null -w 'authwall=%{http_code}\n' https://<hostname>/api/config  # 401 -- never 200
```

`authwall` returning **200** would mean the tunnel is pointed at Frigate's
unauthenticated port 5000 instead of 8971, i.e. the cameras are public. Treat
that as an incident, not a config drift.

Traefik answering **404** on a bare `/` is correct — it is up with no route
matching a request that carries no `Host` header. Connection-refused is failure.
It went down for 15 hours without any other check noticing ([07 §7a](docs/07-dokploy.md#7a-four-boot-persistence-bugs-found-while-validating)).

**Housekeeping:** delete the plaintext SSH password file at the repo root if it still exists — key auth replaced it and `.gitignore` excludes it, but it should not persist on disk.
