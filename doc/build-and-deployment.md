# Build & Deployment Guide

## 1. Apply Patches & Config to OpenWrt

Use the helper script:

```sh
# Option A: append only kmod-tun + kmod-zram + zram-swap to an existing .config
./scripts/apply.sh /path/to/openwrt

# Option B: start from the full qualcommbe/ipq95xx JIDU6J11 diffconfig
./scripts/apply.sh /path/to/openwrt --full-config
```

If `build_dir` already had `mac80211` unpacked from an earlier build, clean and re-prepare `mac80211` so `999-ath11k-reduce-rx-monitor-rings.patch` is applied:

```sh
cd /path/to/openwrt
make package/kernel/mac80211/clean
make package/kernel/mac80211/prepare V=s
```

Verify the patched ring sizes in `backports-*/drivers/net/wireless/ath/ath11k/dp.h`:

```sh
grep -n "DP_RXDMA_BUF_RING_SIZE\|DP_RXDMA_MON_STATUS_RING_SIZE" \
  build_dir/target-*/linux-qualcommbe_ipq95xx/mac80211-regular/backports-*/drivers/net/wireless/ath/ath11k/dp.h
```

## 2. Build the Image

```sh
make -j"$(nproc)"
```

Expected artifacts under `bin/targets/qualcommbe/ipq95xx/`:
- `openwrt-qualcommbe-ipq95xx-jiorouter_ax6000-jidu6j11-squashfs-sysupgrade.bin`
- `openwrt-qualcommbe-ipq95xx-jiorouter_ax6000-jidu6j11.manifest` (check for `kmod-tun`, `kmod-zram`, `zram-swap`)

## 3. Stage, Validate, and Flash (`sysupgrade`)

OpenWrt snapshots without `sftp-server` can transfer the image over plain `ssh`:

```sh
IMG="bin/targets/qualcommbe/ipq95xx/openwrt-qualcommbe-ipq95xx-jiorouter_ax6000-jidu6j11-squashfs-sysupgrade.bin"
sha256sum "$IMG"
ssh root@192.168.1.1 "cat > /tmp/openwrt-jidu6j11-sysupgrade.bin && sha256sum /tmp/openwrt-jidu6j11-sysupgrade.bin && sysupgrade -T /tmp/openwrt-jidu6j11-sysupgrade.bin" < "$IMG"
```

Once `sysupgrade -T` succeeds, flash (preserving existing configuration):

```sh
ssh root@192.168.1.1 "sysupgrade /tmp/openwrt-jidu6j11-sysupgrade.bin"
```

## 4. Post-Flash Verification

After the router finishes rebooting:

```sh
ssh root@192.168.1.1 "
  uname -r
  grep -E 'MemTotal|MemFree|MemAvailable|Slab|SUnreclaim|SwapTotal' /proc/meminfo
  cat /proc/swaps
  ls -l /dev/net/tun /lib/modules/\$(uname -r)/tun.ko
  lsmod | grep -E 'tun|zram'
  apk list -I kmod-tun kmod-zram zram-swap
"
```

To install Tailscale afterward:

```sh
ssh root@192.168.1.1 "apk update && apk add tailscale && service tailscale enable && service tailscale start && tailscale up"
```
