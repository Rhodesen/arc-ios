#!/usr/bin/env python3
"""Zero-dependency PNG visual integrity & regression signal analyzer for UIKitBenchmark.

Pure Python 3 standard library (struct + zlib).
Supports PNG color types 0 (Gray), 2 (RGB), 3 (Indexed/PLTE), 4 (Gray+Alpha), 6 (RGBA),
bit depth 8 (and 16-bit downsampled to 8-bit), and all 5 PNG scanline filters.

IMPORTANT ENGINEERING BOUNDARY:
- Pixel/luminance delta checks verify ONLY that Light/Dark or Dynamic Type changes produced
  measurable rendering differences and that screenshots are valid, non-blank PNGs.
- Pixel delta PASS NEVER equals HIG visual quality pass or real-device Liquid Glass acceptance;
  human visual inspection and L4 device verification remain mandatory.
"""
from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import zlib
from pathlib import Path
from typing import Any

PNG_SIG = b"\x89PNG\r\n\x1a\n"
COLOR_TYPE_NAMES = {
    0: "Grayscale",
    2: "RGB",
    3: "Indexed",
    4: "Grayscale+Alpha",
    6: "RGBA",
}
CHANNELS_BY_COLOR_TYPE = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}


class PNGDecodeError(Exception):
    pass


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def decode_png_rgb_grid(path: Path, max_sample_dim: int = 160) -> dict[str, Any]:
    """Decode PNG header and sample pixels onto a normalized RGB grid (alpha composited over neutral gray).

    Raises PNGDecodeError on missing, truncated, corrupted, interlaced/unsupported, or invalid PNGs.
    """
    if not path.exists():
        raise PNGDecodeError(f"File not found: {path.name}")
    raw = path.read_bytes()
    if len(raw) < 33 or raw[:8] != PNG_SIG:
        raise PNGDecodeError("Invalid PNG signature or truncated file")

    pos = 8
    ihdr: tuple[int, int, int, int, int, int, int] | None = None
    idat_parts: list[bytes] = []
    plte: bytes | None = None
    saw_iend = False

    while pos + 8 <= len(raw):
        length = struct.unpack(">I", raw[pos : pos + 4])[0]
        ctype = raw[pos + 4 : pos + 8]
        data_start = pos + 8
        data_end = data_start + length
        crc_end = data_end + 4
        if crc_end > len(raw):
            raise PNGDecodeError(f"Truncated chunk {ctype!r}")
        chunk_data = raw[data_start:data_end]
        expected_crc = struct.unpack(">I", raw[data_end:crc_end])[0]
        actual_crc = zlib.crc32(ctype + chunk_data) & 0xFFFFFFFF
        if actual_crc != expected_crc:
            raise PNGDecodeError(f"CRC mismatch in chunk {ctype!r}")

        if ctype == b"IHDR":
            if length != 13:
                raise PNGDecodeError("Malformed IHDR length")
            ihdr = struct.unpack(">IIBBBBB", chunk_data)
        elif ctype == b"PLTE":
            plte = chunk_data
        elif ctype == b"IDAT":
            idat_parts.append(chunk_data)
        elif ctype == b"IEND":
            saw_iend = True
            break
        pos = crc_end

    if ihdr is None or not idat_parts or not saw_iend:
        raise PNGDecodeError("Incomplete PNG structure (missing IHDR, IDAT, or IEND)")

    width, height, bit_depth, color_type, compression, filter_method, interlace = ihdr
    if width == 0 or height == 0:
        raise PNGDecodeError(f"Zero image dimension ({width}x{height})")
    if compression != 0 or filter_method != 0:
        raise PNGDecodeError("Unsupported PNG compression/filter method")
    if interlace != 0:
        raise PNGDecodeError("Interlaced (Adam7) PNG not supported by lightweight verifier")
    if color_type not in CHANNELS_BY_COLOR_TYPE:
        raise PNGDecodeError(f"Unsupported PNG color type {color_type}")
    if bit_depth not in (8, 16):
        raise PNGDecodeError(f"Unsupported PNG bit depth {bit_depth}")
    if color_type == 3 and (bit_depth != 8 or plte is None or len(plte) % 3 != 0):
        raise PNGDecodeError("Indexed PNG missing valid PLTE palette")

    try:
        decompressed = zlib.decompress(b"".join(idat_parts))
    except zlib.error as exc:
        raise PNGDecodeError(f"IDAT zlib decompression failed: {exc}") from exc

    channels = CHANNELS_BY_COLOR_TYPE[color_type]
    bytes_per_sample = bit_depth // 8
    bpp = channels * bytes_per_sample
    stride = width * bpp
    expected_len = height * (stride + 1)
    if len(decompressed) < expected_len:
        raise PNGDecodeError(
            f"Truncated decompressed pixel stream ({len(decompressed)} < {expected_len})"
        )

    step_y = max(1, height // max_sample_dim)
    step_x = max(1, width // max_sample_dim)

    prev_row = bytearray(stride)
    sampled_rgb: list[tuple[int, int, int]] = []
    lumas: list[float] = []
    transparent_samples = 0
    total_samples = 0

    offset = 0
    for y in range(height):
        ftype = decompressed[offset]
        offset += 1
        row = bytearray(decompressed[offset : offset + stride])
        offset += stride

        if ftype == 0:
            pass
        elif ftype == 1:
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(stride):
                row[i] = (row[i] + prev_row[i]) & 0xFF
        elif ftype == 3:
            for i in range(stride):
                left = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((left + prev_row[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                b = prev_row[i]
                c = prev_row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + _paeth(a, b, c)) & 0xFF
        else:
            raise PNGDecodeError(f"Unknown PNG scanline filter type {ftype} on row {y}")

        if y % step_y == 0:
            for x in range(0, width, step_x):
                px_off = x * bpp
                total_samples += 1
                if color_type == 0:  # Grayscale
                    g = row[px_off]
                    r, g_c, b_c, a = g, g, g, 255
                elif color_type == 2:  # RGB
                    r = row[px_off]
                    g_c = row[px_off + bytes_per_sample]
                    b_c = row[px_off + 2 * bytes_per_sample]
                    a = 255
                elif color_type == 3:  # Indexed
                    idx = row[px_off] * 3
                    if idx + 2 >= len(plte):  # type: ignore[arg-type]
                        raise PNGDecodeError("Palette index out of range")
                    r, g_c, b_c, a = plte[idx], plte[idx + 1], plte[idx + 2], 255  # type: ignore[index]
                elif color_type == 4:  # Gray+Alpha
                    g = row[px_off]
                    a = row[px_off + bytes_per_sample]
                    r, g_c, b_c = g, g, g
                else:  # color_type == 6 (RGBA)
                    r = row[px_off]
                    g_c = row[px_off + bytes_per_sample]
                    b_c = row[px_off + 2 * bytes_per_sample]
                    a = row[px_off + 3 * bytes_per_sample]

                if a < 255:
                    transparent_samples += 1
                    # Composite semi-transparent pixels onto neutral mid-gray (128) for stable diffing
                    alpha = a / 255.0
                    r = int(round(r * alpha + 128 * (1.0 - alpha)))
                    g_c = int(round(g_c * alpha + 128 * (1.0 - alpha)))
                    b_c = int(round(b_c * alpha + 128 * (1.0 - alpha)))

                sampled_rgb.append((r, g_c, b_c))
                lumas.append(0.2126 * r + 0.7152 * g_c + 0.0722 * b_c)

        prev_row = row

    mean_luma = sum(lumas) / len(lumas) if lumas else 0.0
    var_luma = sum((lv - mean_luma) ** 2 for lv in lumas) / len(lumas) if lumas else 0.0
    std_luma = math.sqrt(var_luma)
    distinct_luma_buckets = len({int(lv // 4) for lv in lumas})

    sample_w = (width + step_x - 1) // step_x
    sample_h = (height + step_y - 1) // step_y

    return {
        "file": path.name,
        "bytes": len(raw),
        "width": width,
        "height": height,
        "bit_depth": bit_depth,
        "color_type": COLOR_TYPE_NAMES[color_type],
        "has_alpha_channel": color_type in (4, 6),
        "transparent_pixel_ratio": round(transparent_samples / max(total_samples, 1), 4),
        "mean_luma": round(mean_luma, 2),
        "luma_stddev": round(std_luma, 2),
        "distinct_luma_buckets": distinct_luma_buckets,
        "is_non_blank": std_luma >= 2.0 and distinct_luma_buckets >= 3,
        "sample_w": sample_w,
        "sample_h": sample_h,
        "_samples": sampled_rgb,
    }


def compare_decoded(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
    if a["width"] != b["width"] or a["height"] != b["height"]:
        return {
            "compatible_dimensions": False,
            "reason": f"Dimension mismatch: {a['width']}x{a['height']} vs {b['width']}x{b['height']}",
        }
    sa = a["_samples"]
    sb = b["_samples"]
    n = min(len(sa), len(sb))
    if n == 0:
        return {"compatible_dimensions": False, "reason": "Empty sample buffers"}

    abs_diff_sum = 0.0
    changed_pixels = 0
    for i in range(n):
        dr = abs(sa[i][0] - sb[i][0])
        dg = abs(sa[i][1] - sb[i][1])
        db = abs(sa[i][2] - sb[i][2])
        px_diff = (dr + dg + db) / 3.0
        abs_diff_sum += px_diff
        if px_diff >= 8.0:
            changed_pixels += 1

    mean_abs_diff = abs_diff_sum / n
    changed_ratio = changed_pixels / n
    luma_delta = abs(a["mean_luma"] - b["mean_luma"])

    # Block-level diff (8x8 blocks on sample grid) to separate subtle anti-aliasing jitter from structural shift
    sw, sh = a["sample_w"], a["sample_h"]
    grid_cols, grid_rows = min(8, sw), min(8, sh)
    major_blocks = 0
    total_blocks = grid_cols * grid_rows
    for gy in range(grid_rows):
        y0 = (gy * sh) // grid_rows
        y1 = max(y0 + 1, ((gy + 1) * sh) // grid_rows)
        for gx in range(grid_cols):
            x0 = (gx * sw) // grid_cols
            x1 = max(x0 + 1, ((gx + 1) * sw) // grid_cols)
            b_sum = 0.0
            b_cnt = 0
            for y in range(y0, y1):
                row_base = y * sw
                for x in range(x0, x1):
                    idx = row_base + x
                    if idx < n:
                        b_sum += (
                            abs(sa[idx][0] - sb[idx][0])
                            + abs(sa[idx][1] - sb[idx][1])
                            + abs(sa[idx][2] - sb[idx][2])
                        ) / 3.0
                        b_cnt += 1
            if b_cnt > 0 and (b_sum / b_cnt) >= 12.0:
                major_blocks += 1

    return {
        "compatible_dimensions": True,
        "mean_abs_diff": round(mean_abs_diff, 2),
        "changed_pixel_ratio": round(changed_ratio, 4),
        "mean_luma_delta": round(luma_delta, 2),
        "major_diff_block_ratio": round(major_blocks / max(total_blocks, 1), 4),
    }


def analyze_directory(
    artifacts_dir: Path,
    expected_list: Path | None = None,
    baseline_dir: Path | None = None,
    sdk_version: str = "unknown",
    xcode_mode: str = "unknown",
) -> tuple[int, dict[str, Any]]:
    screens_dir = artifacts_dir / "screens"
    failures: list[str] = []
    warnings: list[str] = []

    expected_files: list[str] = []
    if expected_list and expected_list.exists():
        expected_files = [
            line.strip() for line in expected_list.read_text(encoding="utf-8").splitlines() if line.strip()
        ]
    elif screens_dir.exists():
        expected_files = sorted(p.name for p in screens_dir.glob("*.png"))

    if not expected_files:
        failures.append("No screenshots found or listed for verification")

    decoded_map: dict[str, dict[str, Any]] = {}
    inventory: list[dict[str, Any]] = []

    for fname in expected_files:
        fpath = screens_dir / fname
        try:
            info = decode_png_rgb_grid(fpath)
            decoded_map[fname] = info
            pub = {k: v for k, v in info.items() if k != "_samples"}
            if not info["is_non_blank"]:
                pub["status"] = "FAIL"
                pub["error"] = "Blank or near-uniform screenshot (possible crash or unrendered screen)"
                failures.append(f"{fname}: blank/uniform image (luma_stddev={info['luma_stddev']})")
            else:
                pub["status"] = "PASS"
            inventory.append(pub)
        except PNGDecodeError as exc:
            failures.append(f"{fname}: {exc}")
            inventory.append({"file": fname, "status": "FAIL", "error": str(exc)})

    # Light vs Dark pair verification (rendering-change signal only; NOT visual HIG pass)
    light_dark_checks: list[dict[str, Any]] = []
    for fname, light_info in sorted(decoded_map.items()):
        if not fname.endswith("-light.png"):
            continue
        dark_name = fname[:-len("-light.png")] + "-dark.png"
        if dark_name not in decoded_map:
            failures.append(f"Missing dark pair for {fname} (expected {dark_name})")
            light_dark_checks.append({"light": fname, "dark": dark_name, "status": "FAIL", "error": "Missing dark screenshot"})
            continue
        diff = compare_decoded(light_info, decoded_map[dark_name])
        if not diff.get("compatible_dimensions"):
            failures.append(f"Light/Dark mismatch {fname} vs {dark_name}: {diff.get('reason')}")
            light_dark_checks.append({"light": fname, "dark": dark_name, "status": "FAIL", **diff})
            continue
        changed_ok = diff["mean_luma_delta"] >= 20.0 or diff["changed_pixel_ratio"] >= 0.25
        status = "PASS" if changed_ok else "FAIL"
        if not changed_ok:
            failures.append(
                f"Light/Dark delta too small for {fname} vs {dark_name} "
                f"(luma_delta={diff['mean_luma_delta']}, changed_ratio={diff['changed_pixel_ratio']})"
            )
        light_dark_checks.append({"light": fname, "dark": dark_name, "status": status, **diff})

    # Standard vs Dynamic Type AX pair verification (layout-change signal only; NOT visual HIG pass)
    ax_checks: list[dict[str, Any]] = []
    for fname, ax_info in sorted(decoded_map.items()):
        if not fname.endswith("-light-ax.png"):
            continue
        std_name = fname[:-len("-light-ax.png")] + "-light.png"
        if std_name not in decoded_map:
            failures.append(f"Missing standard Dynamic Type pair for {fname} (expected {std_name})")
            ax_checks.append({"standard": std_name, "ax": fname, "status": "FAIL", "error": "Missing standard screenshot"})
            continue
        diff = compare_decoded(decoded_map[std_name], ax_info)
        if not diff.get("compatible_dimensions"):
            failures.append(f"Standard/AX mismatch {std_name} vs {fname}: {diff.get('reason')}")
            ax_checks.append({"standard": std_name, "ax": fname, "status": "FAIL", **diff})
            continue
        changed_ok = diff["changed_pixel_ratio"] >= 0.02 or diff["mean_abs_diff"] >= 1.5
        status = "PASS" if changed_ok else "FAIL"
        if not changed_ok:
            failures.append(
                f"Dynamic Type AX produced negligible visual delta for {std_name} vs {fname} "
                f"(mean_abs_diff={diff['mean_abs_diff']}, changed_ratio={diff['changed_pixel_ratio']})"
            )
        ax_checks.append({"standard": std_name, "ax": fname, "status": status, **diff})

    # Optional baseline visual regression triage
    baseline_checks: list[dict[str, Any]] = []
    if baseline_dir and baseline_dir.exists():
        for fname, cur_info in sorted(decoded_map.items()):
            base_path = baseline_dir / fname
            if not base_path.exists():
                warnings.append(f"No baseline image for {fname}")
                baseline_checks.append({"file": fname, "classification": "NO_BASELINE"})
                continue
            try:
                base_info = decode_png_rgb_grid(base_path)
            except PNGDecodeError as exc:
                failures.append(f"Corrupt baseline {fname}: {exc}")
                baseline_checks.append({"file": fname, "classification": "BASELINE_ERROR", "error": str(exc)})
                continue
            diff = compare_decoded(base_info, cur_info)
            if not diff.get("compatible_dimensions"):
                classification = "DIMENSION_MISMATCH"
                failures.append(f"Baseline dimension mismatch for {fname}: {diff.get('reason')}")
            elif diff["mean_abs_diff"] < 1.0 and diff["major_diff_block_ratio"] == 0.0:
                classification = "UNCHANGED"
            elif diff["major_diff_block_ratio"] <= 0.06 and diff["mean_abs_diff"] < 6.0:
                classification = "MINOR_SYSTEM_RENDER_DIFF"
                warnings.append(f"{fname}: minor render jitter vs baseline (review optional)")
            else:
                classification = "MAJOR_STRUCTURAL_DIFF_REVIEW_REQUIRED"
                warnings.append(f"{fname}: major diff vs baseline (requires human HIG visual review)")
            baseline_checks.append({"file": fname, "classification": classification, **diff})

    report = {
        "sdk_version": sdk_version,
        "xcode_mode": xcode_mode,
        "note": (
            "Automated checks validate PNG integrity, non-blank rendering, Light/Dark & Dynamic Type "
            "rendering deltas, and baseline drift signals only. Pixel checks NEVER substitute for "
            "human HIG visual review or L4 real-device Liquid Glass acceptance."
        ),
        "summary": {
            "total_expected": len(expected_files),
            "decoded_ok": len(decoded_map),
            "light_dark_pairs": len(light_dark_checks),
            "dynamic_type_ax_pairs": len(ax_checks),
            "baseline_comparisons": len(baseline_checks),
            "failures": len(failures),
            "warnings": len(warnings),
            "status": "FAIL" if failures else "PASS",
        },
        "failures": failures,
        "warnings": warnings,
        "inventory": inventory,
        "light_dark_checks": light_dark_checks,
        "dynamic_type_ax_checks": ax_checks,
        "baseline_checks": baseline_checks,
    }

    artifacts_dir.mkdir(parents=True, exist_ok=True)
    (artifacts_dir / "visual-report.json").write_text(
        json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )

    md_lines = [
        "# UIKit Benchmark Visual Integrity Report",
        "",
        f"- **Status**: `{report['summary']['status']}`",
        f"- **SDK / Mode**: `{sdk_version}` / `{xcode_mode}`",
        f"- **Screenshots Decoded**: {len(decoded_map)} / {len(expected_files)}",
        f"- **Light/Dark Pairs**: {len(light_dark_checks)} | **Dynamic Type AX Pairs**: {len(ax_checks)}",
        "",
        "> **Scope Note**: Automated checks verify PNG integrity, non-blank rendering, Light/Dark & Dynamic Type response signals, and baseline drift classification. They **do not** prove Apple HIG aesthetic quality or L4 real-device Liquid Glass fidelity.",
        "",
    ]
    if failures:
        md_lines.append("## Failures")
        for f in failures:
            md_lines.append(f"- {f}")
        md_lines.append("")
    if warnings:
        md_lines.append("## Warnings")
        for w in warnings:
            md_lines.append(f"- {w}")
        md_lines.append("")

    md_lines.append("## Screenshot Inventory")
    md_lines.append("| File | Resolution | Color | Alpha Ratio | Mean Luma | StdDev | Status |")
    md_lines.append("|---|---|---|---|---|---|---|")
    for item in inventory:
        if "width" in item:
            md_lines.append(
                f"| `{item['file']}` | {item['width']}×{item['height']} | {item['color_type']} ({item['bit_depth']}b) | "
                f"{item['transparent_pixel_ratio']} | {item['mean_luma']} | {item['luma_stddev']} | **{item['status']}** |"
            )
        else:
            md_lines.append(f"| `{item['file']}` | — | — | — | — | — | **FAIL** ({item.get('error', '')}) |")

    if light_dark_checks:
        md_lines.extend(["", "## Light vs Dark Response Signals", "| Light | Dark | Luma Delta | Changed Ratio | Status |", "|---|---|---|---|---|"])
        for c in light_dark_checks:
            md_lines.append(
                f"| `{c['light']}` | `{c['dark']}` | {c.get('mean_luma_delta', '—')} | "
                f"{c.get('changed_pixel_ratio', '—')} | **{c['status']}** |"
            )

    if ax_checks:
        md_lines.extend(["", "## Standard vs Dynamic Type AX Response Signals", "| Standard | AX | Mean Abs Diff | Changed Ratio | Status |", "|---|---|---|---|---|"])
        for c in ax_checks:
            md_lines.append(
                f"| `{c['standard']}` | `{c['ax']}` | {c.get('mean_abs_diff', '—')} | "
                f"{c.get('changed_pixel_ratio', '—')} | **{c['status']}** |"
            )

    (artifacts_dir / "visual-report.md").write_text("\n".join(md_lines) + "\n", encoding="utf-8")
    return (1 if failures else 0), report


def main() -> int:
    parser = argparse.ArgumentParser(description="Analyze UIKitBenchmark screenshots (pure Python stdlib).")
    parser.add_argument("artifacts_dir", type=Path)
    parser.add_argument("--expected-list", type=Path, default=None)
    parser.add_argument("--baseline-dir", type=Path, default=None)
    parser.add_argument("--sdk-version", default="unknown")
    parser.add_argument("--xcode-mode", default="unknown")
    args = parser.parse_args()

    code, report = analyze_directory(
        args.artifacts_dir,
        expected_list=args.expected_list,
        baseline_dir=args.baseline_dir,
        sdk_version=args.sdk_version,
        xcode_mode=args.xcode_mode,
    )
    print(f"Visual check status: {report['summary']['status']} ({report['summary']['decoded_ok']}/{report['summary']['total_expected']} screenshots)")
    for fail in report["failures"]:
        print("FAIL:", fail)
    return code


if __name__ == "__main__":
    sys.exit(main())
