#!/bin/bash
cd ~/shusky-kernel
exec > chain4.log 2>&1
set -x
# Canonical (savedefconfig-clean) defconfig is the baseline. Do NOT re-run
# apply-docker-configs.sh: it would re-append a non-canonical block and the
# Kleaf check_defconfig gate would reject it again.
cp gki_defconfig.docker.canonical aosp/arch/arm64/configs/gki_defconfig

# Gate 1: generated .config must really enable PID_NS (it is absent from the
# defconfig because it is a kernel default once the negative line is removed).
tools/bazel build --config=stamp --config=use_source_tree_aosp //aosp:kernel_aarch64_config || {
  echo "FATAL: config target failed"; touch chain.failed; exit 1; }
C=bazel-bin/aosp/kernel_aarch64_config/out_dir/.config
for f in PID_NS SYSVIPC IPC_NS POSIX_MQUEUE CGROUP_DEVICE BRIDGE_NETFILTER NETFILTER_XT_MATCH_ADDRTYPE IP_VS NETFILTER_XT_MATCH_IPVS IP6_NF_NAT IP6_NF_TARGET_MASQUERADE; do
  grep -q "^CONFIG_$f=y" "$C" || { echo "FATAL: CONFIG_$f not =y in generated .config"; touch chain.failed; exit 1; }
done
echo "GATE1_OK all required flags =y in generated .config"

# Gate 2: full build
date -u "+BUILD_START %Y-%m-%dT%H:%M:%SZ"
tools/bazel run \
  --config=stamp \
  --config=shusky \
  --config=use_source_tree_aosp \
  --config=no_download_gki_fips140 \
  //private/devices/google/shusky:zuma_shusky_dist
rc=$?
echo "BUILD_EXIT=$rc"
date -u "+BUILD_END %Y-%m-%dT%H:%M:%SZ"
if [ $rc -eq 0 ]; then touch chain.done; else touch chain.failed; fi
