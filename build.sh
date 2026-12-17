#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${RUNNER_TEMP:-/tmp}/rock-kernel-build"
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

log() { printf '[ROCK] %s\n' "$*"; }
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
    if grep -q 'set_nameidata(nd, old_dfd, fake_filename, NULL)' "$KERNEL_DIR/fs/namei.c" 2>/dev/null; then
        sed -i 's/set_nameidata(nd, old_dfd, fake_filename, NULL)/set_nameidata(nd, old_dfd, fake_filename)/g' "$KERNEL_DIR/fs/namei.c"
    fi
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
    local fragment="$KERNEL_DIR/arch/arm64/configs/rock.fragment"
    [[ -s "$fragment" ]] || die "rock.fragment missing"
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

extract_clang_archive() {
    local archive="$1" destination="$2"
    case "$archive" in
        *.tar.zst|*.zst) tar --zstd -xf "$archive" -C "$destination" ;;
        *.tar.xz|*.xz) tar -xJf "$archive" -C "$destination" ;;
        *) tar -xf "$archive" -C "$destination" ;;
    esac
}

setup_clang_vendor() {
    local clang_dir="" asset_url="" release_json="" tmp_dir="" archive_name="" clang_bin_dir="" clang_lib_dir="" configured_bin=""
    case "$CLANG_VENDOR" in
        GKI)
            log "Using the compiler supplied by Android GKI."
            configured_bin="$(sed -n 's/^CLANG_PREBUILT_BIN=//p' "$KERNEL_DIR/build.config.common" | head -1 | tr -d '"')"
            [[ -n "$configured_bin" ]] || die "CLANG_PREBUILT_BIN missing from build.config.common"
            if [[ "$configured_bin" = /* ]]; then
                clang_bin_dir="$configured_bin"
            else
                clang_bin_dir="$WORKSPACE/$configured_bin"
            fi
            ;;
        ZyC)
            log "Resolving latest ZyCromerZ/Clang release"
            if release_json="$(curl -fsSL --retry 3 --retry-delay 2 -H 'Accept: application/vnd.github+json' -H 'User-Agent: Rock-Builder' https://api.github.com/repos/ZyCromerZ/Clang/releases/latest)"; then
                asset_url="$(printf '%s' "$release_json" | jq -r '(.assets // [])[]?.browser_download_url // empty' | grep -E 'Clang-.*\.(tar\.gz|tar\.zst|tar\.xz)' | sort -V | tail -1 || true)"
            fi
            if [[ -z "$asset_url" ]]; then
                asset_url="$(curl -fsSL --retry 3 --retry-delay 2 -H 'User-Agent: Rock-Builder' https://github.com/ZyCromerZ/Clang/releases/latest | grep -oE 'https://github\.com/ZyCromerZ/Clang/releases/download/[^"< ]+/Clang-[^"< ]+\.(tar\.gz|tar\.zst|tar\.xz)' | head -1 || true)"
            fi
            if [[ -z "$asset_url" ]]; then
                asset_url="https://github.com/ZyCromerZ/Clang/releases/download/23.0.0git-20260130-release/Clang-23.0.0git-20260130.tar.gz"
                log "Using pinned ZyC Clang fallback"
            fi
            clang_dir="$WORKSPACE/clang-zyc"
            ;;
        Custom)
            [[ -n "$CLANG_CUSTOM_URL" ]] || die "CLANG_CUSTOM_URL is required when CLANG_VENDOR=Custom"
            asset_url="$CLANG_CUSTOM_URL"
            clang_dir="$WORKSPACE/clang-custom"
            ;;
        *)
            die "Unknown CLANG_VENDOR: $CLANG_VENDOR"
            ;;
    esac

    if [[ "$CLANG_VENDOR" != "GKI" ]]; then
        tmp_dir="$(mktemp -d)"
        archive_name="$(basename "$asset_url" | sed 's/[?].*$//')"
        [[ -n "$archive_name" ]] || archive_name="clang.tar"
        rm -rf "$clang_dir"
        mkdir -p "$clang_dir"
        log "Downloading Clang archive: $asset_url"
        wget -q --show-progress "$asset_url" -O "$tmp_dir/$archive_name" || die "Clang download failed"
        case "$archive_name" in
            *.tar.zst|*.zst) tar --zstd -xf "$tmp_dir/$archive_name" -C "$clang_dir" ;;
            *.tar.xz|*.xz) tar -xJf "$tmp_dir/$archive_name" -C "$clang_dir" ;;
            *) tar -xf "$tmp_dir/$archive_name" -C "$clang_dir" ;;
        esac
        rm -rf "$tmp_dir"
        [[ -x "$clang_dir/bin/clang" ]] || die "Clang archive must contain bin/clang at its root"
        python3 - "$KERNEL_DIR/build.config.common" "$clang_dir" "$WORKSPACE" <<'PY'
import pathlib
import sys

config = pathlib.Path(sys.argv[1])
clang = pathlib.Path(sys.argv[2])
workspace = pathlib.Path(sys.argv[3])
relative = clang.relative_to(workspace)
lines = config.read_text().splitlines()
matches = [i for i, line in enumerate(lines) if line.startswith("CLANG_PREBUILT_BIN=")]
if len(matches) != 1:
    raise SystemExit(f"Expected one CLANG_PREBUILT_BIN entry, found {len(matches)}")
lines[matches[0]] = f"CLANG_PREBUILT_BIN={relative}/bin"
config.write_text("\n".join(lines) + "\n")
PY
        clang_bin_dir="$clang_dir/bin"
    fi

    [[ -x "$clang_bin_dir/clang" ]] || die "Selected Clang not found: $clang_bin_dir/clang"
    clang_lib_dir="$(dirname "$clang_bin_dir")/lib"
    export PATH="$clang_bin_dir:$PATH"
    if [[ -d "$clang_lib_dir" ]]; then
        export LD_LIBRARY_PATH="$clang_lib_dir:$LD_LIBRARY_PATH"
    fi
    export CLANG_BIN="$clang_bin_dir/clang"
    export KBUILD_COMPILER_STRING="$("$CLANG_BIN" --version | sed -n '1p')"
    log "Compiler: $KBUILD_COMPILER_STRING"
    log "Compiler path: $CLANG_BIN"
}


KERNEL_SOURCE="${KERNEL_SOURCE:-Asmodeus7999}"
case "$KERNEL_SOURCE" in
    Asmodeus7999)
        KERNEL_REPO="https://github.com/Asmodeus7999/android_kernel_xiaomi_rock.git"
        KERNEL_BRANCH="6.12"
        ;;
    *) die "Unsupported kernel source: $KERNEL_SOURCE (this builder targets Asmodeus Linux 6.12)" ;;
esac

MODULE_SELECTION="${MODULES:-}"
MALI_DRIVER="${MALI_DRIVER:-r32p1}"
case "$MALI_DRIVER" in
    r32p1|r54p1) ;;
    *) die "Unknown MALI_DRIVER: $MALI_DRIVER (expected r32p1 or r54p1)" ;;
esac
if [[ "$MALI_DRIVER" == "r54p1" ]]; then
    [[ "$KERNEL_SOURCE" == "Asmodeus7999" ]] || \
        die "Mali r54p1 is supported only with the Asmodeus7999 6.12 kernel source"
    # r54p1 is imported into the Asmodeus 6.12 external-module tree below.
    CLONE_EXTERNAL_MODULES=true
fi
ROOT_VARIANT="${ROOT_VARIANT:-VANILLA}"
ZIP_PREFIX="${ZIP_PREFIX:-Rock}"
KERNEL_NAME="${KERNEL_NAME:-AlterEgo}"
KERNEL_DISPLAY_STRING="${KERNEL_DISPLAY_STRING:-Xiaomi Rock Kernel 6.12}"
KERNEL_LOCALVERSION="${KERNEL_LOCALVERSION:--AlterEgo}"
# Remove a trailing plus marker from the displayed release.
KERNEL_LOCALVERSION="${KERNEL_LOCALVERSION%+}"
CLONE_EXTERNAL="${CLONE_EXTERNAL_MODULES:-false}"
CLANG_VENDOR="${CLANG_VENDOR:-GKI}"
CLANG_CUSTOM_URL="${CLANG_CUSTOM_URL:-}"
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

log "Replacing GKI common source with selected Rock kernel"
rm -rf "$KERNEL_DIR"
git clone --depth=1 --single-branch --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_DIR"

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

[[ -s "$KERNEL_DIR/build.config.rock" ]] || die "build.config.rock not found in kernel source"
[[ -s "$KERNEL_DIR/BUILD.bazel" ]] || die "Asmodeus Kleaf BUILD.bazel is missing"

# Export the device fragments to Bazel. Kleaf applies them on top of GKI
# defconfig; legacy PRE_DEFCONFIG_CMDS in build.config.rock are not executed.
python3 - "$KERNEL_DIR/BUILD.bazel" <<'PY'
import pathlib
import sys

p = pathlib.Path(sys.argv[1])
s = p.read_text()
marker = 'name = "rock_defconfig_fragments"'
if marker not in s:
    s += """

# Rock / MT6789 device configuration consumed by Kleaf.
filegroup(
    name = "rock_defconfig_fragments",
    srcs = [
        "arch/arm64/configs/rock_612.fragment",
        "arch/arm64/configs/rock.fragment",
    ],
    visibility = ["//visibility:public"],
)
"""
    p.write_text(s)
PY
[[ -s "$KERNEL_DIR/arch/arm64/configs/rock_612.fragment" ]] || die "Rock MT6789 Kleaf fragment is missing"
# Asmodeus keeps the device config in rock_612.fragment. Create the mutable
# overlay consumed by root integration and kernel identity customization.
if [[ ! -s "$KERNEL_DIR/arch/arm64/configs/rock.fragment" ]]; then
    cp -f "$KERNEL_DIR/arch/arm64/configs/rock_612.fragment" "$KERNEL_DIR/arch/arm64/configs/rock.fragment"
fi
[[ -s "$KERNEL_DIR/arch/arm64/configs/rock.fragment" ]] || die "Rock configuration overlay could not be generated"

for file in build.config.common build.config.aarch64; do
    [[ -s "$WORKSPACE/$file" ]] || die "Saved GKI config missing: $file"
    cp -f "$WORKSPACE/$file" "$KERNEL_DIR/$file"
done

# Android 16 Kleaf owns the hermetic Clang toolchain. Do not download or
# rewrite legacy CLANG_PREBUILT_BIN settings from build.config.common.
KBUILD_COMPILER_STRING="Clang (Android Kleaf hermetic toolchain)"
export KBUILD_COMPILER_STRING
log "Using the compiler pinned by the Android 16 Kleaf toolchain"
setup_root_variant

log "Applying kernel identity and localversion"
python3 - "$KERNEL_DIR/arch/arm64/configs/rock.fragment" "$KERNEL_DIR/init/version.c" "$KERNEL_LOCALVERSION" "$KBUILD_COMPILER_STRING" "$KERNEL_NAME" <<'PY'
import json
import pathlib
import re
import sys

fragment = pathlib.Path(sys.argv[1])
version_file = pathlib.Path(sys.argv[2])
localversion, compiler, display_name = sys.argv[3:6]

config = fragment.read_text()
config = re.sub(r"(?m)^CONFIG_LOCALVERSION=.*\n?", "", config)
config = re.sub(r"(?m)^# CONFIG_LOCALVERSION_AUTO is not set\n?", "", config)
config = re.sub(r"(?m)^CONFIG_LOCALVERSION_AUTO=.*\n?", "", config)
config += f"\nCONFIG_LOCALVERSION={json.dumps(localversion)}\nCONFIG_LOCALVERSION_AUTO=n\n"
fragment.write_text(config)

source = version_file.read_text()
compiler_c = json.dumps(compiler)
name_c = json.dumps(display_name)

start = source.index("const char linux_proc_banner[] =")
end = source.index("\n\nBUILD_SALT;", start)
source = source[:start] + (
    "const char linux_proc_banner[] =\n"
    '\t"%s version %s"\n'
    f'\t" (" {compiler_c} ") %s\\n";'
) + source[end:]

start = source.index("const char linux_banner[] =")
end = source.index(";", start) + 1
source = source[:start] + (
    "const char linux_banner[] =\n"
    '\t"Linux version " UTS_RELEASE\n'
    f'\t" (" {compiler_c} ") " UTS_VERSION "\\n";'
) + source[end:]
version_file.write_text(source)
PY
if [[ "$CLONE_EXTERNAL" == "true" ]]; then
    [[ "$KERNEL_SOURCE" == "Asmodeus7999" ]] || \
        die "External MTK modules branch 6.12 is only supported with Asmodeus7999; disable clone_external_modules for other kernel sources"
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
        log "No in-tree vendor modules found. Disabling EXT_MODULES."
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
    git -C "$R54_IMPORT_DIR" sparse-checkout set gpu/gpu_mali/mali_avalon/mali-r54p1

    R54_SOURCE="$R54_IMPORT_DIR/gpu/gpu_mali/mali_avalon/mali-r54p1"
    R54_TARGET="$MODULES_DIR/gpu/gpu_mali/mali_avalon/mali-r54p1"
    R32_BASE="$MODULES_DIR/gpu/gpu_mali/mali_valhall/mali-r32p1/drivers/base/arm"
    [[ -s "$R54_SOURCE/drivers/gpu/arm/midgard/Kbuild" ]] || die "Transsion r54p1 Kbuild missing"
    [[ -d "$R32_BASE/memory_group_manager" && -d "$R32_BASE/protected_memory_allocator" ]] || \
        die "Asmodeus r32p1 MGM/PMA companion sources missing"
    mkdir -p "$(dirname "$R54_TARGET")"
    cp -a "$R54_SOURCE" "$R54_TARGET"
    # The MTK module recipe builds these companion modules from the selected DDK directory.
    mkdir -p "$R54_TARGET/drivers/base/arm"
    cp -a "$R32_BASE/memory_group_manager" "$R54_TARGET/drivers/base/arm/"
    cp -a "$R32_BASE/protected_memory_allocator" "$R54_TARGET/drivers/base/arm/"

    python3 - "$MODULES_DIR/gpu/Makefile" "$R54_TARGET/drivers/gpu/arm/midgard/Kbuild" "$KERNEL_DIR/build.config.rock" <<'PY'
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
kbuild.write_text(s)

s = build_config.read_text()
old_cfg = 'LOCAL_MTK_GPU_VERSION="mali_valhall_r32p1_mt6789"'
if s.count(old_cfg) != 1:
    raise SystemExit('Could not uniquely find Rock r32p1 GPU build selector')
build_config.write_text(s.replace(old_cfg, 'LOCAL_MTK_GPU_VERSION="mali_avalon_r54p1_mt6789"'))
PY
    rm -rf "$R54_IMPORT_DIR"
fi

# Match the GKI build.config preparation used by 3-Cluster-CPU.
sed -i '/build.config.common/d; /build.config.aarch64/d' "$KERNEL_DIR/build.config.rock"
sed -i '1i . ./build.config.common' "$KERNEL_DIR/build.config.rock"
sed -i '2i . ./build.config.aarch64' "$KERNEL_DIR/build.config.rock"
sed -i 's|${ROOT_DIR}/${KERNEL_DIR}/|${KERNEL_DIR}/|g' "$KERNEL_DIR/build.config.rock"

if [[ ! -d "$MODULES_DIR" ]]; then
    log "No vendor module source available. Disabling EXT_MODULES in build.config.rock"
    python3 - "$KERNEL_DIR/build.config.rock" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
text, count = re.subn(r'(?ms)^EXT_MODULES=".*?^"', 'EXT_MODULES=""', text)
if count != 1:
    raise SystemExit(f"Expected one EXT_MODULES block, found {count}")
path.write_text(text)
PY
fi

# Keep build identity deterministic after GKI build.config files are sourced.
cat >> "$KERNEL_DIR/build.config.rock" <<EOF

KBUILD_BUILD_USER="$KERNEL_NAME"
KBUILD_BUILD_HOST="$ZIP_PREFIX"
export KBUILD_BUILD_USER KBUILD_BUILD_HOST
EOF

# Keep the selected compiler identity intact and omit linker metadata.
python3 - "$KERNEL_DIR/scripts/mkcompile_h" <<'PY'
import pathlib
import sys

p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'CC_VERSION="$6"'
new = '''CC_VERSION="$6"
if [ -n "$KBUILD_COMPILER_STRING" ]; then
	CC_VERSION="$KBUILD_COMPILER_STRING"
fi'''
if old not in s:
    raise SystemExit("Cannot locate CC_VERSION assignment in scripts/mkcompile_h")
s = s.replace(old, new, 1)
old = '''LD_VERSION=$($LD -v | head -n1 | sed 's/(compatible with [^)]*)//' \\
		      | sed 's/[[:space:]]*$//')'''
if old not in s:
    raise SystemExit("Cannot locate linker version block in scripts/mkcompile_h")
s = s.replace(old, 'LD_VERSION=""', 1)
old = '''printf '#define LINUX_COMPILER "%s"\\n' "$CC_VERSION, $LD_VERSION"'''
new = '''printf '#define LINUX_COMPILER "%s"\\n' "$CC_VERSION"'''
if old not in s:
    raise SystemExit("Cannot locate LINUX_COMPILER output in scripts/mkcompile_h")
s = s.replace(old, new, 1)
p.write_text(s)
PY

# The kernel tree's build script expects the Rock build config at common/build.config.rock.
cd "$WORKSPACE"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

export KBUILD_BUILD_USER="$KERNEL_NAME"
export KBUILD_BUILD_HOST="$ZIP_PREFIX"
export KBUILD_BUILD_VERSION="1"

export KCFLAGS="${KCFLAGS:+$KCFLAGS }-Wno-unused-command-line-argument"

log "Building Rock MT6789 kernel with Android Kleaf (LTO=$LTO_MODE)"
cd "$WORKSPACE"
tools/bazel run \
    --jobs="$(nproc)" \
    --notrim \
    --defconfig_fragment=//common:rock_defconfig_fragments \
    //common:kernel_dist -- --destdir="$OUT_DIR/dist" 2>&1 | tee "$WORKSPACE/build.log"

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
LLVM_STRIP="$(dirname "$CLANG_BIN")/llvm-strip"
[[ -x "$LLVM_STRIP" ]] || die "llvm-strip not found in selected Clang toolchain: $LLVM_STRIP"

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
