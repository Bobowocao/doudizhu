"""Realistic WeChat Doudizhu VFX & occlusion augmentation engine for card rank CNN."""

from __future__ import annotations

import cv2
import numpy as np

from tools.vision_cnn.config import IMG_SIZE


def _jitter_and_crop(
    ctx_bgr: np.ndarray,
    win_w: int,
    win_h: int,
    pad: int,
    rng: np.random.Generator,
    max_shift: float,
    scale_range: tuple[float, float],
    rot_deg: float,
) -> np.ndarray:
    """Apply translation/scale/rotation on the padded context canvas, then extract [win_w x win_h]."""
    ch, cw = ctx_bgr.shape[:2]
    center = (cw * 0.5, ch * 0.5)
    scale = float(rng.uniform(scale_range[0], scale_range[1]))
    angle = float(rng.uniform(-rot_deg, rot_deg))
    dx = float(rng.uniform(-max_shift, max_shift))
    dy = float(rng.uniform(-max_shift, max_shift))
    mat = cv2.getRotationMatrix2D(center, angle, scale)
    mat[0, 2] += dx
    mat[1, 2] += dy
    warped = cv2.warpAffine(ctx_bgr, mat, (cw, ch), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
    x0 = pad
    y0 = pad
    return warped[y0 : y0 + win_h, x0 : x0 + win_w].copy()


def _additive_fire_glow(patch: np.ndarray, rng: np.random.Generator, strength: tuple[float, float]) -> np.ndarray:
    """Overlay orange-yellow / gold-white additive radial glow (bomb fire, plane flare, straight shimmer)."""
    h, w = patch.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    out = patch.astype(np.float32)
    n_blobs = int(rng.integers(1, 4))
    for _ in range(n_blobs):
        cx = float(rng.uniform(-0.15 * w, 1.15 * w))
        cy = float(rng.uniform(-0.15 * h, 1.15 * h))
        rx = float(rng.uniform(0.32 * w, 0.95 * w))
        ry = float(rng.uniform(0.28 * h, 0.85 * h))
        dist2 = ((xx - cx) / max(rx, 1.0)) ** 2 + ((yy - cy) / max(ry, 1.0)) ** 2
        mask = np.exp(-1.8 * dist2)[..., None]
        amp = float(rng.uniform(strength[0], strength[1]))
        palette = rng.choice(["fire_orange", "gold_white", "cyan_magic"])
        if palette == "fire_orange":
            color = np.array([35.0, 145.0, 255.0], dtype=np.float32)
        elif palette == "gold_white":
            color = np.array([175.0, 232.0, 255.0], dtype=np.float32)
        else:
            color = np.array([255.0, 225.0, 160.0], dtype=np.float32)
        out = out + mask * color * amp
    return np.clip(out, 0, 255).astype(np.uint8)


def _smoke_fog_overlay(patch: np.ndarray, rng: np.random.Generator, alpha_range: tuple[float, float]) -> np.ndarray:
    """Alpha-blend translucent white/cream explosion smoke or fog veil."""
    h, w = patch.shape[:2]
    # Generate smooth low-frequency cloud field by upsampling tiny noise
    gh = int(rng.integers(3, 7))
    gw = int(rng.integers(3, 7))
    cloud = rng.uniform(0.35, 1.0, size=(gh, gw)).astype(np.float32)
    cloud = cv2.resize(cloud, (w, h), interpolation=cv2.INTER_CUBIC)
    cloud = np.clip(cloud, 0.0, 1.0)[..., None]
    alpha = float(rng.uniform(alpha_range[0], alpha_range[1])) * cloud
    smoke_val = float(rng.uniform(220.0, 255.0))
    smoke_rgb = np.array([smoke_val - 12.0, smoke_val - 4.0, smoke_val], dtype=np.float32)
    out = patch.astype(np.float32) * (1.0 - alpha) + smoke_rgb * alpha
    return np.clip(out, 0, 255).astype(np.uint8)


def _diagonal_light_streaks(patch: np.ndarray, rng: np.random.Generator, n_range: tuple[int, int]) -> np.ndarray:
    """Draw diagonal bright laser/lightning streaks across the corner."""
    h, w = patch.shape[:2]
    layer = np.zeros((h, w, 3), dtype=np.float32)
    count = int(rng.integers(n_range[0], n_range[1] + 1))
    for _ in range(count):
        if rng.random() < 0.5:
            p1 = (int(rng.integers(-w // 4, w // 2)), int(rng.integers(0, h)))
            p2 = (int(rng.integers(w // 2, w + w // 4)), int(rng.integers(0, h)))
        else:
            p1 = (int(rng.integers(0, w)), int(rng.integers(-h // 4, h // 2)))
            p2 = (int(rng.integers(0, w)), int(rng.integers(h // 2, h + h // 4)))
        thickness = int(rng.integers(2, max(4, w // 12)))
        color = rng.choice(["gold", "white", "orange"])
        bgr = (160, 235, 255) if color == "gold" else ((248, 250, 255) if color == "white" else (60, 165, 255))
        cv2.line(layer, p1, p2, color=bgr, thickness=thickness, lineType=cv2.LINE_AA)
    k = int(rng.choice([3, 5, 7]))
    layer = cv2.GaussianBlur(layer, (k, k), 0)
    gain = float(rng.uniform(0.45, 0.95))
    return np.clip(patch.astype(np.float32) + layer * gain, 0, 255).astype(np.uint8)


def _irregular_occlusion_blobs(
    patch: np.ndarray,
    rng: np.random.Generator,
    min_cov: float = 0.10,
    max_cov: float = 0.35,
) -> tuple[np.ndarray, float]:
    """Paint irregular spark / debris / red-envelope / smoke blobs targeting [min_cov, max_cov] coverage."""
    h, w = patch.shape[:2]
    area = float(h * w)
    occ_mask = np.zeros((h, w), dtype=np.uint8)
    overlay = patch.copy()

    n_shapes = int(rng.integers(2, 6))
    for _ in range(n_shapes):
        if (occ_mask > 0).sum() / area >= max_cov:
            break
        cx = int(rng.integers(int(0.08 * w), int(0.92 * w)))
        cy = int(rng.integers(int(0.08 * h), int(0.92 * h)))
        rx = int(rng.integers(max(3, w // 12), max(5, w // 5)))
        ry = int(rng.integers(max(3, h // 12), max(5, h // 5)))
        ang = float(rng.uniform(0, 180))
        kind = rng.choice(["spark_orange", "white_smoke", "red_packet", "gold_flash"])
        if kind == "spark_orange":
            col = (int(rng.integers(25, 80)), int(rng.integers(140, 210)), int(rng.integers(220, 255)))
        elif kind == "white_smoke":
            v = int(rng.integers(225, 255))
            col = (v, v, v)
        elif kind == "red_packet":
            col = (int(rng.integers(35, 80)), int(rng.integers(45, 95)), int(rng.integers(195, 240)))
        else:
            col = (int(rng.integers(140, 195)), int(rng.integers(215, 245)), 255)
        cv2.ellipse(occ_mask, (cx, cy), (rx, ry), ang, 0, 360, 255, -1)
        cv2.ellipse(overlay, (cx, cy), (rx, ry), ang, 0, 360, col, -1)

    cov = float((occ_mask > 0).sum()) / area
    if cov > max_cov and cov > 1e-6:
        alpha = float(max_cov / max(cov, 1e-6)) * (occ_mask > 0)[..., None].astype(np.float32)
    else:
        alpha = float(rng.uniform(0.45, 0.85)) * (occ_mask > 0)[..., None].astype(np.float32)
    # Soften mask edge slightly
    alpha = cv2.GaussianBlur(alpha, (3, 3), 0)
    if alpha.ndim == 2:
        alpha = alpha[..., None]
    out = patch.astype(np.float32) * (1.0 - alpha) + overlay.astype(np.float32) * alpha
    return np.clip(out, 0, 255).astype(np.uint8), cov


def _color_wb_contrast(patch: np.ndarray, rng: np.random.Generator, strong: bool) -> np.ndarray:
    """Apply physical brightness, contrast & white-balance drift preserving hue separability."""
    out = patch.astype(np.float32)
    if strong:
        contrast = float(rng.uniform(0.68, 1.38))
        bright = float(rng.uniform(-34.0, 38.0))
        wb = rng.uniform(0.85, 1.16, size=(1, 1, 3)).astype(np.float32)
    else:
        contrast = float(rng.uniform(0.88, 1.12))
        bright = float(rng.uniform(-12.0, 12.0))
        wb = rng.uniform(0.94, 1.06, size=(1, 1, 3)).astype(np.float32)
    mean_v = 128.0
    out = ((out - mean_v) * contrast + mean_v + bright) * wb
    return np.clip(out, 0, 255).astype(np.uint8)


def _blur_patch(patch: np.ndarray, rng: np.random.Generator) -> np.ndarray:
    if rng.random() < 0.55:
        k = int(rng.choice([3, 5]))
        kernel = np.zeros((k, k), dtype=np.float32)
        if rng.random() < 0.5:
            kernel[k // 2, :] = 1.0 / k
        else:
            np.fill_diagonal(kernel, 1.0 / k)
            if rng.random() < 0.5:
                kernel = np.fliplr(kernel)
        return cv2.filter2D(patch, -1, kernel)
    sigma = float(rng.uniform(0.45, 1.15))
    return cv2.GaussianBlur(patch, (5, 5), sigmaX=sigma)


def _jpeg_artifacts(patch_40: np.ndarray, rng: np.random.Generator, q_min: int = 20, q_max: int = 75) -> np.ndarray:
    q = int(rng.integers(q_min, q_max + 1))
    ok, enc = cv2.imencode(".jpg", patch_40, [int(cv2.IMWRITE_JPEG_QUALITY), q])
    if not ok:
        return patch_40
    dec = cv2.imdecode(enc, cv2.IMREAD_COLOR)
    return dec if dec is not None else patch_40


def synthesize_positive_rgb(
    ctx_bgr: np.ndarray,
    win_w: int,
    win_h: int,
    pad: int,
    severity: str,
    rng: np.random.Generator,
) -> np.ndarray:
    """Synthesize a 40x40 RGB uint8 positive card-corner patch at 'clean' | 'medium' | 'heavy'."""
    if severity == "clean":
        patch = _jitter_and_crop(ctx_bgr, win_w, win_h, pad, rng, max_shift=2.0, scale_range=(0.96, 1.04), rot_deg=1.2)
        if rng.random() < 0.5:
            patch = _color_wb_contrast(patch, rng, strong=False)
        small = cv2.resize(patch, (IMG_SIZE, IMG_SIZE), interpolation=cv2.INTER_LINEAR)
        if rng.random() < 0.35:
            small = _jpeg_artifacts(small, rng, 65, 92)
        return cv2.cvtColor(small, cv2.COLOR_BGR2RGB)

    if severity == "medium":
        patch = _jitter_and_crop(ctx_bgr, win_w, win_h, pad, rng, max_shift=3.2, scale_range=(0.92, 1.08), rot_deg=2.2)
        if rng.random() < 0.70:
            patch = _additive_fire_glow(patch, rng, (0.20, 0.52))
        if rng.random() < 0.55:
            patch = _smoke_fog_overlay(patch, rng, (0.14, 0.36))
        if rng.random() < 0.55:
            patch = _diagonal_light_streaks(patch, rng, (1, 2))
        if rng.random() < 0.55:
            patch, _ = _irregular_occlusion_blobs(patch, rng, 0.08, 0.22)
        if rng.random() < 0.70:
            patch = _color_wb_contrast(patch, rng, strong=True)
        if rng.random() < 0.40:
            patch = _blur_patch(patch, rng)
        small = cv2.resize(patch, (IMG_SIZE, IMG_SIZE), interpolation=cv2.INTER_LINEAR)
        if rng.random() < 0.50:
            small = _jpeg_artifacts(small, rng, 35, 80)
        return cv2.cvtColor(small, cv2.COLOR_BGR2RGB)

    # Heavy VFX battle-realistic compound assault
    patch = _jitter_and_crop(ctx_bgr, win_w, win_h, pad, rng, max_shift=3.5, scale_range=(0.90, 1.10), rot_deg=3.0)
    if rng.random() < 0.85:
        patch = _additive_fire_glow(patch, rng, (0.28, 0.65))
    if rng.random() < 0.78:
        patch = _smoke_fog_overlay(patch, rng, (0.16, 0.42))
    if rng.random() < 0.78:
        patch = _diagonal_light_streaks(patch, rng, (1, 3))
    if rng.random() < 0.82:
        patch, _ = _irregular_occlusion_blobs(patch, rng, 0.10, 0.35)
    patch = _color_wb_contrast(patch, rng, strong=True)
    if rng.random() < 0.60:
        patch = _blur_patch(patch, rng)
    small = cv2.resize(patch, (IMG_SIZE, IMG_SIZE), interpolation=cv2.INTER_LINEAR)
    if rng.random() < 0.70:
        small = _jpeg_artifacts(small, rng, 28, 75)
    return cv2.cvtColor(small, cv2.COLOR_BGR2RGB)


def synthesize_negative_rgb(
    neg_item: dict | None,
    pos_item_for_full_occ: dict | None,
    mode: str,
    rng: np.random.Generator,
) -> np.ndarray:
    """Synthesize a 40x40 RGB uint8 bg_occluded hard negative."""
    if mode == "full_occluded_pos" and pos_item_for_full_occ is not None:
        patch = _jitter_and_crop(
            pos_item_for_full_occ["ctx"],
            pos_item_for_full_occ["win_w"],
            pos_item_for_full_occ["win_h"],
            pos_item_for_full_occ["pad"],
            rng,
            max_shift=4.0,
            scale_range=(0.90, 1.10),
            rot_deg=3.0,
        )
        # Cover >= 75% of the rank glyph corner with dense opaque VFX / smoke / fire explosion
        h, w = patch.shape[:2]
        mask = np.zeros((h, w), dtype=np.float32)
        for _ in range(int(rng.integers(4, 9))):
            cx = int(rng.integers(w // 6, 5 * w // 6))
            cy = int(rng.integers(h // 8, 5 * h // 8))
            rx = int(rng.integers(w // 4, w // 2))
            ry = int(rng.integers(h // 4, h // 2))
            cv2.ellipse(mask, (cx, cy), (rx, ry), float(rng.uniform(0, 180)), 0, 360, 1.0, -1)
        # Ensure upper rank region (top 65%) is almost completely covered
        mask[: int(0.68 * h), int(0.15 * w) : int(0.85 * w)] = np.maximum(
            mask[: int(0.68 * h), int(0.15 * w) : int(0.85 * w)],
            float(rng.uniform(0.88, 1.0)),
        )
        mask = cv2.GaussianBlur(mask, (5, 5), 0)[..., None]
        style = rng.choice(["white_blast", "fire_blast", "red_packet_cover"])
        if style == "white_blast":
            col = np.array([240.0, 245.0, 250.0], dtype=np.float32)
        elif style == "fire_blast":
            col = np.array([45.0, 160.0, 255.0], dtype=np.float32)
        else:
            col = np.array([45.0, 45.0, 215.0], dtype=np.float32)
        patch = np.clip(patch.astype(np.float32) * (1.0 - mask) + col * mask, 0, 255).astype(np.uint8)
        patch = _diagonal_light_streaks(patch, rng, (2, 4))
        small = cv2.resize(patch, (IMG_SIZE, IMG_SIZE), interpolation=cv2.INTER_LINEAR)
        return cv2.cvtColor(small, cv2.COLOR_BGR2RGB)

    if mode == "pure_vfx":
        h, w = 90, 72
        base_kind = rng.choice(["green_felt", "dark", "white_card_blank", "gray"])
        if base_kind == "green_felt":
            col = [int(rng.integers(40, 75)), int(rng.integers(95, 135)), int(rng.integers(20, 48))]
        elif base_kind == "white_card_blank":
            v = int(rng.integers(228, 248))
            col = [v, v, v]
        elif base_kind == "dark":
            v = int(rng.integers(18, 55))
            col = [v, v, v]
        else:
            v = int(rng.integers(90, 175))
            col = [v, v, v]
        patch = np.full((h, w, 3), col, dtype=np.uint8)
        patch = _additive_fire_glow(patch, rng, (0.35, 1.10))
        patch = _smoke_fog_overlay(patch, rng, (0.20, 0.70))
        patch = _diagonal_light_streaks(patch, rng, (2, 5))
        if rng.random() < 0.7:
            patch, _ = _irregular_occlusion_blobs(patch, rng, 0.15, 0.45)
        small = cv2.resize(patch, (IMG_SIZE, IMG_SIZE), interpolation=cv2.INTER_LINEAR)
        if rng.random() < 0.5:
            small = _jpeg_artifacts(small, rng, 25, 80)
        return cv2.cvtColor(small, cv2.COLOR_BGR2RGB)

    # Real background / off-center half-card / card center / HUD text crop with optional VFX
    assert neg_item is not None
    patch = _jitter_and_crop(
        neg_item["ctx"],
        neg_item["win_w"],
        neg_item["win_h"],
        neg_item["pad"],
        rng,
        max_shift=4.0,
        scale_range=(0.90, 1.10),
        rot_deg=3.0,
    )
    roll = rng.random()
    if roll < 0.45:
        patch = _additive_fire_glow(patch, rng, (0.25, 0.70))
    if roll < 0.35:
        patch = _smoke_fog_overlay(patch, rng, (0.15, 0.45))
    if rng.random() < 0.35:
        patch = _diagonal_light_streaks(patch, rng, (1, 3))
    if rng.random() < 0.50:
        patch = _color_wb_contrast(patch, rng, strong=True)
    if rng.random() < 0.35:
        patch = _blur_patch(patch, rng)
    small = cv2.resize(patch, (IMG_SIZE, IMG_SIZE), interpolation=cv2.INTER_LINEAR)
    if rng.random() < 0.50:
        small = _jpeg_artifacts(small, rng, 25, 80)
    return cv2.cvtColor(small, cv2.COLOR_BGR2RGB)
