# Rock-Builder

Automated Android 16 / Linux 6.12 kernel builder for Xiaomi Rock (MediaTek MT6789), powered by GitHub Actions and Android Kleaf.

[![Build](https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml/badge.svg)](https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml)
[![Platform](https://img.shields.io/badge/Platform-Xiaomi%20Rock-blue)](https://github.com/Anomali1304/Rock-Builder)

## Development Progress

| Component | Status |
|---|---|
| Android 16 GKI / Kleaf build integration | Implemented |
| Asmodeus Xiaomi Rock Linux 6.12 source | Implemented |
| Android GKI hermetic Clang toolchain | Implemented |
| Thin / Full LTO | Implemented |
| Vanilla / KernelSU-Next / BakaSU integration | Implemented |
| Optional external MTK kernel modules | Implemented |
| Separate kernel and modules ZIP packaging | Implemented |
| MT6789 GPU OPP header replacement | Implemented |
| GPU OPP generation up to 1500 MHz | Implemented |
| Mali r54p1 Avalon/JM integration | Experimental |
| Selectable panel refresh rates | Implemented |
| Panel 92 Hz overclock option | Implemented |

"Implemented" describes builder integration. It does not mean every optional driver configuration has passed device-level validation. Mali r54p1 remains experimental until it builds and passes runtime testing on the target device.

## Features

- Builds the Asmodeus Xiaomi Rock Linux 6.12 kernel using the Android 16 GKI manifest and Kleaf.
- Uses the hermetic Clang toolchain supplied by the Android GKI build environment. The workflow does not offer a separate Clang download or selection.
- Supports Thin and Full LTO.
- Supports Vanilla, KernelSU-Next, and BakaSU root variants.
- Supports the Mali r32p1 driver and an experimental Mali r54p1 Avalon/Job Manager port.
- Can use the vendor kernel modules included in the selected kernel source or optionally clone the Asmodeus MTK kernel modules repository.
- Mali r54p1 automatically enables the external MTK modules clone because its build requires the imported R54 DDK and companion sources.
- Packages the flashable kernel and selected kernel modules into separate ZIP files.
- Uses one `kernel_name` input for the kernel release suffix, AnyKernel installer label, ZIP filename prefix, and artifact names.
- Replaces the MT6789 GPU OPP header with the builder's maintained header before compilation.
- Generates GPU OPP entries for a selected maximum frequency from 1100 to 1500 MHz in 25 MHz steps.
- Accepts custom panel refresh-rate lists and sorts the generated modes.
- Offers an optional 92 Hz panel overclock.
- Restricts the AnyKernel installer to Android 16. This installer check does not validate manually flashed images or other installation methods.

## Build

1. Open the repository's **Actions** tab.
2. Select **ViceVersa Kernel Builder**.
3. Select **Run workflow**.
4. Configure the available inputs.
5. Start the workflow and wait for it to finish.
6. Download the Kernel and Modules artifacts from the completed run.

The workflow is manually triggered with `workflow_dispatch`. Pushing a commit does not automatically start a kernel build.

## Build Options

| Input | Choices / default | Description |
|---|---|---|
| Kernel Source | `Asmodeus7999` (only available choice) | Uses `Asmodeus7999/android_kernel_xiaomi_rock`, branch `6.12`. |
| Mali Driver | `r32p1`, `r54p1`; default `r54p1` | Selects the GPU kernel driver. R54p1 is experimental and supported with the Asmodeus 6.12 source only. |
| Kernel Name | `ViceVersa` | Single name input used for kernel local version, AnyKernel display label, ZIP filename prefix, and artifact names. |
| LTO | `Thin` (default), `Full` | Selects the link-time optimization mode passed to Kleaf. |
| Root Variant | `Vanilla` (default), `KSU Next`, `BakaSU` | Selects the root integration. KernelSU-Next uses the `dev-susfs` branch; BakaSU uses `main`. |
| Modules | Empty by default, or comma-separated module names | Empty packages all 386 configured module inventory entries. A non-empty value selects module basenames to package. |
| GPU OC Target | `1100` (default), `1125` through `1500` MHz | Selects the maximum generated GPU frequency in 25 MHz increments. 1100 MHz keeps the stock OPP ceiling. |
| Panel Refresh Rates | Empty by default, or comma-separated values | Accepts rates from 4 to 90 Hz, up to 12 modes. Empty keeps stock 30/50/60/90 Hz modes. |
| Panel 92 Hz OC | `false` (default), `true` | Replaces the 90 Hz mode with a 92 Hz overclock. |
| Clone External Modules | `false` (default), `true` | Clones `Asmodeus7999/MTK_kernel_modules`, branch `6.12`. R54p1 forces this on automatically. |

The module inventory contains 192 entries assigned to `modulesdlkm/` and 194 entries assigned to `modulesvboot/`. These are package destinations, not counts of unique module basenames. A module basename can appear in both inventories and will be packaged in both destinations when selected.

When selecting modules manually, enter comma-separated module basenames, with or without the `.ko` suffix. The selection matches built module basenames. If a selected module belongs to both package inventories, it is included in both folders. An unknown or unbuilt module causes packaging to fail rather than being silently skipped.

### Mali r54p1 status and source

The r54p1 option imports the MT6789 Mali Avalon/Job Manager DDK from the Transsion 6.12 modules tree, branch `lineage-23.2`. The builder adapts its Kbuild integration for the Asmodeus Linux 6.12 tree and redirects the Kleaf module targets to the R54 DDK.

The Memory Group Manager (MGM) and Protected Memory Allocator (PMA) companion sources are taken from the Asmodeus MTK modules tree. The builder verifies that the R54 Kleaf target appears in the build log and rejects packaging if the log still contains the corresponding R32 target.

This is a source/build integration, not proof of complete device compatibility. A successful compilation does not establish GLES/Vulkan userspace compatibility, correct GPU power management, thermal behavior, or runtime stability. Treat R54p1 output as an experimental bring-up build and keep a known-good boot image available.

## Kernel Identity and Naming

The `kernel_name` workflow input defaults to `ViceVersa`. The builder derives these names from that single value:

| Output | Example with the default name |
|---|---|
| Kernel release suffix | `-ViceVersa` |
| Kernel release | `6.12.x-ViceVersa` (the exact patch version comes from the selected source) |
| AnyKernel installer label | `ViceVersa Kernel 6.12` |
| Kernel ZIP prefix | `ViceVersa-Kernel-` |
| Modules ZIP prefix | `ViceVersa-Modules-` |
| GitHub Actions artifact names | `ViceVersa-Kernel-Vanilla` and `ViceVersa-Modules-Vanilla` for the Vanilla variant |

The root variant and build timestamp are appended to the ZIP filenames. The workflow artifact names use the kernel name and root variant. The kernel build identity, compiler identity, build host, and build timestamp are supplied by the build environment; the builder does not force a fixed compiler string or timestamp.

## GPU Overclock

The builder copies `gpu/gpufreq_mt6789.h` into the selected kernel source before compilation. The workflow's GPU OC target controls the generated maximum frequency. The generator adds OPP entries above the stock 1100 MHz ceiling in 25 MHz steps.

Voltage values for generated OPPs are extrapolated from the first five stock OPP entries, rounded up to the supported 625-unit PMIC step, and checked against the generator's configured limits. The generator also updates the associated AVS, aging, segment, and MCL50 indices. AVS remains enabled.

Generated voltage values are estimates based on the source table. They do not establish safe voltage for every device or guarantee stability. Validate frequency, voltage, temperature, and sustained load on the target hardware.

When the selected target is above 1100 MHz, the builder patches the GPU thermal-AP limiter so it does not cap the generated OPP range. Other GPU limiters remain active. At 1100 MHz, the stock thermal-AP behavior remains unchanged.

## Panel Refresh Rates

The builder modifies `panel-nt36672c-tianma-fhdp-dsi-vdo-90hz-l19a.c` before compilation when a custom refresh-rate list or the 92 Hz option is selected.

- Enter comma-separated values in `panel_refresh_rates`, for example `10,24,30,50,60,90`.
- Accepted rates are 4 to 90 Hz, with a maximum of 12 modes. Values are sorted in ascending order and duplicates are removed.
- Leave the field empty to retain the stock 30/50/60/90 Hz modes.
- The stock 30, 50, 60, and 90 Hz modes retain their stock timing. Other rates derive the vertical total from the closest stock mode to preserve line time.
- The 60 Hz mode remains the preferred/default mode when present. Otherwise, the generator selects the rate closest to 60 Hz.
- Enabling `panel_oc_92hz` replaces the 90 Hz mode with 92 Hz and raises the pixel clock, DSI PLL, and data rate by approximately 2.2 percent. This option is disabled by default.

The build log reports the generated mode table. Test every custom refresh rate on the device before relying on it.

## Output

The workflow uploads two artifacts:

- **Kernel ZIP:** Minimal AnyKernel3-based flashable package containing `Image.gz`, the license, installer scripts, and the required `ak3-core.sh`, `busybox`, and `magiskboot` tools. The builder validates the exact eight-file allowlist before upload. The installer accepts Android 16 only.
- **Modules ZIP:** Contains the `modulesdlkm/` and `modulesvboot/` folders. By default, it packages the 192 configured `modulesdlkm` entries and 194 configured `modulesvboot` entries. A manual module selection can produce a smaller package. Duplicate basenames are retained in both folders when they belong to both inventories.

The builder strips debug information from selected modules before packaging. It keeps normal ELF symbols required for kernel module symbol resolution.

## Sources & Credits

- [Asmodeus7999 Rock Kernel Source, branch `6.12`](https://github.com/Asmodeus7999/android_kernel_xiaomi_rock/tree/6.12) — device kernel source and Kleaf build configuration.
- [Asmodeus7999 MTK Kernel Modules, branch `6.12`](https://github.com/Asmodeus7999/MTK_kernel_modules/tree/6.12) — external MediaTek modules and the MGM/PMA companion sources used by the R54 integration.
- [Android Common Kernel](https://android.googlesource.com/kernel/common/) — Android common kernel project.
- [Android Kernel Manifest, branch `common-android16-6.12-lts`](https://android.googlesource.com/kernel/manifest/+/refs/heads/common-android16-6.12-lts) — Android 16 GKI/Kleaf build environment and hermetic toolchain configuration.
- [Transsion MT6789 Kernel Modules, branch `lineage-23.2`](https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12/tree/lineage-23.2) — Mali r54p1 Avalon/Job Manager DDK source.
- [KernelSU-Next, branch `dev-susfs`](https://github.com/pershoot/KernelSU-Next/tree/dev-susfs) — optional KernelSU-Next integration.
- [BakaSU](https://github.com/Baka-SU/BakaSU) — optional BakaSU integration.
- [SUSFS](https://gitlab.com/simonpunk/susfs4ksu) — optional SUSFS patch source attempted by the root integration. SUSFS is included only when the source clone and patch preparation succeed.
- [AnyKernel3 upstream](https://github.com/osm0sis/AnyKernel3) — installer framework.
- [AnyKernel3 builder fork, branch `rock`](https://github.com/Anomali1304/AnyKernel3/tree/rock) — AnyKernel3 tree used by this builder.

## Disclaimer

This project is intended for development and testing on Xiaomi Rock / MT6789. Kernel compilation and packaging do not guarantee that an image or module is compatible with every device, ROM, firmware, or configuration. Flash at your own risk and keep a known-good boot image and recovery method available.
