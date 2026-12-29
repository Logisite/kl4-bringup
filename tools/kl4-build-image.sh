#!/bin/bash
# =============================================================================
# *** DEFAULT: --no-reconfig - KEEP the current build/.config AS-IS. ***
# Reconfiguring from kl4-ms-original-Image.bin is OPT-IN (--reconfig) and
# REFUSES to lose symbols (see guard below). The Dec-4 original config
# predates all later subsystem enablement (MD, HI846, IR, torch,
# detectors...); reconfiguring over the evolved build/.config silently
# produced an unbootable kernel once already. Just run the script plain.
# =============================================================================
# kl4-build-image.sh — rebuild the KL4 kernel Image.
#
# The config that produced kl4-ms-original-Image.bin is embedded in that image
# (CONFIG_IKCONFIG=y).  A hand-edited/regenerated build/.config silently lost
# CONFIG_ARCH_SPRD (and DRM_SPRD, MMC_SDHCI_SPRD, ...), which makes a kernel
# that boots into nothing.  That is what --reconfig protects against; the
# evolved build/.config is the golden config (restore it from a known-good
# blob with extract-ikconfig if in doubt).
#
# Usage:
#   tools/kl4-build-image.sh [-j N] [--reconfig] [--reconfig-only]
#
#   (default)        keep the current build/.config and just build
#   --no-reconfig    explicit no-op (accepted, kept for compatibility)
#   --reconfig       replace build/.config from the original image
#                    (aborts if it would lose symbols; KL4_FORCE_RECONFIG=1 overrides)
#   --reconfig-only  extract + olddefconfig + verify, then stop
#   -j N             parallel jobs (default: nproc)
#
# Nothing here touches the phone.  Output: build/arch/arm64/boot/Image
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
SRC=$ROOT/kernel
OUT=$ROOT/build
ORIG=$ROOT/kl4-ms-original-Image.bin
IMAGE=$OUT/arch/arm64/boot/Image
CROSS=aarch64-linux-gnu-
MAKE_ARGS=(ARCH=arm64 CROSS_COMPILE=$CROSS)
LOGD=$ROOT/logs

JOBS=$(nproc)
RECONFIG=0
ONLY=0
while [ $# -gt 0 ]; do
	case "$1" in
	-j) JOBS=$2; shift 2 ;;
	-j*) JOBS=${1#-j}; shift ;;
	--no-reconfig) RECONFIG=0; shift ;;
	--reconfig-only) ONLY=1; shift ;;
	-h|--help) sed -n '2,20p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

[ -d "$SRC" ] && [ -d "$OUT" ] || { echo "missing $SRC or $OUT" >&2; exit 2; }
mkdir -p "$LOGD"

if [ "$RECONFIG" = 1 ]; then
	[ -s "$ORIG" ] || { echo "missing $ORIG" >&2; exit 2; }
	mkdir -p "$ROOT/tmp"
	tmp=$(mktemp "$ROOT/tmp/kl4-config.XXXXXX")
	trap 'rm -f "$tmp"' EXIT
	echo "== extracting config from $ORIG"
	"$SRC/scripts/extract-ikconfig" "$ORIG" >"$tmp" || {
		echo "extract-ikconfig failed" >&2; exit 3; }
	grep -q '^CONFIG_ARCH_SPRD=y' "$tmp" || {
		echo "extracted config has no CONFIG_ARCH_SPRD=y - refusing" >&2
		exit 3; }
	backup=$OUT/.config.bak-$(date +%Y%m%d-%H%M%S)
	if [ -f "$OUT/.config" ]; then
		cp -p "$OUT/.config" "$backup"
		echo "== saved previous config: $backup"
		# Guard: reconfig must not silently lose symbols added since
		# the original image (this wiped Dec 11-16 config evolution
		# once: MD/HI846/IR/torch/etc. -- crcfix125 boot failure).
		# Abort listing lost/changed symbols unless KL4_FORCE_RECONFIG=1.
		lost=$(comm -23 \
			<(grep -E '^CONFIG_[A-Za-z0-9_]+=' "$OUT/.config" | sort) \
			<(grep -E '^CONFIG_[A-Za-z0-9_]+=' "$tmp" | sort) || true)
		if [ -n "$lost" ] && [ "${KL4_FORCE_RECONFIG:-0}" != 1 ]; then
			echo "== REFUSING reconfig: extracted config loses/changes these symbols:" >&2
			echo "$lost" >&2
			echo "== current .config preserved. Use --no-reconfig, or KL4_FORCE_RECONFIG=1 to override." >&2
			exit 3
		fi
	fi
	cp "$tmp" "$OUT/.config"
	echo "== build/.config replaced from the image ($(grep -c '^CONFIG_' "$tmp") CONFIG lines)"
	make -C "$OUT" "${MAKE_ARGS[@]}" olddefconfig >/dev/null || {
		echo "olddefconfig failed" >&2; exit 3; }
fi

echo "== config check"
missing=0
for sym in CONFIG_ARCH_SPRD=y CONFIG_DRM_SPRD=y CONFIG_MMC_SDHCI_SPRD=y \
	CONFIG_TOUCHSCREEN_OMNIVISION_TCM=y CONFIG_USB_GADGET=y \
	CONFIG_USB_CONFIGFS_RNDIS=y; do
	if ! grep -qx "$sym" "$OUT/.config"; then
		echo "   MISSING $sym"
		missing=1
	fi
done
[ "$missing" = 0 ] || { echo "config is incomplete - aborting" >&2; exit 3; }
echo "   ok ($(grep -c '^CONFIG_' "$OUT/.config") CONFIG lines)"

# Snapshot the exact config about to be built (a wrong-arch raw
# `make` once mangled build/.config via syncconfig; backups make
# recovery a copy instead of a reconstruction).
cp -p "$OUT/.config" "$OUT/.config.bak-$(date +%Y%m%d-%H%M%S)" && \
	echo "   config snapshot saved"

if [ "$ONLY" = 1 ]; then
	echo "== reconfig only, not building"
	exit 0
fi

LOG=$LOGD/build-image-$(date +%Y%m%d-%H%M%S).log
echo "== building Image with -j$JOBS (log: $LOG)"
if ! make -C "$OUT" -j"$JOBS" "${MAKE_ARGS[@]}" Image >"$LOG" 2>&1; then
	echo "== build FAILED, last lines:" >&2
	grep -aE 'error:|Error [0-9]|No rule' "$LOG" | tail -20 >&2 || true
	echo "   full log: $LOG" >&2
	exit 4
fi

echo "== built: $IMAGE"
python3 - "$IMAGE" <<'PY'
import struct, sys, os
p = sys.argv[1]
with open(p, 'rb') as f:
    h = f.read(64)
code0, code1, text_off, img_size, flags, r2, r3, r4 = struct.unpack('<IIQQQQQQ', h[:56])
print('   file_size=%d image_size=%#x flags=%#x magic=%r'
      % (os.path.getsize(p), img_size, flags, h[56:60]))
if h[56:60] != b'ARM\x64':
    print('   WARNING: not an arm64 Image', file=sys.stderr)
PY
echo "== done.  Next: tools/kl4-make-blob.sh (see blobbuild.py) or run make again to resume."
