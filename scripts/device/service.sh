#!/system/bin/sh
# Native Docker + SSH on Pixel 8 (shiba) - boot setup.
# Magisk late_start service, runs as root.
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 120 ]; do sleep 2; i=$((i+1)); done
sleep 5

# Docker's labelling does not map onto Android's SELinux policy.
setenforce 0

# /tmp is tmpfs and cleared each boot. The docker/containerd/runc binaries were
# byte-patched /run/* -> /tmp/* because Android's / is read-only and has no /run.
mkdir -p /tmp/docker/plugins /tmp/containerd /tmp/runc
mkdir -p /data/docker/data /data/docker/run

# Go's TLS stack does not read Android's hash-named cert store; use a bundle.
[ -s /data/docker/ca-certificates.crt ] || \
  cat /system/etc/security/cacerts/* > /data/docker/ca-certificates.crt 2>/dev/null

export PATH=/data/docker/bin:$PATH
export SSL_CERT_FILE=/data/docker/ca-certificates.crt
export SSL_CERT_DIR=/system/etc/security/cacerts

nohup /data/docker/bin/dockerd \
  --data-root /data/docker/data \
  --exec-root /data/docker/run \
  --host unix:///data/docker/docker.sock \
  --pidfile /data/docker/docker.pid \
  --iptables=false --ip6tables=false \
  --bridge=none \
  --storage-driver vfs \
  >> /data/docker/dockerd.log 2>&1 &

# ---- SSH (dropbear, key-only) -------------------------------------------
# Dropbear refuses an authorized_keys path whose parents are not root-owned and
# group/other-unwritable. Android's /data is system:system drwxrwx--x, so the
# runtime copy lives under /debug_ramdisk (root:root drwx--x--x). That is tmpfs,
# so it must be recreated every boot from the persistent copy in /data/ssh.
if [ -x /data/ssh/bin/dropbear ]; then
  mkdir -p /debug_ramdisk/ssh
  cp /data/ssh/authorized_keys /debug_ramdisk/ssh/authorized_keys
  chown -R 0:0 /debug_ramdisk/ssh
  chmod 700 /debug_ramdisk/ssh
  chmod 600 /debug_ramdisk/ssh/authorized_keys
  /data/ssh/bin/dropbear \
    -p 8022 \
    -r /data/ssh/dropbear_ed25519_host_key \
    -D /debug_ramdisk/ssh \
    -P /data/ssh/dropbear.pid \
    >> /data/ssh/dropbear.log 2>&1 &
fi
