#!/bin/bash
# kl4-install-modules.sh - install the KL4 kernel modules on the phone and
# load the daily-use drivers (GPU, thermal, ...).
#
# The kernel Image is built separately (tools/kl4-build-image.sh); this script
# handles the *modules* half: build (optional), stage, copy to the phone's
# /lib/modules/<release>, depmod, modprobe.
#
# Usage: tools/kl4-install-modules.sh [--build] [--boot] [--load] [--list] [--mods "a b"]
#   --build     build only git-changed module dirs (fast; incremental objects reused)
#   --full      with --build: build ALL modules (slow cold pass, ~30min)
#   --boot      if the phone is in Android, boot Fedora first (otherwise stop)
#   --load      modprobe the selected modules after installing
#   --list      only show what is installed and loaded on the phone
#   --mods STR  modules to load with --load (default: "panfrost sprd_thermal")
#
# Env: KL4_PHONE (default root@192.168.42.2), KL4_KEY (default ~/.ssh/id_ed25519)
#
# If the phone is in Android/fastboot it is booted into Fedora first
# (tools/kl4-boot-kde-touch.sh, honouring KL4_BLOB); if it is running Fedora
# but asleep the script stops and asks you to wake it.
set -u -o pipefail

ROOT=/home/logisiteau/pop9-work
SRC=$ROOT/kernel
OUT=$ROOT/build
STAGE=$ROOT/tmp/mods
PHONE=${KL4_PHONE:-root@192.168.42.2}
KEY=${KL4_KEY:-$HOME/.ssh/id_ed25519}
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
	-o BatchMode=yes -o ConnectTimeout=8 -o KexAlgorithms=curve25519-sha256 \
	-i "$KEY")
MAKE_ARGS=(ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-)

DO_BUILD=0
DO_FULL=0
DO_BOOT=0
DO_LOAD=0
DO_LIST=0
LOAD_MODS="panfrost sprd_thermal"

while [ $# -gt 0 ]; do
	case "$1" in
	--build) DO_BUILD=1; shift ;;
	--boot) DO_BOOT=1; shift ;;
	--load) DO_LOAD=1; shift ;;
	--list) DO_LIST=1; shift ;;
	--mods) LOAD_MODS=$2; shift 2 ;;
	--full) DO_FULL=1; shift ;;
	-h|--help) sed -n '2,20p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

say() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die() { say "ERROR: $*" >&2; exit 2; }
phone() { ssh "${SSH_OPTS[@]}" "$PHONE" "$@"; }

[ -d "$OUT" ] || die "missing build dir $OUT"

REL=$(make -s -C "$OUT" "${MAKE_ARGS[@]}" kernelrelease) || die "cannot get kernelrelease"
say "kernel release: $REL"

# Make sure Fedora is up.  If the phone is in Android (or fastboot), boot it
# first; if it is already running Fedora but asleep, say so instead of booting.
ensure_phone() {
	local i
	if phone 'true' >/dev/null 2>&1; then
		return 0
	fi
	if adb devices 2>/dev/null | grep -qw device \
		|| lsusb -d 18d1:4ee8 >/dev/null 2>&1 \
		|| lsusb -d 18d1:4ee0 >/dev/null 2>&1; then
		if [ "$DO_BOOT" != 1 ]; then
			say "phone is in Android - rerun with --boot to boot Fedora first"
			die "not booted"
		fi
		say "phone is in Android - booting Fedora (full output below)"
		"$ROOT/tools/kl4-boot-kde-touch.sh" || die "boot failed"
	elif lsusb -d 1d6b:0104 >/dev/null 2>&1; then
		say "Fedora gadget is present but the phone does not answer ssh"
		say "(it is probably asleep - touch the screen to wake it, then rerun)"
		die "phone asleep"
	else
		die "phone not connected (no Android/fastboot/gadget on USB)"
	fi
	for i in $(seq 1 12); do
		phone 'true' >/dev/null 2>&1 && return 0
		sleep 10
	done
	die "phone did not come up on ssh after boot"
}

ensure_phone

PRESENT=$(phone 'uname -r' 2>/dev/null) || die "phone not reachable via ssh ($PHONE)"
say "phone kernel:   $PRESENT"
if [ "$PRESENT" != "$REL" ]; then
	say "WARNING: phone runs a different release; modules will be installed but"
	say "         cannot be loaded into the running kernel."
fi

if [ "$DO_LIST" = 1 ]; then
	say "installed on the phone:"
	phone "ls -1 /lib/modules/$REL 2>/dev/null | head -5; \
	       echo modules: \$(find /lib/modules/$REL -name '*.ko*' 2>/dev/null | wc -l)" || true
	say "loaded on the phone:"
	phone "lsmod | grep -E 'panfrost|sprd_thermal|snd_soc_sprd|wcn' || echo '(none of the KL4 modules loaded)'" || true
	exit 0
fi

if [ "$DO_BUILD" = 1 ]; then
	# Preflight (added 2026-12-14): snapshot .config, and refuse to
	# build if it no longer matches the config embedded in the
	# Image these modules will pair with. A raw x86 `make` once
	# regenerated build/.config for the wrong arch via syncconfig;
	# the hash check catches that class of error before building.
	cp -p "$OUT/.config" "$OUT/.config.bak-$(date +%Y%m%d-%H%M%S)" \
		|| die "cannot backup build/.config"
	if [ -s "$OUT/arch/arm64/boot/Image" ]; then
		mkdir -p "$ROOT/tmp"
		imgcfg=$(mktemp "$ROOT/tmp/kl4-imgcfg.XXXXXX") \
			|| die "mktemp failed"
		"$SRC/scripts/extract-ikconfig" \
			"$OUT/arch/arm64/boot/Image" >"$imgcfg" \
			|| { rm -f "$imgcfg"; die "extract-ikconfig from Image failed"; }
		imghash=$(sha256sum "$imgcfg" | cut -d' ' -f1)
		rm -f "$imgcfg"
		cfghash=$(sha256sum "$OUT/.config" | cut -d' ' -f1)
		[ "$imghash" = "$cfghash" ] || die "build/.config sha $cfghash does not match Image embedded config $imghash - refusing to build (restore .config via extract-ikconfig from the Image)"
		say "config preflight ok (sha ${cfghash:0:8} matches Image)"
	fi
	# Build-state diffing: remember HEAD/config/Image of the last
	# successful build in $OUT/.kl4-build-state so changed-module
	# detection works across commits (git status alone only sees
	# uncommitted changes). Union of: diff since recorded HEAD,
	# current dirty files. Config-hash mismatch warns full rebuild.
	STATE="$OUT/.kl4-build-state"
	LAST_HEAD=""; LAST_CFG=""
	if [ -s "$STATE" ]; then
		LAST_HEAD=$(sed -n 's/^HEAD=//p' "$STATE" | head -1)
		LAST_CFG=$(sed -n 's/^CONFIG_SHA=//p' "$STATE" | head -1)
	fi
	CUR_CFG=$(sha256sum "$OUT/.config" | cut -d' ' -f1)
	if [ -n "$LAST_CFG" ] && [ "$LAST_CFG" != "$CUR_CFG" ]; then
		say "WARNING: .config changed since last build (state ${LAST_CFG:0:8} vs now ${CUR_CFG:0:8}) - ABI may differ, consider --full"
	fi
	changed_files=""
	if [ -n "$LAST_HEAD" ] && git -C "$SRC" rev-parse --verify -q "$LAST_HEAD" >/dev/null 2>&1; then
		changed_files=$(git -C "$SRC" diff --name-only "$LAST_HEAD" 2>/dev/null || true)
	fi
	changed_files="$changed_files
$(git -C "$SRC" status --porcelain 2>/dev/null | sed 's/^...//' | grep -E '\.(c|h)$' || true)"
	CHANGED_DIRS=$(printf '%s\n' "$changed_files" | grep -E '\.(c|h)$' \
		| xargs -r -n1 dirname | sort -u | grep -v '^include' || true)
	if [ "${DO_FULL:-0}" = 1 ]; then
		say "building ALL modules (-j$(nproc)) [--full]"
		make -C "$OUT" "${MAKE_ARGS[@]}" -j"$(nproc)" modules \
			|| die "module build failed"
	elif [ -z "$CHANGED_DIRS" ]; then
		say "no changed module sources since last build - skipping module build"
	else
		say "building only changed module dirs (diff since ${LAST_HEAD:-HEAD}):"
		for d in $CHANGED_DIRS; do
			say "  M=$d"
			make -C "$OUT" "${MAKE_ARGS[@]}" -j"$(nproc)" \
				"M=$SRC/$d" modules \
				|| die "module build failed for $d"
			# With O= builds, M=<abs src> puts .ko in the source
			# tree; sync them back into the build dir.
			mkdir -p "$OUT/$d"
			cp -f "$SRC/$d"/*.ko "$OUT/$d/" 2>/dev/null || true
		done
	fi
fi

if [ "${DO_FULL:-0}" = 1 ]; then
	NKO=$(find "$OUT" -name '*.ko' 2>/dev/null | wc -l)
	[ "$NKO" -gt 0 ] || die "no .ko files in $OUT - run with --build first"
	say "staging $NKO modules via modules_install (debug info stripped)"
	rm -rf "$STAGE"
	make -C "$OUT" "${MAKE_ARGS[@]}" INSTALL_MOD_PATH="$STAGE" INSTALL_MOD_STRIP=1 modules_install \
		|| die "modules_install failed"
	rm -f "$STAGE/lib/modules/$REL/build" "$STAGE/lib/modules/$REL/source"
else
	# Changed-only install: copy just the rebuilt .ko files (stripped)
	# to the staging tree at their kernel/ paths. modules_install
	# needs a complete .ko set, which a changed-only build lacks.
	STAGE="$ROOT/tmp/mods-changed"
	rm -rf "$STAGE"
	for d in $CHANGED_DIRS; do
		for ko in "$OUT/$d"/*.ko; do
			[ -e "$ko" ] || continue
			dest="$STAGE/lib/modules/$REL/kernel/$d"
			mkdir -p "$dest"
			${CROSS_COMPILE:-aarch64-linux-gnu-}strip --strip-debug "$ko" -o "$dest/$(basename "$ko")" \
				|| cp -f "$ko" "$dest/"
		done
	done
	NKO=$(find "$STAGE" -name '*.ko' 2>/dev/null | wc -l)
	[ "$NKO" -gt 0 ] || die "no changed .ko files staged - nothing built?"
	say "staging $NKO changed modules"
fi

# Record the kernel config these modules were built with.  CONFIG_MODVERSIONS
# is off, so vermagic does not change when the config does: stale modules load
# silently and crash with wrong struct offsets (tools/kl4-check-modules.sh).
sha256sum "$OUT/.config" | cut -d' ' -f1 \
	> "$STAGE/lib/modules/$REL/.kl4-config-hash"

SIZE=$(du -sh "$STAGE/lib/modules/$REL" | cut -f1)
say "staged $SIZE -> $PHONE:/lib/modules/$REL"

say "copying to the phone (rsync, live progress)"
rsync -a --partial --info=progress2 \
	-e "ssh ${SSH_OPTS[*]}" \
	"$STAGE/lib/modules/$REL/" "$PHONE:/lib/modules/$REL/" \
	|| die "rsync failed"

say "running depmod on the phone"
phone "depmod -a $REL && \
       echo installed: \$(find /lib/modules/$REL -name '*.ko*' | wc -l) modules" \
	|| die "depmod failed on the phone"

# Record build state for next run's diffing.
{
	echo "HEAD=$(git -C "$SRC" rev-parse HEAD 2>/dev/null)"
	echo "CONFIG_SHA=$CUR_CFG"
	echo "IMAGE_SHA=$(sha256sum "$OUT/arch/arm64/boot/Image" 2>/dev/null | cut -d' ' -f1)"
} > "$STATE" 2>/dev/null || true

if [ "$DO_LOAD" = 1 ]; then
	say "loading: $LOAD_MODS"
	for m in $LOAD_MODS; do
		phone "modprobe $m 2>&1 && echo '  $m: ok'" || say "  $m: FAILED"
	done
	say "dmesg (last lines for the loaded drivers):"
	phone "dmesg | grep -iE 'panfrost|mali|thermal|sprd' | tail -12" || true
	say "devices now present:"
	phone "ls /dev/dri/ 2>/dev/null; ls /sys/class/thermal/thermal_zone* 2>/dev/null | wc -l | sed 's/^/thermal zones: /'" || true
fi

say "done"
