"""Feature definitions and coordinate-only research geometry for the erase-intent study."""
from __future__ import annotations

import math

import numpy as np
from scipy.spatial import ConvexHull, QhullError
from scipy.spatial.distance import pdist

CORE = [
    "reversals",
    "path_ratio",
    "revisit_ratio",
    "straightness",
    "turn_ratio",
]
DIAGNOSTIC = ["extent", "duration_ms", "context_stroke_count"]
MORPHOLOGY = [
    "cov_minor_major_ratio",
    "hull_area_over_extent2",
    "hull_compactness_4pi",
    "hull_perimeter_over_path",
    "closure_over_extent",
    "turn_q50_deg",
    "turn_q90_deg",
    "turn_q95_deg",
    "large_turn_fraction_45",
    "large_turn_fraction_90",
    "direction_entropy_8",
    "grid_occupancy_5x5",
    "grid_cell_revisit_ratio",
    "radial_distance_cv",
]
CONTEXT = [
    "neighbor_count_bbox",
    "neighbor_count_1x",
    "neighbor_count_2x",
    "neighbor_count_ring_1x",
    "neighbor_count_ring_2x",
    "neighbor_length_ratio_bbox",
    "neighbor_length_ratio_1x",
    "neighbor_median_length_ratio_1x",
    "nearest_context_gap_over_scale",
    "gesture_scale_over_context_median_scale",
    "neighbor_density_1x_per_gesture_area",
]
INTERACTIONS = ["path_ratio_x_revisit_ratio", "relative_span_x_neighbor_density"]
MAIN_FEATURES = CORE + MORPHOLOGY + CONTEXT + INTERACTIONS
ALL_CANDIDATES = CORE + DIAGNOSTIC + MORPHOLOGY + CONTEXT + INTERACTIONS

FEATURE_DEFINITIONS = {
    "reversals": ("core", "Dart extractScribbleFeatures: 主轴折返次数（18% 跨度阈值）"),
    "path_ratio": ("core", "Dart: 路径长度 / 采样点直径"),
    "revisit_ratio": ("core", "Dart: 96 点中与 8 点前轨迹相距 <10.5% 直径的比例"),
    "straightness": ("core", "Dart: 首尾距离 / 路径长度"),
    "turn_ratio": ("core", "Dart: 累计绝对转角 / π"),
    "extent": ("diagnostic", "Dart: 96 点采样直径；绝对尺度，仅诊断/消融"),
    "duration_ms": ("diagnostic", "Dart: 首末时间差；导入/缺省采样来源差异，仅诊断/消融"),
    "context_stroke_count": ("diagnostic", "同页此前对象数量；含页序/来源信息，仅诊断"),
    "cov_minor_major_ratio": ("morphology", "96 点协方差 minor/major 特征值之比的平方根；平移旋转尺度归一"),
    "hull_area_over_extent2": ("morphology", "凸包面积 / 真实直径²；无量纲"),
    "hull_compactness_4pi": ("morphology", "4π·凸包面积 / 凸包周长²；圆为 1"),
    "hull_perimeter_over_path": ("morphology", "凸包周长 / 采样轨迹长度"),
    "closure_over_extent": ("morphology", "首尾距离 / 真实直径"),
    "turn_q50_deg": ("morphology", "内部相邻段绝对转角的中位数（度）"),
    "turn_q90_deg": ("morphology", "内部绝对转角的 90% 分位（度）"),
    "turn_q95_deg": ("morphology", "内部绝对转角的 95% 分位（度）"),
    "large_turn_fraction_45": ("morphology", "绝对转角 >45° 的采样点比例"),
    "large_turn_fraction_90": ("morphology", "绝对转角 >90° 的采样点比例"),
    "direction_entropy_8": ("morphology", "按段长加权的 8 方向直方图 Shannon 熵 / log(8)；桶中心为 0°/45°/…/315°，角度按 2π 周期取模并做边界容差吸附；先按几何主轴对齐；主轴不明确时为缺失"),
    "grid_occupancy_5x5": ("morphology", "主轴对齐后归一化包围盒 5×5 网格中 96 点占用格数 / 25；主轴不明确时为缺失"),
    "grid_cell_revisit_ratio": ("morphology", "1 - 主轴对齐后 5×5 网格唯一占用格 / 96；重复访问代理；主轴不明确时为缺失"),
    "radial_distance_cv": ("morphology", "各点到质心距离的变异系数（总体标准差 / 均值）"),
    "neighbor_count_bbox": ("context", "与手势轴对齐包围盒重叠的此前正文笔数（bbox 代理，非真实面积）"),
    "neighbor_count_1x": ("context", "手势包围盒外扩 1 倍手势尺度后的重叠正文笔数"),
    "neighbor_count_2x": ("context", "外扩 2 倍手势尺度后的重叠正文笔数"),
    "neighbor_count_ring_1x": ("context", "1 倍外扩环内笔数 = count_1x - count_bbox"),
    "neighbor_count_ring_2x": ("context", "2 倍外扩环内笔数 = count_2x - count_1x"),
    "neighbor_length_ratio_bbox": ("context", "与手势轴对齐 bbox 相交的此前正文对象整笔长之和 / 手势原始路径长；整笔长未裁剪到相交区域，bbox 为代理"),
    "neighbor_length_ratio_1x": ("context", "与 1 倍外扩 bbox 相交的正文对象整笔长之和 / 手势原始路径长；整笔长未裁剪到相交区域"),
    "neighbor_median_length_ratio_1x": ("context", "与 1 倍外扩 bbox 相交的正文对象整笔长中位数 / 手势原始路径长；整笔长未裁剪到相交区域"),
    "nearest_context_gap_over_scale": ("context", "最近正文 objectBounds 间距 / 手势 bbox 对角线；objectBounds 含笔尖外扩"),
    "gesture_scale_over_context_median_scale": ("context", "手势 bbox 对角线 / 邻近正文 objectBounds 对角线中位数；objectBounds 含笔尖外扩"),
    "neighbor_density_1x_per_gesture_area": ("context", "count_1x / 9：约定的邻近笔计数归一代理，与 neighbor_count_1x 完全共线；不是以 s² 为单位的真实面积密度，bbox 每侧外扩对角线 s 的实际面积也不是 9s²"),
    "path_ratio_x_revisit_ratio": ("interaction", "path_ratio × revisit_ratio"),
    "relative_span_x_neighbor_density": ("interaction", "gesture_scale_over_context_median_scale × neighbor_density_1x_per_gesture_area"),
}


def _clean(points):
    pts = np.asarray(points, dtype=float)
    if pts.ndim != 2 or pts.shape[1] != 2 or len(pts) < 2:
        return None
    keep = [pts[0]]
    for p in pts[1:]:
        if float(np.linalg.norm(p - keep[-1])) >= 1e-5:
            keep.append(p)
    clean = np.asarray(keep)
    if len(clean) < 4:
        return None
    return clean


def _resample(clean):
    deltas = np.linalg.norm(np.diff(clean, axis=0), axis=1)
    total = float(deltas.sum())
    if total < 1.0:
        return None, total
    cumulative = np.concatenate([[0.0], np.cumsum(deltas)])
    targets = total * np.arange(1, 95) / 95.0
    x = np.interp(targets, cumulative, clean[:, 0])
    y = np.interp(targets, cumulative, clean[:, 1])
    sampled = np.vstack([clean[0], np.column_stack([x, y]), clean[-1]])
    return sampled, total


def _principal_axis(eigenvalues, eigenvectors):
    """Return the major-axis angle, or None for a near-isotropic point cloud."""
    major = float(max(eigenvalues[1], 1e-12))
    minor = float(max(eigenvalues[0], 0.0))
    # Resampling a circle leaves ~2% covariance anisotropy; treat <=5% as a tie.
    if minor / major >= 0.95:
        return None
    axis = eigenvectors[:, 1]
    return math.atan2(float(axis[1]), float(axis[0]))


def _rotate(points, angle):
    cosine, sine = math.cos(angle), math.sin(angle)
    return np.column_stack([
        points[:, 0] * cosine + points[:, 1] * sine,
        -points[:, 0] * sine + points[:, 1] * cosine,
    ])


def _direction_bins(directions):
    """Eight circular bins centered on 0, 45, ..., 315 degrees.

    Angles are wrapped to [0, 2*pi) before binning, so +pi and -pi share a
    center. Values within 1e-9 bin units of a boundary are snapped there and
    assigned to the upper bin deterministically; this keeps floating-point
    jitter from splitting one physical direction across neighboring bins.
    """
    turn = np.mod(np.asarray(directions, dtype=float), 2 * math.pi) / (2 * math.pi) * 8.0
    lower = np.floor(turn)
    near_boundary = np.abs(turn - lower - 0.5) <= 1e-9
    turn = np.where(near_boundary, lower + 0.5, turn)
    return np.mod(np.floor(turn + 0.5), 8).astype(int)


def morphology(points):
    """Research-only geometry; the seven runtime fields remain Dart-authored."""
    clean = _clean(points)
    if clean is None:
        return None
    sampled, path_length = _resample(clean)
    if sampled is None or len(sampled) != 96:
        return None
    centered = sampled - sampled.mean(axis=0)
    covariance = centered.T @ centered / len(sampled)
    eigenvalues, eigenvectors = np.linalg.eigh(covariance)
    major = float(max(eigenvalues[1], 1e-12))
    minor = float(max(eigenvalues[0], 0.0))
    axis_angle = _principal_axis(eigenvalues, eigenvectors)
    aligned = None if axis_angle is None else _rotate(sampled, axis_angle)
    try:
        hull = ConvexHull(sampled)
        area = float(hull.volume)
        vertices = sampled[hull.vertices]
        extent = float(pdist(vertices).max()) if len(vertices) > 1 else 0.0
        if area <= 1e-12:
            perimeter = 2.0 * extent
        else:
            closed = np.vstack([vertices, vertices[0]])
            perimeter = float(np.linalg.norm(np.diff(closed, axis=0), axis=1).sum())
    except (QhullError, ValueError):
        # Collinear points have no 2-D hull; keep the still-defined 1-D descriptors.
        area = 0.0
        extent = float(pdist(sampled).max()) if len(sampled) > 1 else 0.0
        perimeter = 2.0 * extent
    if extent <= 1e-9:
        return None
    deltas = np.diff(sampled, axis=0)
    lengths = np.linalg.norm(deltas, axis=1)
    if aligned is not None:
        aligned_deltas = np.diff(aligned, axis=0)
        directions = np.arctan2(aligned_deltas[:, 1], aligned_deltas[:, 0])
        bins = _direction_bins(directions)
        weights = lengths / lengths.sum() if lengths.sum() > 0 else None
        if weights is None:
            entropy = None
        else:
            hist = np.bincount(bins, weights=weights, minlength=8)
            hist = hist[hist > 0]
            entropy = float(-(hist * np.log(hist)).sum() / math.log(8))
        width = float(aligned[:, 0].max() - aligned[:, 0].min())
        height = float(aligned[:, 1].max() - aligned[:, 1].min())
        if width <= 1e-9 or height <= 1e-9:
            occupancy = revisit = None
        else:
            gx = np.floor((aligned[:, 0] - aligned[:, 0].min()) / width * 5).astype(int).clip(0, 4)
            gy = np.floor((aligned[:, 1] - aligned[:, 1].min()) / height * 5).astype(int).clip(0, 4)
            cells = gx * 5 + gy
            unique = len(np.unique(cells))
            occupancy = unique / 25.0
            revisit = 1.0 - unique / len(sampled)
    else:
        entropy = occupancy = revisit = None
    vectors = sampled[2:] - sampled[1:-1], sampled[1:-1] - sampled[:-2]
    cross = np.abs(vectors[0][:, 0] * vectors[1][:, 1] - vectors[0][:, 1] * vectors[1][:, 0])
    dot = (vectors[0] * vectors[1]).sum(axis=1)
    turns = np.degrees(np.arctan2(cross, dot))
    radial = np.linalg.norm(centered, axis=1)
    radial_mean = float(radial.mean())
    radial_cv = float(radial.std() / radial_mean) if radial_mean > 1e-12 else None
    return {
        "cov_minor_major_ratio": math.sqrt(minor / major),
        "hull_area_over_extent2": area / (extent * extent),
        "hull_compactness_4pi": 4 * math.pi * area / (perimeter * perimeter) if perimeter > 1e-12 else 0.0,
        "hull_perimeter_over_path": perimeter / path_length,
        "closure_over_extent": float(np.linalg.norm(sampled[-1] - sampled[0])) / extent,
        "turn_q50_deg": float(np.quantile(turns, 0.50)),
        "turn_q90_deg": float(np.quantile(turns, 0.90)),
        "turn_q95_deg": float(np.quantile(turns, 0.95)),
        "large_turn_fraction_45": float((turns > 45).mean()),
        "large_turn_fraction_90": float((turns > 90).mean()),
        "direction_entropy_8": entropy,
        "grid_occupancy_5x5": occupancy,
        "grid_cell_revisit_ratio": revisit,
        "radial_distance_cv": radial_cv,
    }


def row_feature_values(row):
    """Assemble whitelisted features; diagnostics remain separately flagged."""
    dart = row.get("features_dart") or {}
    context = row.get("context") or {}
    values = {name: dart.get(name) for name in CORE + ["extent", "duration_ms"]}
    values.update({name: context.get(name) for name in CONTEXT + ["context_stroke_count"]})
    morph = morphology(row["points"]) if row.get("points") else None
    for name in MORPHOLOGY:
        values[name] = None if morph is None else morph[name]
    path_ratio = values.get("path_ratio")
    revisit = values.get("revisit_ratio")
    relative_span = values.get("gesture_scale_over_context_median_scale")
    density = values.get("neighbor_density_1x_per_gesture_area")
    values["path_ratio_x_revisit_ratio"] = (
        None if path_ratio is None or revisit is None else path_ratio * revisit
    )
    values["relative_span_x_neighbor_density"] = (
        None if relative_span is None or density is None else relative_span * density
    )
    return values
