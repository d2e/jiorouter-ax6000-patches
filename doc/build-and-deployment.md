# Build, Deployment & Observability Pipeline

## Pipeline Overview

```mermaid
flowchart LR
    A["1. Patch & Config (scripts/apply.sh)"] --> B["2. Build & Manifest Gate (make)"]
    B --> C["3. Stage & Integrity Gate (SHA-256 + sysupgrade -T)"]
    C --> D["4. Flash & Reboot (sysupgrade)"]
    D --> E["5. Post-Flash & Telemetry (scripts/observe.sh)"]

    B -. checks .-> B1["dp.h ring macros + .manifest packages"]
    C -. checks .-> C1["Remote SHA-256 match + tar integrity"]
    E -. monitors .-> E1["MemAvailable, SUnreclaim Slab, /dev/zram0, /dev/net/tun, iwinfo, dmesg"]
```

## 1. Apply Patches & Config to OpenWrt

Use the helper script:

```sh
# Option A: append only kmod-tun + kmod-zram + zram-swap to an existing .config
./scripts/apply.sh /path/to/openwrt

# Option B: start from the full qualcommbe/ipq95xx JIDU6J11 diffconfig
./scripts/apply.sh /path/to/openwrt --full-config
```

If `build_dir` already had `mac80211` or `linux` unpacked from an earlier build, clean and re-prepare both so `9928`, `999`, and `0368/0370/0371` are applied:

```sh
cd /path/to/openwrt
make package/kernel/mac80211/clean
make package/kernel/mac80211/prepare V=s
make target/linux/clean
make target/linux/prepare V=s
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

## 4. Post-Flash Verification & Continuous Observability

Use the included telemetry script against the router (`root@192.168.1.1` by default):

```sh
./scripts/observe.sh root@192.168.1.1
```

It reports:
- **System & Uptime:** kernel version, uptime, load average
- **Memory & Slab:** `MemTotal`, `MemFree`, `MemAvailable`, `Slab`, `SUnreclaim`, `AnonPages`, `Cached`, `VmallocUsed`
- **ZRAM Swap:** `/proc/swaps` (`Size` and `Used` on `/dev/zram0`)
- **Modules & Packages:** `/dev/net/tun`, `tun.ko`, `lsmod` (`tun`, `zram`, `zsmalloc`, `ath11k*`), `apk list -I`
- **Wi-Fi & Errors:** `iwinfo` link rates/signal, top 10 process RSS, and `dmesg` OOM/`ath11k` fault lines

Or run a quick manual check:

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

### Continuous Baseline Watch (Optional)
To sample `MemAvailable`, `SUnreclaim`, and `zram` swap over time from your host:

```sh
while true; do
  date -Iseconds
  ssh root@192.168.1.1 "grep -E 'MemAvailable|MemFree|SUnreclaim|SwapFree' /proc/meminfo"
  sleep 300
done
```

### Installing Tailscale After Verification

```sh
ssh root@192.168.1.1 "apk update && apk add tailscale && service tailscale enable && service tailscale start && tailscale up"
```
