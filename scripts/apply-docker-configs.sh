#!/bin/bash
# Apply Docker-required kernel configs to the GKI defconfig.
# Tree is aosp/ : //common is only an ALIAS package (common/BUILD.bazel ->
# kernel_package string_flag, build_setting_default = "@//aosp").
set -euo pipefail
cd "$(dirname "$0")"
DEFCONFIG=aosp/arch/arm64/configs/gki_defconfig
[ -s "$DEFCONFIG" ] || { echo "ERROR: $DEFCONFIG missing" >&2; exit 1; }

echo "=== GKI source tree (aosp/) ==="
awk '/^VERSION/{v=$3}/^PATCHLEVEL/{p=$3}/^SUBLEVEL/{s=$3}END{print "  source version: "v"."p"."s}' aosp/Makefile
git -C aosp log -1 --format='  HEAD: %h (%ad)' --date=short
echo "  device currently runs: 6.1.145-android14-11  (source is OLDER - see notes)"
echo
echo "=== KMI strict mode gating ==="
if ls aosp/android/abi_gki_aarch64 >/dev/null 2>&1; then
  echo "  abi_gki_aarch64 present => trim_nonlisted_kmi=True AND kmi_symbol_list_strict_mode=True"
else
  echo "  absent => strict mode OFF"
fi
echo

REQUIRED="PID_NS SYSVIPC IPC_NS CGROUP_DEVICE BRIDGE_NETFILTER NETFILTER_XT_MATCH_ADDRTYPE IP_VS NETFILTER_XT_MATCH_IPVS IP6_NF_NAT IP6_NF_TARGET_MASQUERADE POSIX_MQUEUE"
RECOMMENDED="CGROUP_PIDS CFS_BANDWIDTH USER_NS NET_CLS_CGROUP VXLAN MACVLAN IPVLAN BRIDGE_VLAN_FILTERING HUGETLBFS CHECKPOINT_RESTORE"

cp -n "$DEFCONFIG" "$DEFCONFIG.orig" 2>/dev/null || true
cp "$DEFCONFIG.orig" "$DEFCONFIG"          # always start from pristine => idempotent

echo "=== BEFORE (from pristine .orig) ==="
for f in $REQUIRED; do
  printf '  %-34s %s\n' "$f" "$(grep -E "^CONFIG_$f=|^# CONFIG_$f is not set" "$DEFCONFIG" | head -1 || echo '<absent>')"
done

for f in $REQUIRED $RECOMMENDED; do
  sed -i "/^# CONFIG_$f is not set\$/d; /^CONFIG_$f=/d" "$DEFCONFIG"
done
{
  echo ""
  echo "# --- Docker support (native Docker on shiba) ---"
  for f in $REQUIRED;    do echo "CONFIG_$f=y"; done
  echo "# --- Docker: recommended ---"
  for f in $RECOMMENDED; do echo "CONFIG_$f=y"; done
} >> "$DEFCONFIG"

echo
echo "=== DIFF ==="
diff -u "$DEFCONFIG.orig" "$DEFCONFIG" || true
echo
bad=0
for f in $REQUIRED $RECOMMENDED; do
  grep -qE "^# CONFIG_$f is not set" "$DEFCONFIG" && { echo "  STILL NEGATIVE: $f"; bad=1; }
  [ "$(grep -cE "^CONFIG_$f=y" "$DEFCONFIG")" = "1" ] || { echo "  NOT EXACTLY ONCE: $f"; bad=1; }
done
[ $bad -eq 0 ] && echo "OK: all $(echo $REQUIRED $RECOMMENDED | wc -w) flags set =y exactly once" || exit 1
