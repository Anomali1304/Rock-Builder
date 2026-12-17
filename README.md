<p align="center">
  <a href="https://github.com/Anomali1304/Rock-Builder/tree/6.12">
    <img src="https://raw.githubusercontent.com/Anomali1304/Rock-Builder/6.12/assets/viceversa-mark.svg" width="128" alt="ViceVersa Kernel">
  </a>
</p>

<h1 align="center">ViceVersa Kernel</h1>

<p align="center">
  POCO M5 (stone) · MediaTek MT6789 · Android 16 · Linux 6.12
  <br>
  Kleaf-based kernel build and packaging automation.
</p>

<p align="center">
  <a href="https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml"><img src="https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml/badge.svg" alt="Build status"></a>
  <img src="https://img.shields.io/badge/Device-POCO%20M5-0C8CE9" alt="POCO M5">
  <img src="https://img.shields.io/badge/Android-16-3DDC84?logo=android&logoColor=white" alt="Android 16">
  <img src="https://img.shields.io/badge/Linux-6.12-557C94?logo=linux&logoColor=white" alt="Linux 6.12">
</p>

---

## Project

ViceVersa is a device-specific builder for the POCO M5 (stone), powered by the MediaTek MT6789 platform. It combines the Asmodeus Rock 6.12 kernel source with the Android 16 GKI manifest, Kleaf, and the manifest-provided hermetic toolchain.

This repository builds and packages kernel images and selected kernel modules. A successful compilation confirms build integration only. It does not certify runtime compatibility or stability on every firmware and ROM.

## Build

1. Open [GitHub Actions](https://github.com/Anomali1304/Rock-Builder/actions/workflows/build.yml).
2. Select **ViceVersa Kernel Builder**.
3. Select **Run workflow**.
4. Configure the inputs.
5. Start the workflow.
6. Download the Kernel and Modules artifacts after the run completes.

The workflow is manually triggered. A normal push does not start a build. The kernel source is fixed to [Asmodeus7999/android_kernel_xiaomi_rock](https://github.com/Asmodeus7999/android_kernel_xiaomi_rock/tree/6.12), branch `6.12`. The workflow does not expose a redundant source selector.

## Workflow inputs

The kernel source and target device are fixed by this builder. Only the build configuration options below are exposed in GitHub Actions.

| Input | Default | Description |
|---|---|---|
| Mali driver | `r54p1` | Selects `r32p1` or experimental `r54p1`. |
| Kernel name | `ViceVersa` | One naming value controls the kernel release suffix, AnyKernel installer label, ZIP prefixes, and artifact names. |
| LTO | Thin | Selects Thin or Full LTO. |
| Root variant | Vanilla | Vanilla, KernelSU-Next, or BakaSU. |
| Modules | Empty | Empty selects the complete configured module inventory. Otherwise, provide comma-separated module basenames. |
| GPU maximum frequency | 1100 MHz | 1100–1500 MHz in 25 MHz steps. 1100 MHz retains the stock OPP ceiling. |
| Panel refresh rates | Empty | Optional comma-separated rates from 4–90 Hz, up to 12 modes. Empty retains stock modes. |
| Panel 92 Hz OC | Disabled | Replaces the 90 Hz mode with a 92 Hz experimental mode. |
| Clone external modules | Disabled | Uses the Asmodeus external MTK modules tree when enabled. Mali R54 automatically requires and enables this source. |

## Mali driver

### R32p1

Uses the Mali Valhall R32p1 implementation selected by the Asmodeus kernel source.

### R54p1 Avalon / Job Manager

The experimental R54 option imports the MT6789 Mali Avalon DDK from the [Transsion 6.12 kernel modules tree](https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12/tree/lineage-23.2), branch `lineage-23.2`.

The MGM and PMA companion sources are taken from [Asmodeus MTK kernel modules](https://github.com/Asmodeus7999/MTK_kernel_modules/tree/6.12). The builder adapts the Kbuild and Kleaf integration and checks that the R54 Mali target is selected instead of the R32 target.

Compilation does not prove compatibility with the installed GLES/Vulkan userspace, GPU DVFS, power management, thermal controls, suspend/resume, or sustained workloads. Treat R54 output as bring-up software until it passes device testing.

## GPU frequency table

The builder replaces the MT6789 GPU OPP header with `gpu/gpufreq_mt6789.h`.

- The default 1100 MHz setting keeps the stock OPP ceiling.
- Higher targets add OPP entries in 25 MHz increments, up to 1500 MHz.
- Generated voltage values are extrapolated from the first five source OPP entries and rounded to the configured 625-unit PMIC step.
- Related AVS, aging, segment, and MCL50 table indices are adjusted.
- Above 1100 MHz, the builder modifies the thermal-AP limiter so it does not cap the generated OPP range. Other limiters remain active.

Generated voltage values are estimates. They are not validated safe voltages for every chip or device. Test GPU frequency, voltage, temperature, and sustained load on the target phone.

## Panel modes

The panel generator targets the POCO M5 Tianma NT36672C L19A panel driver.

- Empty input keeps the source driver's stock modes.
- Custom rates accept whole-number values from 4 to 90 Hz.
- Duplicate values are removed and modes are sorted.
- The generator calculates mode timing and selects a preferred mode closest to 60 Hz.
- The optional 92 Hz setting replaces 90 Hz and adjusts the pixel clock and DSI link rates.

Panel timing changes are experimental. Validate display stability, touch behavior, brightness, suspend/resume, and thermal behavior on the device.

## Kernel identity and outputs

The `kernel_name` input is the single project naming source. With the default `ViceVersa` value, the builder derives:

| Output | Example |
|---|---|
| Kernel local version | `-ViceVersa` |
| Kernel release | `6.12.x-ViceVersa` |
| AnyKernel installer label | `ViceVersa Kernel 6.12` |
| Kernel ZIP prefix | `ViceVersa-Kernel-` |
| Modules ZIP prefix | `ViceVersa-Modules-` |
| Actions artifacts | `ViceVersa-Kernel-Vanilla`, `ViceVersa-Modules-Vanilla` |

The exact patch version comes from the selected kernel source. Compiler identity, build host, and build timestamp come from the Android build environment. The builder does not hardcode these values.

Each successful run uploads two artifacts:

**Kernel**
- AnyKernel3-based flashable ZIP.
- Contains `Image.gz`, installer metadata, scripts, and required tools.
- ZIP contents are checked against an explicit file allowlist.
- The installer declares Android 16 as its supported Android version.

**Modules**
- ZIP with `modulesdlkm/` and `modulesvboot/` destinations.
- The default inventory contains 192 DLKM entries and 194 vendor-boot entries.
- Duplicate module basenames can intentionally appear in both destinations.
- Selected modules are stripped of debug sections before packaging.

ZIP creation and structural checks do not replace device-side installation and boot tests.

## Sources and credits

- [Asmodeus7999 Rock Kernel, branch 6.12](https://github.com/Asmodeus7999/android_kernel_xiaomi_rock/tree/6.12) — device kernel source and Kleaf configuration.
- [Asmodeus7999 MTK Kernel Modules, branch 6.12](https://github.com/Asmodeus7999/MTK_kernel_modules/tree/6.12) — external MediaTek modules and MGM/PMA companion sources.
- [Transsion MT6789 Kernel Modules, branch lineage-23.2](https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12/tree/lineage-23.2) — experimental Mali R54 DDK source.
- [Android Common Kernel](https://android.googlesource.com/kernel/common/) — Android common kernel project.
- [Android Kernel Manifest, common-android16-6.12-lts](https://android.googlesource.com/kernel/manifest/+/refs/heads/common-android16-6.12-lts) — GKI/Kleaf build environment and hermetic toolchain.
- [KernelSU-Next](https://github.com/pershoot/KernelSU-Next/tree/dev-susfs) — optional root integration.
- [BakaSU](https://github.com/Baka-SU/BakaSU) — optional root integration.
- [SUSFS](https://gitlab.com/simonpunk/susfs4ksu) — optional SUSFS patch source.
- [AnyKernel3](https://github.com/osm0sis/AnyKernel3) — installer framework.
- [ViceVersa AnyKernel3 fork](https://github.com/Anomali1304/AnyKernel3/tree/rock) — installer tree used by this builder.

## Scope

This builder is configured for the POCO M5 (stone, MT6789). It is not advertised as a generic GKI builder or as a universal MT6789 device builder. Other devices require their own verified kernel source, device configuration, partition layout, module inventory, display configuration, and installation validation.

Build and flash at your own risk. Keep a known-good boot image and a working recovery method.
