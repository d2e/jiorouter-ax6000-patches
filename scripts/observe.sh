#!/bin/sh
set -eu

ROUTER="${1:-root@192.168.1.1}"

ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$ROUTER" '
echo "=== SYSTEM ==="
uname -a
uptime

echo "=== MEMORY (/proc/meminfo) ==="
grep -E "^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree|AnonPages|Slab|SReclaimable|SUnreclaim|VmallocUsed):" /proc/meminfo

echo "=== SWAP (/proc/swaps) ==="
cat /proc/swaps

echo "=== TUN & ZRAM ==="
ls -l /dev/net/tun "/lib/modules/$(uname -r)/tun.ko" 2>/dev/null || echo "missing tun device/module"
lsmod | grep -E "^(tun|zram|zsmalloc|ath11k)" || true
apk list -I kmod-tun kmod-zram zram-swap tailscale 2>/dev/null || true

echo "=== WIFI (iwinfo) ==="
iwinfo 2>/dev/null | grep -E "ESSID|Mode|Channel|Signal|Bit Rate" || true

echo "=== MULTI-CORE IRQS (EDMA & ATH11K) ==="
grep -E "CPU0|rxdesc_2|txcmpl_1|DP_EXT_IRQ|reo2host-destination-ring|wbm2host-tx-completions-ring" /proc/interrupts || true

echo "=== TOP PROCESS RSS (kB) ==="
for p in /proc/[0-9]*/status; do
  awk "/^Name:/{n=\$2} /^VmRSS:/{r=\$2} END{if(r>0) printf \"%6d kB  %s\n\", r, n}" "$p" 2>/dev/null
done | sort -rn | head -n 10

echo "=== DMESG (OOM / ath11k / memory mode) ==="
dmesg | grep -iE "oom|killed process|FW memory mode|ath11k.*(error|fail|crash)|zram|affinity" | tail -n 15 || true
'
