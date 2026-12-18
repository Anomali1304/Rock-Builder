#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${RUNNER_TEMP:-/tmp}/viceversa-kernel-build"
WORKSPACE="$WORK_DIR/workspace"
KERNEL_DIR="$WORKSPACE/common"
OUT_DIR="$WORKSPACE/out"
MODULES_DIR="$WORKSPACE/vendor/mediatek/kernel_modules"
RELEASE_DIR="$ROOT_DIR/dist"

GKI_MANIFEST_BRANCH="common-android16-6.12-lts"
EXTERNAL_MODULES_REPO="https://github.com/Asmodeus7999/MTK_kernel_modules.git"
EXTERNAL_MODULES_BRANCH="6.12"
ANYKERNEL_REPO="https://github.com/Anomali1304/AnyKernel3.git"
ANYKERNEL_BRANCH="rock"

log() { printf '[VICEVERSA] %s\n' "$*"; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
trap 'status=$?; printf "[ERROR] Failed at line %s (exit %s)\n" "$LINENO" "$status" >&2; exit "$status"' ERR

install_susfs() {
    SUSFS_READY=false
    log "Attempting SUSFS integration"
    local sus_tmp="$WORK_DIR/susfs-source"
    rm -rf "$sus_tmp"
    if ! git clone --depth=1 --single-branch --branch gki-android16-6.12 \
        https://gitlab.com/simonpunk/susfs4ksu.git "$sus_tmp"; then
        log "SUSFS source unavailable. Continuing without SUSFS."
        return 0
    fi
    cp "$sus_tmp"/kernel_patches/fs/* "$KERNEL_DIR/fs/" 2>/dev/null || true
    cp "$sus_tmp"/kernel_patches/include/linux/* "$KERNEL_DIR/include/linux/" 2>/dev/null || true
    if ! patch -d "$KERNEL_DIR" -p1 --forward --no-backup-if-mismatch \
        < "$sus_tmp/kernel_patches/50_add_susfs_in_gki-android16-6.12.patch"; then
        log "SUSFS patch did not apply cleanly. Checking required files."
    fi
    # Keep the 4-argument Linux 6.12 set_nameidata() call intact.
    if [[ -s "$KERNEL_DIR/fs/susfs.c" && -s "$KERNEL_DIR/include/linux/susfs.h" ]]; then
        # These helpers are conditionally unused in some BakaSU/SUSFS feature combinations.
        # Mark only these helpers as optional instead of weakening -Werror globally.
        sed -i \
            -e 's/^static struct cred \*susfs_switch_to_ksu_domain(/static __maybe_unused struct cred *susfs_switch_to_ksu_domain(/' \
            -e 's/^static void susfs_restore_creds(/static __maybe_unused void susfs_restore_creds(/' \
            "$KERNEL_DIR/fs/susfs.c"
        grep -q 'susfs.o' "$KERNEL_DIR/fs/Makefile" || \
            printf '\nobj-$(CONFIG_KSU_SUSFS) += susfs.o\n' >> "$KERNEL_DIR/fs/Makefile"
        SUSFS_READY=true
        log "SUSFS source and build entry are ready"
    else
        log "SUSFS files are incomplete. Continuing without SUSFS."
    fi
    rm -rf "$sus_tmp"
}

setup_root_variant() {
    local fragment="$KERNEL_DIR/arch/arm64/configs/rock_612.fragment"
    [[ -s "$fragment" ]] || die "rock_612.fragment missing"
    case "$ROOT_VARIANT" in
        VANILLA)
            log "Root variant: VANILLA"
            return 0
            ;;
        KSUN)
            log "Installing KernelSU-Next dev-susfs"
            git clone --depth=1 --single-branch --branch dev-susfs \
                https://github.com/pershoot/KernelSU-Next.git "$KERNEL_DIR/KernelSU-Next"
            if [[ -s "$KERNEL_DIR/KernelSU-Next/kernel/setup.sh" ]]; then
                (cd "$KERNEL_DIR" && bash KernelSU-Next/kernel/setup.sh dev-susfs)
            else
                ln -sfn ../KernelSU-Next/kernel "$KERNEL_DIR/drivers/kernelsu"
                grep -q 'obj-y += kernelsu/' "$KERNEL_DIR/drivers/Makefile" || \
                    printf '\nobj-y += kernelsu/\n' >> "$KERNEL_DIR/drivers/Makefile"
                grep -q 'source "drivers/kernelsu/Kconfig"' "$KERNEL_DIR/drivers/Kconfig" || \
                    printf '\nsource "drivers/kernelsu/Kconfig"\n' >> "$KERNEL_DIR/drivers/Kconfig"
            fi
            install_susfs
            {
                printf '\nCONFIG_KSU=y\n# CONFIG_KSU_MANUAL_HOOK is not set\n'
                printf 'CONFIG_KPROBES=y\nCONFIG_KPROBE_EVENTS=y\n'
                if [[ "$SUSFS_READY" == true ]]; then
                    printf 'CONFIG_KSU_SUSFS=y\n'
                else
                    printf '# CONFIG_KSU_SUSFS is not set\n'
                fi
            } >> "$fragment"
            ;;
        BAKASU)
            log "Installing BakaSU"
            git clone --depth=1 --single-branch --branch main \
                https://github.com/Baka-SU/BakaSU.git "$KERNEL_DIR/KernelSU"
            [[ -s "$KERNEL_DIR/KernelSU/kernel/setup.sh" ]] || die "BakaSU kernel/setup.sh missing"
            (cd "$KERNEL_DIR" && bash KernelSU/kernel/setup.sh main)
            install_susfs
            {
                printf '\nCONFIG_KSU=y\n'
                if [[ "$SUSFS_READY" == true ]]; then
                    printf 'CONFIG_KSU_SUSFS=y\n'
                elif grep -q 'ksu_handle_newfstat_ret' "$KERNEL_DIR/fs/stat.c" 2>/dev/null; then
                    printf 'CONFIG_KSU_MANUAL_HOOK=y\n'
                else
                    printf '# CONFIG_KSU_MANUAL_HOOK is not set\n'
                    printf 'CONFIG_KPROBES=y\nCONFIG_KPROBE_EVENTS=y\n'
                fi
            } >> "$fragment"
            ;;
        *)
            die "Unknown ROOT_VARIANT: $ROOT_VARIANT"
            ;;
    esac
    log "Root integration completed: $ROOT_VARIANT"
}

KERNEL_REPO="https://github.com/Asmodeus7999/android_kernel_xiaomi_rock.git"
KERNEL_BRANCH="6.12"

MODULE_SELECTION="${MODULES:-}"
MALI_DRIVER="${MALI_DRIVER:-r54p1}"
case "$MALI_DRIVER" in
    r32p1|r54p1) ;;
    *) die "Unknown MALI_DRIVER: $MALI_DRIVER (expected r32p1 or r54p1)" ;;
esac
if [[ "$MALI_DRIVER" == "r54p1" ]]; then
    # r54p1 is imported into the Asmodeus 6.12 external-module tree below.
    CLONE_EXTERNAL_MODULES=true
fi
ROOT_VARIANT="${ROOT_VARIANT:-VANILLA}"
KERNEL_NAME="ViceVersa"
ZIP_PREFIX="$KERNEL_NAME"
KERNEL_LOCALVERSION="-$KERNEL_NAME"
CLONE_EXTERNAL="${CLONE_EXTERNAL_MODULES:-false}"
LTO_MODE="${LTO_MODE:-thin}"
case "${LTO_MODE,,}" in
    thin|full) LTO_MODE="${LTO_MODE,,}" ;;
    *) die "Unknown LTO_MODE: $LTO_MODE (expected thin or full)" ;;
esac

PANEL_REFRESH_RATES="${PANEL_REFRESH_RATES:-}"
PANEL_OC_92HZ="${PANEL_OC_92HZ:-false}"
PANEL_SOURCE_REL="drivers/gpu/drm/panel/panel-nt36672c-tianma-fhdp-dsi-vdo-90hz-l19a.c"
PANEL_PATCH=false
if [[ -n "${PANEL_REFRESH_RATES//[[:space:]]/}" || "$PANEL_OC_92HZ" == "true" ]]; then
    PANEL_PATCH=true
fi

command -v git >/dev/null || die "git is required"
command -v curl >/dev/null || die "curl is required"
command -v python3 >/dev/null || die "python3 is required"
command -v zip >/dev/null || die "zip is required"
command -v unzip >/dev/null || die "unzip is required"
command -v wget >/dev/null || die "wget is required"
command -v jq >/dev/null || die "jq is required"
export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"

log "Kernel source: $KERNEL_REPO ($KERNEL_BRANCH)"
log "Mali kernel driver: $MALI_DRIVER"
log "Root variant: $ROOT_VARIANT"
log "External modules clone: $CLONE_EXTERNAL"
log "LTO mode: $LTO_MODE"
log "Module selection: ${MODULE_SELECTION:-ALL}"
if [[ "$PANEL_PATCH" == true ]]; then
    # Validate the panel options now so a typo fails before the long source sync.
    python3 "$ROOT_DIR/panel/generate_panel_modes.py" --check "$PANEL_REFRESH_RATES" "$PANEL_OC_92HZ"
else
    log "Panel refresh modes: stock"
fi

rm -rf "$WORKSPACE" "$RELEASE_DIR"
mkdir -p "$WORKSPACE" "$RELEASE_DIR"
cd "$WORKSPACE"

if ! command -v repo >/dev/null 2>&1; then
    mkdir -p "$HOME/bin"
    curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo"
    chmod a+x "$HOME/bin/repo"
    export PATH="$HOME/bin:$PATH"
fi

log "Initializing Android GKI manifest"
repo init --no-repo-verify \
    -u https://android.googlesource.com/kernel/manifest \
    -b "$GKI_MANIFEST_BRANCH" \
    --repo-rev=main \
    --depth=1 \
    --groups=default,ddk,ddk-external
repo sync -c -j"$(nproc)" --no-tags --no-clone-bundle --force-sync

# Android 16 / 6.12 LTS uses Kleaf with bzlmod. The manifest links
# kleaf/bazel.sh to tools/bazel and provides MODULE.bazel + WORKSPACE.bzlmod.
[[ -s "$WORKSPACE/build/kernel/kleaf/bazel.sh" ]] || die "Kleaf Bazel launcher is missing"
[[ -s "$WORKSPACE/MODULE.bazel" ]] || die "Kleaf MODULE.bazel is missing"
[[ -s "$WORKSPACE/WORKSPACE.bzlmod" ]] || die "Kleaf WORKSPACE.bzlmod is missing"
[[ -x "$WORKSPACE/tools/bazel" ]] || die "Manifest-linked tools/bazel launcher is missing"

for file in build.config.common build.config.aarch64; do
    [[ -s "$KERNEL_DIR/$file" ]] || die "GKI file missing: $KERNEL_DIR/$file"
    cp "$KERNEL_DIR/$file" "$WORKSPACE/$file"
done

log "Preparing ViceVersa POCO M5 kernel source"
rm -rf "$KERNEL_DIR"
git clone --depth=1 --single-branch --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_DIR"
git -C "$KERNEL_DIR" checkout --quiet "$KERNEL_BRANCH"
SOURCE_COMMIT="$(git -C "$KERNEL_DIR" rev-parse --short=12 HEAD)"
SOURCE_VERSION="$(sed -n 's/^PATCHLEVEL = //p' "$KERNEL_DIR/Makefile" | head -1)"
[[ "$SOURCE_VERSION" == "12" ]] || die "Selected source is not Linux 6.12 (PATCHLEVEL=$SOURCE_VERSION)"
KERNEL_VERSION_MAJOR="$(sed -n 's/^VERSION = //p' "$KERNEL_DIR/Makefile" | head -1)"
KERNEL_VERSION_SUBLEVEL="$(sed -n 's/^SUBLEVEL = //p' "$KERNEL_DIR/Makefile" | head -1)"
KERNEL_VERSION_EXTRA="$(sed -n 's/^EXTRAVERSION = //p' "$KERNEL_DIR/Makefile" | head -1)"
[[ "$KERNEL_VERSION_MAJOR" =~ ^[0-9]+$ && "$SOURCE_VERSION" =~ ^[0-9]+$ && "$KERNEL_VERSION_SUBLEVEL" =~ ^[0-9]+$ ]] || \
    die "Could not parse kernel version from $KERNEL_DIR/Makefile"
KERNEL_BASE_VERSION="${KERNEL_VERSION_MAJOR}.${SOURCE_VERSION}.${KERNEL_VERSION_SUBLEVEL}${KERNEL_VERSION_EXTRA}"
KERNEL_DISPLAY_STRING="${KERNEL_NAME} Kernel ${KERNEL_VERSION_MAJOR}.${SOURCE_VERSION}"
log "Kernel release label: ${KERNEL_BASE_VERSION}${KERNEL_LOCALVERSION}"
python3 - "$KERNEL_DIR/BUILD.bazel" "$KERNEL_DIR/arch/arm64/configs/rock_612.fragment" <<'PY'
import pathlib
import sys

build = pathlib.Path(sys.argv[1]).read_text()
fragment = pathlib.Path(sys.argv[2]).read_text()
if 'name = "kernel_aarch64"' not in build or 'name = "kernel_dist"' not in build:
    raise SystemExit("Selected source does not expose the expected Kleaf arm64 kernel/dist targets")
if 'CONFIG_ARCH_MEDIATEK=y' not in fragment:
    raise SystemExit("Selected Rock fragment is missing CONFIG_ARCH_MEDIATEK=y")
PY
log "Validated Asmodeus Linux 6.12 source commit $SOURCE_COMMIT"

GPU_HEADER_SOURCE="$ROOT_DIR/gpu/gpufreq_mt6789.h"
GPU_HEADER_TARGET="$KERNEL_DIR/drivers/gpu/mediatek/gpufreq/v2/include/gpufreq_mt6789.h"
[[ -s "$GPU_HEADER_SOURCE" ]] || die "Custom GPU header missing: $GPU_HEADER_SOURCE"
[[ -d "$(dirname "$GPU_HEADER_TARGET")" ]] || die "MT6789 GPU header directory missing in selected kernel source"
cp -f "$GPU_HEADER_SOURCE" "$GPU_HEADER_TARGET"
log "Applied custom MT6789 GPU frequency table: gpu/gpufreq_mt6789.h"

GPU_OC_TARGET="${GPU_OC_TARGET:-1100}"
[[ "$GPU_OC_TARGET" =~ ^(1100|1125|1150|1175|1200|1225|1250|1275|1300|1325|1350|1375|1400|1425|1450|1475|1500)$ ]] || die "Invalid GPU_OC_TARGET: $GPU_OC_TARGET"
python3 "$ROOT_DIR/gpu/generate_gpu_opp.py" "$GPU_HEADER_TARGET" "$GPU_OC_TARGET"
log "GPU maximum frequency: ${GPU_OC_TARGET} MHz"

if (( GPU_OC_TARGET > 1100 )); then
    GPU_PPM_SOURCE="$KERNEL_DIR/drivers/gpu/mediatek/gpufreq/v2/gpuppm.c"
    [[ -s "$GPU_PPM_SOURCE" ]] || die "GPU PPM source missing: $GPU_PPM_SOURCE"
    python3 - "$GPU_PPM_SOURCE" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
pattern = r"(?ms)(\t\tcase LIMIT_THERMAL_AP:\n)(.*?)(?=\n\t\tcase LIMIT_THERMAL_EB:)"
replacement = (
    "\\1"
    "\t\t\t/* Allow generated GPU OPPs above the stock thermal-AP ceiling. */\n"
    "\t\t\t*ceiling_idx = 0;\n"
    "\t\t\t*floor_idx = GPUPPM_KEEP_IDX;\n"
    "\t\t\tbreak;\n"
)
updated, count = re.subn(pattern, replacement, source)
if count != 1:
    raise SystemExit(f"Expected one LIMIT_THERMAL_AP case in gpuppm.c, found {count}")
if updated == source:
    raise SystemExit("LIMIT_THERMAL_AP patch made no changes")
path.write_text(updated)
print("LIMIT_THERMAL_AP patched: ceiling forced to OPP 0.")
PY
    log "Applied GPU thermal-AP override for GPU overclock"
else
    log "GPU OC disabled. Keeping stock thermal-AP behavior."
fi

if [[ "$PANEL_PATCH" == true ]]; then
    PANEL_SOURCE="$KERNEL_DIR/$PANEL_SOURCE_REL"
    [[ -s "$PANEL_SOURCE" ]] || die "Panel driver source missing: $PANEL_SOURCE_REL"
    python3 "$ROOT_DIR/panel/generate_panel_modes.py" "$PANEL_SOURCE" "$PANEL_REFRESH_RATES" "$PANEL_OC_92HZ"
    log "Applied panel refresh-rate modes"
fi

[[ -s "$KERNEL_DIR/build.config.rock.kleaf" ]] || die "build.config.rock.kleaf not found in kernel source"
[[ -s "$KERNEL_DIR/BUILD.bazel" ]] || die "Asmodeus Kleaf BUILD.bazel is missing"

# Build the device-specific Kleaf target already defined by Asmodeus.
# Do not modify the generic GKI kernel_aarch64 target or its BUILD.bazel.
python3 - "$KERNEL_DIR/BUILD.bazel" "$KERNEL_DIR/arch/arm64/configs/rock_612.fragment" "$ROOT_DIR/config/rock_612_module_outs.txt" <<'PY'
import pathlib
import sys

build_path = pathlib.Path(sys.argv[1])
fragment = pathlib.Path(sys.argv[2])
manifest = pathlib.Path(sys.argv[3])
build = build_path.read_text()
if not fragment.is_file() or not fragment.stat().st_size:
    raise SystemExit("Asmodeus MT6789 rock_612.fragment is missing")
if not manifest.is_file() or not manifest.stat().st_size:
    raise SystemExit("Rock 6.12 module output manifest is missing")
modules = sorted({
    line.strip() for line in manifest.read_text().splitlines()
    if line.strip() and not line.lstrip().startswith("#")
})
if len(modules) < 100 or any(not item.endswith(".ko") or item.startswith("/") or ".." in item.split("/") for item in modules):
    raise SystemExit(f"Invalid or incomplete Rock module output manifest: {len(modules)} entries")
start = build.find('kernel_build(\n    name = "rock",')
if start < 0:
    raise SystemExit('Asmodeus BUILD.bazel has no device kernel_build(name = "rock") target')
end = build.find("\n)", start)
if end < 0:
    raise SystemExit("Cannot locate end of Asmodeus rock kernel_build target")
target = build[start:end]
for required in (
    'build_config = "build.config.rock.kleaf"',
    'defconfig = "arch/arm64/configs/gki_defconfig"',
    'pre_defconfig_fragments = [',
    '"arch/arm64/configs/rock_612.fragment"',
):
    if required not in target:
        raise SystemExit(f"Asmodeus rock target is missing expected setting: {required}")
if "module_outs = [" in target:
    raise SystemExit("Unexpected existing module_outs in Asmodeus rock target; review before replacing")
entries = "    module_outs = [\n" + "".join(f"        {item!r},\n" for item in modules) + "    ],\n"
anchor = "    strip_modules = True,"
if target.count(anchor) != 1:
    raise SystemExit("Cannot uniquely locate rock target strip_modules setting")
target = target.replace(anchor, entries + anchor)
build_path.write_text(build[:start] + target + build[end:])
if 'name = "rock_dist"' not in build:
    raise SystemExit('Asmodeus BUILD.bazel has no rock_dist packaging target')
print(f"Registered {len(modules)} in-tree MT6789 module outputs on //common:rock")
PY

for file in build.config.common build.config.aarch64; do
    [[ -s "$WORKSPACE/$file" ]] || die "Saved GKI config missing: $file"
    cp -f "$WORKSPACE/$file" "$KERNEL_DIR/$file"
done

# Android 16 Kleaf owns the hermetic Clang toolchain. Do not download or
# rewrite legacy CLANG_PREBUILT_BIN settings from build.config.common.
log "Using the default kernel build identity and Android Kleaf compiler"
setup_root_variant

log "Applying kernel identity and localversion"
python3 - "$KERNEL_DIR/arch/arm64/configs/rock_612.fragment" "$KERNEL_LOCALVERSION" <<'PY'
import json
import pathlib
import re
import sys

fragment = pathlib.Path(sys.argv[1])
localversion = sys.argv[2]

config = fragment.read_text()
config = re.sub(r"(?m)^CONFIG_LOCALVERSION=.*\n?", "", config)
config = re.sub(r"(?m)^# CONFIG_LOCALVERSION_AUTO is not set\n?", "", config)
config = re.sub(r"(?m)^CONFIG_LOCALVERSION_AUTO=.*\n?", "", config)
config = re.sub(r"(?m)^# CONFIG_MODULE_SCMVERSION is not set\n?", "", config)
config = re.sub(r"(?m)^CONFIG_MODULE_SCMVERSION=.*\n?", "", config)
config += (
    f"\nCONFIG_LOCALVERSION={json.dumps(localversion)}"
    "\n# CONFIG_LOCALVERSION_AUTO is not set"
    "\nCONFIG_MODULE_SCMVERSION=y\n"
)
fragment.write_text(config)
PY
if [[ "$CLONE_EXTERNAL" == "true" ]]; then
    log "Cloning Asmodeus MTK modules branch $EXTERNAL_MODULES_BRANCH"
    mkdir -p "$(dirname "$MODULES_DIR")"
    git clone --depth=1 --single-branch --branch "$EXTERNAL_MODULES_BRANCH" \
        "$EXTERNAL_MODULES_REPO" "$MODULES_DIR"
else
    SOURCE_MODULES_DIR="$KERNEL_DIR/vendor/mediatek/kernel_modules"
    if [[ -d "$SOURCE_MODULES_DIR" ]]; then
        log "Using modules included in the selected kernel source"
        mkdir -p "$(dirname "$MODULES_DIR")"
        ln -sfn "$SOURCE_MODULES_DIR" "$MODULES_DIR"
    else
        # The rock_dist target always references the external MTK module package.
        # Fall back to the matching module tree instead of leaving Kleaf with a
        # dangling //vendor/mediatek/kernel_modules package reference.
        log "No in-tree vendor modules found. Fetching the matching external module tree."
        mkdir -p "$(dirname "$MODULES_DIR")"
        git clone --depth=1 --single-branch --branch "$EXTERNAL_MODULES_BRANCH" \
            "$EXTERNAL_MODULES_REPO" "$MODULES_DIR"
    fi
fi

if [[ "$MALI_DRIVER" == "r54p1" ]]; then
    log "Importing MT6789 Mali r54p1 JM port from Transsion modules"
    R54_IMPORT_DIR="$WORK_DIR/r54p1-import"
    rm -rf "$R54_IMPORT_DIR"
    git clone --depth=1 --filter=blob:none --sparse --single-branch \
        --branch lineage-23.2 \
        https://github.com/mt6789-transsion/android_vendor_mediatek_kernel_modules-6.12.git \
        "$R54_IMPORT_DIR"
    git -C "$R54_IMPORT_DIR" sparse-checkout set \
        gpu/gpu_mali/mali_avalon/mali-r54p1 \
        gpu/gpu_mali/mali_avalon/mali-r54p1/support

    R54_SOURCE="$R54_IMPORT_DIR/gpu/gpu_mali/mali_avalon/mali-r54p1"
    R54_TARGET="$MODULES_DIR/gpu/gpu_mali/mali_avalon/mali-r54p1"
    R32_BASE="$MODULES_DIR/gpu/gpu_mali/mali_valhall/mali-r32p1/drivers/base/arm"
    R32_MIDGARD="$MODULES_DIR/gpu/gpu_mali/mali_valhall/mali-r32p1/drivers/gpu/arm/midgard"
    R54_MIDGARD="$R54_TARGET/drivers/gpu/arm/midgard"
    R32_PMA_HEADER="$R32_MIDGARD/include/linux/protected_memory_allocator.h"
    R54_IRQ_MON_HEADER="$R54_SOURCE/support/mt-plat/mtk_irq_mon.h"
    [[ -s "$R54_SOURCE/drivers/gpu/arm/midgard/Kbuild" ]] || die "Transsion r54p1 Kbuild missing"
    [[ -s "$R54_IRQ_MON_HEADER" ]] || die "R54 IRQ monitor compatibility header missing: $R54_IRQ_MON_HEADER"
    [[ -d "$R32_BASE/memory_group_manager" && -d "$R32_BASE/protected_memory_allocator" ]] || \
        die "Asmodeus r32p1 MGM/PMA companion sources missing"
    [[ -s "$R32_PMA_HEADER" ]] || die "Asmodeus r32p1 protected_memory_allocator.h missing"
    mkdir -p "$(dirname "$R54_TARGET")"
    cp -a "$R54_SOURCE" "$R54_TARGET"
    # This R54 MT6789 platform file retained three R32-only SWPM/Vinstr hooks.
    # R54 has a different power-model API and does not export those callbacks;
    # remove the stale guarded include/calls instead of hiding missing symbols.
    R54_PLATFORM_SOURCE="$R54_TARGET/drivers/gpu/arm/midgard/platform/mt6789/mali_kbase_config_mt6789.c"
    [[ -s "$R54_PLATFORM_SOURCE" ]] || die "R54 MT6789 platform source missing"
    python3 - "$R54_PLATFORM_SOURCE" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
stale_blocks = (
    "#if IS_ENABLED(CONFIG_MTK_GPU_SWPM_SUPPORT)\n#include <mtk_gpu_power_sspm_ipi.h>\n#endif",
    "#if IS_ENABLED(CONFIG_MTK_GPU_SWPM_SUPPORT)\n\tMTKGPUPower_model_resume();\n#endif",
    "#if IS_ENABLED(CONFIG_MTK_GPU_SWPM_SUPPORT)\n\tMTKGPUPower_model_suspend();\n#endif",
)
for block in stale_blocks:
    if source.count(block) != 1:
        raise SystemExit(f"Expected exactly one stale R32 SWPM/Vinstr block, found {source.count(block)}: {block!r}")
    source = source.replace(block, "")
if "mtk_gpu_power_sspm_ipi.h" in source or "MTKGPUPower_model_" in source:
    raise SystemExit("R32-only SWPM/Vinstr API reference remains in R54 MT6789 platform source")
for old, new, expected in (
    ("GED_POWER_ON", "true", 2),
    ("GED_POWER_OFF", "false", 1),
    ("GPU_PWR_ON", "POWER_ON", 1),
    ("GPU_PWR_OFF", "POWER_OFF", 1),
):
    count = source.count(old)
    if count != expected:
        raise SystemExit(f"Expected {expected} R54 power-state uses of {old}, found {count}")
    source = source.replace(old, new)
if any(token in source for token in ("GED_POWER_ON", "GED_POWER_OFF", "GPU_PWR_ON", "GPU_PWR_OFF")):
    raise SystemExit("Legacy R54 power-state constants remain after API adaptation")
path.write_text(source)
print("Adapted R54 MT6789 SWPM/Vinstr hooks and power-state constants to Asmodeus 6.12 APIs")
PY
    python3 "$ROOT_DIR/tools/patch_mali_r54_asmodeus.py" "$R54_TARGET"
    # The MTK module recipe builds these companion modules from the selected DDK directory.
    mkdir -p "$R54_TARGET/drivers/base/arm"
    cp -a "$R32_BASE/memory_group_manager" "$R54_TARGET/drivers/base/arm/"
    cp -a "$R32_BASE/protected_memory_allocator" "$R54_TARGET/drivers/base/arm/"
    # R32 MGM companion callbacks predate the unsigned group_id API used by
    # the R54 DDK. Adapt the imported implementation before Kleaf compilation.
    MGM_SOURCE="$R54_TARGET/drivers/base/arm/memory_group_manager/memory_group_manager.c"
    [[ -s "$MGM_SOURCE" ]] || die "Imported MGM implementation missing"
    python3 - "$MGM_SOURCE" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
replacements = (
    ("int\n\t\tgroup_id, int order, bool alloc)", "unsigned int\n\t\tgroup_id, int order, bool alloc)"),
    ("mgm_dev, int group_id,", "mgm_dev, unsigned int group_id,"),
    ("mgm_dev, int const group_id,", "mgm_dev, unsigned int const group_id,"),
)
for old, new in replacements:
    count = source.count(old)
    expected = 1 if "group_id, int order" in old else 2
    if count != expected:
        raise SystemExit(f"Unexpected MGM signature pattern {old!r}: expected {expected}, found {count}")
    source = source.replace(old, new)

negative_guard = "if (WARN_ON(group_id < 0) ||\n\t\tWARN_ON(group_id >= MEMORY_GROUP_MANAGER_NR_GROUPS))"
if source.count(negative_guard) != 3:
    raise SystemExit("Expected exactly three signed group_id range guards in MGM callbacks")
source = source.replace(
    negative_guard,
    "if (WARN_ON(group_id >= MEMORY_GROUP_MANAGER_NR_GROUPS))",
)
for old, new in (
    ('group_id=%d gfp_mask=', 'group_id=%u gfp_mask='),
    ('group_id=%d page=', 'group_id=%u page='),
    ('group_id=%d, vma=', 'group_id=%u, vma='),
):
    if source.count(old) != 1:
        raise SystemExit(f"Unexpected MGM log format: {old!r}")
    source = source.replace(old, new)

import re
if re.search(r"(?<!unsigned )\bint(?: const)? group_id\b", source):
    raise SystemExit("Signed MGM group_id parameter remains after compatibility patch")
if len(re.findall(r"\bunsigned\s+int\s+group_id\b", source)) != 3 or len(
    re.findall(r"\bunsigned\s+int\s+const\s+group_id\b", source)
) != 2:
    raise SystemExit("MGM unsigned group_id signature verification failed")
if "WARN_ON(group_id < 0)" in source:
    raise SystemExit("Invalid negative check remains for unsigned MGM group_id")
path.write_text(source)
print("MGM R54 callback compatibility verified: all group_id parameters are unsigned")
PY
    [[ -s "$MGM_SOURCE" ]] || die "MGM source disappeared after compatibility patch"
    grep -q 'unsigned int group_id' "$MGM_SOURCE" || die "MGM unsigned callback patch missing"
    grep -q 'unsigned int const group_id' "$MGM_SOURCE" || die "MGM const callback patch missing"
    ! grep -q 'WARN_ON(group_id < 0)' "$MGM_SOURCE" || die "MGM signed group_id guard remains"
    log "Validated MGM callback signatures for Mali R54"
    # MGM/PMA sources are imported from R32, so their matching public headers
    # must be present in the R54 DDK include tree and exposed to Kleaf's headers filegroup.
    mkdir -p "$R54_MIDGARD/include/linux" "$R54_MIDGARD/include/mt-plat"
    cp -f "$R32_PMA_HEADER" "$R54_MIDGARD/include/linux/protected_memory_allocator.h"
    [[ -s "$R54_SOURCE/support/perf_tracker.h" ]] || \
        die "R54 performance tracker compatibility header missing: $R54_SOURCE/support/perf_tracker.h"
    cp -f "$R54_SOURCE/support/perf_tracker.h" "$R54_MIDGARD/include/perf_tracker.h"
    MBOOT_PARAMS_HEADER="$KERNEL_DIR/drivers/misc/mediatek/include/mt-plat/mboot_params.h"
    [[ -s "$MBOOT_PARAMS_HEADER" ]] || \
        die "Kernel mboot_params.h compatibility header missing: $MBOOT_PARAMS_HEADER"
    cp -f "$MBOOT_PARAMS_HEADER" "$R54_MIDGARD/include/mboot_params.h"
    grep -q -- '-I$(src)/include' "$R54_MIDGARD/Kbuild" || \
        die "R54 Kbuild does not expose the staged support headers"
    # Stage the matching R54 IRQ-monitor API shim. The kernel-tree header
    # lacks irq_mon_aee_period_set(), which the R54 IRQ backend requires.
    cp -f "$R54_IRQ_MON_HEADER" "$R54_MIDGARD/include/mt-plat/mtk_irq_mon.h"
    grep -q 'irq_mon_aee_period_set' "$R54_MIDGARD/include/mt-plat/mtk_irq_mon.h" || \
        die "R54 IRQ monitor compatibility header lacks irq_mon_aee_period_set()"
    [[ -s "$R54_MIDGARD/include/linux/protected_memory_allocator.h" ]] || \
        die "R54 protected-memory allocator header was not staged"
    [[ -s "$R54_MIDGARD/include/mt-plat/mtk_irq_mon.h" ]] || \
        die "R54 IRQ monitor compatibility header was not staged"

    python3 - "$MODULES_DIR/gpu/Makefile" "$R54_TARGET/drivers/gpu/arm/midgard/Kbuild" "$KERNEL_DIR/build.config.rock.kleaf" <<'PY'
import pathlib
import re
import sys

gpu_make, kbuild, build_config = map(pathlib.Path, sys.argv[1:])
old = 'mali,mt6789,mali_valhall,mali-r32p1,mali_valhall_r32p1_mt6789'
new = 'mali,mt6789,mali_avalon,mali-r54p1,mali_avalon_r54p1_mt6789'
s = gpu_make.read_text()
if s.count(old) != 2:
    raise SystemExit(f'Expected two MT6789 r32p1 selectors in gpu/Makefile, found {s.count(old)}')
gpu_make.write_text(s.replace(old, new))

s = kbuild.read_text()
old_root = 'DEVICE_MODULES_PATH ?= $(abspath $(src)/../../../../../../../../../device_modules)'
if s.count(old_root) != 1:
    raise SystemExit('Unexpected r54p1 DEVICE_MODULES_PATH default')
s = s.replace(old_root, 'DEVICE_MODULES_PATH ?= $(srctree)')
old_v2 = '-I$(DEVICE_MODULES_PATH)/drivers/gpu/mediatek/gpufreq/v2_legacy/include'
if s.count(old_v2) != 1:
    raise SystemExit('Expected one gpufreq v2_legacy include path in r54p1 Kbuild')
s = s.replace(old_v2, '-I$(DEVICE_MODULES_PATH)/drivers/gpu/mediatek/gpufreq/v2/include')
if '-I$(src)/include' not in s:
    raise SystemExit('R54 Kbuild does not expose its staged compatibility headers')
kbuild.write_text(s)

s = build_config.read_text()
old_cfg = 'LOCAL_MTK_GPU_VERSION="mali_valhall_r32p1_mt6789"'
if s.count(old_cfg) != 1:
    raise SystemExit('Could not uniquely find Rock r32p1 GPU build selector')
build_config.write_text(s.replace(old_cfg, 'LOCAL_MTK_GPU_VERSION="mali_avalon_r54p1_mt6789"'))
PY
    # Kleaf builds external modules from explicit labels in the cloned modules repo's
    # root BUILD.bazel. Changing gpu/Makefile alone does not move those labels.
    R54_BASE="$R54_TARGET/drivers/base/arm"
    R54_MIDGARD="$R54_TARGET/drivers/gpu/arm/midgard"
    mkdir -p "$R54_MIDGARD"
    cat > "$MODULES_DIR/gpu/gpu_mali/mali_avalon/Makefile" <<'MAKE'
# MT6789 Mali Avalon R54 DDK directory selector.
ifneq ($(CONFIG_MTK_GPU_VERSION),)
MTK_GPU_VERSION = $(subst ",,$(CONFIG_MTK_GPU_VERSION))
endif
ifneq ($(word 3,$(MTK_GPU_VERSION)),)
obj-y += mali-$(word 3,$(MTK_GPU_VERSION))/drivers/gpu/arm/midgard/
else
$(error Unsupported Mali Avalon version: $(MTK_GPU_VERSION))
endif
MAKE

    # Kleaf's external-module action invokes the module through its Makefile.
    # The Transsion R54 drop provides Kbuild only, so add the standard wrapper.
    cat > "$R54_MIDGARD/Makefile" <<'MAKE'
ifneq ($(KERNELRELEASE),)
include $(src)/Kbuild
else
.PHONY: all modules_install clean
all:
	$(MAKE) -C $(KERNEL_SRC) M=$(M) modules $(KBUILD_OPTIONS)
modules_install:
	$(MAKE) -C $(KERNEL_SRC) M=$(M) modules_install
clean:
	$(MAKE) -C $(KERNEL_SRC) M=$(M) clean
endif
MAKE

    python3 - "$MODULES_DIR/BUILD.bazel" "$R54_MIDGARD" "$R54_BASE/memory_group_manager" "$R54_BASE/protected_memory_allocator" <<'PY'
import pathlib
import sys

root_build, midgard, mgm, pma = map(pathlib.Path, sys.argv[1:])
root = root_build.read_text()
old = "gpu/gpu_mali/mali_valhall/mali-r32p1"
new = "gpu/gpu_mali/mali_avalon/mali-r54p1"
for target in (
    f"//vendor/mediatek/kernel_modules/{old}/drivers/base/arm/memory_group_manager:mali_mgm",
    f"//vendor/mediatek/kernel_modules/{old}/drivers/base/arm/protected_memory_allocator:mali_prot_alloc",
    f"//vendor/mediatek/kernel_modules/{old}/drivers/gpu/arm/midgard:mali_kbase_mt6789",
):
    if root.count(target) != 1:
        raise SystemExit(f"Expected exactly one Kleaf module-group entry: {target}")
    root = root.replace(target, target.replace(old, new))
if old in root:
    raise SystemExit("A Mali R32 Bazel label remains in the external module group")
root_build.write_text(root)

header = f"//vendor/mediatek/kernel_modules/{new}/drivers/gpu/arm/midgard:headers"
midgard.joinpath("BUILD.bazel").write_text('''load("//build/kernel/kleaf:kernel.bzl", "kernel_module")

filegroup(
    name = "headers",
    srcs = glob(["**/*.h"]),
    visibility = ["//vendor/mediatek/kernel_modules/gpu:__subpackages__"],
)

kernel_module(
    name = "mali_kbase_mt6789",
    srcs = glob(["**"], exclude = ["BUILD.bazel"]),
    outs = ["mali_kbase_mt6789.ko"],
    kernel_build = "//common:rock",
    visibility = ["//vendor/mediatek/kernel_modules:__subpackages__"],
)
''')
for directory, name, output in (
    (mgm, "mali_mgm", "mali_mgm.ko"),
    (pma, "mali_prot_alloc", "mali_prot_alloc.ko"),
):
    directory.joinpath("BUILD.bazel").write_text(f'''load("//build/kernel/kleaf:kernel.bzl", "kernel_module")

kernel_module(
    name = "{name}",
    srcs = glob(["**"], exclude = ["BUILD.bazel"]) + [
        "{header}",
    ],
    outs = ["{output}"],
    kernel_build = "//common:rock",
    visibility = ["//vendor/mediatek/kernel_modules:__subpackages__"],
)
''')
print("Kleaf Mali module group redirected to R54: kbase, MGM and PMA")
PY
    # Fail closed if the selected Kleaf module group or DDK directory still points at R32.
    grep -q 'mali_avalon/mali-r54p1/drivers/gpu/arm/midgard:mali_kbase_mt6789' "$MODULES_DIR/BUILD.bazel" || die "Kleaf Mali R54 target was not registered"
    grep -q 'mali_avalon_r54p1_mt6789' "$KERNEL_DIR/build.config.rock.kleaf" || die "R54 GPU version selector was not applied"
    [[ -s "$R54_MIDGARD/Kbuild" ]] || die "R54 midgard Kbuild missing after import"
    [[ -s "$R54_MIDGARD/Makefile" ]] || die "R54 midgard Makefile wrapper missing after import"
    [[ -s "$R54_MIDGARD/BUILD.bazel" ]] || die "R54 Kleaf BUILD.bazel missing after import"
    log "Kleaf Mali module group now targets R54 DDK only"
    rm -rf "$R54_IMPORT_DIR"
fi

# Legacy build.config and mkcompile_h hooks are intentionally not patched.
# Android 16 uses Kleaf; build configuration is declared on the Bazel target.

cd "$WORKSPACE"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

export KCFLAGS="${KCFLAGS:+$KCFLAGS }-Wno-unused-command-line-argument"
BAZEL_DISK_CACHE="${BAZEL_DISK_CACHE:-$HOME/.cache/bazel-disk}"
BAZEL_REPO_CACHE="${BAZEL_REPO_CACHE:-$HOME/.cache/bazel-repo}"
mkdir -p "$BAZEL_DISK_CACHE" "$BAZEL_REPO_CACHE"

log "Building ViceVersa for POCO M5 (rock / stone, MT6789) with Android Kleaf (LTO=$LTO_MODE)"
cd "$WORKSPACE"
tools/bazel run \
    --disk_cache="$BAZEL_DISK_CACHE" \
    --repository_cache="$BAZEL_REPO_CACHE" \
    --jobs="$(nproc)" \
    --notrim \
    --lto="$LTO_MODE" \
    //common:rock_dist -- --destdir="$OUT_DIR/dist" 2>&1 | tee "$WORKSPACE/build.log"

if [[ "$MALI_DRIVER" == "r54p1" ]]; then
    R54_BAZEL_LABEL="//vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r54p1/drivers/gpu/arm/midgard:mali_kbase_mt6789"
    grep -Fq "$R54_BAZEL_LABEL" "$WORKSPACE/build.log" || die "Build log does not show the Mali R54 Kleaf target"
    if grep -Fq "//vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_valhall/mali-r32p1/" "$WORKSPACE/build.log"; then
        die "Build log still contains a Mali R32 Kleaf target; refusing to package this build"
    fi
    grep -Fq -- "-DMALI_RELEASE_NAME='\"r54p1-12eac0\"'" "$MODULES_DIR/gpu/gpu_mali/mali_avalon/mali-r54p1/drivers/gpu/arm/midgard/Kbuild" || die "R54 DDK release marker missing"
    log "Verified Mali R54 DDK target and rejected all Mali R32 build targets"
fi

IMAGE="$(find "$OUT_DIR/dist" -type f \( -name Image.gz -o -name Image \) -print -quit)"
[[ -n "$IMAGE" && -s "$IMAGE" ]] || die "Kleaf distribution did not contain Image or Image.gz"
if [[ "$IMAGE" == */Image ]]; then
    gzip -n -9 -c "$IMAGE" > "$OUT_DIR/dist/Image.gz"
    IMAGE="$OUT_DIR/dist/Image.gz"
fi

log "Collecting module files"
mapfile -t ALL_MODULES < <(find "$OUT_DIR" -type f -name '*.ko' -print | sort -u)
(("${#ALL_MODULES[@]}" > 0)) || die "No .ko modules were produced"

SELECTED_MODULES=()
SELECTED_MODULE_GROUPS=()
REQUIRED_MODULES_FILE="$ROOT_DIR/modules/required_modules.txt"
[[ -s "$REQUIRED_MODULES_FILE" ]] || die "Required module list missing: $REQUIRED_MODULES_FILE"
declare -A BUILT_MODULE_MAP=()
for module in "${ALL_MODULES[@]}"; do
    BUILT_MODULE_MAP["$(basename "$module")"]="$module"
done

REQUIRED_MODULE_NAMES=()
REQUIRED_MODULE_GROUPS=()
declare -A MODULE_GROUP_MAP=()
MISSING_MODULES=()
while IFS= read -r required || [[ -n "$required" ]]; do
    required="${required%%#*}"
    required="$(printf '%s' "$required" | xargs)"
    [[ -n "$required" ]] || continue
    [[ "$required" == */* ]] || die "Required module entry must include a package folder: $required"
    group="${required%%/*}"
    module_name="${required#*/}"
    [[ "$module_name" != */* ]] || die "Invalid required module path: $required"
    case "$group" in
        modulesdlkm|modulesvboot) ;;
        *) die "Unknown required module package folder: $group" ;;
    esac
    [[ "$module_name" == *.ko ]] || module_name="$module_name.ko"
    if [[ -n "${BUILT_MODULE_MAP[$module_name]:-}" ]]; then
        REQUIRED_MODULE_NAMES+=("$module_name")
        REQUIRED_MODULE_GROUPS+=("$group")
        if [[ -n "${MODULE_GROUP_MAP[$module_name]:-}" ]]; then
            MODULE_GROUP_MAP["$module_name"]+=" $group"
        else
            MODULE_GROUP_MAP["$module_name"]="$group"
        fi
    else
        MISSING_MODULES+=("$required")
    fi
done < "$REQUIRED_MODULES_FILE"

if [[ -z "${MODULE_SELECTION//[[:space:]]/}" ]]; then
    (("${#MISSING_MODULES[@]}" == 0)) || {
        printf '[ERROR] Required modules were not built:\n' >&2
        printf '  %s\n' "${MISSING_MODULES[@]}" >&2
        exit 1
    }
    for i in "${!REQUIRED_MODULE_NAMES[@]}"; do
        SELECTED_MODULES+=("${BUILT_MODULE_MAP[${REQUIRED_MODULE_NAMES[$i]}]}")
        SELECTED_MODULE_GROUPS+=("${REQUIRED_MODULE_GROUPS[$i]}")
    done
    (("${#SELECTED_MODULES[@]}" > 0)) || die "Required module list is empty"
else
    IFS=',' read -ra REQUESTED <<< "$MODULE_SELECTION"
    for requested in "${REQUESTED[@]}"; do
        requested="$(printf '%s' "$requested" | xargs)"
        requested="${requested%.ko}"
        [[ -n "$requested" ]] || continue
        module_name="$requested.ko"
        found="${BUILT_MODULE_MAP[$module_name]:-}"
        [[ -n "$found" ]] || die "Requested module not built or not found: $requested"
        unset groups
        if [[ -n "${MODULE_GROUP_MAP[$module_name]:-}" ]]; then
            read -ra groups <<< "${MODULE_GROUP_MAP[$module_name]}"
        else
            groups=(modulesdlkm)
        fi
        for group in "${groups[@]}"; do
            SELECTED_MODULES+=("$found")
            SELECTED_MODULE_GROUPS+=("$group")
        done
    done
    (("${#SELECTED_MODULES[@]}" > 0)) || die "No valid module names were provided"
fi

MODULES_DLKM_COUNT=0
MODULES_VBOOT_COUNT=0
for group in "${SELECTED_MODULE_GROUPS[@]}"; do
    if [[ "$group" == "modulesdlkm" ]]; then
        MODULES_DLKM_COUNT=$((MODULES_DLKM_COUNT + 1))
    else
        MODULES_VBOOT_COUNT=$((MODULES_VBOOT_COUNT + 1))
    fi
done
log "Selected module entries: ${#SELECTED_MODULES[@]} (modulesdlkm: $MODULES_DLKM_COUNT, modulesvboot: $MODULES_VBOOT_COUNT)"

AK_DIR="$WORK_DIR/AnyKernel3"
STAGE_DIR="$WORK_DIR/package"
log "Cloning AnyKernel3"
git clone --depth=1 --single-branch --branch "$ANYKERNEL_BRANCH" "$ANYKERNEL_REPO" "$AK_DIR"
[[ -s "$AK_DIR/anykernel.sh" ]] || die "AnyKernel3 anykernel.sh missing"

python3 - "$AK_DIR/anykernel.sh" "$KERNEL_DISPLAY_STRING" <<'PY'
import pathlib
import re
import sys

p = pathlib.Path(sys.argv[1])
s = p.read_text()
s, n = re.subn(r"(?m)^kernel\.string=.*$", "kernel.string=" + sys.argv[2], s)
if n != 1:
    raise SystemExit(f"Expected one kernel.string entry, found {n}")
s, n = re.subn(r"(?m)^supported\.versions=.*$", "supported.versions=16", s)
if n != 1:
    raise SystemExit(f"Expected one supported.versions entry, found {n}")
p.write_text(s)
PY
log "AnyKernel label: $KERNEL_DISPLAY_STRING (installer restricted to Android 16)"

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
for item in LICENSE anykernel.sh META-INF; do
    [[ -e "$AK_DIR/$item" ]] || die "Required AnyKernel3 item missing: $item"
    cp -a "$AK_DIR/$item" "$STAGE_DIR/"
done
mkdir -p "$STAGE_DIR/tools"
for item in ak3-core.sh busybox magiskboot; do
    [[ -s "$AK_DIR/tools/$item" ]] || die "Required AnyKernel3 tool missing: $item"
    cp -a "$AK_DIR/tools/$item" "$STAGE_DIR/tools/$item"
done
for item in META-INF/com/google/android/update-binary META-INF/com/google/android/updater-script tools/ak3-core.sh tools/busybox tools/magiskboot; do
    [[ -s "$STAGE_DIR/$item" ]] || die "Required AnyKernel3 file missing: $item"
done

IMAGE_NAME="Image.gz"
cp "$IMAGE" "$STAGE_DIR/$IMAGE_NAME"
SAFE_PREFIX="${ZIP_PREFIX//[^A-Za-z0-9._-]/-}"
BUILD_STAMP="$(date -u '+%Y%m%d-%H%M')"
ROOT_VARIANT_LABEL="$ROOT_VARIANT"
if [[ "$ROOT_VARIANT" == "BAKASU" ]]; then
    ROOT_VARIANT_LABEL="BakaSU"
fi
KERNEL_ZIP="$SAFE_PREFIX-Kernel-${ROOT_VARIANT_LABEL}-$BUILD_STAMP.zip"
MODULES_ZIP="$SAFE_PREFIX-Modules-${ROOT_VARIANT_LABEL}-$BUILD_STAMP.zip"

(
    cd "$STAGE_DIR"
    zip -qr9D "$RELEASE_DIR/$KERNEL_ZIP" "$IMAGE_NAME" LICENSE META-INF anykernel.sh tools
)
unzip -tq "$RELEASE_DIR/$KERNEL_ZIP" >/dev/null

EXPECTED_KERNEL_ZIP_FILES=(
    Image.gz
    LICENSE
    anykernel.sh
    META-INF/com/google/android/update-binary
    META-INF/com/google/android/updater-script
    tools/ak3-core.sh
    tools/busybox
    tools/magiskboot
)
EXPECTED_KERNEL_ZIP_LIST="$(printf '%s\n' "${EXPECTED_KERNEL_ZIP_FILES[@]}" | sort)"
ACTUAL_KERNEL_ZIP_LIST="$(unzip -Z1 "$RELEASE_DIR/$KERNEL_ZIP" | sort)"
if [[ "$ACTUAL_KERNEL_ZIP_LIST" != "$EXPECTED_KERNEL_ZIP_LIST" ]]; then
    diff -u \
        <(printf '%s\n' "$EXPECTED_KERNEL_ZIP_LIST") \
        <(printf '%s\n' "$ACTUAL_KERNEL_ZIP_LIST") >&2 || true
    die "Kernel ZIP contents differ from the required allowlist"
fi
log "Kernel ZIP contents verified (8 files; no placeholder or directory entries)"

# Remove DWARF/debug sections from selected modules before packaging.
# Keep normal ELF symbols so the kernel can still resolve module symbols.
LLVM_STRIP="$(command -v llvm-strip || true)"
[[ -n "$LLVM_STRIP" && -x "$LLVM_STRIP" ]] || die "llvm-strip is required (install the llvm package)"

log "Stripping debug information from selected modules"
declare -A STRIPPED_MODULE_MAP=()
for module in "${SELECTED_MODULES[@]}"; do
    if [[ -n "${STRIPPED_MODULE_MAP[$module]:-}" ]]; then
        continue
    fi
    STRIPPED_MODULE_MAP["$module"]=1
    before_size="$(stat -c '%s' "$module")"
    "$LLVM_STRIP" --strip-debug "$module"
    after_size="$(stat -c '%s' "$module")"
    log "$(basename "$module"): $before_size -> $after_size bytes"
done

MODULE_STAGE="$WORK_DIR/modules-package"
rm -rf "$MODULE_STAGE"
mkdir -p "$MODULE_STAGE/modulesdlkm" "$MODULE_STAGE/modulesvboot"
for i in "${!SELECTED_MODULES[@]}"; do
    module="${SELECTED_MODULES[$i]}"
    group="${SELECTED_MODULE_GROUPS[$i]}"
    cp "$module" "$MODULE_STAGE/$group/"
done
(
    cd "$MODULE_STAGE"
    zip -qr9 "$RELEASE_DIR/$MODULES_ZIP" modulesdlkm modulesvboot
)
unzip -tq "$RELEASE_DIR/$MODULES_ZIP" >/dev/null

log "Built module entries: ${#SELECTED_MODULES[@]} (modulesdlkm: $MODULES_DLKM_COUNT, modulesvboot: $MODULES_VBOOT_COUNT)"
log "Flashable kernel ZIP: dist/$KERNEL_ZIP"
log "Modules ZIP: dist/$MODULES_ZIP"
log "Kernel ZIP size: $(du -h "$RELEASE_DIR/$KERNEL_ZIP" | cut -f1)"
log "Modules ZIP size: $(du -h "$RELEASE_DIR/$MODULES_ZIP" | cut -f1)"
