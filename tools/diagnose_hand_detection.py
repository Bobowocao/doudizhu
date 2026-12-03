"""只读手牌 ROI 轮廓诊断；不识牌、不扣牌、不评分。"""
from __future__ import annotations

import argparse
from collections import Counter
from datetime import datetime, timezone
import hashlib
import inspect
import json
from pathlib import Path
import sys

import cv2
import numpy as np
from vision.card_detector import CardDetector
from vision.image_io import read_image
from vision.preprocess import binarize
from vision.recognizer import TemplateRecognizer

SCHEMA_VERSION = 'hand-detection-diagnostic-v1'
# 以下过滤解释仅对这个已核验实现有效；检测器变化后必须重新审查。
EXPECTED_RECOGNIZER_SHA256 = '6e409c95341ab0139ddd260b452907ac7b70d457fb0af574b7a99400f5a9eb17'


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def detector_source_hash():
    return sha256(inspect.getfile(TemplateRecognizer))


def diagnose_binary(binary):
    if detector_source_hash() != EXPECTED_RECOGNIZER_SHA256:
        raise ValueError('检测器源码变化，请先审查并更新诊断规则版本')
    if binary.dtype != np.uint8 or binary.ndim != 2 or binary.size == 0 or not np.isin(binary, (0, 255)).all():
        raise ValueError('需要非空 uint8 二值单通道图')
    kept = CardDetector().detect(binary)
    contours, _ = cv2.findContours(binary, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    observations, counts = [], Counter()
    for contour in contours:
        x, y, w, h = cv2.boundingRect(contour)
        area = float(cv2.contourArea(contour))
        reasons = []
        if w < 40 or h < 60 or w > 400 or h > 600:
            reasons.append('size')
        if not 0.45 <= w / h <= 1.1:
            reasons.append('aspect')
        if area < 0.6 * w * h:
            reasons.append('fill')
        retained = (x, y, w, h) in kept
        if not reasons and not retained:
            reasons.append('overlap_suppressed')
        if retained and reasons:
            raise ValueError('真实检测器与解释不一致，拒绝输出过时结论')
        counts.update(reasons)
        observations.append(dict(bbox=[x, y, w, h], contour_area=area, aspect_ratio=w / h,
                                 fill_ratio=area / (w * h), rejection_reasons=reasons, retained=retained))
    observations.sort(key=lambda o: (-o['bbox'][2] * o['bbox'][3], o['bbox'][0], o['bbox'][1]))
    return dict(contour_count=len(contours), detector_boxes=[list(b) for b in kept],
                detector_box_count=len(kept), multi_reason_counts=dict(counts), contours=observations)


def validate_roi(raw, width, height):
    if not isinstance(raw, list) or len(raw) != 4 or any(type(v) is not int for v in raw):
        raise ValueError('hand ROI 必须为四个整数，布尔值不合法')
    x, y, w, h = raw
    if x < 0 or y < 0 or w <= 0 or h <= 0 or x + w > width or y + h > height:
        raise ValueError('hand ROI 为空、负数或越界')
    return x, y, w, h


def diagnose(project_root, manifest_path):
    root, manifest_path = Path(project_root).resolve(), Path(manifest_path).resolve()
    before = {str(manifest_path): sha256(manifest_path)}
    manifest = json.loads(manifest_path.read_text(encoding='utf-8-sig'))
    images = manifest.get('images') if isinstance(manifest, dict) else None
    if not isinstance(images, list) or not images:
        raise ValueError('清单 images 必须为非空列表')
    names = [row.get('filename') if isinstance(row, dict) else None for row in images]
    if any(not isinstance(n, str) or not n or n in ('.', '..') or any(c in n for c in '/\\:') for n in names):
        raise ValueError('图片名非法，不允许路径穿越')
    if len(set(n.casefold() for n in names)) != len(names):
        raise ValueError('清单含重复图片名')
    raw_dir = (root / 'dataset/raw').resolve()
    paths = [(raw_dir / name).resolve() for name in names]
    if any(not p.is_relative_to(raw_dir) for p in paths):
        raise ValueError('源图片路径越出 dataset/raw')
    for path in paths:
        before[str(path)] = sha256(path)
    items = []
    for row, path in zip(images, paths):
        item = dict(filename=row['filename'], image_path=str(path), status='error')
        try:
            if row.get('sha256') != before[str(path)]:
                raise ValueError('图片 SHA-256 与清单不匹配')
            image = read_image(path)
            height, width = image.shape[:2]
            if type(row.get('width')) is not int or type(row.get('height')) is not int or (width, height) != (row['width'], row['height']):
                raise ValueError('图片尺寸与清单不匹配')
            regions = row.get('regions')
            if not isinstance(regions, dict):
                raise ValueError('清单缺少 regions')
            x, y, w, h = validate_roi(regions.get('hand'), width, height)
            crop = image[y:y + h, x:x + w]
            binary = binarize(cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY))
            item.update(status='diagnosed', image_sha256=before[str(path)], roi=[x, y, w, h],
                        coordinate_space='hand_roi_pixels', source_offset=[x, y], detection=diagnose_binary(binary))
        except (ValueError, OSError, cv2.error) as exc:
            item['error'] = f'{type(exc).__name__}: {exc}'
        items.append(item)
    after, read_errors = {}, []
    for raw in before:
        try:
            after[raw] = sha256(raw)
        except OSError as exc:
            read_errors.append(dict(path=raw, error=str(exc)))
    integrity = 'unverifiable' if read_errors else ('verified' if before == after else 'changed')
    successful = [i for i in items if i['status'] == 'diagnosed']
    complete = len(successful) == len(items) and integrity == 'verified'
    return dict(schema_version=SCHEMA_VERSION, generated_at=datetime.now(timezone.utc).isoformat(),
                report_kind='hand_contour_filter_diagnostic', status='completed' if complete else 'incomplete',
                project_root=str(root), manifest_path=str(manifest_path), detector_source_sha256=detector_source_hash(),
                scope='hand ROI contour filtering only; no rank recognition or card counting',
                formal_scoring_status='not_implemented', formal_metrics=None,
                limitations=['ROI 来自指定清单，仅用于复现开发样本；不读取点数候选作为真值。',
                             '轮廓和过滤原因不是逐牌真值，不证明正确牌数、识别质量或自动扣牌可用。',
                             '同一轮廓可有多个过滤原因，原因计数不可相加当作轮廓总数。',
                             '实际框由现有检测器计算；解释规则绑定其源码哈希。'],
                summary=dict(images=len(items), diagnosed=len(successful),
                             zero_box_images=sum(i['detection']['detector_box_count'] == 0 for i in successful),
                             detector_boxes=sum(i['detection']['detector_box_count'] for i in successful)),
                integrity=dict(status=integrity, before=before, after=after, read_errors=read_errors), items=items)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project-root', required=True)
    parser.add_argument('--manifest', required=True)
    parser.add_argument('--output', required=True, help='尚不存在的 JSON 报告；父目录须存在')
    args = parser.parse_args(argv)
    output = Path(args.output)
    if output.exists():
        print('输出已存在，拒绝覆盖', file=sys.stderr)
        return 2
    try:
        report = diagnose(args.project_root, args.manifest)
        with output.open('x', encoding='utf-8') as stream:
            json.dump(report, stream, ensure_ascii=False, indent=2, allow_nan=False)
        print(json.dumps(dict(status=report['status'], **report['summary'], output=str(output)), ensure_ascii=False))
        return 0 if report['status'] == 'completed' else 1
    except FileExistsError:
        print('输出已存在，拒绝覆盖', file=sys.stderr)
        return 2
    except (ValueError, OSError) as exc:
        print(f'诊断失败：{exc}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
