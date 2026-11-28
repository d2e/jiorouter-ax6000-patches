# Patches & Technical Architecture

## Visual Architecture

### 1. JioRouter AX6000 Memory & Data-Path Overview

```mermaid
flowchart TD
    HW["512 MiB Physical RAM"] --> RES["81.1 MiB Boot Reserved + Kernel (45 MiB wcss Q6 DSP)"]
    HW --> LINUX["431.9 MiB Visible to Linux (MemTotal: 442,228 kB)"]

    LINUX --> WIFI["ath11k Radios (AHB IPQ9574 + PCIe QCN9074, FW mode 2)"]
    LINUX --> KERNEL["Kernel & Networking (qcom_ppe, EDMA, tun.ko)"]
    LINUX --> USER["User Space (procd, hostapd, wpa_supplicant, dnsmasq, Tailscale)"]

    WIFI --> P999["Patch 999: dp.h Ring Reduction (2048 RXDMA / 256-512 Monitor)"]
    P999 --> P961["Patch 961: alloc_skb kmalloc in dp_rx.c + ce.c"]
    P961 --> SLAB["SUnreclaim Slab: 73.2 MiB (-55.2 MiB vs baseline)"]
    WIFI --> P9928["Patch 9928: Spread ath11k_ahb DP IRQs across CPU0-3"]

    KERNEL --> EDMA["Patches 0368/0370/0371: Spread EDMA RX+TX IRQs across CPU0-3"]
    KERNEL --> TUN["kmod-tun: /dev/net/tun (53 KiB module)"]
    TUN <--> USER

    USER --> ZRAM["zram-swap + zsmalloc: /dev/zram0 (215 MiB compressed swap)"]
    LINUX --> AVAIL["190-200 MiB MemAvailable (+55.6 to +66.3 MiB gained)"]
```

### 2. RX Buffer Allocation: Stock vs. PR #24254 vs. This Bundle (`961 + 999`)

```mermaid
flowchart LR
    subgraph Stock["Stock ath11k (dev_alloc_skb)"]
        S_DP["dp_rx.c RXDMA & Monitor Rings"] --> S_FRAG["Shared per-CPU 32 KB page_frag cache"]
        S_CE["ce.c Control/WMI/HTT RX Pipes"] --> S_FRAG
        S_OTHER["Other Kernel / Net Allocations"] --> S_FRAG
        S_FRAG --> S_PIN["Cross-origin 32 KB Page Pinning (MemAvailable drains)"]
    end

    subgraph PR24254["OpenWrt PR #24254 (950 + 951)"]
        P_DP["dp_rx.c RXDMA Rings (4096 stock size)"] --> P_PRIV["Per-Ring private page_frag_cache"]
        P_CE["ce.c RX Pipes (unchanged)"] --> P_SHARED["Shared per-CPU page_frag cache"]
    end

    subgraph Bundle["This Repo (961 + 999)"]
        B_DP["dp_rx.c Rings (999: 2048 RXDMA / 256-512 Monitor)"] --> B_KM["alloc_skb (independent kmalloc slab)"]
        B_CE["ce.c RX Pipes (961: alloc_skb)"] --> B_KM
        B_KM --> B_FREE["Independent Buffer Freeing + -55.2 MiB Steady Slab"]
    end
```

## 1. `961-wifi-ath11k-use-kmalloc-backed-skbs-for-rx-ring-buffers.patch`

**Source:** Michael Phan (OpenWrt PR [#24713](https://github.com/openwrt/openwrt/pull/24713), `OPEN`)  
**Files modified:** `drivers/net/wireless/ath/ath11k/dp_rx.c`, `drivers/net/wireless/ath/ath11k/ce.c`

### Root Cause Addressed
Stock `ath11k` allocates RX ring buffers with `dev_alloc_skb()`, which draws sub-page chunks from Linux's shared per-CPU `page_frag` cache (32 KB compound pages allocated append-only). A 32 KB page cannot be freed until every fragment on it is released. Because `ath11k` posts long-lived ~2 KB buffers to its DMA rings while other subsystems/rings allocate short-lived fragments on the same pages, a few lingering RX ring buffers pin entire 32 KB pages—draining `MemAvailable` over time even while `Slab` looks flat.

### How `961` Fixes It
- Replaces `dev_alloc_skb()` with `alloc_skb(... + NET_SKB_PAD, GFP_ATOMIC)` followed by `skb_reserve(skb, NET_SKB_PAD)` in:
  - `ath11k_dp_rxbufs_replenish()` (`dp_rx.c`)
  - `ath11k_dp_rx_alloc_mon_status_buf()` (`dp_rx.c`)
  - `ath11k_ce_rx_post_pipe()` (`ce.c`)
- Because `alloc_skb()` uses independent `kmalloc` slab allocations rather than shared 32 KB `page_frag` pages, each buffer is freed independently.

### Comparison with OpenWrt PR `#24254` (`950`/`951` or `954`/`955`)
OpenWrt PR [#24254](https://github.com/openwrt/openwrt/pull/24254) (`OPEN`, used by `SahilB69/jidu6j11-openwrt`) tackles the same bug by giving each `dp_rxdma_ring` a private `struct page_frag_cache`. Key differences:
- **`ce.c` coverage:** `961` covers Copy Engine (`ce.c`) RX pipes (`ath11k_ce_rx_post_pipe`), which PR `#24254` leaves on `dev_alloc_skb()`.
- **Slab vs. page_frag accounting:** `961` moves RX ring buffers into visible `SUnreclaim` kernel slab (`alloc_skb`), whereas `#24254` keeps them in `page_frag` pages outside `Slab`.
- **Mutual exclusion:** `961` and `#24254` (`955`) modify the exact same allocation sites in `dp_rx.c` and **must not** be stacked together.
- **Future path (`page_pool`):** OpenWrt PR [#26075](https://github.com/openwrt/openwrt/pull/26075) (`OPEN`) moves `ath11k` RX refill rings to Linux `page_pool` (order-0 pages with no intra-ring compound-page stranding and reduced DMA map/unmap CPU cost).

---

## 2. `999-ath11k-reduce-rx-monitor-rings.patch`

**Source:** Sahil Bakshi (`SahilB69/jidu6j11-openwrt`), rebased cleanly onto `mac80211` `backports-7.2`  
**File modified:** `drivers/net/wireless/ath/ath11k/dp.h`

### Changes per `ath11k` `pdev`
| Macro | Stock | Patched | Notes |
| :--- | ---: | ---: | :--- |
| `DP_RXDMA_BUF_RING_SIZE` | `4096` | `2048` | Main pre-filled RXDMA buffer ring |
| `DP_RXDMA_MON_STATUS_RING_SIZE` | `1024` | `256` | Monitor status ring (rarely needed outside monitor mode) |
| `DP_RXDMA_MONITOR_BUF_RING_SIZE` | `4096` | `256` | Monitor buffer ring |
| `DP_RXDMA_MONITOR_DST_RING_SIZE` | `2048` | `512` | Monitor destination descriptor ring |
| `DP_RXDMA_MONITOR_DESC_RING_SIZE` | `4096` | `256` | Monitor descriptor ring |

`DP_RXDMA_REFILL_RING_SIZE` (`2048`), `DP_RXDMA_ERR_DST_RING_SIZE` (`1024`), and the TX completion ring remain unchanged.

### Why `999` + `961` Pair So Well
When `961` allocates pre-filled RXDMA and monitor status buffers from `kmalloc` slab, cutting those ring capacities across both radios immediately removes **55.2 MiB** from `SUnreclaim` slab on boot.

---

## 3. `kmod-tun` (`tun.ko`) and `zram-swap` (`kmod-zram`)

- **`kmod-tun` (`CONFIG_TUN`):** Installs `/lib/modules/<kernel>/tun.ko` (`72,440` bytes on flash, `53,248` bytes loaded in `lsmod`) and auto-loads it (`AutoLoad,30,tun`) to expose `/dev/net/tun`. Baking it into the custom kernel image avoids vermagic mismatches when installing `tailscale` or `openvpn` from snapshot feeds after flashing.
- **`zram-swap` + `kmod-zram`:** Loads `zram` + `zsmalloc` and mounts a `220,156` kB (~215.0 MiB) compressed swap device at `/dev/zram0` (priority `100`), buffering user-space memory spikes without wearing NAND flash.

---

## 4. `9928` (AHB `ath11k` DP IRQ Spreading) & EDMA `0368` / `0370` / `0371`

- **`9928-wifi-ath11k-spread-the-DP-ring-interrupts-of-an-AHB-device-over-the-CPUs.patch`** (`drivers/net/wireless/ath/ath11k/ahb.c`, from OpenWrt PR [#26075](https://github.com/openwrt/openwrt/pull/26075)):
  - Maps AHB `reo2host-destination-ring1..4` and `wbm2host-tx-completions-ring1..3` IRQs across `CPU0–3` via `irq_set_affinity_and_hint()` while keeping Copy Engine (`ce*`) IRQs on CPU 0 as firmware requires.
- **`0368-net-ethernet-qualcomm-edma-spread-Rx-ring-interrupts-over-cores.patch`** (`drivers/net/ethernet/qualcomm/ppe/edma.c`):
  - Pins each `rxdesc_*` IRQ (`intr_rx[i]`) to `cpumask_of(i % num_possible_cpus())` and clears the hint on teardown.
- **`0370-net-ethernet-qualcomm-edma-wake-the-Tx-queue-of-the-completed-ring.patch`** (`drivers/net/ethernet/qualcomm/ppe/edma_tx.c`):
  - Fixes `edma_tx_complete()` to wake `(txcmpl_ring - edma_ctx->txcmpl_rings) % num_possible_cpus()` instead of `smp_processor_id()`, preventing TX queue stalls when completions run on another core.
- **`0371-net-ethernet-qualcomm-edma-spread-Tx-completion-ring-interrupts-over-cores.patch`** (`drivers/net/ethernet/qualcomm/ppe/edma.c`):
  - Companion patch pinning each `txcmpl_*` IRQ (`intr_txcmpl[i]`) to `cpumask_of(i % num_possible_cpus())` so both RX and TX Ethernet interrupts balance across `CPU0–3`.
- **`0372-net-ethernet-qualcomm-edma-reduce-rx-tx-ring-sizes.patch`** (`drivers/net/ethernet/qualcomm/ppe/edma_rx.h`, `edma_tx.h`):
  - Halves `EDMA_RX_RING_SIZE` and `EDMA_TX_RING_SIZE` (`2048 → 1024`), reducing pre-allocated Ethernet RX fill buffers across 4 cores from `8,188` to `4,092`.
- **`0001-crypto-package-aarch64-ce-for-qualcommbe.patch`** (`package/kernel/linux/modules/crypto.mk`):
  - Packages `aes-ce-cipher.ko`, `aes-ce-blk.ko`, `aes-ce-ccm.ko`, and `ghash-ce.ko` for `qualcommbe` (matching `qualcommax`), activating ARMv8 Cryptography Extensions (`aes-ce`, `ccm-aes-ce`, `gcm-aes-ce`) in `/proc/crypto`.

---

## 5. Upstream Status Summary

| Item | Main OpenWrt (`openwrt/openwrt`) | Downstream (`SahilB69/jidu6j11-openwrt`) |
| :--- | :--- | :--- |
| JioRouter AX6000 (`JIDU6J11`) + `fw-memory-mode = <2>` | PR [#26498](https://github.com/openwrt/openwrt/pull/26498) (`OPEN`) | Included |
| `961` (`kmalloc` RX skbs) | PR [#24713](https://github.com/openwrt/openwrt/pull/24713) (`OPEN`) | Uses `954` + `955` (PR [#24254](https://github.com/openwrt/openwrt/pull/24254)) instead |
| `9928` (`ath11k_ahb` IRQ spreading) | PR [#26075](https://github.com/openwrt/openwrt/pull/26075) (`OPEN`) | Not included |
| `999` (ring size reduction) | Not upstream (downstream 512 MiB tuning) | Included |
| `0368` + `0370` (EDMA RX IRQ & TX wake) | Not upstream yet | Included (`0371` TX IRQ spread is local) |
| `zram-swap` + `kmod-tun` | Available in tree, off by default | Enabled in `config/extra-packages.txt` |
