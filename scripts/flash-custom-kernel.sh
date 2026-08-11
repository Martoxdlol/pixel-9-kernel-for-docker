#!/usr/bin/env bash
# Flash a locally built shusky kernel to a Pixel 8 (shiba).
#
# Order matters — see docs/00-lessons.md D4:
#   logical partitions are flashed from fastbootd, which runs on the CURRENTLY
#   INSTALLED kernel. Do them first, while the known-good stock kernel is still
#   in place; only then replace the kernel itself.
#
# Requires: unlocked bootloader, device in fastboot, stock vbmeta.img available.
set -euo pipefail
DIST="${1:?usage: $0 <out/shusky/dist> [stock-vbmeta.img]}"
VBMETA="${2:-restore/stock/vbmeta.img}"
HERE="$(cd "$(dirname "$0")" && pwd)"

for f in boot.img dtbo.img vendor_kernel_boot.img vendor_dlkm.img system_dlkm.img; do
  [ -f "$DIST/$f" ] || { echo "missing $DIST/$f" >&2; exit 1; }
done
[ -f "$VBMETA" ] || { echo "missing stock vbmeta: $VBMETA" >&2; exit 1; }

echo "== device =="
fastboot devices -l
fastboot getvar battery-soc 2>&1 | grep -i battery-soc || true
echo "!! ensure battery >= 50% before continuing"

# Slot b only: slot a is unbootable on this device and has no logical
# partitions in super. NEVER --set-active=a.
fastboot --set-active=b

echo "== 1/4 fastbootd (runs on the stock kernel) =="
fastboot reboot fastboot
sleep 8
fastboot getvar is-userspace 2>&1 | grep -i userspace

echo "== 2/4 logical partitions =="
fastboot flash vendor_dlkm  "$DIST/vendor_dlkm.img"
fastboot flash system_dlkm  "$DIST/system_dlkm.img"

echo "== 3/4 back to bootloader =="
fastboot reboot bootloader
sleep 10

echo "== 4/4 vbmeta (verity off) + kernel =="
"$HERE/patch-vbmeta-noverity.sh" "$VBMETA" /tmp/vbmeta_noverity.img
fastboot flash vbmeta             /tmp/vbmeta_noverity.img
fastboot flash boot               "$DIST/boot.img"
fastboot flash dtbo               "$DIST/dtbo.img"
fastboot flash vendor_kernel_boot "$DIST/vendor_kernel_boot.img"

echo "== rebooting =="
fastboot reboot
cat <<'MSG'

Verify once booted (USB debugging must be re-enabled if /data was wiped):
  adb shell uname -r                  # expect 6.1.124-android14-11
  adb shell ls /proc/self/ns/         # MUST now include: pid ipc user
  adb shell 'dmesg | grep -iE "disagrees about version|Unknown symbol"'   # expect none
If it does not boot: hold Power+VolDown, then docs/04-restore.md Tier 1.
MSG
