# Dokploy on the Pixel 8

**Status: installed and running.** `http://192.168.68.67:3000` serves the Dokploy UI (HTTP 200 at `/register`), with `dokploy 1/1` and `dokploy-postgres 1/1` as Docker Swarm services on the phone.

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

## 7. ⚠️ IPVS: Swarm VIPs do not work (known limitation)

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

### Workaround in place

Switch affected services to DNS round-robin, which bypasses IPVS — DNS then returns the container IP directly:

```bash
docker service update --detach --endpoint-mode dnsrr dokploy-postgres
# dokploy-postgres now resolves to 10.0.1.253, TCP 5432 OPEN
```

Constraint: `dnsrr` cannot be combined with ingress-mode published ports. Services that publish ports need `--publish mode=host` instead.

### Proper fix (not yet applied)

Rebuild the kernel adding:

```
CONFIG_IP_VS_PROTO_TCP=y
CONFIG_IP_VS_PROTO_UDP=y
CONFIG_IP_VS_RR=y
CONFIG_IP_VS_WRR=y
CONFIG_IP_VS_NFCT=y
```

The compile is ~5 minutes ([02-kernel-build.md](02-kernel-build.md)); it needs a flash and reboot. Until then, **assume Swarm VIPs are non-functional** and use `dnsrr` for any service that other services must reach by name.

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

## 10. Honest assessment

Dokploy **works**, but it is a poor fit for this device:

- **`vfs` makes everything expensive.** ~60 GB for two services, and slow pulls. overlayfs is unavailable because `/data` is FBE-encrypted.
- **No resource limits** — Android keeps `cpu`/`cpuset`/`blkio` in cgroup v1, so `--memory`/`--cpus` are silently ignored. A runaway container cannot be capped.
- **Swarm VIPs are broken** until the kernel is rebuilt (§7).
- **Every Docker upgrade needs re-patching** (`/run/*` and `/var/*`).
- Dokploy expects a long-lived server; a phone sleeps, drops Wi-Fi, and thermally throttles.

If the goal is simply running containers on the phone, plain `docker run` / Compose avoids Swarm, IPVS, VIPs and most of this document. If the goal is a web UI, a single-container manager such as Portainer would cost a fraction of the disk and complexity.
