#!/bin/sh
set -eu

# Validate ARMv8 Cryptography Extensions (CE) on a live JioRouter AX6000,
# and optionally build + run kernel tcrypt.ko throughput benchmarks.
#
# Usage:
#   ./scripts/test-crypto.sh [root@192.168.1.1]
#   ./scripts/test-crypto.sh [root@192.168.1.1] --bench /path/to/openwrt

ROUTER="${1:-root@192.168.1.1}"
MODE="${2:-}"
OPENWRT_DIR="${3:-}"
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no"

echo "=== 1. CPU & KERNEL CRYPTO MODULES ($ROUTER) ==="
# shellcheck disable=SC2086
ssh $SSH_OPTS "$ROUTER" '
set -eu
grep -m1 "^Features" /proc/cpuinfo
echo "--- Loaded CE modules ---"
lsmod | grep -E "^(aes_ce|ghash_ce)" || { echo "ERROR: ARMv8 CE modules not loaded" >&2; exit 1; }

echo "--- /proc/crypto CE entries ---"
awk "
  /^name/{n=\$3}
  /^driver/{d=\$3}
  /^priority/{p=\$3}
  /^selftest/{s=\$3; if (d ~ /-ce\$/ || d ~ /-ce-/) printf \"%-24s %-24s prio=%-4s selftest=%s\n\", n, d, p, s}
" /proc/crypto | sort -u

missing=0
for drv in aes-ce cbc-aes-ce ccm-aes-ce ctr-aes-ce gcm-aes-ce rfc4106-gcm-aes-ce xts-aes-ce; do
  if ! grep -q "driver.*: $drv" /proc/crypto; then
    echo "FAIL: missing driver $drv" >&2
    missing=1
  fi
done
if grep -B3 "selftest.*: failed" /proc/crypto | grep -q "driver"; then
  echo "FAIL: kernel crypto selftest failure detected" >&2
  exit 1
fi
[ "$missing" -eq 0 ] || exit 1
echo "PASS: all expected ARMv8 CE drivers active and selftest=passed"
'

if [ "$MODE" = "--bench" ]; then
  if [ -z "$OPENWRT_DIR" ] || [ ! -d "$OPENWRT_DIR/build_dir" ]; then
    echo "Usage: $0 [root@192.168.1.1] --bench /path/to/openwrt" >&2
    exit 1
  fi

  LDIR="$(find "$OPENWRT_DIR/build_dir" -maxdepth 3 -type d -name 'linux-6.*' | head -n 1)"
  CC_PATH="$(find "$OPENWRT_DIR/staging_dir" -path '*/bin/aarch64-openwrt-linux-musl-gcc' | head -n 1)"
  if [ -z "$LDIR" ] || [ -z "$CC_PATH" ]; then
    echo "Error: built kernel dir or cross-compiler not found under $OPENWRT_DIR" >&2
    exit 1
  fi

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  cp "$LDIR/crypto/tcrypt.c" "$LDIR/crypto/"*.h "$TMP_DIR/"
  echo 'obj-m := tcrypt.o' > "$TMP_DIR/Makefile"

  PATH="$(dirname "$CC_PATH"):$PATH" STAGING_DIR="$OPENWRT_DIR/staging_dir" \
    make -C "$LDIR" M="$TMP_DIR" ARCH=arm64 CROSS_COMPILE=aarch64-openwrt-linux-musl- modules

  echo "=== 2. RUNNING KERNEL TCRYPT BENCHMARKS ON $ROUTER ==="
  # shellcheck disable=SC2086
  ssh $SSH_OPTS "$ROUTER" "cat > /tmp/tcrypt.ko" < "$TMP_DIR/tcrypt.ko"
  # shellcheck disable=SC2086
  ssh $SSH_OPTS "$ROUTER" '
    insmod /tmp/tcrypt.ko mode=200 sec=1 2>/dev/null || true
    insmod /tmp/tcrypt.ko mode=211 sec=1 2>/dev/null || true
    rm -f /tmp/tcrypt.ko
    dmesg | grep -E "tcrypt: testing|tcrypt: test .*(1420 byte|1424 byte|4096 byte|8192 byte)" | tail -n 60
  '
fi
