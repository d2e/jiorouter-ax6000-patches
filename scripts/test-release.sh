#!/bin/sh
# test-release.sh — Post-flash validation suite for JioRouter AX6000 (JIDU6411)
# Release: v2026.11.28-r38465
#
# Runs all checks from the release notes validation table on a live router.
# Every test prints PASS or FAIL with the observed value.
#
# Usage:
#   ./scripts/test-release.sh [root@192.168.1.1]
#
# Optional WireGuard + iperf3 tunnel benchmark (requires iperf3 on this PC):
#   ./scripts/test-release.sh [root@192.168.1.1] --wg
#
# Optional forwarding baseline (requires iperf3 on 192.168.0.51):
#   ./scripts/test-release.sh [root@192.168.1.1] --fwd

set -eu
ROUTER="${1:-root@192.168.1.1}"
MODE="${2:-}"
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
PASS=0; FAIL=0

pass() { echo "  PASS: $*"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
header() { printf '\n=== %s ===\n' "$*"; }

# ─── 1. KERNEL & BUILD ───────────────────────────────────────────────────────
header "1. KERNEL & BUILD INFO"
INFO=$($SSH "$ROUTER" 'uname -r; cat /etc/openwrt_release | grep -E "DISTRIB_REVISION|DISTRIB_CODENAME"')
echo "$INFO"
echo "$INFO" | grep -q "6.18" && pass "Kernel 6.18.x running" || fail "Expected kernel 6.18.x"
echo "$INFO" | grep -q "r38465" && pass "OpenWrt revision r38465" || fail "Expected r38465 in DISTRIB_REVISION"

# ─── 2. MEMORY ───────────────────────────────────────────────────────────────
header "2. MEMORY"
MEM=$($SSH "$ROUTER" 'cat /proc/meminfo | grep -E "MemTotal|MemFree|MemAvailable|Slab|SUnreclaim"')
echo "$MEM"
AVAIL=$(echo "$MEM" | awk '/MemAvailable/{print $2}')
if [ -n "$AVAIL" ] && [ "$AVAIL" -ge 220000 ]; then
    pass "MemAvailable >= 220,000 kB (got ${AVAIL} kB)"
else
    fail "MemAvailable too low: ${AVAIL:-unknown} kB (expected >= 220,000 kB)"
fi
USED=$($SSH "$ROUTER" 'free -k | awk "/^Mem/{print $3}"')
if [ -n "$USED" ] && [ "$USED" -le 190000 ]; then
    pass "RAM used <= 190,000 kB (got ${USED} kB)"
else
    fail "RAM used too high: ${USED:-unknown} kB (expected <= 190,000 kB)"
fi

# ─── 3. CPU GOVERNOR & THERMALS ──────────────────────────────────────────────
header "3. CPU GOVERNOR & THERMALS"
GOV=$($SSH "$ROUTER" 'cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2>/dev/null | sort -u || echo "unknown"')
echo "  Governors: $GOV"
echo "$GOV" | grep -q "performance" && pass "CPU governor = performance" || fail "Expected performance governor"

TEMPS=$($SSH "$ROUTER" 'head -n1 /sys/class/thermal/thermal_zone*/temp 2>/dev/null | grep -v "==>" | sort -n | tail -n1')
echo "  Max thermal zone raw: ${TEMPS} (millidegrees)"
if [ -n "$TEMPS" ] && [ "$TEMPS" -lt 85000 ]; then
    pass "Max temperature < 85°C (got $(( TEMPS / 1000 ))°C)"
else
    fail "Temperature too high or unreadable: ${TEMPS:-unknown}"
fi

# ─── 4. ARMv8 CE CRYPTO MODULES ──────────────────────────────────────────────
header "4. ARMv8 CRYPTO EXTENSIONS (ARM-CE)"
$SSH "$ROUTER" 'grep -m1 "^Features" /proc/cpuinfo'
LSMOD=$($SSH "$ROUTER" 'lsmod')

for mod in aes_ce_cipher aes_ce_blk aes_ce_ccm ghash_ce; do
    echo "$LSMOD" | grep -q "^$mod" \
        && pass "Module loaded: $mod" \
        || fail "Module NOT loaded: $mod"
done

CRYPTO=$($SSH "$ROUTER" 'cat /proc/crypto')
for drv in aes-ce cbc-aes-ce ccm-aes-ce gcm-aes-ce rfc4106-gcm-aes-ce ghash-ce; do
    echo "$CRYPTO" | grep -q "driver.*: $drv" \
        && pass "/proc/crypto driver active: $drv" \
        || fail "/proc/crypto driver MISSING: $drv"
done

# Priority check — CE must beat generic (prio >= 250)
PRIO=$($SSH "$ROUTER" 'awk "/^driver.*gcm-aes-ce/{found=1} found && /^priority/{print $3; exit}" /proc/crypto')
if [ -n "$PRIO" ] && [ "$PRIO" -ge 250 ]; then
    pass "gcm-aes-ce priority >= 250 (got $PRIO)"
else
    fail "gcm-aes-ce priority too low or missing: ${PRIO:-unknown}"
fi

# Selftest check
$SSH "$ROUTER" 'grep -B3 "selftest.*: failed" /proc/crypto | grep -q "driver"' \
    && fail "crypto selftest FAILURE detected in /proc/crypto" \
    || pass "No crypto selftest failures in /proc/crypto"

# QCE must NOT be loaded
echo "$LSMOD" | grep -q "^qce" \
    && fail "QCE module loaded — should be absent on retail JIDU6411" \
    || pass "QCE driver (qce.ko) correctly absent"

# ─── 5. QCE / DMA DT NODES DISABLED ─────────────────────────────────────────
header "5. DEVICE TREE — QCE & DMA NODES"
CRYPTO_STATUS=$($SSH "$ROUTER" 'tr "\0" "\n" < /sys/firmware/devicetree/base/soc@0/crypto@73a000/status 2>/dev/null || echo "MISSING"')
DMA_STATUS=$($SSH "$ROUTER" 'tr "\0" "\n" < /sys/firmware/devicetree/base/soc@0/dma-controller@704000/status 2>/dev/null || echo "MISSING"')
echo "  crypto@73a000/status: $CRYPTO_STATUS"
echo "  dma-controller@704000/status: $DMA_STATUS"
echo "$CRYPTO_STATUS" | grep -q "disabled" && pass "crypto@73a000 status = disabled" || fail "crypto@73a000 not disabled: $CRYPTO_STATUS"
echo "$DMA_STATUS" | grep -q "disabled"    && pass "dma-controller@704000 status = disabled" || fail "dma-controller@704000 not disabled: $DMA_STATUS"

# ─── 6. CLOCK CONTROLLER sync_state() ────────────────────────────────────────
header "6. CLOCK CONTROLLER sync_state()"
SYNCED=$($SSH "$ROUTER" 'cat /sys/devices/platform/soc@0/1800000.clock-controller/state_synced 2>/dev/null || echo "MISSING"')
echo "  state_synced: $SYNCED"
echo "$SYNCED" | grep -q "^1$" && pass "gcc-ipq9574 state_synced = 1 (no stuck sync_state)" || fail "state_synced not 1: $SYNCED"

DMESG_MATCH=$($SSH "$ROUTER" 'dmesg | grep -cE "73a000|704000|qce|sync_state" || true')
echo "  dmesg matches for 73a000/704000/qce/sync_state: $DMESG_MATCH"
[ "${DMESG_MATCH:-0}" -eq 0 ] && pass "No QCE/sync_state warnings in dmesg" || fail "Unexpected QCE/sync_state messages in dmesg ($DMESG_MATCH lines)"

# ─── 7. TRUSTZONE / qcom_scm ─────────────────────────────────────────────────
header "7. TRUSTZONE & qcom_scm"
SCM=$($SSH "$ROUTER" 'ls /sys/devices/platform/firmware:scm/driver 2>/dev/null && echo OK || echo MISSING')
echo "  firmware:scm driver: $SCM"
echo "$SCM" | grep -q "OK" && pass "qcom_scm driver bound to firmware:scm" || fail "qcom_scm not bound"

SCM_DMESG=$($SSH "$ROUTER" 'dmesg | grep "qcom_scm" | head -n1')
echo "  $SCM_DMESG"
echo "$SCM_DMESG" | grep -q "smc arm 64" && pass "qcom_scm SMC convention: smc arm 64" || fail "qcom_scm SMC convention not found"

QFPROM=$($SSH "$ROUTER" 'ls /sys/bus/nvmem/devices/qfprom27/ 2>/dev/null && echo OK || echo MISSING')
echo "  qfprom27 nvmem device: $QFPROM"
echo "$QFPROM" | grep -q "OK" && pass "qfprom27 nvmem device present" || fail "qfprom27 nvmem device missing"

# ─── 8. WIREGUARD ────────────────────────────────────────────────────────────
header "8. WIREGUARD"
WG_VER=$($SSH "$ROUTER" 'wg --version 2>/dev/null || echo MISSING')
echo "  $WG_VER"
echo "$WG_VER" | grep -q "wireguard-tools" && pass "wireguard-tools installed" || fail "wireguard-tools missing"

echo "$LSMOD" | grep -q "^wireguard" && pass "wireguard.ko loaded" || fail "wireguard.ko not loaded"
for dep in libchacha20poly1305 libcurve25519 udp_tunnel; do
    echo "$LSMOD" | grep -q "^$dep" && pass "WireGuard dep loaded: $dep" || fail "WireGuard dep missing: $dep"
done

# ─── 9. LED MONITOR ──────────────────────────────────────────────────────────
header "9. LED INTERNET MONITOR"
LED_STATUS=$($SSH "$ROUTER" '/etc/init.d/led_internet_monitor status 2>/dev/null || echo MISSING')
echo "  Status: $LED_STATUS"
echo "$LED_STATUS" | grep -q "running" && pass "led_internet_monitor running" || fail "led_internet_monitor not running"

# ─── 10. MTD PARTITION TABLE ─────────────────────────────────────────────────
header "10. MTD PARTITION TABLE"
MTD=$($SSH "$ROUTER" 'cat /proc/mtd')
echo "$MTD"
for part in SBL1 QSEE DEVCFG APPSBL ART ubi; do
    echo "$MTD" | grep -q "$part" && pass "MTD partition present: $part" || fail "MTD partition missing: $part"
done

# ─── 11. KEY SERVICES ────────────────────────────────────────────────────────
header "11. KEY SERVICES & PACKAGES"
$SSH "$ROUTER" 'which iperf3 wg wpad 2>/dev/null' | while read -r bin; do
    pass "Binary present: $bin"
done
# transmission should be installed but service should be stopped
TRANS=$($SSH "$ROUTER" '/etc/init.d/transmission status 2>/dev/null || echo "not running"')
echo "  transmission: $TRANS"
echo "$TRANS" | grep -qv "running" && pass "transmission service not running (expected)" || fail "transmission running — disable to save RAM"

# ─── 12. FORWARDING BENCHMARK (optional) ─────────────────────────────────────
if [ "$MODE" = "--fwd" ] || [ "$MODE" = "--wg" ]; then
    header "12. FORWARDING BASELINE (iperf3 -P4 -t10 via 192.168.0.51)"
    $SSH root@192.168.0.51 "pkill -f 'iperf3 -s' 2>/dev/null; iperf3 -s -D" 2>/dev/null || true
    sleep 1

    echo "  Upload (PC -> router -> 192.168.0.51):"
    UP=$(iperf3 -c 192.168.0.51 -P 4 -t 10 2>/dev/null | grep -E "^\[SUM\].*sender" | awk '{print $(NF-1), $NF}')
    echo "  $UP"
    UP_MBPS=$(echo "$UP" | awk '{print $1}' | cut -d. -f1)
    [ "${UP_MBPS:-0}" -ge 800 ] && pass "Upload >= 800 Mbits/sec (got $UP)" || fail "Upload too low: $UP"

    echo "  Download (192.168.0.51 -> router -> PC):"
    DN=$(iperf3 -c 192.168.0.51 -P 4 -t 10 -R 2>/dev/null | grep -E "^\[SUM\].*receiver" | awk '{print $(NF-1), $NF}')
    echo "  $DN"
    DN_MBPS=$(echo "$DN" | awk '{print $1}' | cut -d. -f1)
    [ "${DN_MBPS:-0}" -ge 850 ] && pass "Download >= 850 Mbits/sec (got $DN)" || fail "Download too low: $DN"
    $SSH root@192.168.0.51 "pkill -f 'iperf3 -s' 2>/dev/null" || true
fi

# ─── 13. WIREGUARD TUNNEL BENCHMARK (optional) ───────────────────────────────
if [ "$MODE" = "--wg" ]; then
    header "13. WIREGUARD TUNNEL BENCHMARK"
    command -v iperf3 >/dev/null 2>&1 || { fail "iperf3 not on this PC"; }
    command -v wg     >/dev/null 2>&1 || { fail "wg not on this PC — install wireguard-tools"; }

    R_PRIV=$($SSH "$ROUTER" 'wg genkey')
    R_PUB=$(echo "$R_PRIV"  | $SSH "$ROUTER" 'cat | wg pubkey' 2>/dev/null || echo "$R_PRIV" | wg pubkey)
    P_PRIV=$(wg genkey); P_PUB=$(echo "$P_PRIV" | wg pubkey)

    # Setup router wg0
    $SSH "$ROUTER" "
        ip link del dev wg0 2>/dev/null || true
        umask 077; printf '%s' '$R_PRIV' > /tmp/wg_r.key
        ip link add dev wg0 type wireguard
        wg set wg0 listen-port 51820 private-key /tmp/wg_r.key \\
            peer '$P_PUB' allowed-ips 10.99.99.2/32 endpoint $(ip route get 192.168.1.1 | awk '/src/{print $5}'):51821
        rm -f /tmp/wg_r.key
        ip addr add 10.99.99.1/24 dev wg0
        ip link set mtu 1420 up dev wg0
        nft insert rule inet fw4 input iifname wg0 accept comment temp-wg-test
        pkill -f 'iperf3 -s' 2>/dev/null || true; iperf3 -s -D"

    # Setup PC wg0
    sudo ip link del dev wg0 2>/dev/null || true
    sudo ip link add dev wg0 type wireguard
    sudo wg set wg0 listen-port 51821 private-key <(echo "$P_PRIV") \
        peer "$R_PUB" endpoint 192.168.1.1:51820 allowed-ips 10.99.99.1/32
    sudo ip addr add 10.99.99.2/24 dev wg0
    sudo ip link set mtu 1420 up dev wg0

    sleep 2
    ping -c 3 10.99.99.1 >/dev/null 2>&1 && pass "WireGuard ICMP ping 10.99.99.1 OK" || fail "WireGuard ping failed"

    echo "  WireGuard upload (PC -> wg0):"
    WG_UP=$(iperf3 -c 10.99.99.1 -P 4 -t 10 2>/dev/null | grep -E "^\[SUM\].*sender" | awk '{print $(NF-1), $NF}')
    echo "  $WG_UP"
    WG_UP_M=$(echo "$WG_UP" | awk '{print $1}' | cut -d. -f1)
    [ "${WG_UP_M:-0}" -ge 700 ] && pass "WireGuard upload >= 700 Mbits/sec (got $WG_UP)" || fail "WireGuard upload too low: $WG_UP"

    echo "  WireGuard download (wg0 -> PC):"
    WG_DN=$(iperf3 -c 10.99.99.1 -P 4 -t 10 -R 2>/dev/null | grep -E "^\[SUM\].*receiver" | awk '{print $(NF-1), $NF}')
    echo "  $WG_DN"
    WG_DN_M=$(echo "$WG_DN" | awk '{print $1}' | cut -d. -f1)
    [ "${WG_DN_M:-0}" -ge 700 ] && pass "WireGuard download >= 700 Mbits/sec (got $WG_DN)" || fail "WireGuard download too low: $WG_DN"

    # Cleanup
    sudo ip link del dev wg0 2>/dev/null || true
    $SSH "$ROUTER" "
        ip link del dev wg0 2>/dev/null || true
        pkill -f 'iperf3 -s' 2>/dev/null || true
        H=\$(nft -a list chain inet fw4 input | sed -n 's/.*temp-wg-test.*# handle \([0-9]*\).*/\1/p')
        [ -n \"\$H\" ] && nft delete rule inet fw4 input handle \"\$H\" || true"
    pass "WireGuard tunnel cleaned up"
fi

# ─── SUMMARY ─────────────────────────────────────────────────────────────────
printf '\n════════════════════════════════════════\n'
printf 'RESULTS: %d passed, %d failed\n' "$PASS" "$FAIL"
printf '════════════════════════════════════════\n'
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
