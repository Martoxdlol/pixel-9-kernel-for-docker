#!/usr/bin/env bash
# Cross-compile iptables 1.8.11 for Android with the `ipvs` match extension.
#
# WHY: Android ships iptables v1.8.11 (legacy) built with a reduced extension
# set. It has no `libxt_ipvs`, so `iptables -m ipvs` fails with
#
#     iptables v1.8.11 (legacy): Couldn't find match `ipvs'
#
# Docker Swarm needs that match to program its load balancer:
#
#     -t nat -A POSTROUTING -m ipvs --ipvs -d 10.0.1.0/24 -j SNAT --to-source ...
#
# Without it the LB rules are never installed, so service VIPs resolve via DNS
# and then refuse every connection. The kernel side is fine once
# CONFIG_NETFILTER_XT_MATCH_IPVS and the IP_VS sub-options are built in.
#
# Three Android-specific porting fixes are applied below:
#   1. bionic has no `prioritynames`/`facilitynames` (glibc's SYSLOG_NAMES
#      extension) which extensions/libxt_LOG.c uses -> supply a compat header.
#   2. bionic defines O_PATH as a macro in <fcntl.h>; libxt_cgroup.c uses it as
#      an enum identifier -> #undef it before the enum.
#   3. Upstream hardcodes /run/xtables.lock. Android has no /run and / is
#      read-only, so iptables exits with status 4 ("resource problem") and
#      dockerd fails with "failed to create NAT chain DOCKER".
#      -> --with-xt-lock-name=/tmp/xtables.lock  (/tmp is a writable tmpfs)
#
# --disable-nftables avoids needing libmnl/libnftnl. We only need legacy, which
# is what Android uses and what our NF_TABLES=off kernel supports.
#
# Install the result as /data/docker/bin/xtables-legacy-multi with symlinks, and
# make sure /data/docker/bin precedes /system/bin in dockerd's PATH.
set -euo pipefail

NDK="${NDK:-$HOME/shusky-kernel/prebuilts/ndk-r23}"
VER="${VER:-1.8.11}"
WORK="${WORK:-$HOME/iptables-build}"
API="${API:-29}"

TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
[ -d "$TC" ] || { echo "NDK toolchain not found at $TC" >&2; exit 1; }

mkdir -p "$WORK" && cd "$WORK"
[ -f "iptables-$VER.tar.xz" ] || \
  curl -fsSLO "https://www.netfilter.org/projects/iptables/files/iptables-$VER.tar.xz"
rm -rf "iptables-$VER" && tar xf "iptables-$VER.tar.xz"
cd "iptables-$VER"

# fix 1: glibc SYSLOG_NAMES tables that bionic omits
cat > syslog_names_compat.h <<'EOF'
#ifndef IPTABLES_SYSLOG_NAMES_COMPAT_H
#define IPTABLES_SYSLOG_NAMES_COMPAT_H
#include <syslog.h>
typedef struct _code { const char *c_name; int c_val; } CODE;
static const CODE prioritynames[] = {
    {"alert",LOG_ALERT},{"crit",LOG_CRIT},{"debug",LOG_DEBUG},{"emerg",LOG_EMERG},
    {"err",LOG_ERR},{"error",LOG_ERR},{"info",LOG_INFO},{"none",8},
    {"notice",LOG_NOTICE},{"panic",LOG_EMERG},{"warn",LOG_WARNING},
    {"warning",LOG_WARNING},{NULL,-1}
};
static const CODE facilitynames[] = {
    {"auth",LOG_AUTH},{"authpriv",LOG_AUTHPRIV},{"cron",LOG_CRON},{"daemon",LOG_DAEMON},
    {"ftp",LOG_FTP},{"kern",LOG_KERN},{"lpr",LOG_LPR},{"mail",LOG_MAIL},{"news",LOG_NEWS},
    {"syslog",LOG_SYSLOG},{"user",LOG_USER},{"uucp",LOG_UUCP},{"local0",LOG_LOCAL0},
    {"local1",LOG_LOCAL1},{"local2",LOG_LOCAL2},{"local3",LOG_LOCAL3},{"local4",LOG_LOCAL4},
    {"local5",LOG_LOCAL5},{"local6",LOG_LOCAL6},{"local7",LOG_LOCAL7},{NULL,-1}
};
#endif
EOF

# fix 2: O_PATH is a bionic macro, used here as an enum identifier
grep -q '#undef O_PATH' extensions/libxt_cgroup.c || \
  sed -i '0,/^enum {/s//#undef O_PATH\nenum {/' extensions/libxt_cgroup.c

export CC="$TC/bin/aarch64-linux-android$API-clang"
export AR="$TC/bin/llvm-ar" RANLIB="$TC/bin/llvm-ranlib" STRIP="$TC/bin/llvm-strip"
export CFLAGS="-Os -D_GNU_SOURCE -include $PWD/syslog_names_compat.h -Wno-unused-const-variable"
unset LDFLAGS   # configure bakes LDFLAGS into the Makefile; keep it clean

./configure --host=aarch64-linux-android \
  --disable-nftables --disable-shared --enable-static \
  --disable-libipq --without-kernel \
  --with-xt-lock-name=/tmp/xtables.lock          # fix 3

make -j"$(nproc)"

BIN=iptables/xtables-legacy-multi
"$STRIP" "$BIN" 2>/dev/null || true
echo
echo "built: $PWD/$BIN"
file "$BIN"
echo
echo "verify it has the ipvs match:"
strings "$BIN" | grep -q 'xtables.lock' && echo "  lock: $(strings "$BIN" | grep -m1 'xtables\.lock')"
cat <<'EOF'

Install on the device:
  adb push xtables-legacy-multi /data/local/tmp/
  adb shell su -c '
    cp /data/local/tmp/xtables-legacy-multi /data/docker/bin/ &&
    chmod 755 /data/docker/bin/xtables-legacy-multi &&
    cd /data/docker/bin &&
    for n in iptables ip6tables iptables-save iptables-restore \
             ip6tables-save ip6tables-restore; do
      ln -sf xtables-legacy-multi $n
    done'

Check:  /data/docker/bin/iptables -m ipvs --help    # must list --vaddr/--vport
EOF
