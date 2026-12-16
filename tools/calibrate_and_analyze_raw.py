#!/usr/bin/env python3
"""Offline Bayer RAW / ColorChecker calibration & Phase 1 illumination repeatability tool.

Zero third-party dependencies required for JSON patch tables and synthetic validation.
If `rawpy` is installed in the environment, also supports direct 12/14-bit DNG Bayer
2x2 super-pixel linearization (zero demosaicking) for exact parity with Swift Core.
"""

from __future__ import annotations

import argparse
import json
import math
import statistics
import struct
import sys
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Sequence

# CIE 1931 2-degree standard illuminants (Y = 1.0)
D65_WHITE: tuple[float, float, float] = (0.95047, 1.00000, 1.08883)
D50_WHITE: tuple[float, float, float] = (0.96422, 1.00000, 0.82521)

# Post-Nov 2014 Calibrite / X-Rite ColorChecker Classic 24 patches (D50 2° L*a*b*)
COLORCHECKER_D50_LAB: tuple[tuple[str, float, float, float], ...] = (
    ("Dark Skin", 37.54, 14.37, 14.92),
    ("Light Skin", 64.66, 19.27, 17.50),
    ("Blue Sky", 49.32, -3.82, -22.54),
    ("Foliage", 43.46, -12.74, 22.72),
    ("Blue Flower", 54.94, 9.61, -24.79),
    ("Bluish Green", 70.48, -32.26, -0.37),
    ("Orange", 62.73, 35.83, 56.50),
    ("Purplish Blue", 39.43, 10.75, -45.17),
    ("Moderate Red", 50.57, 48.64, 16.67),
    ("Purple", 30.10, 22.54, -20.87),
    ("Yellow Green", 71.77, -24.13, 58.19),
    ("Orange Yellow", 71.51, 18.24, 67.37),
    ("Blue", 28.37, 15.42, -49.80),
    ("Green", 54.38, -39.72, 32.27),
    ("Red", 42.43, 51.05, 28.62),
    ("Yellow", 81.80, 2.67, 80.41),
    ("Magenta", 50.63, 51.28, -14.12),
    ("Cyan", 49.57, -29.71, -28.32),
    ("White 9.5", 95.19, -1.03, 2.93),
    ("Neutral 8", 81.29, -0.57, 0.44),
    ("Neutral 6.5", 66.89, -0.75, -0.06),
    ("Neutral 5", 50.76, -0.13, 0.14),
    ("Neutral 3.5", 35.63, -0.46, -0.48),
    ("Black 2", 20.64, 0.07, -0.46),
)
NEUTRAL_PATCH_INDICES: tuple[int, ...] = (18, 19, 20, 21, 22, 23)


def _lab_f(t: float) -> float:
    delta = 6.0 / 29.0
    if t > delta**3:
        return t ** (1.0 / 3.0)
    return t / (3.0 * delta * delta) + 4.0 / 29.0


def _lab_f_inv(f: float) -> float:
    delta = 6.0 / 29.0
    if f > delta:
        return f**3
    return 3.0 * delta * delta * (f - 4.0 / 29.0)


def lab_to_xyz(lab: tuple[float, float, float], white: tuple[float, float, float] = D65_WHITE) -> tuple[float, float, float]:
    l_val, a_val, b_val = lab
    fy = (l_val + 16.0) / 116.0
    fx = fy + a_val / 500.0
    fz = fy - b_val / 200.0
    return (white[0] * _lab_f_inv(fx), white[1] * _lab_f_inv(fy), white[2] * _lab_f_inv(fz))


def xyz_to_lab(xyz: tuple[float, float, float], white: tuple[float, float, float] = D65_WHITE) -> tuple[float, float, float]:
    fx = _lab_f(max(0.0, xyz[0] / white[0]))
    fy = _lab_f(max(0.0, xyz[1] / white[1]))
    fz = _lab_f(max(0.0, xyz[2] / white[2]))
    return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))


def adapt_d50_to_d65(xyz50: tuple[float, float, float]) -> tuple[float, float, float]:
    x, y, z = xyz50
    return (
        0.9555766 * x - 0.0230393 * y + 0.0631636 * z,
        -0.0282895 * x + 1.0099416 * y + 0.0210077 * z,
        0.0122982 * x - 0.0204830 * y + 1.3299098 * z,
    )


def xyz_d65_to_linear_srgb(xyz: tuple[float, float, float]) -> tuple[float, float, float]:
    x, y, z = xyz
    return (
        3.2404542 * x - 1.5371385 * y - 0.4985314 * z,
        -0.9692660 * x + 1.8760108 * y + 0.0415560 * z,
        0.0556434 * x - 0.2040259 * y + 1.0572252 * z,
    )


def delta_e_2000(
    lab1: tuple[float, float, float],
    lab2: tuple[float, float, float],
    k_l: float = 1.0,
    k_c: float = 1.0,
    k_h: float = 1.0,
) -> float:
    """Sharma, Wu, Dalal (2005) CIEDE2000 color difference."""
    l1, a1, b1 = lab1
    l2, a2, b2 = lab2

    c1 = math.hypot(a1, b1)
    c2 = math.hypot(a2, b2)
    c_bar = 0.5 * (c1 + c2)
    c_bar7 = c_bar**7
    pow25_7 = 25.0**7
    g = 0.5 * (1.0 - math.sqrt(c_bar7 / (c_bar7 + pow25_7)))

    a1p = (1.0 + g) * a1
    a2p = (1.0 + g) * a2
    c1p = math.hypot(a1p, b1)
    c2p = math.hypot(a2p, b2)

    def _hp(ap: float, bv: float) -> float:
        if abs(ap) < 1e-12 and abs(bv) < 1e-12:
            return 0.0
        deg = math.degrees(math.atan2(bv, ap))
        return deg + 360.0 if deg < 0 else deg

    h1p = _hp(a1p, b1)
    h2p = _hp(a2p, b2)

    d_lp = l2 - l1
    d_cp = c2p - c1p
    if c1p * c2p < 1e-12:
        d_hp_deg = 0.0
    else:
        diff = h2p - h1p
        if abs(diff) <= 180.0:
            d_hp_deg = diff
        elif diff > 180.0:
            d_hp_deg = diff - 360.0
        else:
            d_hp_deg = diff + 360.0
    d_hp = 2.0 * math.sqrt(c1p * c2p) * math.sin(math.radians(d_hp_deg * 0.5))

    l_barp = 0.5 * (l1 + l2)
    c_barp = 0.5 * (c1p + c2p)
    if c1p * c2p < 1e-12:
        h_barp = h1p + h2p
    elif abs(h1p - h2p) <= 180.0:
        h_barp = 0.5 * (h1p + h2p)
    elif (h1p + h2p) < 360.0:
        h_barp = 0.5 * (h1p + h2p + 360.0)
    else:
        h_barp = 0.5 * (h1p + h2p - 360.0)

    t_val = (
        1.0
        - 0.17 * math.cos(math.radians(h_barp - 30.0))
        + 0.24 * math.cos(math.radians(2.0 * h_barp))
        + 0.32 * math.cos(math.radians(3.0 * h_barp + 6.0))
        - 0.20 * math.cos(math.radians(4.0 * h_barp - 63.0))
    )
    d_theta = 30.0 * math.exp(-(((h_barp - 275.0) / 25.0) ** 2))
    c_barp7 = c_barp**7
    r_c = 2.0 * math.sqrt(c_barp7 / (c_barp7 + pow25_7))
    l_diff_sq = (l_barp - 50.0) ** 2
    s_l = 1.0 + (0.015 * l_diff_sq) / math.sqrt(20.0 + l_diff_sq)
    s_c = 1.0 + 0.045 * c_barp
    s_h = 1.0 + 0.015 * c_barp * t_val
    r_t = -math.sin(math.radians(2.0 * d_theta)) * r_c

    tl = d_lp / (k_l * s_l)
    tc = d_cp / (k_c * s_c)
    th = d_hp / (k_h * s_h)
    return math.sqrt(max(0.0, tl * tl + tc * tc + th * th + r_t * tc * th))


def reference_patches_d65() -> list[tuple[str, tuple[float, float, float], tuple[float, float, float]]]:
    out = []
    for name, l50, a50, b50 in COLORCHECKER_D50_LAB:
        xyz65 = adapt_d50_to_d65(lab_to_xyz((l50, a50, b50), white=D50_WHITE))
        lab65 = xyz_to_lab(xyz65, white=D65_WHITE)
        out.append((name, xyz65, lab65))
    return out


def rpcc_basis(rgb: Sequence[float], model_type: str = "rpcc_degree_2") -> list[float]:
    r = max(0.0, float(rgb[0]))
    g = max(0.0, float(rgb[1]))
    b = max(0.0, float(rgb[2]))
    if model_type == "linear_3x3":
        return [r, g, b]
    if model_type == "rpcc_degree_2":
        return [r, g, b, math.sqrt(r * g), math.sqrt(r * b), math.sqrt(g * b)]
    raise ValueError(f"Unsupported model_type: {model_type}")


def _solve_linear_system(a_in: list[list[float]], b_in: list[list[float]]) -> list[list[float]]:
    n = len(a_in)
    m = len(b_in[0])
    mat = [row[:] for row in a_in]
    rhs = [row[:] for row in b_in]
    for col in range(n):
        pivot_row = max(range(col, n), key=lambda r: abs(mat[r][col]))
        if abs(mat[pivot_row][col]) <= 1e-12:
            raise ValueError("Singular matrix while solving calibration equations.")
        if pivot_row != col:
            mat[col], mat[pivot_row] = mat[pivot_row], mat[col]
            rhs[col], rhs[pivot_row] = rhs[pivot_row], rhs[col]
        pivot = mat[col][col]
        for k in range(col, n):
            mat[col][k] /= pivot
        for c in range(m):
            rhs[col][c] /= pivot
        for r in range(n):
            if r == col:
                continue
            factor = mat[r][col]
            if abs(factor) < 1e-15:
                continue
            for k in range(col, n):
                mat[r][k] -= factor * mat[col][k]
            for c in range(m):
                rhs[r][c] -= factor * rhs[col][c]
    return rhs


def fit_ridge_ccm(
    phi: list[list[float]],
    targets_xyz: list[tuple[float, float, float]],
    ridge_lambda: float = 1e-4,
) -> list[list[float]]:
    d = len(phi[0])
    ata = [[0.0] * d for _ in range(d)]
    atb = [[0.0, 0.0, 0.0] for _ in range(d)]
    for row, target in zip(phi, targets_xyz):
        for j in range(d):
            rj = row[j]
            atb[j][0] += rj * target[0]
            atb[j][1] += rj * target[1]
            atb[j][2] += rj * target[2]
            for k in range(d):
                ata[j][k] += rj * row[k]
    for j in range(d):
        ata[j][j] += max(0.0, ridge_lambda)
    w = _solve_linear_system(ata, atb)
    return [[w[col][ch] for col in range(d)] for ch in range(3)]


def apply_ccm(matrix_rows: list[list[float]], rgb: Sequence[float], model_type: str) -> tuple[float, float, float]:
    vec = rpcc_basis(rgb, model_type=model_type)
    return (
        max(0.0, sum(matrix_rows[0][i] * vec[i] for i in range(len(vec)))),
        max(0.0, sum(matrix_rows[1][i] * vec[i] for i in range(len(vec)))),
        max(0.0, sum(matrix_rows[2][i] * vec[i] for i in range(len(vec)))),
    )


def gray_linearity_r2(measured_y: Sequence[float], reference_y: Sequence[float]) -> float:
    if len(measured_y) != len(reference_y) or len(measured_y) < 2:
        return 0.0
    mx = statistics.mean(reference_y)
    my = statistics.mean(measured_y)
    sxx = sum((x - mx) ** 2 for x in reference_y)
    syy = sum((y - my) ** 2 for y in measured_y)
    sxy = sum((x - mx) * (y - my) for x, y in zip(reference_y, measured_y))
    if sxx <= 1e-12 or syy <= 1e-12:
        return 0.0
    r = sxy / math.sqrt(sxx * syy)
    return round(r * r, 6)


def _percentile(sorted_vals: Sequence[float], p: float) -> float:
    if not sorted_vals:
        return 0.0
    if len(sorted_vals) == 1:
        return sorted_vals[0]
    pos = min(1.0, max(0.0, p)) * (len(sorted_vals) - 1)
    lo = int(math.floor(pos))
    hi = int(math.ceil(pos))
    frac = pos - lo
    return sorted_vals[lo] * (1.0 - frac) + sorted_vals[hi] * frac


@dataclass(frozen=True)
class CalibrationProfileDict:
    profile_id: str
    created_at: str
    illumination_mode: str
    lighting_env_id: str | None
    model_type: str
    matrix_rows: list[list[float]]
    ridge_lambda: float
    train_mean_delta_e00: float
    train_max_delta_e00: float
    loo_mean_delta_e00: float
    loo_p95_delta_e00: float
    loo_max_delta_e00: float
    gray_linearity_r2: float


def calibrate_colorchecker(
    measured_patches: Sequence[Sequence[float]],
    model_type: str = "rpcc_degree_2",
    ridge_lambda: float = 1e-4,
    illumination_mode: str = "torch_pulse",
    lighting_env_id: str | None = None,
    profile_id: str = "cal-offline-001",
) -> CalibrationProfileDict:
    refs = reference_patches_d65()
    if len(measured_patches) != len(refs):
        raise ValueError(f"Expected {len(refs)} ColorChecker patches, got {len(measured_patches)}")

    phi_all = [rpcc_basis(p, model_type=model_type) for p in measured_patches]
    targets_xyz = [r[1] for r in refs]
    targets_lab = [r[2] for r in refs]

    full_matrix = fit_ridge_ccm(phi_all, targets_xyz, ridge_lambda=ridge_lambda)
    train_errors = [
        delta_e_2000(xyz_to_lab(apply_ccm(full_matrix, p, model_type)), ref_lab)
        for p, ref_lab in zip(measured_patches, targets_lab)
    ]

    loo_errors: list[float] = []
    for holdout in range(len(refs)):
        sub_phi = [phi_all[i] for i in range(len(refs)) if i != holdout]
        sub_xyz = [targets_xyz[i] for i in range(len(refs)) if i != holdout]
        cv_mat = fit_ridge_ccm(sub_phi, sub_xyz, ridge_lambda=ridge_lambda)
        pred_lab = xyz_to_lab(apply_ccm(cv_mat, measured_patches[holdout], model_type))
        loo_errors.append(delta_e_2000(pred_lab, targets_lab[holdout]))

    gray_meas_y = [
        0.2126 * measured_patches[i][0] + 0.7152 * measured_patches[i][1] + 0.0722 * measured_patches[i][2]
        for i in NEUTRAL_PATCH_INDICES
    ]
    gray_ref_y = [targets_xyz[i][1] for i in NEUTRAL_PATCH_INDICES]
    r2 = gray_linearity_r2(gray_meas_y, gray_ref_y)

    sorted_loo = sorted(loo_errors)
    return CalibrationProfileDict(
        profile_id=profile_id,
        created_at=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        illumination_mode=illumination_mode,
        lighting_env_id=lighting_env_id,
        model_type=model_type,
        matrix_rows=full_matrix,
        ridge_lambda=ridge_lambda,
        train_mean_delta_e00=round(statistics.mean(train_errors), 4),
        train_max_delta_e00=round(max(train_errors), 4),
        loo_mean_delta_e00=round(statistics.mean(loo_errors), 4),
        loo_p95_delta_e00=round(_percentile(sorted_loo, 0.95), 4),
        loo_max_delta_e00=round(sorted_loo[-1], 4),
        gray_linearity_r2=r2,
    )


def evaluate_illumination_repeatability(
    env_patch_sets: dict[str, Sequence[Sequence[float]]],
    profile: CalibrationProfileDict,
) -> dict[str, Any]:
    """Compares cross-environment repeatability (e.g. darkroom vs fluorescent vs daylight)
    for Phase 1 True Tone Flash vs Torch Pulse benchmarking.

    Returns mean/max pairwise ΔE00 across environments for each patch and overall summary.
    """
    env_names = sorted(env_patch_sets.keys())
    if len(env_names) < 2:
        raise ValueError("At least 2 lighting environments are required to measure repeatability.")

    env_labs: dict[str, list[tuple[float, float, float]]] = {}
    for env in env_names:
        env_labs[env] = [
            xyz_to_lab(apply_ccm(profile.matrix_rows, p, profile.model_type))
            for p in env_patch_sets[env]
        ]

    num_patches = len(env_labs[env_names[0]])
    pairwise_des: list[float] = []
    for patch_idx in range(num_patches):
        for i in range(len(env_names)):
            for j in range(i + 1, len(env_names)):
                de = delta_e_2000(env_labs[env_names[i]][patch_idx], env_labs[env_names[j]][patch_idx])
                pairwise_des.append(de)

    return {
        "environments": env_names,
        "illumination_mode": profile.illumination_mode,
        "mean_cross_env_delta_e00": round(statistics.mean(pairwise_des), 4),
        "p95_cross_env_delta_e00": round(_percentile(sorted(pairwise_des), 0.95), 4),
        "max_cross_env_delta_e00": round(max(pairwise_des), 4),
    }


# ---- Direct Uncompressed DNG Bayer Parser & Optional rawpy Bridge (Issue #6) ----

@dataclass(frozen=True)
class BayerDNGImage:
    width: int
    height: int
    pattern: str  # "rggb" | "bggr" | "grbg" | "gbrg"
    samples: list[int]
    black_level: tuple[float, float, float, float]
    white_level: float


def encode_uncompressed_bayer_dng(img: BayerDNGImage) -> bytes:
    """Encodes a BayerDNGImage into a valid little-endian uncompressed 16-bit Bayer DNG."""
    cfa_map = {
        "rggb": (0, 1, 1, 2),
        "bggr": (2, 1, 1, 0),
        "grbg": (1, 0, 2, 1),
        "gbrg": (1, 2, 0, 1),
    }
    if img.pattern not in cfa_map:
        raise ValueError(f"Unsupported Bayer pattern: {img.pattern}")
    cfa = cfa_map[img.pattern]
    entry_count = 15
    header_size = 8
    ifd_size = 2 + entry_count * 12 + 4
    bl_offset = header_size + ifd_size
    px_offset = bl_offset + 16
    px_bytes = len(img.samples) * 2

    def pack4(b: tuple[int, int, int, int]) -> int:
        return b[0] | (b[1] << 8) | (b[2] << 16) | (b[3] << 24)

    entries = [
        (254, 4, 1, 0),
        (256, 4, 1, img.width),
        (257, 4, 1, img.height),
        (258, 3, 1, 16),
        (259, 3, 1, 1),
        (262, 3, 1, 32803),
        (273, 4, 1, px_offset),
        (277, 3, 1, 1),
        (278, 4, 1, img.height),
        (279, 4, 1, px_bytes),
        (33421, 3, 2, 2 | (2 << 16)),
        (33422, 1, 4, pack4(cfa)),
        (50706, 1, 4, pack4((1, 4, 0, 0))),
        (50714, 4, 4, bl_offset),
        (50717, 4, 1, int(round(img.white_level))),
    ]

    buf = bytearray()
    buf.extend(b"II")
    buf.extend(struct.pack("<HI", 42, header_size))
    buf.extend(struct.pack("<H", entry_count))
    for tag, typ, cnt, val in entries:
        buf.extend(struct.pack("<HHII", tag, typ, cnt, val))
    buf.extend(struct.pack("<I", 0))
    for bl in img.black_level:
        buf.extend(struct.pack("<I", max(0, int(round(bl)))))
    buf.extend(struct.pack(f"<{len(img.samples)}H", *img.samples))
    return bytes(buf)


def read_bayer_dng_bytes(data: bytes) -> BayerDNGImage:
    """Zero-dependency TIFF/DNG parser matching Swift's `DNGDirectBayerParser` bit-for-bit."""
    if len(data) < 8:
        raise ValueError("Invalid TIFF/DNG header")
    if data[:2] == b"II":
        endian = "<"
    elif data[:2] == b"MM":
        endian = ">"
    else:
        raise ValueError("Invalid TIFF byte order marker")

    magic, ifd0_off = struct.unpack_from(f"{endian}HI", data, 2)
    if magic != 42:
        raise ValueError(f"Invalid TIFF magic: {magic}")

    type_sizes = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8}

    def parse_ifd(offset: int) -> dict[int, tuple[int, int, int]]:
        (cnt,) = struct.unpack_from(f"{endian}H", data, offset)
        out: dict[int, tuple[int, int, int]] = {}
        cursor = offset + 2
        for _ in range(cnt):
            tag, typ, count = struct.unpack_from(f"{endian}HHI", data, cursor)
            out[tag] = (typ, count, cursor + 8)
            cursor += 12
        return out

    def read_vals(entry: tuple[int, int, int]) -> list[float]:
        typ, count, val_off = entry
        total = count * type_sizes.get(typ, 1)
        start = val_off if total <= 4 else struct.unpack_from(f"{endian}I", data, val_off)[0]
        res: list[float] = []
        for i in range(count):
            if typ in (1, 7):
                res.append(float(data[start + i]))
            elif typ == 3:
                res.append(float(struct.unpack_from(f"{endian}H", data, start + i * 2)[0]))
            elif typ == 4:
                res.append(float(struct.unpack_from(f"{endian}I", data, start + i * 4)[0]))
            elif typ == 5:
                num, den = struct.unpack_from(f"{endian}II", data, start + i * 8)
                res.append(num / den if den > 0 else 0.0)
            else:
                res.append(float(struct.unpack_from(f"{endian}I", data, start + i * 4)[0]))
        return res

    ifd0 = parse_ifd(ifd0_off)
    candidates = [ifd0]
    if 330 in ifd0:
        for sub_off in read_vals(ifd0[330]):
            if 0 < int(sub_off) < len(data):
                candidates.append(parse_ifd(int(sub_off)))

    cfa_ifd = None
    for ifd in candidates:
        if 262 in ifd and int(read_vals(ifd[262])[0]) == 32803:
            cfa_ifd = ifd
            break
        if 33422 in ifd and 273 in ifd:
            cfa_ifd = ifd
            break
    if cfa_ifd is None:
        raise ValueError("Missing CFA image IFD in DNG")

    width = int(read_vals(cfa_ifd[256])[0])
    height = int(read_vals(cfa_ifd[257])[0])
    bps = int(read_vals(cfa_ifd[258])[0]) if 258 in cfa_ifd else 16
    comp = int(read_vals(cfa_ifd[259])[0]) if 259 in cfa_ifd else 1
    if comp != 1:
        raise ValueError(f"Unsupported DNG compression={comp}; install rawpy for compressed DNGs.")

    cfa_rev = {(0, 1, 1, 2): "rggb", (2, 1, 1, 0): "bggr", (1, 0, 2, 1): "grbg", (1, 2, 0, 1): "gbrg"}
    if 33422 in cfa_ifd:
        pat_tuple = tuple(int(v) for v in read_vals(cfa_ifd[33422])[:4])
        if pat_tuple not in cfa_rev:
            raise ValueError(f"Unsupported CFA pattern: {pat_tuple}")
        pattern = cfa_rev[pat_tuple]
    else:
        pattern = "rggb"

    bl_entry = cfa_ifd.get(50714) or ifd0.get(50714)
    if bl_entry:
        bl_vals = read_vals(bl_entry)
        bl_tuple = tuple(bl_vals[:4]) if len(bl_vals) >= 4 else (bl_vals[0],) * 4
    else:
        bl_tuple = (0.0, 0.0, 0.0, 0.0)

    wl_entry = cfa_ifd.get(50717) or ifd0.get(50717)
    white_level = read_vals(wl_entry)[0] if wl_entry else float((1 << bps) - 1)

    offsets = [int(v) for v in read_vals(cfa_ifd[273])]
    counts = [int(v) for v in read_vals(cfa_ifd[279])]
    samples: list[int] = []
    expected = width * height
    for off, cnt in zip(offsets, counts):
        n_samp = min(cnt // 2, expected - len(samples))
        samples.extend(struct.unpack_from(f"{endian}{n_samp}H", data, off))

    return BayerDNGImage(
        width=width,
        height=height,
        pattern=pattern,
        samples=samples,
        black_level=bl_tuple,  # type: ignore[arg-type]
        white_level=white_level,
    )


def read_bayer_dng(path: Path) -> BayerDNGImage:
    """Reads an uncompressed DNG natively or delegates compressed DNGs to `rawpy` if installed."""
    raw_bytes = path.read_bytes()
    try:
        return read_bayer_dng_bytes(raw_bytes)
    except ValueError:
        try:
            import rawpy  # type: ignore[import-not-found]
        except ImportError as exc:
            raise RuntimeError(
                f"{path}: compressed DNG requires `pip install rawpy` for offline decoding."
            ) from exc
        with rawpy.imread(str(path)) as rp:
            vis = rp.raw_image_visible
            h, w = int(vis.shape[0]), int(vis.shape[1])
            bl = tuple(float(v) for v in rp.black_level_per_channel[:4])
            wl = float(rp.white_level)
            desc = rp.color_desc.decode("ascii", errors="ignore").lower()
            pat_arr = rp.raw_pattern[:2, :2].flatten()
            pat_str = "".join(desc[idx] for idx in pat_arr)
            if pat_str not in ("rggb", "bggr", "grbg", "gbrg"):
                pat_str = "rggb"
            return BayerDNGImage(
                width=w,
                height=h,
                pattern=pat_str,
                samples=[int(v) for v in vis.flatten().tolist()],
                black_level=bl,  # type: ignore[arg-type]
                white_level=wl,
            )


def superpixel_linearize(
    img: BayerDNGImage,
    roi: tuple[float, float, float, float] | None = None,
    saturation_fraction: float = 0.98,
) -> tuple[int, int, list[tuple[float, float, float, bool]]]:
    """Demosaic-free 2x2 Bayer super-pixel linearization matching Swift's `BayerLinearizer`."""
    qw, qh = img.width // 2, img.height // 2
    if roi is not None:
        rx, ry, rw, rh = roi
        sx = max(0, min(qw - 1, int(math.floor(rx * qw))))
        sy = max(0, min(qh - 1, int(math.floor(ry * qh))))
        ew = max(1, min(qw - sx, int(math.floor(rw * qw))))
        eh = max(1, min(qh - sy, int(math.floor(rh * qh))))
        ex, ey = sx + ew, sy + eh
    else:
        sx, sy, ex, ey = 0, 0, qw, qh

    bl = img.black_level
    wl = img.white_level
    sat_th = wl * saturation_fraction
    inv = [1.0 / (wl - bl[i]) for i in range(4)]

    pixels: list[tuple[float, float, float, bool]] = []
    for qy in range(sy, ey):
        r0 = (qy * 2) * img.width
        r1 = (qy * 2 + 1) * img.width
        for qx in range(sx, ex):
            x0 = qx * 2
            s0 = float(img.samples[r0 + x0])
            s1 = float(img.samples[r0 + x0 + 1])
            s2 = float(img.samples[r1 + x0])
            s3 = float(img.samples[r1 + x0 + 1])
            is_sat = s0 >= sat_th or s1 >= sat_th or s2 >= sat_th or s3 >= sat_th
            v0 = max(0.0, (s0 - bl[0]) * inv[0])
            v1 = max(0.0, (s1 - bl[1]) * inv[1])
            v2 = max(0.0, (s2 - bl[2]) * inv[2])
            v3 = max(0.0, (s3 - bl[3]) * inv[3])
            if img.pattern == "rggb":
                r, g, b = v0, 0.5 * (v1 + v2), v3
            elif img.pattern == "bggr":
                b, g, r = v0, 0.5 * (v1 + v2), v3
            elif img.pattern == "grbg":
                g, r, b = 0.5 * (v0 + v3), v1, v2
            else:  # gbrg
                g, b, r = 0.5 * (v0 + v3), v1, v2
            pixels.append((r, g, b, is_sat))
    return (ex - sx, ey - sy, pixels)


def sample_colorchecker_24_from_linear_image(
    width: int,
    height: int,
    pixels: Sequence[tuple[float, float, float, bool]],
) -> list[list[float]]:
    """Samples the inner 40% median RGB of each 4x6 cell matching Swift's `ColorCalibrationService`."""
    cell_w = width / 6.0
    cell_h = height / 4.0
    patches: list[list[float]] = []
    for row in range(4):
        for col in range(6):
            xs = max(0, int(math.floor((col + 0.30) * cell_w)))
            xe = min(width, max(xs + 1, int(math.ceil((col + 0.70) * cell_w))))
            ys = max(0, int(math.floor((row + 0.30) * cell_h)))
            ye = min(height, max(ys + 1, int(math.ceil((row + 0.70) * cell_h))))
            rs, gs, bs = [], [], []
            for y in range(ys, ye):
                off = y * width
                for x in range(xs, xe):
                    r, g, b, is_sat = pixels[off + x]
                    if not is_sat:
                        rs.append(r)
                        gs.append(g)
                        bs.append(b)
            if rs:
                rs.sort()
                gs.sort()
                bs.sort()
                mid = len(rs) // 2
                patches.append([rs[mid], gs[mid], bs[mid]])
            else:
                cx = min(width - 1, (xs + xe) // 2)
                cy = min(height - 1, (ys + ye) // 2)
                r, g, b, _ = pixels[cy * width + cx]
                patches.append([r, g, b])
    return patches


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Fit Finlayson RPCC / 3x3 CCM calibration from 24 linear ColorChecker patches (JSON or DNG)."
    )
    parser.add_argument("input_path", type=Path, help="JSON patch file OR Bayer DNG image containing a 4x6 ColorChecker")
    parser.add_argument(
        "--dng-roi",
        type=float,
        nargs=4,
        default=None,
        metavar=("X", "Y", "W", "H"),
        help="Normalized ROI (x y w h) of the 4x6 chart inside the DNG (default: full image).",
    )
    parser.add_argument("--model", choices=("rpcc_degree_2", "linear_3x3"), default="rpcc_degree_2")
    parser.add_argument("--ridge-lambda", type=float, default=1e-4)
    parser.add_argument("--illumination", default="torch_pulse")
    parser.add_argument("--env-id", default=None)
    parser.add_argument("--output", "-o", type=Path, default=None, help="Output Swift-compatible calibration JSON")
    args = parser.parse_args(argv)

    if args.input_path.suffix.lower() == ".dng":
        dng_img = read_bayer_dng(args.input_path)
        roi_tuple = tuple(args.dng_roi) if args.dng_roi else None
        w, h, pix = superpixel_linearize(dng_img, roi=roi_tuple)  # type: ignore[arg-type]
        patches = sample_colorchecker_24_from_linear_image(w, h, pix)
    else:
        payload = json.loads(args.input_path.read_text(encoding="utf-8"))
        patches = payload["patches"] if isinstance(payload, dict) else payload
    profile = calibrate_colorchecker(
        measured_patches=patches,
        model_type=args.model,
        ridge_lambda=args.ridge_lambda,
        illumination_mode=args.illumination,
        lighting_env_id=args.env_id,
    )
    out_text = json.dumps(asdict(profile), indent=2, ensure_ascii=False)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(out_text, encoding="utf-8")
        print(
            f"Saved {args.model} calibration profile to {args.output} "
            f"(LOO mean ΔE00={profile.loo_mean_delta_e00:.3f}, gray R²={profile.gray_linearity_r2:.5f})"
        )
    else:
        print(out_text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
