# JioRouter AX6000 (JIDU6J11) — Memory, IRQ Scaling & `kmod-tun` Patches

Standalone kernel patches, config fragments, and deployment/observability scripts for **JioRouter AX6000 (`qualcommbe/ipq95xx`, `jiorouter_ax6000-jidu6j11`)** on OpenWrt `main` (`r38465-2ccaccdb98`, Linux `6.18.60`, `mac80211` `backports-7.2`).

## Patch Information

| Component | Path | Purpose | Upstream Status |
| :--- | :--- | :--- | :--- |
| **RX ring `kmalloc` leak fix** (`961`) | [`patches/.../ath11k/961-...patch`](patches/package/kernel/mac80211/patches/ath11k/961-wifi-ath11k-use-kmalloc-backed-skbs-for-rx-ring-buffers.patch) | Replaces `dev_alloc_skb()` with `alloc_skb(..., GFP_ATOMIC)` in `dp_rx.c` and `ce.c` to stop `page_frag` 32 KB page pinning | OpenWrt PR [#24713](https://github.com/openwrt/openwrt/pull/24713) (`OPEN`) |
| **AHB Wi-Fi IRQ spreading** (`9928`) | [`patches/.../ath11k/9928-...patch`](patches/package/kernel/mac80211/patches/ath11k/9928-wifi-ath11k-spread-the-DP-ring-interrupts-of-an-AHB-device-over-the-CPUs.patch) | Spreads `ath11k_ahb` REO RX and WBM TX completion IRQs across `CPU0–3` in `ahb.c` | OpenWrt PR [#26075](https://github.com/openwrt/openwrt/pull/26075) (`OPEN`) |
| **RX / monitor ring reduction** (`999`) | [`patches/.../ath11k/999-...patch`](patches/package/kernel/mac80211/patches/ath11k/999-ath11k-reduce-rx-monitor-rings.patch) | Shrinks pre-filled `ath11k` RXDMA (`4096 → 2048`) and monitor rings (`1024/4096/2048 → 256/512`) in `dp.h` | Downstream-only (`SahilB69/jidu6j11-openwrt`) |
| **EDMA RX IRQ spreading** (`0368`) | [`patches/.../patches-6.18/0368-...patch`](patches/target/linux/qualcommbe/patches-6.18/0368-net-ethernet-qualcomm-edma-spread-Rx-ring-interrupts-over-cores.patch) | Pins `rxdesc_*` interrupts across `CPU0–3` in `ppe/edma.c` | Downstream (`SahilB69/jidu6j11-openwrt`) |
| **EDMA TX queue wake fix** (`0370`) | [`patches/.../patches-6.18/0370-...patch`](patches/target/linux/qualcommbe/patches-6.18/0370-net-ethernet-qualcomm-edma-wake-the-Tx-queue-of-the-completed-ring.patch) | Wakes the TX queue matching the completion ring index in `ppe/edma_tx.c` | Downstream (`SahilB69/jidu6j11-openwrt`) |
| **EDMA TX IRQ spreading** (`0371`) | [`patches/.../patches-6.18/0371-...patch`](patches/target/linux/qualcommbe/patches-6.18/0371-net-ethernet-qualcomm-edma-spread-Tx-completion-ring-interrupts-over-cores.patch) | Pins `txcmpl_*` completion interrupts across `CPU0–3` in `ppe/edma.c` | Local extension of `0368` |
| **EDMA ring size reduction** (`0372`) | [`patches/.../patches-6.18/0372-...patch`](patches/target/linux/qualcommbe/patches-6.18/0372-net-ethernet-qualcomm-edma-reduce-rx-tx-ring-sizes.patch) | Halves `EDMA_RX_RING_SIZE` & `EDMA_TX_RING_SIZE` (`2048 → 1024`) in `edma_rx.h` / `edma_tx.h` for 512 MiB devices | Local (`512 MiB` tuning) |
| **ARMv8 Crypto CE packaging** | [`patches/.../linux/0001-...patch`](patches/package/kernel/linux/0001-crypto-package-aarch64-ce-for-qualcommbe.patch) | Packages `aes-ce-{cipher,blk,ccm}.ko` and `ghash-ce.ko` in `crypto.mk` for `qualcommbe` (matching `qualcommax`) | OpenWrt packaging fix |
| **Memory & VPN config fragment** | [`config/memory-bundle.diffconfig`](config/memory-bundle.diffconfig) | Enables `kmod-tun` (`tun.ko`), `kmod-zram`, and `zram-swap` | Package options in OpenWrt (off by default) |
| **Full device diffconfig** | [`config/qualcomm.diffconfig`](config/qualcomm.diffconfig) | Full `qualcommbe/ipq95xx` `jidu6j11` profile (`wpad-mesh-mbedtls`, `BBR`, `CAKE`, `kmod-tun`, `zram-swap`) | Device support in PR [#26498](https://github.com/openwrt/openwrt/pull/26498) (`OPEN`) |
| **Apply, observe & test scripts** | [`scripts/apply.sh`](scripts/apply.sh), [`scripts/observe.sh`](scripts/observe.sh), [`scripts/test-crypto.sh`](scripts/test-crypto.sh) | Installs patches/config, collects live telemetry, and validates ARMv8 CE crypto over SSH | — |

## Test Results (`JioRouter AX6000 JIDU6J11` @ `192.168.1.1`)

### Memory Optimization (`961` + `999` + `zram-swap` + `kmod-tun`)
| Metric (`/proc/meminfo`) | Baseline (`961` + `kmod-tun`) | Optimized (`961` + `999` + `zram-swap` + `9928`) | Delta |
| :--- | ---: | ---: | ---: |
| `MemTotal` | `442,228` kB | `442,228` kB | `0` kB |
| `MemAvailable` | `138,496` kB (~135.2 MiB) | **`194,100`–`204,804` kB (~189.6–200.0 MiB)** | **`+40.1%` to `+47.9%`** |
| `MemFree` | `134,588` kB (~131.4 MiB) | **`190,112`–`200,792` kB (~185.7–196.1 MiB)** | **`+41.3%` to `+49.2%`** |
| `Slab` (total) | `142,320` kB (~139.0 MiB) | **`85,788`–`86,664` kB (~83.8–84.6 MiB)** | **`-39.1%` to `-39.7%`** |
| `SUnreclaim` | `131,460` kB (~128.4 MiB) | **`74,976`–`75,696` kB (~73.2–73.9 MiB)** | **`-42.4%` to `-43.0%`** |
| `SwapTotal` (`/dev/zram0`) | `0` kB | **`220,156` kB (~215.0 MiB)** | **`+220,156` kB** (`0` used) |

### Multi-Core IRQ Scaling & Live Network Performance (`9928` + EDMA `CPU0–3`)
- **LAN RTT (`ping -c 20`):** `0.118 ms` avg (`0.099` min / `0.174` max / `0.017` jitter), `0%` loss
- **4-stream download (`67.06 MB` in `6.00 s` = `89.4 Mbps` WAN-limited):** `2.9%` total CPU busy (`cpu0: 6.1%`, `cpu1: 0.2%`, `cpu2: 5.0%`, `cpu3: 0.7%`)
- **EDMA Wired IRQ offload (`23,790` interrupts):** shifted from **`100%` on `CPU0`** to **`99.8%` offloaded off `CPU0`** (`CPU0: 51`, `CPU1: 19`, `CPU2: 15,224`, `CPU3: 8,496`)
- **`ath11k_ahb` (`9928`):** verified `wbm2host-tx-completions-ring1..3` on `CPU0–2` and `reo2host-destination-ring1..4` on `CPU0–3` with `radio0` active (`MemAvailable` `194,100` kB with both radios up)

## Quick Start

```sh
./scripts/apply.sh /path/to/openwrt
make -C /path/to/openwrt -j"$(nproc)"
```

## Flashing / Uploading Firmware to the Router

- **Existing OpenWrt (SSH):**
  ```sh
  IMG="openwrt-qualcommbe-ipq95xx-jiorouter_ax6000-jidu6j11-squashfs-sysupgrade.bin"
  ssh root@192.168.1.1 "cat > /tmp/sysupgrade.bin && sha256sum /tmp/sysupgrade.bin && sysupgrade -T /tmp/sysupgrade.bin" < "$IMG"
  ssh root@192.168.1.1 "sysupgrade /tmp/sysupgrade.bin"
  ```
- **Existing OpenWrt (LuCI Web UI):** **System → Backup / Flash Firmware → Flash new firmware image** → upload `*-squashfs-sysupgrade.bin`.
- **First-time U-Boot (UART `115200 8N1` + TFTP):** boot `*-initramfs-uImage.itb` at `0x44000000` (`tftpboot 0x44000000 ... && bootm 0x44000000`), then transfer `*-squashfs-sysupgrade.bin` to `/tmp` and run `sysupgrade`.

See [`doc/build-and-deployment.md`](doc/build-and-deployment.md) for full checksum, `sysupgrade`, and post-flash verification commands.

## Detailed Documentation

- [`doc/patches-and-architecture.md`](doc/patches-and-architecture.md) — Visual Mermaid architecture, `961` vs. PR `#24254`, `999`, `9928`, EDMA `0368/0370/0371`, and upstream status
- [`doc/memory-analysis-and-benchmarks.md`](doc/memory-analysis-and-benchmarks.md) — 512 MiB physical memory map, full `/proc/meminfo`, process RSS, and live multi-stream benchmarks
- [`doc/build-and-deployment.md`](doc/build-and-deployment.md) — Deployment & observability pipeline, `/etc/rc.local` persistence, `sysupgrade`, and `scripts/observe.sh`
