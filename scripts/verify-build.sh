#!/bin/bash
# Wait for the build, then prove the BUILT kernel actually contains the Docker
# configs, by extracting the config embedded in the kernel binary itself
# (CONFIG_IKCONFIG=y). Writes verify.pass or verify.fail.
cd ~/shusky-kernel
exec > verify.log 2>&1
set -x
while [ ! -f chain.done ] && [ ! -f chain.failed ]; do sleep 30; done
if [ -f chain.failed ]; then echo "RESULT: BUILD CHAIN FAILED (see chain2.log)"; touch verify.fail; exit 1; fi
grep -aE 'BUILD_START|BUILD_EXIT|BUILD_END' chain2.log

D=out/shusky/dist
echo "=== dist artifacts ==="
ls -l "$D" 2>/dev/null | head -40

REQ="PID_NS SYSVIPC IPC_NS POSIX_MQUEUE CGROUP_DEVICE BRIDGE_NETFILTER NETFILTER_XT_MATCH_ADDRTYPE IP_VS NETFILTER_XT_MATCH_IPVS IP6_NF_NAT IP6_NF_TARGET_MASQUERADE"
ok=1
rm -f ikconfig.txt

# Authoritative: config embedded in the built kernel image.
for cand in "$D/Image" "$D/boot.img" "$D/Image.lz4" "$D/vmlinux"; do
  [ -f "$cand" ] || continue
  if aosp/scripts/extract-ikconfig "$cand" > ikconfig.txt 2>/dev/null && [ -s ikconfig.txt ]; then
    echo "=== IKCONFIG extracted from $cand ($(wc -l < ikconfig.txt) lines) ==="
    break
  fi
  rm -f ikconfig.txt
done

if [ -s ikconfig.txt ]; then
  echo "=== BUILT KERNEL: required Docker flags ==="
  for f in $REQ; do
    v=$(grep -E "^CONFIG_$f=|^# CONFIG_$f is not set" ikconfig.txt | head -1)
    printf '  %-32s %s\n' "$f" "${v:-<absent>}"
    echo "$v" | grep -q "^CONFIG_$f=y" || ok=0
  done
  echo "=== kernel version embedded ==="
  grep -E '^CONFIG_LOCALVERSION|^CONFIG_IKCONFIG' ikconfig.txt | sed 's/^/  /'
else
  echo "ERROR: could not extract embedded config from any artifact"
  ok=0
fi

echo "=== required images present? ==="
for img in boot.img dtbo.img vendor_kernel_boot.img vendor_dlkm.img system_dlkm.img; do
  if [ -f "$D/$img" ]; then printf '  OK   %-26s %s\n' "$img" "$(du -h "$D/$img" | cut -f1)"
  else printf '  MISS %s\n' "$img"; ok=0; fi
done

if [ $ok -eq 1 ]; then echo "RESULT: PASS - built kernel has all required flags"; touch verify.pass
else echo "RESULT: FAIL - do NOT flash"; touch verify.fail; fi
