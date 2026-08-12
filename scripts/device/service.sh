#!/system/bin/sh
# Native Docker (+Swarm) + SSH on Pixel 8 (shiba). Magisk late_start, root.
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 120 ]; do sleep 2; i=$((i+1)); done
sleep 5

setenforce 0

# /tmp is tmpfs, cleared each boot. Binaries were byte-patched /run/* -> /tmp/*
# and /var/* -> /tmp/* because Android's / is read-only with no /run and no /var.
mkdir -p /tmp/docker/plugins /tmp/containerd /tmp/runc /tmp/lib/docker /tmp/run

# Dokploy and friends expect a writable /etc/dokploy. /etc -> /system/etc is
# read-only; the Magisk module supplies the empty dir, we bind a writable one.
mkdir -p /data/dokploy
[ -d /system/etc/dokploy ] && mountpoint -q /system/etc/dokploy || \
  mount --bind /data/dokploy /system/etc/dokploy 2>/dev/null

[ -s /data/docker/ca-certificates.crt ] || \
  cat /system/etc/security/cacerts/* > /data/docker/ca-certificates.crt 2>/dev/null

# --exec-root is on persistent /data, but on a normal Linux it lives in /var/run
# (tmpfs, cleared at boot). EVERYTHING under it is runtime state that must not
# outlive a boot:
#   *.pid              -> "process with PID N is still running", once reused
#   containerd/        -> "timeout waiting for containerd to start"
#   runtime-runc/moby/ -> runc create: "container with given ID already exists"
#   netns/, libnetwork/-> stale namespace binds and sandbox state
# The runtime-runc case is the subtle one: it does not stop dockerd, so the boot
# looks clean. It kills individual containers whose restart policy fires before
# the stale state is gone -- dokploy-traefik died on every reboot this way,
# leaving 80/443 dead while everything else looked healthy. Deleting only
# containerd/ (as we did before) is not enough.
# So wipe the whole exec-root, which is exactly what a tmpfs /var/run gives you.
# Guarded on dockerd being down, so re-running this script cannot nuke a live
# daemon's state. -x, not -f: `pgrep -f dockerd` also matches this script.
if ! pgrep -x dockerd > /dev/null 2>&1; then
  rm -f /data/docker/docker.pid
  rm -rf /data/docker/run
fi
mkdir -p /data/docker/data /data/docker/run
rm -f /tmp/xtables.lock

# /data/docker/bin first: dockerd must use OUR iptables (Android's lacks the
# `ipvs` match, without which Swarm cannot program its load balancer).
export PATH=/data/docker/bin:$PATH
export SSL_CERT_FILE=/data/docker/ca-certificates.crt
export SSL_CERT_DIR=/system/etc/security/cacerts

# NOTE: bridge + iptables are ENABLED (no --bridge=none/--iptables=false).
# Swarm requires them, and they work on Android once the routing rules below
# are in place.
nohup /data/docker/bin/dockerd \
  --data-root /data/docker/data \
  --exec-root /data/docker/run \
  --host unix:///data/docker/docker.sock \
  --pidfile /data/docker/docker.pid \
  --storage-driver vfs \
  >> /data/docker/dockerd.log 2>&1 &

# Android uses policy routing: the default route lives in `table wlan0`, the
# main table has none, and the rule list ends in `32000: from all unreachable`.
# Container traffic therefore matches no rule in EITHER direction.
#   from <subnet> lookup wlan0 -> egress finds the default route
#   to   <subnet> lookup main  -> replies find their way back to the bridge
# Android's `table wlan0` only exists once Wi-Fi associates, so this has to
# wait. It must run DETACHED: a plain `( ... ) &` subshell is killed when
# Magisk's service.sh returns, which silently left the rules unapplied.
cat > /data/docker/setup-routing.sh <<'ROUTE'
#!/system/bin/sh
n=0
while [ $n -lt 150 ]; do
  ip route show table wlan0 2>/dev/null | grep -q '^default' && break
  sleep 2; n=$((n+1))
done
for net in 172.17.0.0/16 172.18.0.0/16 10.0.0.0/8; do
  ip rule del from $net lookup wlan0 2>/dev/null
  ip rule add from $net lookup wlan0 priority 15000 2>/dev/null
  ip rule del to $net lookup main 2>/dev/null
  ip rule add to $net lookup main priority 14999 2>/dev/null
done
ROUTE
chmod 755 /data/docker/setup-routing.sh
setsid /data/docker/setup-routing.sh < /dev/null > /dev/null 2>&1 &

# ---- SSH (dropbear, key-only) -------------------------------------------
# Dropbear rejects an authorized_keys path whose parents are not root-owned and
# group/other-unwritable. /data is system:system drwxrwx--x, so the runtime copy
# lives under /debug_ramdisk (root:root drwx--x--x), which is tmpfs.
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
