# Rock-Builder

Automated kernel builder for Xiaomi Rock (MT6789), powered by GitHub Actions.

[![Build](https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml/badge.svg)](https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml)
[![Platform](https://img.shields.io/badge/Platform-Xiaomi%20Rock-blue)](https://github.com/Anomali1304/Rock-Builder)

## Development Progress

| Component | Status |
|---|---|
| GKI Build System | Complete |
| Kernel Source Selection | Complete |
| Clang Toolchain Selection | Complete |
| Thin / Full LTO | Complete |
| Vanilla / KSU Next / BakaSU | Complete |
| External Kernel Modules | Complete |
| AnyKernel3 Packaging | Complete |
| Separate Kernel / Modules ZIP | Complete |
| Replaceable MT6789 GPU OPP Header | Complete |
| Automatic GPU OPP Overclock | Complete |
| Optional Mali r54p1 JM port (experimental) | Experimental |
| Selectable Panel Refresh Rates | Complete |
| Panel 92 Hz Overclock Toggle | Complete |

## Features

- Build the Asmodeus Xiaomi Rock Linux 6.12 source with matching Android 16 GKI infrastructure.
- Choose GKI, ZyC, or a custom Clang toolchain.
- Select Thin or Full LTO.
- Choose Vanilla, KernelSU Next, or BakaSU.
- Select the existing Mali r32p1 driver or the experimental r54p1 Job Manager port (Asmodeus 6.12 only).
- Build all external modules or select specific modules.
- Generate separate flashable kernel and modules ZIP files.
- Restrict the AnyKernel ZIP installer to Android 16; manual image flashing is not covered by this installer check.
- Configure the kernel build name, AnyKernel installer label, local version, and ZIP prefix independently.
- Override the MT6789 GPU frequency and voltage table from `gpu/gpufreq_mt6789.h`.
- Select a GPU maximum frequency from 1100 to 1500 MHz in 25 MHz steps.
- Type your own panel refresh rates in the workflow; they are sorted ascending automatically.
- Optional real 92 Hz panel overclock toggle, off by default.
- Automatically patch `LIMIT_THERMAL_AP` to allow generated GPU OPPs when GPU OC is enabled. Other GPU limiters remain active.

## Build

1. Open the **Actions** tab.
2. Select **Rock Kernel Builder**.
3. Choose **Run workflow**.
4. Configure the build options.
5. Start the workflow and wait for completion.
6. Download the artifacts from the completed run.

## Build Options

| Option | Choices |
|---|---|
| Kernel Source | Asmodeus7999 `6.12` (default and only supported source) |
| Mali Driver | r32p1 (default), r54p1 (experimental; Asmodeus7999 only) |
| AnyKernel Installer Label | `Xiaomi Rock Kernel 6.12` (default; customizable independently of kernel build name) |
| Clang | GKI, ZyC, Custom |
| LTO | Thin, Full |
| Root Variant | Vanilla, KSU Next, BakaSU |
| External Modules | Enabled or Disabled |
| GPU OC Target | 1100 to 1500 MHz, 25 MHz steps |
| Panel Refresh Rates | Comma separated Hz, 4 to 90. Empty keeps stock 30/50/60/90 |
| Panel 92 Hz OC | Enabled or Disabled (default Disabled) |
| Module Selection | Full inventory by default (192 modulesdlkm + 194 modulesvboot entries), or comma-separated module names |

Leave the module selection empty to build all configured modules.

The r54p1 option imports the MT6789 JM port from the Transsion 6.12 modules tree and builds it against the selected Asmodeus 6.12 kernel/provider sources. It retains the r32p1 memory-group-manager and protected-memory-allocator companion modules. A successful compile does not establish userspace GLES/Vulkan compatibility, power-management correctness, or device stability; treat the artifact as a bring-up build and keep a known-good boot image.

## GPU Overclock

The builder copies `gpu/gpufreq_mt6789.h` over the kernel source header before compilation. Set the GPU OC target in the workflow. The generator adds OPPs above 1100 MHz in 25 MHz steps. It extrapolates voltage from the first five stock OPPs, rounds up to the 625-unit PMIC step, validates hardware limits, and updates AVS, aging, segment, and MCL50 indices. AVS remains enabled. Calculated voltage is a starting point and does not guarantee silicon stability.

## Panel Refresh Rates

The builder rewrites the mode list of `panel-nt36672c-tianma-fhdp-dsi-vdo-90hz-l19a.c` before compilation.

- Enter any rates in **panel_refresh_rates**, for example `10,24,30,50,60,90`. Values are sorted ascending and duplicates are removed. The mode index follows that order.
- Rates from 4 to 90 Hz are accepted, up to 12 modes. Leave the field empty to keep the stock 30/50/60/90 modes.
- 30, 50, 60 and 90 Hz use the stock panel timing. Other rates scale the vertical total from the closest stock mode so the line time stays the same. 60 Hz stays the boot default when present, otherwise the rate closest to it.
- **panel_oc_92hz** replaces the 90 Hz mode with 92 Hz by raising the pixel clock and the DSI PLL and data rate by about 2.2 percent. It is off by default.
- The build log prints the final mode table. Test every added rate on the device before daily use.

## Output

The workflow uploads two separate artifacts:

- **Kernel ZIP:** Minimal AnyKernel3-based flashable package containing `Image.gz`, the license and installer scripts, plus only the required `ak3-core.sh`, `busybox`, and `magiskboot` tools. Its installer accepts Android 16 only. Empty `patch/` and `ramdisk/` placeholders and unrelated optional upstream tools are excluded; the builder verifies the exact file allowlist before upload.
- **Modules ZIP:** Two top-level folders: `modulesdlkm/` (192 `.ko` files) and `modulesvboot/` (194 `.ko` files, sourced from the kernel tree's `modulesvndr/`). Duplicate basenames remain in both folders when present in both source inventories.

## Sources & Credits

- [Asmodeus7999 Rock Kernel Source (`6.12`)](https://github.com/Asmodeus7999/android_kernel_xiaomi_rock/tree/6.12)
- [Asmodeus7999 MTK Kernel Modules (`6.12`)](https://github.com/Asmodeus7999/MTK_kernel_modules/tree/6.12)
- [Android Common Kernel](https://android.googlesource.com/kernel/common/)
- [Android Kernel Manifest (`common-android16-6.12-lts`)](https://android.googlesource.com/kernel/manifest/+/refs/heads/common-android16-6.12-lts)
- [Transsion MT6789 Kernel Modules and Mali r54p1 JM source (`lineage-23.2`)](https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12/tree/lineage-23.2)
- [KernelSU-Next](https://github.com/pershoot/KernelSU-Next/tree/dev-susfs)
- [BakaSU](https://github.com/Baka-SU/BakaSU)
- [SUSFS](https://gitlab.com/simonpunk/susfs4ksu)
- [AnyKernel3 upstream](https://github.com/osm0sis/AnyKernel3)
- [AnyKernel3 builder fork](https://github.com/Anomali1304/AnyKernel3/tree/rock)

## Disclaimer

For development and testing. Flash at your own risk and keep a backup of your current boot image.
