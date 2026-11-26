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
