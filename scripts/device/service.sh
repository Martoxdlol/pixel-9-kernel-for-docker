#!/system/bin/sh
# Native Docker on Pixel 8 (shiba) - boot setup. Magisk late_start service, root.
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
