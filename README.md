# JioRouter AX6000 (JIDU6J11) — Memory Optimization & `kmod-tun` Patches

Standalone kernel patches, config fragments, and deployment helper for **JioRouter AX6000 (`qualcommbe/ipq95xx`, `jiorouter_ax6000-jidu6j11`)** on OpenWrt `main` (`r38465-2ccaccdb98`, Linux `6.18.60`, `mac80211` `backports-7.2`).

## Patch Information

| Component | Path | Purpose | Upstream Status |
| :--- | :--- | :--- | :--- |
| **RX ring `kmalloc` leak fix** (`961`) | [`patches/.../961-wifi-ath11k-use-kmalloc-backed-skbs-for-rx-ring-buffers.patch`](patches/package/kernel/mac80211/patches/ath11k/961-wifi-ath11k-use-kmalloc-backed-skbs-for-rx-ring-buffers.patch) | Replaces `dev_alloc_skb()` with `alloc_skb(..., GFP_ATOMIC)` in `dp_rx.c` and `ce.c` to stop `page_frag` 32 KB compound-page pinning | OpenWrt PR [#24713](https://github.com/openwrt/openwrt/pull/24713) (`OPEN`) |
| **RX / monitor ring reduction** (`999`) | [`patches/.../999-ath11k-reduce-rx-monitor-rings.patch`](patches/package/kernel/mac80211/patches/ath11k/999-ath11k-reduce-rx-monitor-rings.patch) | Shrinks pre-filled `ath11k` RXDMA (`4096 → 2048`) and monitor rings (`1024/4096/2048 → 256/512`) in `dp.h` for 512 MiB devices | Downstream-only (from `SahilB69/jidu6j11-openwrt`, rebased for `backports-7.2`) |
| **Memory & VPN config fragment** | [`config/memory-bundle.diffconfig`](config/memory-bundle.diffconfig) | Enables `kmod-tun` (`tun.ko` for Tailscale/OpenVPN), `kmod-zram`, and `zram-swap` | Package options in OpenWrt (disabled by default) |
| **Full device diffconfig** | [`config/qualcomm.diffconfig`](config/qualcomm.diffconfig) | Complete `qualcommbe/ipq95xx` `jidu6j11` profile (`wpad-mesh-mbedtls`, `BBR`, `CAKE`, `kmod-tun`, `zram-swap`) | Device support in OpenWrt PR [#26498](https://github.com/openwrt/openwrt/pull/26498) (`OPEN`) |
| **Apply script** | [`scripts/apply.sh`](scripts/apply.sh) | Copies patches into an OpenWrt tree, appends config, and runs `make defconfig` | — |
| **Observability script** | [`scripts/observe.sh`](scripts/observe.sh) | Collects live router memory, slab, zram, `tun`, Wi-Fi, RSS, and `dmesg` health over SSH | — |

## Test Results (`JioRouter AX6000 JIDU6J11`)

Tested on live `JioRouter AX6000 JIDU6J11` hardware running `OpenWrt SNAPSHOT r38465-2ccaccdb98` (Linux `6.18.60`, `FW memory mode: 2` on both `ath11k` radios, `phy1-sta0` connected at `5.180 GHz / HE160`, preserving settings across `sysupgrade`):

| Metric (`/proc/meminfo`) | Before (`961` + `kmod-tun`) | After (`961` + `999` + `zram-swap` + `kmod-tun`) | Delta |
| :--- | ---: | ---: | ---: |
| `MemTotal` | `442,228` kB | `442,228` kB | `0` kB |
| `MemAvailable` | `138,496` kB (~135.2 MiB) | **`195,392` kB (~190.8 MiB)** | **`+56,896` kB (+55.6 MiB / +41.1%)** |
| `MemFree` | `134,588` kB (~131.4 MiB) | **`192,048` kB (~187.5 MiB)** | **`+57,460` kB (+56.1 MiB)** |
| `Slab` (total) | `142,320` kB (~139.0 MiB) | **`85,788` kB (~83.8 MiB)** | **`-56,532` kB (-55.2 MiB)** |
| `SUnreclaim` | `131,460` kB (~128.4 MiB) | **`74,976` kB (~73.2 MiB)** | **`-56,484` kB (-55.2 MiB)** |
| `SReclaimable` | `10,860` kB | `10,812` kB | `-48` kB |
| `Cached` | `43,912` kB | `43,372` kB | `-540` kB |
| `AnonPages` | `6,896` kB | `6,924` kB | `+28` kB |
| `SwapTotal` (`/dev/zram0`) | `0` kB | **`220,156` kB (~215.0 MiB)** | **`+220,156` kB** (`0` used) |

Verified runtime modules & interfaces after reboot:
- `tun` loaded (`53,248` bytes), `/dev/net/tun` (`10, 200`) present, `kmod-tun-6.18.60-r1` installed
- `zram` (`20,480` bytes) + `zsmalloc` (`20,480` bytes) loaded, `/dev/zram0` active (`220,156` kB, priority `100`)
- Wi-Fi `phy1-sta0` associated cleanly (`5.180 GHz`, `HE160`)

## Quick Start

```sh
./scripts/apply.sh /path/to/openwrt
make -C /path/to/openwrt -j"$(nproc)"
```

## Detailed Documentation

- [`doc/patches-and-architecture.md`](doc/patches-and-architecture.md) — Deep dive into `961` vs. PR `#24254` (`950`/`951`), `999` ring sizing, `kmod-tun`, and upstream status
- [`doc/memory-analysis-and-benchmarks.md`](doc/memory-analysis-and-benchmarks.md) — 512 MiB physical memory map, full `/proc/meminfo` & process RSS breakdown, and further tuning tradeoffs
- [`doc/build-and-deployment.md`](doc/build-and-deployment.md) — Rebuilding, staging, `sysupgrade` validation, and post-flash verification commands
