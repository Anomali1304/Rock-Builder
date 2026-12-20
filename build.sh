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
            # Bazel sandboxes omit .git metadata, but BakaSU's Kbuild currently
            # rejects non-submodule copies and tries to derive its version from git.
            # Keep the source copy usable in Kleaf by replacing those lookups with
            # deterministic CI metadata after setup.sh has linked drivers/kernelsu.
            python3 - "$KERNEL_DIR/drivers/kernelsu/Kbuild" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()
pattern = r"\nLOCAL_GIT_EXISTS :=.*?^KSU_BRANCH_NAME :=[^\n]*\n"
replacement = (
    "\n# Bazel source archives do not contain .git metadata.\n"
    "KSU_VERSION := 30700\n"
    "KSU_TAG_NAME := main\n"
    "KSU_COMMIT_SHA := vendored\n"
    "KSU_BRANCH_NAME := main\n"
)
source, count = re.subn(pattern, replacement, source, count=1, flags=re.S | re.M)
if count != 1:
    raise SystemExit("BakaSU Kbuild git metadata block was not found exactly once")
if any(token in source for token in (
    "LOCAL_GIT_EXISTS", "You should use BakaSU as a git submodule",
    "KSU_LOCAL_VERSION :=", "KSU_VERSION := $(shell", "KSU_TAG_NAME    := $(shell",
    "KSU_COMMIT_SHA  := $(shell", "KSU_BRANCH_NAME := $(shell",
)):
    raise SystemExit("BakaSU Kbuild still contains a git metadata lookup")
path.write_text(source)
PY
            install_susfs
            [[ "$SUSFS_READY" == true ]] || die "BakaSU requires successful SUSFS Inline Hook integration"
            {
                printf '\nCONFIG_KSU=y\nCONFIG_KSU_SUSFS=y\n'
            } >> "$fragment"
            ;;
        SUKISU_NOVA)
            log "Installing SukiSU Nova builtin with SUSFS Inline Hook"
            git clone --depth=1 --single-branch --branch main \
                https://github.com/SukiSU-Nova/SukiSU-Nova.git "$KERNEL_DIR/KernelSU"
            (cd "$KERNEL_DIR/KernelSU" && git fetch --depth=1 origin builtin && git checkout --quiet FETCH_HEAD)
            [[ -s "$KERNEL_DIR/KernelSU/kernel/Kconfig" ]] || die "SukiSU Nova kernel/Kconfig missing"
            ln -sfn ../KernelSU/kernel "$KERNEL_DIR/drivers/kernelsu"
            grep -q 'obj-y += kernelsu/' "$KERNEL_DIR/drivers/Makefile" || \
                printf '\nobj-y += kernelsu/\n' >> "$KERNEL_DIR/drivers/Makefile"
            grep -q 'source "drivers/kernelsu/Kconfig"' "$KERNEL_DIR/drivers/Kconfig" || \
                printf '\nsource "drivers/kernelsu/Kconfig"\n' >> "$KERNEL_DIR/drivers/Kconfig"
            # Linux 6.12 changed security_add_hooks() to accept struct lsm_id.
            # SukiSU builtin still passes the legacy string identifier.
            python3 - "$KERNEL_DIR/drivers/kernelsu/hook/lsm_hook.c" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()
old = 'static struct security_hook_list ksu_hooks[] = {'
new = 'static struct lsm_id ksu_lsmid = { .name = "ksu" };\n\n' + old
if source.count(old) != 1:
    raise SystemExit("SukiSU lsm hook array was not found exactly once")
source = source.replace(old, new, 1)
old_call = 'security_add_hooks(ksu_hooks, ARRAY_SIZE(ksu_hooks), "ksu");'
new_call = 'security_add_hooks(ksu_hooks, ARRAY_SIZE(ksu_hooks), &ksu_lsmid);'
if source.count(old_call) != 1:
    raise SystemExit("SukiSU legacy security_add_hooks call was not found exactly once")
source = source.replace(old_call, new_call, 1)
path.write_text(source)
PY
            install_susfs
            [[ "$SUSFS_READY" == true ]] || die "SukiSU Nova builtin requires successful SUSFS integration"
            {
                # SukiSU Nova builtin carries SUSFS and uses source-side hooks;
                # do not silently fall back to the runtime-hook main branch.
                printf '\nCONFIG_KSU=y\nCONFIG_KSU_SUSFS=y\nCONFIG_EXT4_FS=y\n'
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
ROOT_VARIANT="${ROOT_VARIANT:-VANILLA}"
KERNEL_NAME="ViceVersa"
ZIP_PREFIX="$KERNEL_NAME"
KERNEL_LOCALVERSION="-$KERNEL_NAME"
FIX_PBM_UNITS="${FIX_PBM_UNITS:-false}"
case "${FIX_PBM_UNITS,,}" in
    true|false) FIX_PBM_UNITS="${FIX_PBM_UNITS,,}" ;;
    *) die "Unknown FIX_PBM_UNITS: $FIX_PBM_UNITS (expected true or false)" ;;
esac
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
log "Root variant: $ROOT_VARIANT"
log "External modules: always clone $EXTERNAL_MODULES_REPO ($EXTERNAL_MODULES_BRANCH)"
log "PBM CPU/GPU unit fix: $FIX_PBM_UNITS"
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

if [[ "$FIX_PBM_UNITS" == "true" ]]; then
    PBM_SOURCE="$KERNEL_DIR/drivers/misc/mediatek/pbm/mtk_pbm.c"
    [[ -s "$PBM_SOURCE" ]] || die "PBM source missing: $PBM_SOURCE"
    python3 - "$PBM_SOURCE" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text()

old_compare = """\t\tif (power >= table->state[i].power)\n"""
new_compare = """\t\tif ((u64)power * 1000 >= table->state[i].power)\n"""
if source.count(old_compare) != 1:
    raise SystemExit("PBM CPU power comparison pattern is missing or ambiguous")
source = source.replace(old_compare, new_compare)

old_return = """\tpower = table->state[i].power;\n"""
new_return = """\t/* PBM budgets are mW; Linux 6.12 EM CPU power is uW. */\n\tpower = (table->state[i].power + 500) / 1000;\n"""
if source.count(old_return) != 1:
    raise SystemExit("PBM CPU power return pattern is missing or ambiguous")
source = source.replace(old_return, new_return)

if "(u64)power * 1000 >= table->state[i].power" not in source:
    raise SystemExit("PBM mW-to-uW comparison was not applied")
if "power = (table->state[i].power + 500) / 1000;" not in source:
    raise SystemExit("PBM uW-to-mW conversion was not applied")
path.write_text(source)
PY
    log "Applied PBM CPU/GPU unit fix: Energy Model uW normalized to PBM mW"
fi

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
log "Cloning Asmodeus MTK modules branch $EXTERNAL_MODULES_BRANCH"
mkdir -p "$(dirname "$MODULES_DIR")"
git clone --depth=1 --single-branch --branch "$EXTERNAL_MODULES_BRANCH" \
    "$EXTERNAL_MODULES_REPO" "$MODULES_DIR"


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
case "$ROOT_VARIANT" in
    BAKASU) ROOT_VARIANT_LABEL="BakaSU" ;;
    SUKISU_NOVA) ROOT_VARIANT_LABEL="SukiSU-Nova" ;;
esac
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
