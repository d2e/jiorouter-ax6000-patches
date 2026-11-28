#!/bin/sh
set -eu

if [ $# -lt 1 ]; then
	echo "Usage: $0 /path/to/openwrt [--full-config]" >&2
	exit 1
fi

OPENWRT_DIR="$1"
MODE="${2:-}"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"

ATH11K_DST="$OPENWRT_DIR/package/kernel/mac80211/patches/ath11k"
QUALCOMMBE_DST="$OPENWRT_DIR/target/linux/qualcommbe/patches-6.18"

if [ ! -d "$ATH11K_DST" ]; then
	echo "Error: $ATH11K_DST does not exist" >&2
	exit 1
fi
if [ ! -d "$QUALCOMMBE_DST" ]; then
	echo "Error: $QUALCOMMBE_DST does not exist" >&2
	exit 1
fi

cp -v "$REPO_DIR"/patches/package/kernel/mac80211/patches/ath11k/*.patch "$ATH11K_DST/"
cp -v "$REPO_DIR"/patches/target/linux/qualcommbe/patches-6.18/*.patch "$QUALCOMMBE_DST/"
for p in "$REPO_DIR"/patches/package/kernel/linux/*.patch; do
	[ -f "$p" ] || continue
	if git -C "$OPENWRT_DIR" apply --check "$p" 2>/dev/null; then
		git -C "$OPENWRT_DIR" apply -v "$p"
	fi
done

if [ -d "$REPO_DIR/files" ]; then
	mkdir -p "$OPENWRT_DIR/files"
	cp -av "$REPO_DIR/files/." "$OPENWRT_DIR/files/"
fi

if [ "$MODE" = "--full-config" ]; then
	cp "$REPO_DIR/config/qualcomm.diffconfig" "$OPENWRT_DIR/.config"
else
	cat "$REPO_DIR/config/memory-bundle.diffconfig" >> "$OPENWRT_DIR/.config"
fi

make -C "$OPENWRT_DIR" defconfig
