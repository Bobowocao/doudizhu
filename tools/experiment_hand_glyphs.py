"""在重叠手牌 ROI 顶部定位可见字形候选。输出仅供开发样本检查。"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import sys

import cv2
import numpy as np

from tools.diagnose_hand_detection import validate_roi
from vision.image_io import read_image

METHOD = 'hand-glyph-components-v1'
MULTILINE_METHOD = 'hand-glyph-components-v2'
OVERLAY_METHOD = 'hand-glyph-components-v3'
# ROI 顶边与牌顶接近的布局。几何参数以 ROI 高度为单位。
BAND_END = 0.27
LATEST_TOP = 0.11
MIN_HEIGHT = 0.065
MIN_WIDTH = 0.018
MAX_WIDTH = 0.25
BACKING_MARGIN = 0.035
MIN_BACKING = 0.45
PAIR_GAP = 0.027
PAIR_OVERLAP = 0.028
PAIR_LEFT_WIDTH = 0.08


def locate(roi: np.ndarray) -> dict:
    """保留第一版的字形搜索范围，供历史输出复跑。"""
    return _locate(roi, BAND_END, LATEST_TOP)


def locate_multiline(roi: np.ndarray) -> dict:
    """覆盖普通牌面与抬起牌面的两个字形起点高度。"""
    return _locate(roi, 0.59, 0.25, multiline=True)


def locate_without_warm_overlays(roi: np.ndarray) -> dict:
    """在双行搜索中排除金橙色桌面装饰。"""
    return _locate(roi, 0.59, 0.25, multiline=True, reject_warm_overlay=True)


def _locate(
    roi: np.ndarray, band_end: float, latest_top: float, *, multiline: bool = False,
    reject_warm_overlay: bool = False,
) -> dict:
    """返回 ROI 像素中的字形框、组成部件和过滤原因。"""
    if roi.ndim != 3 or roi.shape[2] != 3 or roi.dtype != np.uint8 or min(roi.shape[:2]) < 24:
        raise ValueError('hand ROI 需要尺寸至少 24×24 的 uint8 BGR 图像')
    height, width = roi.shape[:2]
    band_height = round(height * band_end)
    band = roi[:band_height].astype(np.int16)
    blue, green, red = np.moveaxis(band, -1, 0)
    lightest, darkest = band.max(axis=2), band.min(axis=2)
    spread = lightest - darkest
    dark = (lightest <= 115) & (spread <= 55)
    red_ink = (red >= 60) & (red - green >= 28) & (red - blue >= 22) & (green <= 135)
    backing = (darkest >= 135) & (spread <= 55)
    count, _, stats, _ = cv2.connectedComponentsWithStats((dark | red_ink).astype(np.uint8))
    margin = max(1, round(BACKING_MARGIN * height))
    rejected = Counter()
    parts = []
    if reject_warm_overlay:
        warm = (red >= 115) & (red - green >= 12) & (green - blue >= 23) & (red - blue >= 45)
    for x, y, w, h, area in stats[1:count].tolist():
        if y == 0 or y + h == band_height:
            rejected['band_edge'] += 1
            continue
        if y > latest_top * height or h < MIN_HEIGHT * height or not MIN_WIDTH * height <= w <= MAX_WIDTH * height:
            rejected['geometry'] += 1
            continue
        if area < 0.0008 * height ** 2:
            rejected['ink_area'] += 1
            continue
        left, top = max(0, x - margin), max(0, y - margin)
        right, bottom = min(width, x + w + margin), min(band_height, y + h + margin)
        ring_area = (right - left) * (bottom - top) - w * h
        bright = int(backing[top:bottom, left:right].sum()) - int(backing[y:y+h, x:x+w].sum())
        if not ring_area or bright / ring_area < MIN_BACKING:
            rejected['backing'] += 1
            continue
        if reject_warm_overlay and warm[y:y+h, x:x+w].mean() >= 0.30:
            rejected['warm_overlay'] += 1
            continue
        parts.append([x, y, w, h])

    if multiline:
        # 花色在同一牌角的点数下方。相邻水平牌角保留自己的候选。
        accepted = []
        for part in sorted(parts, key=lambda box: (box[1], box[0])):
            x, y, w, _ = part
            below_rank = any(
                0 <= y - (py + ph) <= 1.5 * ph
                and max(x, px) < min(x + w, px + pw)
                for px, py, pw, ph in accepted
            )
            if below_rank:
                rejected['below_rank'] += 1
            else:
                accepted.append(part)
        parts = accepted

    parts.sort()
    candidates = []
    index = 0
    while index < len(parts):
        first = parts[index]
        x, y, w, h = first
        pair_left_width = PAIR_LEFT_WIDTH * height
        if multiline:
            # A shorter, valid hand ROI should not split the two digits of 10.
            pair_left_width = max(pair_left_width, 0.42 * h)
        if index + 1 < len(parts) and w <= pair_left_width:
            second = parts[index + 1]
            sx, sy, sw, sh = second
            gap = sx - x - w
            overlap = min(y + h, sy + sh) - max(y, sy)
            # 倾斜或带衬线的相邻笔画可以分属不同连通部件，但横向投影略重叠。
            if (sx > x and -PAIR_OVERLAP * height <= gap <= PAIR_GAP * height
                    and overlap >= 0.7 * max(h, sh)
                    and sx + sw - x <= MAX_WIDTH * height):
                top = min(y, sy)
                candidates.append({'box': [x, top, sx + sw - x, max(y + h, sy + sh) - top],
                                   'parts': [first, second]})
                index += 2
                continue
        candidates.append({'box': first, 'parts': [first]})
        index += 1

    return {'status': 'candidates' if candidates else 'no_candidates',
            'band': [0, 0, width, band_height], 'component_count': count - 1,
            'rejections': dict(rejected), 'candidates': candidates}


def run(root: Path, manifest: Path, method: str = METHOD) -> dict:
    locator = {
        METHOD: locate,
        MULTILINE_METHOD: locate_multiline,
        OVERLAY_METHOD: locate_without_warm_overlays,
    }[method]
    raw = (root / 'dataset/raw').resolve()
    manifest_bytes = manifest.read_bytes()
    document = json.loads(manifest_bytes.decode('utf-8-sig'))
    images = document.get('images') if isinstance(document, dict) else None
    if not isinstance(images, list) or not images:
        raise ValueError('清单 images 必须是非空列表')
    seen = set()
    inputs = {manifest.resolve(): hashlib.sha256(manifest_bytes).hexdigest()}
    items = []
    for row in images:
        name = row.get('filename') if isinstance(row, dict) else None
        if (not isinstance(name, str) or not name or name in ('.', '..')
                or any(char in name for char in '/\\:') or name.casefold() in seen):
            raise ValueError('清单含非法或重复图片名')
        seen.add(name.casefold())
        path = (raw / name).resolve()
        if not path.is_relative_to(raw):
            raise ValueError('图片路径越出 dataset/raw')
        item = {'filename': name, 'game_id': row.get('game_id'),
                'holding_id': row.get('holding_id')}
        try:
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            inputs[path] = digest
            if digest != row.get('sha256'):
                raise ValueError('图片 SHA-256 与清单不匹配')
            image = read_image(path)
            height, width = image.shape[:2]
            if (type(row.get('width')) is not int or type(row.get('height')) is not int
                    or (width, height) != (row['width'], row['height'])):
                raise ValueError('图片尺寸与清单不匹配')
            regions = row.get('regions')
            x, y, w, h = validate_roi(regions.get('hand') if isinstance(regions, dict) else None, width, height)
            result = locator(image[y:y+h, x:x+w])
            for candidate in result['candidates']:
                bx, by, bw, bh = candidate['box']
                candidate['image_box'] = [bx + x, by + y, bw, bh]
            item.update(result, image_sha256=digest, roi=[x, y, w, h])
        except (ValueError, OSError, cv2.error) as exc:
            item.update(status='error', error=str(exc))
        items.append(item)

    integrity_errors = []
    for path, digest in inputs.items():
        try:
            if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
                integrity_errors.append(f'内容变化 {path}')
        except OSError as exc:
            integrity_errors.append(str(exc))
    errors = sum(item['status'] == 'error' for item in items)
    counts = [len(item.get('candidates', [])) for item in items]
    return {'method': method, 'status': 'incomplete' if errors or integrity_errors else 'completed',
            'sample_role': 'development', 'formal_metrics': None, 'manifest': str(manifest.resolve()),
            'manifest_sha256': inputs[manifest.resolve()], 'opencv_version': cv2.__version__,
            'integrity': {'checked_files': len(inputs), 'errors': integrity_errors},
            'summary': {'images': len(items), 'images_with_candidates': sum(n > 0 for n in counts),
                        'candidates': sum(counts), 'input_errors': errors}, 'items': items}


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project-root', type=Path, required=True)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--method', choices=(METHOD, MULTILINE_METHOD, OVERLAY_METHOD), default=METHOD)
    args = parser.parse_args(argv)
    try:
        result = run(args.project_root, args.manifest, args.method)
        with args.output.open('x', encoding='utf-8') as stream:
            json.dump(result, stream, ensure_ascii=False, indent=2)
        print(json.dumps(result['summary'], ensure_ascii=False))
        return 0 if result['status'] == 'completed' else 1
    except FileExistsError:
        print('输出已存在，保留原文件', file=sys.stderr)
        return 2
    except (ValueError, OSError) as exc:
        print(str(exc), file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
