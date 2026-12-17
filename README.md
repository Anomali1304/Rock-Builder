<p align="center">
  <a href="https://github.com/Anomali1304/Rock-Builder">
    <img src="https://raw.githubusercontent.com/Anomali1304/Rock-Builder/6.12/assets/viceversa-mark.svg" width="144" alt="ViceVersa Kernel logo">
  </a>
</p>

<h1 align="center">ViceVersa Kernel</h1>

<p align="center">
  Android 16 · Linux 6.12 · Xiaomi Rock (MT6789)
  <br>
  Automated kernel builder powered by Android Kleaf and GitHub Actions.
</p>

<p align="center">
  <a href="https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml"><img src="https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml/badge.svg" alt="Build workflow"></a>
  <img src="https://img.shields.io/badge/Android-16-3DDC84?logo=android&logoColor=white" alt="Android 16">
  <img src="https://img.shields.io/badge/Linux-6.12-557C94?logo=linux&logoColor=white" alt="Linux 6.12">
  <img src="https://img.shields.io/badge/Platform-MT6789-667085" alt="MediaTek MT6789">
</p>

---

## Overview

ViceVersa is a configurable Linux 6.12 kernel builder for Xiaomi Rock devices based on MediaTek MT6789. It uses the Asmodeus kernel source, Android 16 GKI build environment, and Kleaf.

| Component | Status |
|---|---|
| Android 16 GKI / Kleaf integration | Implemented |
| Asmodeus Linux 6.12 source | Integrated |
| Hermetic Android Clang toolchain | Integrated |
| Thin / Full LTO | Supported |
| Vanilla / KernelSU-Next / BakaSU | Supported |
| In-tree and optional external MTK modules | Supported |
| Kernel and modules ZIP packaging | Implemented |
| GPU OPP generation up to 1500 MHz | Supported |
| Mali r32p1 | Supported by builder |
| Mali r54p1 Avalon / Job Manager | Experimental |
| Custom panel refresh rates | Supported |
| 92 Hz panel overclock | Experimental |

Builder integration does not guarantee device-level compatibility. Mali r54p1 and panel overclock options require hardware testing.

## Quick Start

1. Open the [Actions tab](https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml).
2. Select **ViceVersa Kernel Builder**.
3. Press **Run workflow**.
4. Configure the build options.
5. Start the workflow.
6. Download the Kernel and Modules artifacts after the run completes.

The workflow uses `workflow_dispatch`. Pushing a commit does not start a build automatically.

## Build Options

| Input | Default | Available values / behavior |
|---|---|---|
| Kernel Source | `Asmodeus7999` | Only choice. Uses [android_kernel_xiaomi_rock](https://github.com/Asmodeus7999/android_kernel_xiaomi_rock/tree/6.12), branch `6.12`. |
| Mali Driver | `r54p1` | `r32p1` or `r54p1`. R54 is experimental. |
| Kernel Name | `ViceVersa` | Controls the kernel release suffix, AnyKernel label, ZIP prefixes, and artifact names. |
| LTO | `Thin` | `Thin` or `Full`. |
| Root Variant | `Vanilla` | `Vanilla`, `KSU Next`, or `BakaSU`. |
| Modules | Empty | Comma-separated module names. Empty selects all 386 configured inventory entries. |
| GPU OC Target | `1100 MHz` | 1100–1500 MHz in 25 MHz steps. 1100 MHz keeps the stock OPP ceiling. |
| Panel Refresh Rates | Empty | Comma-separated values from 4–90 Hz, maximum 12 modes. Empty keeps stock modes. |
| Panel 92 Hz OC | `false` | Replaces the 90 Hz mode with 92 Hz. |
| Clone External Modules | `false` | Clones the Asmodeus MTK modules repository. R54 automatically enables this option. |

### Module selection

The module inventory contains 192 `modulesdlkm/` entries and 194 `modulesvboot/` entries. These are destination entries, not necessarily unique module names. A module present in both groups is packaged in both locations.

For manual selection, enter comma-separated module basenames, with or without the `.ko` suffix. Selection matches built module basenames. Unknown or unbuilt names stop packaging with an error.

## Mali Driver

### r54p1 Avalon / Job Manager

The R54 option imports the MT6789 Mali Avalon DDK from the [Transsion 6.12 modules tree](https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12/tree/lineage-23.2), branch `lineage-23.2`.

MGM and PMA companion sources come from [Asmodeus MTK_kernel_modules](https://github.com/Asmodeus7999/MTK_kernel_modules/tree/6.12). The builder adapts the Kbuild integration and redirects Kleaf module targets to the R54 DDK. A build-log guard rejects packaging if the R32 target is selected instead.

R54 is an experimental bring-up. Compilation alone does not prove GLES/Vulkan userspace compatibility, GPU power management, thermal behavior, or runtime stability. Keep a known-good boot image available.

## GPU Overclock

The builder replaces `gpu/gpufreq_mt6789.h` with the generated OPP table before compilation.

- The selected target ranges from 1100 to 1500 MHz in 25 MHz steps.
- Additional OPP voltage values are extrapolated from the first five stock entries and rounded up to the configured 625-unit PMIC step.
- Related AVS, aging, segment, and MCL50 indices are updated. AVS remains enabled.
- Above 1100 MHz, the builder adjusts the GPU thermal-AP limiter so it does not cap the generated OPP range. Other limiters remain active.

Generated voltages are estimates from the source table. They are not a device-specific safety or stability guarantee. Test frequency, voltage, temperature, and sustained load on the target hardware.

## Panel Refresh Rates

The generator modifies `panel-nt36672c-tianma-fhdp-dsi-vdo-90hz-l19a.c` when a custom list or 92 Hz mode is requested.

- Example: `10,24,30,50,60,90`
- Accepted custom values: 4–90 Hz, up to 12 modes.
- Values are sorted and duplicates are removed.
- Empty input retains stock 30/50/60/90 Hz modes and their stock timing.
- Other rates derive vertical total from the closest stock mode to preserve line time.
- 60 Hz remains preferred when present. Otherwise, the closest rate to 60 Hz is selected.
- The 92 Hz option replaces 90 Hz and increases pixel clock, DSI PLL, and data rate by approximately 2.2%.

Check the generated mode table in the build log. Test each selected mode on the device.

## Kernel Identity

The `kernel_name` input is the single naming source. With the default value `ViceVersa`, the builder derives:

| Item | Example |
|---|---|
| Kernel local version | `-ViceVersa` |
| Kernel release | `6.12.x-ViceVersa` |
| AnyKernel installer label | `ViceVersa Kernel 6.12` |
| Kernel ZIP prefix | `ViceVersa-Kernel-` |
| Modules ZIP prefix | `ViceVersa-Modules-` |
| Vanilla artifact names | `ViceVersa-Kernel-Vanilla` and `ViceVersa-Modules-Vanilla` |

The exact kernel patch version comes from the selected source. The build environment supplies compiler identity, build host, and timestamp. The builder does not force fixed values for them.

## Build Outputs

Each successful run uploads two artifacts. ZIP filenames also include the root variant and build timestamp.

**Kernel ZIP**
- AnyKernel3-based flashable package.
- Contains `Image.gz`, license, installer scripts, and required tools.
- Validated against the builder's eight-file allowlist.
- Installer checks for Android 16.

**Modules ZIP**
- Contains `modulesdlkm/` and `modulesvboot/`.
- Empty module selection packages the configured inventory.
- Manual selection creates a smaller package when requested.
- Debug sections are stripped from selected modules before packaging.

## Sources & Credits

- [Asmodeus7999 Rock Kernel](https://github.com/Asmodeus7999/android_kernel_xiaomi_rock/tree/6.12) — device kernel source and Kleaf configuration.
- [Asmodeus7999 MTK Kernel Modules](https://github.com/Asmodeus7999/MTK_kernel_modules/tree/6.12) — external MediaTek modules and MGM/PMA companion sources.
- [Android Common Kernel](https://android.googlesource.com/kernel/common/) — Android common kernel project.
- [Android Kernel Manifest](https://android.googlesource.com/kernel/manifest/+/refs/heads/common-android16-6.12-lts) — Android 16 GKI/Kleaf build environment and hermetic toolchain.
- [Transsion MT6789 Kernel Modules](https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12/tree/lineage-23.2) — Mali r54p1 Avalon / Job Manager DDK.
- [KernelSU-Next](https://github.com/pershoot/KernelSU-Next/tree/dev-susfs) — optional root integration.
- [BakaSU](https://github.com/Baka-SU/BakaSU) — optional root integration.
- [SUSFS](https://gitlab.com/simonpunk/susfs4ksu) — optional SUSFS patch source.
- [AnyKernel3](https://github.com/osm0sis/AnyKernel3) — upstream installer framework.
- [ViceVersa AnyKernel3 fork](https://github.com/Anomali1304/AnyKernel3/tree/rock) — installer tree used by this builder.

## Disclaimer

This project is intended for development and testing on Xiaomi Rock / MT6789. A successful build does not guarantee compatibility with every device, ROM, firmware, or configuration. Flash at your own risk. Keep a known-good boot image and recovery method available.
