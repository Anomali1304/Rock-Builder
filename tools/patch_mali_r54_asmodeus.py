#!/usr/bin/env python3
"""Adapt the Transsion MT6789 Mali R54 platform bridge to Asmodeus 6.12 providers."""

from __future__ import annotations

import pathlib
import re
import sys


def replace_exact(text: str, old: str, new: str, count: int, label: str) -> str:
    found = text.count(old)
    if found != count:
        raise SystemExit(f"{label}: expected {count} occurrence(s), found {found}")
    return text.replace(old, new)


def main(root: pathlib.Path) -> None:
    base = root / "drivers/gpu/arm/midgard"
    common_c = base / "platform/mtk_platform_common/mtk_platform_common.c"
    common_h = base / "platform/mtk_platform_common.h"
    dvfs_c = base / "platform/mtk_platform_common/mtk_platform_dvfs.c"
    dvfs_h = base / "platform/mtk_platform_common/mtk_platform_dvfs.h"
    pm_c = base / "backend/gpu/mali_kbase_pm_driver.c"
    for path in (common_c, common_h, dvfs_c, dvfs_h, pm_c):
        if not path.is_file():
            raise SystemExit(f"Required R54 source missing: {path}")

    source = common_c.read_text()
    source = replace_exact(
        source,
        "gpufreq_dual_commit(gpu_oppidx, stack_oppidx)",
        "gpufreq_commit(TARGET_DEFAULT, gpu_oppidx)",
        1,
        "MT6789 has a single GPU frequency domain; map the GED dual callback to its supported GPU commit",
    )
    start_marker = "int mtk_common_ged_dvfs_get_last_commit_top_idx(void)\n{"
    end_marker = "void mtk_common_get_system_timer_and_record(struct kbase_device *kbdev)"
    if source.count(start_marker) != 1 or source.count(end_marker) != 1:
        raise SystemExit("Could not uniquely locate optional GED top/stack/SYSRAM/step-size wrappers")
    start = source.index(start_marker)
    end = source.index(end_marker, start)
    removed = source[start:end]
    unsupported = (
        "ged_dvfs_get_last_commit_top_idx",
        "ged_dvfs_get_last_commit_stack_idx",
        "ged_dvfs_write_sysram_last_commit_idx",
        "ged_dvfs_write_sysram_last_commit_top_idx",
        "ged_dvfs_write_sysram_last_commit_stack_idx",
        "ged_dvfs_write_sysram_last_commit_dual",
        "ged_dvfs_write_sysram_last_commit_idx_test",
        "ged_dvfs_write_sysram_last_commit_top_idx_test",
        "ged_dvfs_write_sysram_last_commit_stack_idx_test",
        "ged_dvfs_write_sysram_last_commit_dual_test",
        "ged_dvfs_update_step_size",
    )
    missing = [name for name in unsupported if name not in removed]
    if missing:
        raise SystemExit(f"Expected unsupported API references are missing from wrapper block: {missing}")
    source = source[:start] + "/* Optional GED top/stack and SYSRAM helpers are not provided by Asmodeus GED. */\n\n" + source[end:]
    common_c.write_text(source)

    header = common_h.read_text()
    prototypes = (
        "int mtk_common_ged_dvfs_get_last_commit_top_idx(void);",
        "int mtk_common_ged_dvfs_get_last_commit_stack_idx(void);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_idx(void);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_top_idx(void);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_stack_idx(void);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_idx_test(int commit_idx);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_top_idx_test(int commit_idx);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_stack_idx_test(int commit_idx);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_dual(void);",
        "unsigned long mtk_common_ged_dvfs_write_sysram_last_commit_dual_test(int top_idx, int stack_idx);",
        "int mtk_common_ged_dvfs_update_step_size(int low_step, int med_step, int high_step);",
    )
    for prototype in prototypes:
        header = replace_exact(header, prototype + "\n", "", 1, f"remove unsupported declaration {prototype}")
    common_h.write_text(header)

    dvfs = dvfs_c.read_text()
    dvfs, removed_delta_time = re.subn(
        r"(?m)^\s*util_ex->delta_time\s*=\s*delta_time\s*<<\s*8;\n",
        "",
        dvfs,
    )
    if removed_delta_time != 2:
        raise SystemExit(
            "GpuUtilization_Ex has no delta_time member in Asmodeus GED: "
            f"expected 2 assignments, found {removed_delta_time}"
        )
    dvfs_c.write_text(dvfs)

    # The Asmodeus GED provider only exports the standard single-GPU commit
    # callback; it has neither the R54 dual-commit pointer nor timer pointer.
    dvfs = dvfs_c.read_text()
    for line, label in (
        ("\tged_dvfs_gpu_freq_dual_commit_fp = mtk_common_ged_dvfs_dual_commit;\n", "dual-commit callback registration"),
        ("\tged_dvfs_gpu_freq_dual_commit_fp = NULL;\n", "dual-commit callback teardown"),
        ("\tmtk_get_system_timer_fp = mtk_common_get_system_timer;\n", "system-timer callback registration"),
        ("\tmtk_get_system_timer_fp = NULL;\n", "system-timer callback teardown"),
    ):
        dvfs = replace_exact(dvfs, line, "", 1, f"remove unsupported {label}")
    dvfs_c.write_text(dvfs)

    dvfs_header = dvfs_h.read_text()
    dual_pointer = (
        "extern void (*ged_dvfs_gpu_freq_dual_commit_fp)(unsigned long gpuNewFreqID,\n"
        "             unsigned long stackNewFreqID, int *pbCommited);\n"
    )
    dvfs_header = replace_exact(dvfs_header, dual_pointer, "", 1, "remove unavailable GED dual-commit pointer declaration")
    dvfs_header = replace_exact(
        dvfs_header,
        "extern u64 (*mtk_get_system_timer_fp)(void);\n",
        "",
        1,
        "remove unavailable system-timer callback pointer declaration",
    )
    dvfs_h.write_text(dvfs_header)

    pm = pm_c.read_text()
    pm = replace_exact(
        pm,
        "\t\t\t\t\tmtk_common_ged_dvfs_write_sysram_last_commit_dual();\n",
        "",
        2,
        "remove unsupported optional GED SYSRAM writes around L2 power transitions",
    )
    pm_c.write_text(pm)

    # Fail closed if any of the missing provider symbols or removed platform
    # wrappers remain in the bridge, header, utilization path, or PM callsites.
    changed_files = (common_c, common_h, dvfs_c, dvfs_h, pm_c)
    forbidden = unsupported + (
        "mtk_common_ged_dvfs_write_sysram_last_commit_dual()",
        "util_ex->delta_time",
        "ged_dvfs_gpu_freq_dual_commit_fp",
        "mtk_get_system_timer_fp",
    )
    remnants = [
        (str(path), token)
        for path in changed_files
        for token in forbidden
        if token in path.read_text()
    ]
    if remnants:
        raise SystemExit(f"Unsupported R54 provider references remain: {remnants}")
    if re.search(r"(?<!common_)gpufreq_dual_commit\(", "\n".join(path.read_text() for path in changed_files)):
        raise SystemExit("Unavailable gpufreq_dual_commit provider call remains")
    if "ged_dvfs_get_last_commit_idx()" not in common_c.read_text():
        raise SystemExit("Existing Asmodeus GED last-commit index path was unexpectedly removed")
    if "gpufreq_commit(TARGET_DEFAULT, gpu_oppidx)" not in common_c.read_text():
        raise SystemExit("Single-domain GPU commit adaptation is missing")
    if re.search(r"\bged_dvfs_(?:write_sysram_last_commit|update_step_size)", common_c.read_text()):
        raise SystemExit("Unsupported GED SYSRAM/step-size provider reference remains")
    print("R54 bridge adapted: supported single-GPU commit retained; unavailable optional GED telemetry removed")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} R54_SOURCE_ROOT")
    main(pathlib.Path(sys.argv[1]))
