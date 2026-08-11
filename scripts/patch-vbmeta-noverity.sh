#!/usr/bin/env bash
# Disable dm-verity + AVB verification by patching the vbmeta flags field.
#
# Needed because a custom-built vendor_dlkm/system_dlkm can never match the
# hashtree descriptors in the stock vbmeta, and veritymode=enforcing then
# refuses to mount them.
#
# `fastboot --disable-verity --disable-verification` is the documented way, but
# it fails with a spurious "Failed to find AVB_MAGIC at offset: 0" on a valid
# image (fastboot 37.0.0 / macOS). This patches the byte directly instead.
#
# AVB vbmeta header: flags is a big-endian uint32 at offset 120.
#   bit 0 (1) = HASHTREE_DISABLED
#   bit 1 (2) = VERIFICATION_DISABLED
# Writing 3 sets both. Exactly one byte changes (offset 123).
set -euo pipefail
SRC="${1:?usage: $0 <stock-vbmeta.img> [out.img]}"
DST="${2:-${SRC%.img}_noverity.img}"

python3 - "$SRC" "$DST" <<'PY'
import struct, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
shutil.copyfile(src, dst)
b = bytearray(open(dst, 'rb').read())
assert b[:4] == b'AVB0', "not an AVB vbmeta image"
OFF = 120
old, = struct.unpack_from('>I', b, OFF)
struct.pack_into('>I', b, OFF, 3)
open(dst, 'wb').write(b)
changed = sum(1 for x, y in zip(open(src,'rb').read(), b) if x != y)
print(f"  {dst}")
print(f"  flags {old} -> 3   (hashtree_disabled|verification_disabled)")
print(f"  bytes changed: {changed}   release string: "
      f"{bytes(b[128:176]).rstrip(chr(0).encode()).decode(errors='replace')}")
assert changed == 1, f"expected exactly 1 byte to change, got {changed}"
PY
