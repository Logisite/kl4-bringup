#!/bin/sh
# kl4-check-modules.sh - warn/fail if the staged modules were built for a
# different kernel config than the current Image.
#
# CONFIG_MODVERSIONS is off in this kernel, so the module vermagic only
# carries the release string.  A config change (e.g. enabling a debug option)
# alters struct layouts, the old modules still load, and the phone crashes at
# boot with a bogus oops (seen: rpc_new_dir NULL deref in sunrpc, kernel
# #64/#65).  Whenever the config changes, rebuild and reinstall the modules.
#
# Usage: tools/kl4-check-modules.sh [--strict]
#   exit 0  modules match (or nothing is staged)
#   exit 1  mismatch (with --strict) / always prints a loud warning
set -u

ROOT=/home/logisiteau/pop9-work
OUT=$ROOT/build
STAGE=$ROOT/tmp/mods
REL=$(make -s -C "$OUT" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- kernelrelease) || exit 2
WANT=$(sha256sum "$OUT/.config" | cut -d' ' -f1)
HAVE=$(cat "$STAGE/lib/modules/$REL/.kl4-config-hash" 2>/dev/null || true)

if [ -z "$HAVE" ]; then
	echo "kl4-check-modules: no staged modules for $REL (or no config hash recorded)"
	exit 0
fi

if [ "$WANT" = "$HAVE" ]; then
	echo "kl4-check-modules: staged modules match build/.config ($REL)"
	exit 0
fi

cat >&2 <<EOF
########################################################################
# WARNING: the staged modules were built with a DIFFERENT kernel config!
#   staged: $HAVE
#   now:    $WANT
# CONFIG_MODVERSIONS is off, so these modules WILL load and can crash the
# phone at boot with wrong struct offsets.
# Rebuild and reinstall them first:
#   tools/kl4-install-modules.sh --build
########################################################################
EOF
[ "${1:-}" = "--strict" ] && exit 1
exit 0
