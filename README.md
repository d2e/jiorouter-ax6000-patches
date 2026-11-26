# JioRouter AX6000 (JIDU6J11) — `ath11k` Memory & `kmod-tun` Patch Bundle

Separate, modular OpenWrt patches and config fragments for 512 MiB **JioRouter AX6000 (`qualcommbe/ipq95xx`, `jiorouter_ax6000-jidu6j11`)** builds on OpenWrt `main` (tested on `r38465-2ccaccdb98`, Linux `6.18.60`, `mac80211` `backports-7.2`).

## Contents

### 1. Kernel / Wi-Fi (`ath11k`) Patches
Located under `patches/package/kernel/mac80211/patches/ath11k/`:

- **`961-wifi-ath11k-use-kmalloc-backed-skbs-for-rx-ring-buffers.patch`** (Michael Phan / OpenWrt PR [#24713](https://github.com/openwrt/openwrt/pull/24713))
  - Replaces `dev_alloc_skb()` with `alloc_skb(..., GFP_ATOMIC)` + `skb_reserve(skb, NET_SKB_PAD)` in both `dp_rx.c` (`ath11k_dp_rxbufs_replenish`, `ath11k_dp_rx_alloc_mon_status_buf`) and `ce.c` (`ath11k_ce_rx_post_pipe`).
  - Eliminates shared per-CPU `page_frag` 32 KB compound-page pinning so `MemAvailable` remains flat over long uptimes.
- **`999-ath11k-reduce-rx-monitor-rings.patch`** (Sahil Bakshi / `SahilB69/jidu6j11-openwrt`, rebased for `backports-7.2`)
  - Shrinks pre-filled `ath11k` RXDMA and monitor rings in `drivers/net/wireless/ath/ath11k/dp.h` per pdev:
    - `DP_RXDMA_BUF_RING_SIZE`: `4096` → `2048`
    - `DP_RXDMA_MON_STATUS_RING_SIZE`: `1024` → `256`
    - `DP_RXDMA_MONITOR_BUF_RING_SIZE`: `4096` → `256`
    - `DP_RXDMA_MONITOR_DST_RING_SIZE`: `2048` → `512`
    - `DP_RXDMA_MONITOR_DESC_RING_SIZE`: `4096` → `256`

### 2. Config Fragments
- **`config/memory-bundle.diffconfig`**: minimal add-on (`kmod-tun`, `kmod-zram`, `zram-swap`)
  - `kmod-tun` bakes in `tun.ko` (`/dev/net/tun`) so user-space VPNs like Tailscale can be installed post-flash without kernel vermagic mismatch.
  - `zram-swap` (`kmod-zram`) enables compressed swap on `/dev/zram0`.
- **`config/qualcomm.diffconfig`**: full device diffconfig (`qualcommbe/ipq95xx`, `jiorouter_ax6000-jidu6j11`, `wpad-mesh-mbedtls`, `kmod-tcp-bbr`, `kmod-sched-cake`, `kmod-sched-core`, `kmod-tun`, `kmod-zram`, `zram-swap`).

## Measured On-Device Impact (`JioRouter AX6000 JIDU6J11`)
Measured on live hardware (`r38465-2ccaccdb98`, kernel `6.18.60`, `FW memory mode: 2`, `phy1-sta0` connected):

| Metric (`/proc/meminfo`) | Before (`961` + `kmod-tun`) | After (`961` + `999` + `zram-swap` + `kmod-tun`) | Delta |
| :--- | ---: | ---: | ---: |
| `MemTotal` | `442,228` kB | `442,228` kB | `0` kB |
| `MemAvailable` | `138,496` kB (~135.2 MiB) | `195,392` kB (~190.8 MiB) | **`+56,896` kB (+55.6 MiB / +41.1%)** |
| `MemFree` | `134,588` kB (~131.4 MiB) | `192,048` kB (~187.5 MiB) | **`+57,460` kB (+56.1 MiB)** |
| `Slab` (`SUnreclaim`) | `142,320` (`131,460`) kB | `85,788` (`74,976`) kB | **`-56,532` (`-56,484`) kB (-55.2 MiB)** |
| `SwapTotal` (`/dev/zram0`) | `0` kB | `220,156` kB (~215.0 MiB) | **`+220,156` kB** |

## Usage

```sh
./scripts/apply.sh /path/to/openwrt
```

Or copy patches and append config manually:

```sh
cp patches/package/kernel/mac80211/patches/ath11k/*.patch \
   /path/to/openwrt/package/kernel/mac80211/patches/ath11k/
cat config/memory-bundle.diffconfig >> /path/to/openwrt/.config
make -C /path/to/openwrt defconfig
```
