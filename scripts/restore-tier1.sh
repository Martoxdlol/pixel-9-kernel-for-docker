#!/usr/bin/env bash
# Tier 1 restore: put the system partitions back to stock, keep userdata.
# See docs/04-restore.md. Use when the device soft-bricks but reaches fastboot.
#
# Reflashes everything this project modified, INCLUDING vbmeta. The device runs
# a vbmeta with verity+verification disabled (flags=3); restoring stock modules
# without restoring stock vbmeta - or vice versa - will not boot, because verity
# would then be enforced against hashes that do not match.
#
# Does NOT remove /data/docker, /data/ssh or the Magisk module: those live in
# userdata. Use Tier 3 (flash-all.sh with -w) or delete them by hand.
set -euo pipefail
STOCK="${1:-restore/stock}"

for f in vbmeta boot dtbo vendor_kernel_boot init_boot vendor_dlkm system_dlkm; do
  [ -f "$STOCK/$f.img" ] || { echo "missing $STOCK/$f.img" >&2; exit 1; }
done

echo "== device =="
fastboot devices -l
fastboot getvar battery-soc 2>&1 | grep -i battery-soc || true
echo "!! ensure battery >= 50%"

# Slot b only: slot a is unbootable on this device. NEVER --set-active=a.
fastboot --set-active=b

echo "== physical partitions (bootloader mode) =="
fastboot flash vbmeta             "$STOCK/vbmeta.img"              # re-enables verity
fastboot flash boot               "$STOCK/boot.img"
fastboot flash dtbo               "$STOCK/dtbo.img"
fastboot flash vendor_kernel_boot "$STOCK/vendor_kernel_boot.img"
fastboot flash init_boot          "$STOCK/init_boot.img"           # removes Magisk

echo "== logical partitions (fastbootd) =="
fastboot reboot fastboot
sleep 8
fastboot flash vendor_dlkm  "$STOCK/vendor_dlkm.img"
fastboot flash system_dlkm  "$STOCK/system_dlkm.img"

fastboot reboot
cat <<'MSG'

Verify once booted:
  adb shell uname -r                 # expect 6.1.145-android14-11 (stock)
  adb shell getenforce               # expect Enforcing
  adb shell ls /proc/self/ns/        # expect NO 'pid' entry = stock kernel back
  adb shell su -c id                 # expect failure - no root

Leftovers in userdata (delete by hand or use Tier 3):
  /data/docker  /data/ssh  /data/adb/modules/dockerhost
MSG
