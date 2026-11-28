# Memory Analysis & On-Device Benchmarks

All measurements below were captured on a live **JioRouter AX6000 (`JIDU6J11`)** at `192.168.1.1` running `OpenWrt SNAPSHOT r38465-2ccaccdb98` (`qualcommbe/ipq95xx`, kernel `6.18.60`).

## 1. Physical 512 MiB RAM Budget at Boot

From kernel boot logs (`dmesg`):

```text
OF: reserved mem: 0x4a100000..0x4a4fffff ( 4096 KiB) nomap non-reusable bootloader@4a100000
OF: reserved mem: 0x4a500000..0x4a5fffff ( 1024 KiB) nomap non-reusable sbl@4a500000
OF: reserved mem: 0x4a600000..0x4a9fffff ( 4096 KiB) nomap non-reusable tz@4a600000
OF: reserved mem: 0x4aa00000..0x4aafffff ( 1024 KiB) nomap non-reusable smem@4aa00000
OF: reserved mem: 0x4ab00000..0x4d7fffff (46080 KiB) nomap non-reusable wcss@4ab00000
Memory: 438268K/524288K available (9600K kernel code, 948K rwdata, 3204K rodata, 960K init, 287K bss, 83020K reserved, 0K cma-reserved)
```

- **Physical DRAM:** `524,288` KiB (512 MiB)
- **Reserved pre-boot + kernel image:** `83,020` KiB (~81.1 MiB, dominated by the 45 MiB `wcss` Q6 Wi-Fi DSP reservation)
- **Linux `MemTotal`:** `442,228` kB (~431.9 MiB)
- **`ath11k` Firmware Memory Mode:** `2` (`smallbuffers`) on both `ath11k c000000.wifi` (AHB) and `ath11k_pci 0001:01:00.0` (PCIe)

---

## 2. Full `/proc/meminfo` Before vs. After Comparison

Both captures were taken after a clean reboot with `phy1-sta0` associated (`5.180 GHz`, `HE160`) and identical userland configuration:

| `/proc/meminfo` Field | Baseline (`961` + `kmod-tun`) | Patched (`961` + `999` + `zram-swap` + `kmod-tun`) | Delta |
| :--- | ---: | ---: | ---: |
| `MemTotal` | `442,228` kB | `442,228` kB | `0` kB |
| `MemFree` | `134,588` kB | `192,048` kB | **`+57,460` kB** |
| `MemAvailable` | `138,496` kB | `195,392` kB | **`+56,896` kB** |
| `Cached` | `43,912` kB | `43,372` kB | `-540` kB |
| `Active(anon)` | `7,304` kB | `7,384` kB | `+80` kB |
| `AnonPages` | `6,896` kB | `6,924` kB | `+28` kB |
| `Slab` | `142,320` kB | `85,788` kB | **`-56,532` kB** |
| `SReclaimable` | `10,860` kB | `10,812` kB | `-48` kB |
| `SUnreclaim` | `131,460` kB | `74,976` kB | **`-56,484` kB** |
| `KernelStack` | `2,304` kB | `2,180` kB | `-124` kB |
| `PageTables` | `1,248` kB | `1,360` kB | `+112` kB |
| `VmallocUsed` | `10,784` kB | `11,704` kB | `+920` kB |
| `Percpu` | `608` kB | `608` kB | `0` kB |
| `SwapTotal` | `0` kB | `220,156` kB | **`+220,156` kB** |
| `SwapFree` | `0` kB | `220,156` kB | **`+220,156` kB** |

*(At steady state ~1 minute later, `free` reported `197,296` kB used, `189,924` kB free, `55,008` kB buff/cache, and `193,968` kB available.)*

---

## 3. Where the Remaining ~197 MiB Used RAM Sits

Even after `999` + `mode 2`, active RAM is overwhelmingly kernel/firmware allocations rather than userland:

1. **Direct kernel / DMA page allocations (~100–110 MiB, outside `Slab` and `AnonPages`):** `ath11k` QMI/MHI host memory segments for both radios, `qcom_ppe` / EDMA Ethernet ring buffers, and `VmallocUsed` (`11.7` MiB).
2. **`SUnreclaim` Slab (`~73.2 MiB` / `74,976` kB):** Remaining `ath11k` `kmalloc` RX buffers (`2048` entries per pdev) + network/VFS kernel objects.
3. **All User-Space Processes (`AnonPages` = `~6.8 MiB` / `6,924` kB):**
   - `transmission-daemon`: `6,560` kB RSS (`transmission` helper: `1,188` kB)
   - `wpa_supplicant`: `4,220` kB RSS
   - `hostapd`: `3,412` kB RSS
   - `netifd`: `2,652` kB RSS
   - `rpcd`: `1,872` kB RSS
   - `dnsmasq`: `1,388` kB RSS
   - `watchcat.sh`, `procd`, `ntpd`, `odhcpd`, `udhcpc`: ~`1,000–1,270` kB RSS each

### Further Reduction Headroom
- **Easy userland trim (~7–10 MiB):** Disabling/removing `transmission-daemon` (if unused on the router) and optional tools (`bluez`, `usbip`, `watchcat`).
- **Aggressive ring reduction (~10–20 MiB):** Lowering `DP_RXDMA_BUF_RING_SIZE` below `2048` risks RX buffer starvation/packet drops at high `HE160` rates.
- **Disabling one Wi-Fi radio (~30–50+ MiB):** Only realistic if running single-radio or wired-only (`ath11k_pci` unloaded).

---

## 4. Multi-Core IRQ Scaling & Live Network Benchmarks

### A. EDMA Ethernet IRQ Offload (4-Stream Download, `192.168.1.1`)
- **Before (default boot affinity):** `100%` of `rxdesc_20..23` + `txcmpl_12..15` (`20,147` interrupts in 5 s test) ran on `CPU0`; `CPU1–3` handled `0`.
- **After (per-CPU affinity `0–3`):** Out of `23,790` EDMA interrupts (`67.06 MB` downloaded in `6.00 s` @ `89.4 Mbps` WAN-limited):
  - `CPU0`: `51` (`0.2%`) — `rxdesc_20`: `30`, `txcmpl_12`: `21`
  - `CPU1`: `19` (`0.1%`) — `rxdesc_21`: `11`, `txcmpl_13`: `8`
  - `CPU2`: `15,224` (`64.0%`) — `rxdesc_22`: `8,660`, `txcmpl_14`: `6,564`
  - `CPU3`: `8,496` (`35.7%`) — `rxdesc_23`: `8,487`, `txcmpl_15`: `9`
  - **Result:** **`99.8%`** of EDMA interrupts offloaded off `CPU0`; total CPU busy **`2.9%`** (`cpu0: 6.1%`, `cpu1: 0.2%`, `cpu2: 5.0%`, `cpu3: 0.7%`); `NET_RX` SoftIRQs distributed across `CPU0` (`18,241`), `CPU2` (`20,838`), and `CPU3` (`8,750`).
- **LAN RTT (`ping -c 20`):** `0.099 / 0.118 / 0.174 ms` (min/avg/max, `0.017 ms` mdev, `0%` loss).
- **Post-test RAM:** `MemAvailable: 204,804 kB`, `Slab: 86,664 kB` (`SUnreclaim: 75,696 kB`).

### B. Dual-Radio Test (`9928` with `radio0` `2.4 GHz` AP + `radio1` `5 GHz` STA Active)
- `wbm2host-tx-completions-ring1..3` (`irq 50, 55, 56`) pinned to `effective_cpu = 0, 1, 2`
- `reo2host-destination-ring1..4` (`irq 60–63`) pinned to `effective_cpu = 0, 1, 2, 3`
- Dual-radio memory delta vs. `radio0` disabled: `MemAvailable: 194,100 kB` (`-212` kB), `SUnreclaim: 75,696 kB` (`+644` kB), `AnonPages: 7,192 kB` (`+732` kB).

### C. EDMA Ring Reduction (`0372`), ARMv8 Crypto CE & RPS/Flowtable Validation (`192.168.1.1`)
- **Memory (`free -k` / `/proc/meminfo`):** `MemAvailable` increased from `193,888` kB to **`240,892` kB** (`+47,004` kB / `+24.24%`), `MemFree` from `190,692` to **`221,684` kB** (`+30,992` kB), and `used` dropped from `197,432` to **`173,204` kB** (`-24,228` kB / `-12.27%`).
- **CPU / IRQ (`iperf3 -c 192.168.0.51 -P 4 -t 8`):** Disabling `packet_steering` (`rps=0`, `xps=1/2/4/8`) and setting `flow_offloading_hw=0` (adding `phy1-sta0` to `flowtable ft`) reduced cross-CPU `IPI1` calls by **`-90.85%`** (`+309,133 → +28,270`, `-99.93%` on `CPU0`) and `softirq` jiffies by **`-16.92%`** (`1,359 → 1,129`) while preserving `848` Mbps upload / `933` Mbps download (`0` retries).
- **Hardware Crypto (`/proc/crypto`):** `aes_ce_cipher`, `aes_ce_blk`, `aes_ce_ccm`, and `ghash_ce` active (`aes-ce` `250`, `cbc/ccm/ctr/gcm-aes-ce` `300`, `selftest: passed`).
- **Single-Core `tcrypt` Throughput (`1.488 GHz`, via `./scripts/test-crypto.sh root@192.168.1.1 --bench`):**
  - `ecb-aes-ce` (`128-bit`, `4096 B`): `1,665.9` MB/s enc / `1,666.7` MB/s dec
  - `cbc-aes-ce` (`128-bit`, `4096 B`): `801.5` MB/s enc / `1,570.9` MB/s dec
  - `ctr-aes-ce` (`128-bit`, `4096 B`): `1,407.2` MB/s enc / `1,409.9` MB/s dec (`256-bit`: `1,120.6` / `1,119.0` MB/s)
  - `xts-aes-ce` (`256-bit`, `4096 B`): `895.2` MB/s enc / `893.7` MB/s dec
  - `gcm-aes-ce` (`128-bit`, `8192 B`): `839.0` MB/s enc / `834.3` MB/s dec (`256-bit`: `730.8` / `725.5` MB/s)
  - `rfc4106-gcm-aes-ce` (`160-bit`, `8192 B`): `840.0` MB/s enc / `834.9` MB/s dec
