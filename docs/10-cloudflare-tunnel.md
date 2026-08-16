# Exposing Frigate to the internet with a Cloudflare Tunnel

**Goal:** reach the Frigate UI from outside the LAN without forwarding a port,
without a static IP, and without trusting the phone's own TLS to the internet.

`cloudflared` runs as a container on the phone and dials *out* to Cloudflare over
QUIC. Nothing listens on the WAN, the router is untouched, and the phone's
address can change (DHCP, or a switch to mobile data) without breaking anything.

---

## 1. What is running

| | |
|---|---|
| Image | `cloudflare/cloudflared:latest` (`linux/arm64`, 72 MB, distroless) |
| Container | `cloudflared`, `--net=host`, `--user 0:0`, `--restart unless-stopped` |
| Tunnel | remotely managed — ingress rules come from the Zero Trust dashboard, **not** from a local `config.yml` |
| Origin | `https://127.0.0.1:8971` — Frigate's **authenticated** UI |
| Metrics | `http://127.0.0.1:20241/metrics`, readiness at `/ready` |

```bash
docker run -d --name cloudflared \
  --restart unless-stopped \
  --net=host --user 0:0 \
  cloudflare/cloudflared:latest \
  tunnel --no-autoupdate run --token <TUNNEL_TOKEN>
```

The token is a **credential** — it is the tunnel's identity. It is not in this
repo and must not be. It is visible on the device in `docker inspect cloudflared`
(the command line), so anyone with root on the phone has it; rotate it from the
dashboard if that ever matters. Recreating the container is the only way to
change it.

### Why `--user 0:0` is not optional

The image runs as uid 65532, and on Android that uid has **no network at all**.
Every packet fails at `send` with `EPERM`, which reads like a DNS failure:

```
ERR edge discovery: error looking up Cloudflare edge IPs: the DNS query failed
    error="lookup _v2-origintunneld._tcp.argotunnel.com on 1.1.1.1:53:
    write udp 192.168.68.67:39168->1.1.1.1:53: write: operation not permitted"
```

Android gates outbound traffic per-UID, and a UID belonging to no Android app is
denied. `--group-add 3003` (`AID_INET`) does **not** fix it, and neither does
moving off host networking — see [lessons F14](00-lessons.md) for the measured
matrix. `--user 0:0` fixes it outright.

### Why host networking

Frigate is published by Swarm on the phone's ports, so `127.0.0.1:8971` in the
host namespace reaches it directly — no overlay attachment, no dependency on the
Swarm VIP/IPVS machinery from [07 §7](07-dokploy.md). Verified:

```bash
docker run --rm --net=host --user 0:0 alpine sh -c \
  'apk add -q curl; curl -sk -o /dev/null -w "%{http_code}\n" https://127.0.0.1:8971/'
# 200
```

---

## 2. Which port to expose — 8971, never 5000

Frigate publishes two UIs, and only one of them has a login:

| Port | Protocol | Auth | Safe to expose |
|---|---|---|---|
| **8971** | HTTPS (self-signed) | **Frigate login** | yes — this is the one |
| 5000 | HTTP | **none** | no — anyone with the URL sees every camera |

Port 5000 exists for trusted-LAN use. Behind a tunnel it would publish the
cameras to the entire internet with no password, so the ingress rule points at
8971.

Because 8971's certificate is self-signed, `cloudflared` must be told not to
verify it. The hop is loopback on the phone, so nothing is lost by skipping
verification; the alternative (`caPool`) would mean shipping Frigate's generated
CA around for no gain.

---

## 3. The Cloudflare half

A token-run tunnel is **remotely managed**: `cloudflared` asks the edge for its
ingress rules. Until a public hostname exists, the connector is up and routes
nothing — the logs stay silent about config, which is the tell.

In the [Zero Trust dashboard](https://one.dash.cloudflare.com/) →
**Networks** → **Connectors** → **Cloudflare Tunnels** → the tunnel → **Edit** →
**Published application routes** → **Add**:

| Field | Value |
|---|---|
| Subdomain | e.g. `frigate` |
| Domain | your zone |
| Path | *(empty)* |
| Type | **HTTPS** |
| URL | `127.0.0.1:8971` |
| Additional application settings → TLS → **No TLS Verify** | **On** |

Saving it also creates the `CNAME <hostname> → <tunnel-id>.cfargotunnel.com`
DNS record, proxied.

### The dashboard could not set **No TLS Verify** — use the API

Here the UI created the route and the DNS record but would not accept the TLS
setting, which leaves the hostname answering a flat **502** (`cloudflared` logs
`x509: certificate signed by unknown authority`). The API sets it in one call,
and needs only an **Account → Cloudflare Tunnel:Edit** token — no zone
permissions, because the DNS record already exists:

```bash
curl -s -X PUT \
  "https://api.cloudflare.com/client/v4/accounts/$ACCT/cfd_tunnel/$TUN/configurations" \
  -H "Authorization: Bearer $CF_API_TOKEN" -H "Content-Type: application/json" \
  --data '{"config":{"ingress":[
     {"hostname":"<hostname>","service":"https://127.0.0.1:8971",
      "originRequest":{"noTLSVerify":true,"connectTimeout":30}},
     {"service":"http_status:404"}],
   "warp-routing":{"enabled":false}}}'
```

`$ACCT` is the `a` field of the tunnel token (base64-decode it); `$TUN` is the
tunnel UUID. **The PUT replaces the whole ingress list**, so `GET` the current
configuration first and edit it — a partial body silently drops every other
hostname. The catch-all `http_status:404` must stay last.

`cloudflared` picks the change up within seconds and logs it, which is the
cheapest confirmation that the write landed on *this* tunnel:

```
INF Updated to new configuration config="{...\"noTLSVerify\":true...}" version=3
```

Do **not** set `httpHostHeader` unless something demands it. Rewriting `Host` to
`127.0.0.1:8971` makes the origin see a different host than the browser's
`Origin` header, which is exactly the mismatch that trips CSRF and cookie checks
in authenticated apps. Frigate is served the original host here.

### Two credentials, neither in this repo

The **tunnel token** identifies the connector; the **API token** was needed only
for the call above and should be deleted at
[dash.cloudflare.com/profile/api-tokens](https://dash.cloudflare.com/profile/api-tokens)
once the route is right. The public hostname is deliberately kept out of these
files too — this repository is public, and the URL of a camera system is not
something to publish alongside instructions for reaching it.

### Put Cloudflare Access in front

Frigate's own login is the only thing between the URL and the cameras. Adding a
Zero Trust **Access** application for the hostname (Google login, or an email
one-time PIN) means unauthenticated requests never reach the phone at all —
worth the five minutes for a camera system.

---

## 4. Verifying

```bash
# 1. Connector healthy: four QUIC connections to the edge
ssh pixelphone 'docker run --rm --net=host --user 0:0 alpine sh -c \
  "apk add -q curl; curl -s http://127.0.0.1:20241/ready"'
# {"status":200,"readyConnections":4,...}

# 2. Ingress actually configured (silent = no public hostname yet)
ssh pixelphone 'docker logs cloudflared 2>&1 | grep -i "config\|ingress"'

# 3. End to end, from anywhere
curl -s -o /dev/null -w '%{http_code}\n' https://<hostname>/          # 200, Frigate's UI
curl -s -o /dev/null -w '%{http_code}\n' https://<hostname>/api/config # 401
```

`readyConnections: 4` with no ingress config means the tunnel is fine and the
Cloudflare side is incomplete — do not go looking for a networking bug.

**Check the 401 as well as the 200.** A 200 on `/` only proves the tunnel
reaches something; Frigate's SPA shell is served to anyone, and the login is
enforced by the API underneath it. `/api/config` answering **401** is what shows
the authentication boundary survived the trip through Cloudflare. Measured here:
`/` → 200, `/login` → 200, `/api/config` → 401, round trip ~220 ms.

---

## 5. Limits

- **Live view falls back.** WebRTC (8555/UDP) and RTSP (8554) are not HTTP and
  do not travel over this tunnel. Frigate's UI degrades to MSE/jsmpeg over
  WebSocket, which Cloudflare proxies fine. Exposing WebRTC would need a
  separate `cloudflared` TCP/UDP route plus a client running `cloudflared
  access` — not done here.
- **Cloudflare's terms restrict serving large volumes of video** through the
  CDN (Section 2.8). A household checking cameras is not what that clause is
  aimed at, but streaming recordings continuously through the tunnel is.
- **Reboot persistence is untested.** `--restart unless-stopped` should bring
  the container back with dockerd, but this device has a history of boot-time
  surprises ([07 §7a](07-dokploy.md), [lessons H1a](00-lessons.md)) — verify it
  after the next reboot rather than assuming.
- **The phone's uplink is the ceiling.** Wi-Fi upstream bandwidth bounds every
  remote viewer, and the tunnel adds a round trip through Cloudflare's nearest
  edge (`eze02`/`eze07` from here).
