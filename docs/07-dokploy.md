# Dokploy on the Pixel 8

**Status: installed, running, and surviving reboots unattended.** `http://192.168.68.67:3000` serves the Dokploy UI (HTTP 200 at `/register`), with `dokploy 1/1` and `dokploy-postgres 1/1` as Docker Swarm services on the phone.

```
$ curl -sSL -o /dev/null -w '%{http_code} %{url_effective}\n' http://192.168.68.67:3000/
200 http://192.168.68.67:3000/register
```

---

## 1. Dokploy requires Docker Swarm

This is not optional and cannot be avoided by "just using local Docker":

- the installer runs `docker swarm init`
- it creates its components with **`docker service create`** (Swarm-only)
- it creates a **`--driver overlay`** network (Swarm-only)
- it deploys *your* applications as Swarm services too

So the whole Swarm stack — overlay networking, `ingress`, `docker_gwbridge`, IPVS — has to work on Android.

---

## 2. Changes required to the Docker setup

The conservative daemon configuration from [05-docker-userland.md](05-docker-userland.md) had to be relaxed. **`--iptables=false --bridge=none` is incompatible with Swarm** and was removed.

Enabling them turned out to be safe: `docker0` came up at `172.17.0.1/16`, Docker installed its own MASQUERADE and FORWARD chains alongside Android's netd chains, and Android's own connectivity was unaffected.

---

## 3. ⚠️ Container networking and Android policy routing

Enabling the bridge was not enough — containers got an IP but no connectivity. **This is a routing problem, not a firewall problem.** Docker's rules were all correct:

- `ip_forward = 1`
- `-A POSTROUTING -s 172.17.0.0/16 ! -o docker0 -j MASQUERADE` (counters incrementing)
- `DOCKER-FORWARD` showing `ACCEPT all -- docker0` matching packets

The cause is Android's **policy-based routing**:

```
$ ip route show table main          # no default route at all
172.17.0.0/16 dev docker0 ...
192.168.68.0/22 dev wlan0 ...

$ ip rule show
...
17000: from all iif lo oif wlan0 lookup wlan0     <- requires iif lo
32000: from all unreachable                       <- everything else dies here
```

The default route lives in `table wlan0`, the main table has none, and the rule list **ends in `unreachable`**. Container packets are forwarded (`iif docker0`, not `iif lo`), so they match no rule in **either** direction.

Two rules fix it — one per direction:

```bash
ip rule add from 172.17.0.0/16 lookup wlan0 priority 15000   # egress finds the default route
ip rule add to   172.17.0.0/16 lookup main  priority 14999   # replies find the bridge
```

Applied to `172.17.0.0/16` (bridge), `172.18.0.0/16` (`docker_gwbridge`) and `10.0.0.0/8` (overlay). After this, containers have full internet — `apk add` works and the container's public IP resolves.

**Timing matters:** `table wlan0` does not exist until Wi-Fi associates. A fixed `sleep` in the boot script loses the race and `ip rule add ... lookup wlan0` fails silently. `service.sh` polls for the table instead.

---

## 4. ⚠️ Swarm needs `/var`, which Android does not have

```
fatal task error: mkdir /var: read-only file system
```

Identical in kind to the `/run` problem from [05-docker-userland.md](05-docker-userland.md) §5.1. Fixed the same way — `/var/` → `/tmp/` is byte-identical in length:

| Binary | occurrences |
|---|---|
| `dockerd` | 19 |
| `containerd` | 9 |
| `runc` | 5 |
| `docker` | 4 |

After this, `docker service create` schedules and runs normally. Handled by [`scripts/patch-run-paths.py`](../scripts/patch-run-paths.py).

*Side effect worth knowing:* the earlier `/run/docker` → `/tmp/docker` patch had already rewritten `/var/run/docker.sock` to `/var/tmp/docker.sock` inside the binaries, because that string contains `/run/docker`. Harmless — we pass `--host` explicitly — but it is why `strings dockerd | grep /var/run` looks odd.

---

## 5. ⚠️ `/etc/dokploy` on a read-only `/etc`

Dokploy writes Traefik configuration to `/etc/dokploy` and bind-mounts it into containers. `/etc` is a symlink to the read-only `/system/etc`.

Solved with the Magisk module plus a bind-mount:

1. The module ships an empty `system/etc/dokploy/` so the path exists after magic mount.
2. `service.sh` bind-mounts a writable directory over it:

```sh
mkdir -p /data/dokploy
mount --bind /data/dokploy /system/etc/dokploy
```

Verified writable and persistent across reboots.

---

## 6. ⚠️ The Docker socket bind

Dokploy's service mounts the host Docker socket so it can manage Docker:

```
bind /var/run/docker.sock -> /var/run/docker.sock
```

Ours lives at `/data/docker/docker.sock`, and `/var` cannot exist, so every task was rejected with:

```
invalid mount config for type "bind": bind source path does not exist: /var/run/docker.sock
```

Fix — keep the **target** (Dokploy expects the socket there *inside* the container), repoint the **source**:

```bash
docker service update --detach \
  --mount-add type=bind,source=/data/docker/docker.sock,target=/var/run/docker.sock \
  dokploy
```

**Gotcha:** do *not* combine `--mount-rm` and `--mount-add` for the same target in one command. Docker applies `--mount-add` first and `--mount-rm` second, so the removal cancels the addition and you silently end up with no mount at all.

### 6.1 Traefik hits the same socket problem — and the installer hides it

Traefik is started with `docker run` (not as a Swarm service) and binds the same
socket. It failed, yet **the installer printed "Congratulations, Dokploy is
installed!" anyway**. The only clue is a stray `Run 'docker run --help'` line
just above it. The real error is buried ~15,000 lines into the install log:

```
docker: Error response from daemon: error while creating mount source path
        '/var/run/docker.sock': mkdir /var: read-only file system
```

Result: no reverse proxy, nothing listening on 80/443, and deployed apps
unreachable by domain — while the UI on :3000 looks perfectly healthy.

Fix — start it by hand with the source repointed:

```bash
docker rm -f dokploy-traefik 2>/dev/null
docker run -d   --name dokploy-traefik --restart always   -v /etc/dokploy/traefik/traefik.yml:/etc/traefik/traefik.yml   -v /etc/dokploy/traefik/dynamic:/etc/dokploy/traefik/dynamic   -v /data/docker/docker.sock:/var/run/docker.sock:ro   -p 80:80/tcp -p 443:443/tcp -p 443:443/udp   traefik:v3.6.7
docker network connect dokploy-network dokploy-traefik
```

Verify: `curl http://<phone>:80/` should return **404** — that is Traefik
running with no route configured yet, which is correct at this stage.

**Any future container Dokploy creates that binds `/var/run/docker.sock` will
fail the same way.** There is no host-side workaround: `/var` cannot be created
on Android, so each such spec must have its bind source repointed at
`/data/docker/docker.sock`.

---

## 7. IPVS: Swarm VIPs — broken, then fixed

The most subtle failure. Dokploy hung on:

```
[wait-for-postgres] Timeout after 121376ms. Postgres not reachable ❌
```

Yet everything looked healthy — Postgres logged `database system is ready to accept connections`, both services were on `dokploy-network`, and DNS resolved. Diagnosis:

| Test | Result |
|---|---|
| `nslookup dokploy-postgres` | `10.0.1.2` — resolves ✅ |
| TCP 5432 to `10.0.1.2` (the **VIP**) | **CLOSED** ❌ |
| ping the real container IP `10.0.1.3` | OK ✅ |
| TCP 5432 to the real container IP | **OPEN** ✅ |

So the overlay data plane is fine; the **virtual IP** is broken. Swarm implements VIPs with **IPVS**, and the running kernel has:

```
CONFIG_IP_VS=y                          <- core enabled
# CONFIG_IP_VS_PROTO_TCP is not set     <- cannot handle TCP
# CONFIG_IP_VS_RR is not set            <- no scheduler at all
# CONFIG_IP_VS_WRR / _LC / _WLC / _FO   <- all off
```

`CONFIG_IP_VS=y` was enabled because Docker's `check-config.sh` asks for `NETFILTER_XT_MATCH_IPVS`. **The sub-options are separate and default to off**, so IPVS is present (`/proc/net/ip_vs` exists) but inert.

### The fix: two halves, kernel *and* userspace

The kernel rebuild was necessary but **not sufficient** — fixing it moved the
error rather than removing it.

**Half 1 — kernel.** Added to the GKI defconfig and rebuilt (~5 min compile,
flashed, booted first try, 0 vendor-module ABI failures, 319 modules):

```
CONFIG_IP_VS_PROTO_TCP=y
CONFIG_IP_VS_PROTO_UDP=y
CONFIG_IP_VS_RR=y
CONFIG_IP_VS_WRR=y
CONFIG_IP_VS_SH=y
CONFIG_IP_VS_LC=y
CONFIG_IP_VS_NFCT=y
```

`/proc/sys/net/ipv4/vs/` now exists, so the old error disappeared:

```
before: Failed to add firewall mark rule: open /proc/sys/net/ipv4/vs/conntrack: no such file or directory
after:  Failed to add firewall mark rule: [-t nat -A POSTROUTING -m ipvs --ipvs ...]
```

**Half 2 — userspace iptables.** The new error is the real one:

```
$ iptables -m ipvs --help
iptables v1.8.11 (legacy): Couldn't find match `ipvs'
```

**Android's `iptables` is built with a reduced extension set and has no
`libxt_ipvs`**, so Docker cannot install the SNAT rule its load balancer needs —
regardless of kernel support. Cross-compiled iptables 1.8.11 with the NDK
([`scripts/build-iptables-android.sh`](../scripts/build-iptables-android.sh)),
installed to `/data/docker/bin/`, and put that directory first in dockerd's
`PATH`. Android's own `/system/bin/iptables` is untouched — `netd` calls it by
absolute path, so only Docker sees ours.

Three Android porting fixes were required, all in the script:

| Problem | Fix |
|---|---|
| bionic has no `prioritynames`/`facilitynames` (glibc `SYSLOG_NAMES`), used by `libxt_LOG.c` | compat header supplying both tables |
| `O_PATH` is a bionic macro in `<fcntl.h>`; `libxt_cgroup.c` uses it as an enum identifier → `error: expected identifier` | `#undef O_PATH` before the enum |
| upstream hardcodes `/run/xtables.lock`; no `/run` on Android → iptables exits **status 4**, dockerd fails with `failed to create NAT chain DOCKER` | `--with-xt-lock-name=/tmp/xtables.lock` |

`--disable-nftables` avoids libmnl/libnftnl entirely; we only need legacy, which
matches both Android and our `NF_TABLES=off` kernel.

### Result — verified

```
$ nsenter --net=/data/docker/run/netns/lb_ds9w3tsvw cat /proc/net/ip_vs
FWM  00000100 rr
  -> 0A000102:0000      Masq    1      0          0
```

`rr` is the round-robin scheduler compiled in above. Swarm now programs IPVS,
and the VIP that was closed is open:

| | Before | After |
|---|---|---|
| `/proc/sys/net/ipv4/vs/conntrack` | missing | present |
| Swarm IPVS rules | none | `FWM … rr → Masq` |
| TCP to service VIP | **CLOSED** | **OPEN** |
| `dokploy-postgres` | `dnsrr` workaround | **`vip`**, as designed |
| firewall-mark errors in the log | every retry | **0** |

`--endpoint-mode dnsrr` is no longer needed.

---

## 7a. Four boot-persistence bugs found while validating

Rebooting repeatedly to verify the fix exposed three latent bugs; a fourth
surfaced later, in production. All are fixed in
[`scripts/device/service.sh`](../scripts/device/service.sh):

1. **Stale pidfiles.** `--exec-root` points at persistent `/data`, but on a
   normal Linux it lives in `/var/run` — a tmpfs cleared at boot. So
   `docker.pid` and containerd's state survived reboots. dockerd then refused to
   start with `process with PID 4519 is still running` (that PID had been reused
   by an unrelated process), and after that with
   `timeout waiting for containerd to start`. The boot script now deletes
   `docker.pid`, any `*.pid` under the exec-root, and `run/containerd` before
   starting. **This bug is intermittent** — it only bites when the recorded PID
   happens to be reused, which is why earlier reboots looked fine.

2. **`nohup` is not enough.** dockerd started with `nohup … &` from an
   `su -c` session was terminated when that session ended. It needs `setsid`.

3. **Magisk kills backgrounded subshells.** The routing rules were added by a
   `( … ) &` subshell inside `service.sh` that waits for `table wlan0`. When
   Magisk's service returns, that subshell dies — silently leaving containers
   with no network. It is now a separate script launched with `setsid`.

4. **⚠️ Bug 1's fix was incomplete, and the remainder was silent.** Clearing
   `run/containerd` left `run/runtime-runc/` — the runc shim's per-container
   state — behind. On the next reboot `dokploy-traefik` failed with
   `runc create failed: container with given ID already exists` and, once
   `restart: always` exhausted its retries, stayed down. **dockerd itself was
   healthy**, so every check above still passed: `docker ps` looked right, the
   Dokploy UI answered 200, the boot script reported success. Ports 80/443 were
   dead for **15 hours** before anyone noticed, and it was found only while
   debugging something unrelated.

   Two details make this hard to diagnose. The container's recorded
   `State.Error` reads like a live problem but is a fossil from boot — a manual
   `docker start dokploy-traefik` succeeds immediately, with no cleanup, because
   the stale directory only had to win the race *once*. And the stale ID is
   often not the failing container's current ID, so grepping the state directory
   for it finds nothing.

   Fixed by wiping the entire exec-root at boot rather than named
   subdirectories, guarded on `pgrep -x dockerd` so re-running the script cannot
   destroy a live daemon's state. See [lesson H1a](00-lessons.md#h1a-the-same-bug-again-one-directory-over--and-this-time-silent-).

Validated by a clean reboot with nothing run by hand:

```
rules=6   dokploy:1/1  dokploy-postgres:1/1   ui=200      (~4 min after boot)
```

**Add Traefik to that check.** Every symptom above was invisible to it:

```
curl -s -o /dev/null -w '%{http_code}' http://<phone>:80/     # 404 = healthy
```

`404` is the *correct* healthy response — Traefik is up and simply has no route
matching a bare `/` without a `Host` header. Connection-refused is the failure.

---

## 8. The install itself

Android has no `curl`, `wget` or `openssl`. The installer tolerates a missing `curl` (version detection falls back to `latest`, and setting `ADVERTISE_ADDR` skips the public-IP lookups), but one line has no fallback:

```sh
AUTH_SECRET=$(openssl rand -hex 32)
```

Patched to use the same `/dev/urandom` approach the script already uses for its password:

```sh
AUTH_SECRET=$(tr -dc "a-f0-9" < /dev/urandom | head -c 64)
```

Then, with the script fetched on another machine and pushed to the device:

```bash
export ADVERTISE_ADDR=192.168.68.67
export DOCKER_HOST=unix:///data/docker/docker.sock
export SSL_CERT_FILE=/data/docker/ca-certificates.crt
sh /data/dokploy-install.sh
```

---

## 9. Result and cost

| | |
|---|---|
| UI | `http://192.168.68.67:3000` → HTTP 200 |
| Reverse proxy | `dokploy-traefik` on :80, :443 (tcp+udp) — 404 with no route, as expected |
| Services | `dokploy 1/1` (healthy), `dokploy-postgres 1/1` |
| Secrets | `dokploy_auth_secret`, `dokploy_postgres_password` |
| Networks | `dokploy-network` (overlay), `ingress`, `docker_gwbridge` |
| Config | `/data/dokploy` (bind-mounted at `/etc/dokploy`) |
| **Disk** | **`/data/docker` grew from ~6 GB to 67 GB**; 162 GB free |

That disk figure is the real cost. With `vfs` every image layer is a full copy, so Postgres + Dokploy alone consumed ~60 GB. Each additional app Dokploy deploys will be similarly expensive. Watch free space.

---

## 9a. Deploying an app through Dokploy — worked example (Frigate)

The first real app exposed three things that will bite any deployment here.
None of them are Android-specific; they are just easy to miss.

**1. A missing config mount looks like an app bug.** Frigate crash-looped with

```
FileNotFoundError: [Errno 2] No such file or directory: '/config/config.yaml'
```

Frigate creates its own config on first start, but only into a `/config` that
already exists — and `/config` **is not in the image**. Confirmed directly:

```bash
docker run --rm --entrypoint sh <image> -c 'ls -ld /config'
# ls: cannot access '/config': No such file or directory
```

With a volume mounted there it comes up `healthy` and writes `config.yaml`,
`frigate.db` and a JWT secret itself. **Check whether a directory the app writes
to exists in the image before assuming the app is misconfigured.**

**2. Nothing is published unless you say so.** A Dokploy app with no domain gets
no Traefik labels *and* no published ports:

```
EndpointSpec: {"Mode":"vip"}      # no Ports array
Networks:     dokploy-network      # overlay only
```

The `5000/tcp, 8554-8555/tcp` shown by `docker ps` is the image's `EXPOSE`
metadata — documentation, not a binding. Add ports under **Advanced → Ports**
(published / target / protocol). Dokploy's own service uses
`PublishMode: host`, which is the mode to prefer here: it skips ingress and
IPVS entirely, so it does not depend on §7's fixes holding.

**3. Swarm has no `shm_size`.** `docker service create` has no such flag, so
neither does Dokploy. Frigate is fine with the 64 MB default while it has no
cameras, but camera buffers need more. The workaround is a tmpfs mount at
`/dev/shm` (Swarm does support `--mount type=tmpfs`), which Dokploy's mount UI
does not currently expose — expect to set that on the service directly.

**4. Enabling recording is a config change, not a UI toggle.** Frigate's
"Enable recording" button cannot turn recording on if the config never enabled
it. Every click logs, and nothing else happens:

```
frigate.comms.dispatcher ERROR : Recordings must be enabled in the config to be turned on via MQTT.
```

The toggle only switches recording off/on for a camera that already has a
`record:` block. Per the [docs](https://docs.frigate.video/configuration/record),
continuous recording is **disabled by default** even after `enabled: true` —
without a `continuous.days`, you get event clips only, not 24/7 footage:

```yaml
    record:
      enabled: true
      continuous:
        days: 1
      alerts:
        retain:
          days: 14
```

Size it from a measurement, not from the camera's advertised bitrate. Estimating
from "~4 Mbps main stream" predicted ~43 GB/day; the actual figure for this
camera, measured off the first segments, was **~7.6 GB/day**:

```
15 segments, 13 MB, spanning 48:45 -> 51:12  =  147 s
13 MB / 147 s  =>  ~7.6 GB/day
```

Roughly 6x lower, because the camera does not sustain its peak bitrate on a
mostly-static scene. Let it run a few minutes and measure `du -sh` before
choosing a retention — `/data` is shared with every `vfs` image copy, so an
over-generous retention takes Docker and Dokploy down with it when it fills.

**5. Recording to Android shared storage works — via a bind mount of the real
path.** `/sdcard` and `/storage/emulated/0` are a FUSE view; bind-mount the
backing directory `/data/media/0/<dir>` instead. Verified working end to end:

```
readlink /proc/self/ns/mnt  ==  readlink /proc/1/ns/mnt   # same mount namespace
docker run -v /data/media/0/FrigateTest:/test alpine ...  # container write succeeds
ls -lZ  ->  root media_rw u:object_r:media_rw_data_file:s0
ls /storage/emulated/0/FrigateTest/  ->  test.txt         # visible to Android
```

**Filenames are not garbled** — this closes the open FBE question in STATUS.md
limitation 4. Files inherit the `media_rw` group and the correct SELinux label
from the parent directory's setgid bit, so Android treats them as ordinary
shared-storage files.

Two traps. `cp -a` when seeding the directory **drops the setgid bit and the
group**, leaving `root:root drwxr-xr-x`; fix with `chown -R root:media_rw` and
`chmod 2770` on directories or Android apps lose access. And files written by
dockerd bypass MediaProvider, so **MediaStore does not index them** — browsing
to the folder works, but Gallery/Videos categories need a media scan.

**6. Under `vfs`, a config change is not live until the new container is.** A
Dokploy redeploy shows `Preparing` for *minutes* while the image is copied
(watch `df -h /data` climb by the image size). The old container keeps serving,
and because `/config` is a shared volume it can even *read* the new file — but
Frigate parses its config only at startup, so the fix appears to have failed.
Check `docker service ps <svc>` and the container ID before concluding anything
is broken.

Worked settings, for Frigate 0.17 with no cameras yet:

| Where | Setting |
|---|---|
| Advanced → Volumes | **Volume Mount**, name `frigate-config`, path `/config` |
| Advanced → Volumes | **Bind Mount**, host `/data/media/0/Frigate`, path `/media/frigate` — recordings land in Android's *Internal storage → Frigate*. A **Volume Mount** works too, but is invisible outside Docker |
| Advanced → Ports | `8971 → 8971` tcp — authenticated UI, **HTTPS** |
| Advanced → Ports | `5000 → 5000` tcp — *unauthenticated*, LAN only, optional |
| Advanced → Ports | `8554` tcp (RTSP), `8555` tcp+udp (WebRTC) — only if used |

Port 8971 is TLS with a self-signed cert: `https://<phone>:8971`. Plain HTTP to
it returns `400`. Frigate prints a generated admin password **once**, in the
first-boot log:

```
***    Created a default user:                       ***
***    User: admin                                   ***
***    Password: <32 hex chars>                      ***
```

That password lives in the `/config` volume's database, so it survives redeploys
and will not be reprinted. Capture it on first start, then change it in the UI.

---

## 10. Honest assessment

Dokploy **works**, but it is a poor fit for this device:

- **`vfs` makes everything expensive.** ~60 GB for two services, and slow pulls. overlayfs is unavailable because `/data` is FBE-encrypted.
- **No resource limits** — Android keeps `cpu`/`cpuset`/`blkio` in cgroup v1, so `--memory`/`--cpus` are silently ignored. A runaway container cannot be capped.
- **Swarm VIPs required both a kernel rebuild and a custom iptables** (§7) — solved, but it is two more things to redo on any upgrade.
- **Every Docker upgrade needs re-patching** (`/run/*` and `/var/*`).
- Dokploy expects a long-lived server; a phone sleeps, drops Wi-Fi, and thermally throttles.

If the goal is simply running containers on the phone, plain `docker run` / Compose avoids Swarm, IPVS, VIPs and most of this document. If the goal is a web UI, a single-container manager such as Portainer would cost a fraction of the disk and complexity.
