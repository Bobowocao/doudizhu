"""字形实验的合成回归，覆盖重叠牌面和分离笔画的误判。"""
import hashlib
import json

import cv2
import numpy as np
import pytest

from tools.experiment_hand_glyphs import (
    METHOD, MULTILINE_METHOD, OVERLAY_METHOD, locate, locate_multiline,
    locate_without_warm_overlays, main,
)
from vision.image_io import write_image


def hand_image():
    image = np.full((200, 320, 3), (101, 110, 30), dtype=np.uint8)
    # 相互接触的浅色牌面。黑红字形分开，花色落在字形带下方。
    image[:154, 28:280] = 223
    cv2.rectangle(image, (42, 8), (53, 39), (15, 15, 15), -1)
    cv2.rectangle(image, (89, 8), (104, 41), (30, 27, 160), -1)
    cv2.rectangle(image, (90, 51), (101, 68), (30, 27, 160), -1)
    # 两个笔画的外接框在 x=154、155 重叠，但像素不相连。
    cv2.rectangle(image, (146, 9), (150, 41), (15, 15, 15), -1)
    cv2.rectangle(image, (149, 39), (155, 41), (15, 15, 15), -1)
    cv2.rectangle(image, (159, 9), (171, 41), (15, 15, 15), -1)
    cv2.rectangle(image, (154, 9), (160, 11), (15, 15, 15), -1)
    return image


@pytest.mark.parametrize('scale', [1, 2])
def test_finds_glyphs_on_joined_cards_and_groups_overlapping_projections(scale):
    image = cv2.resize(hand_image(), None, fx=scale, fy=scale, interpolation=cv2.INTER_NEAREST)
    result = locate(image)
    assert result['status'] == 'candidates'
    assert [candidate['box'][0] for candidate in result['candidates']] == [42 * scale, 89 * scale, 146 * scale]
    pair = result['candidates'][-1]
    assert len(pair['parts']) == 2
    assert pair['box'] == [146 * scale, 9 * scale, 26 * scale, 33 * scale]


def test_missing_glyph_does_not_interpolate_candidate():
    image = hand_image()
    image[:48, 80:120] = 223
    assert [candidate['box'][0] for candidate in locate(image)['candidates']] == [42, 146]


def test_colored_background_ink_lacks_card_backing():
    image = np.full((200, 320, 3), (101, 110, 30), dtype=np.uint8)
    cv2.rectangle(image, (42, 8), (56, 42), (20, 20, 160), -1)
    result = locate(image)
    assert result['status'] == 'no_candidates'
    assert result['rejections']['backing'] == 1


@pytest.mark.parametrize('method', [METHOD, MULTILINE_METHOD, OVERLAY_METHOD])
def test_cli_checks_binding_and_protects_existing_output(tmp_path, method):
    raw = tmp_path / 'dataset/raw'
    raw.mkdir(parents=True)
    path = write_image(raw / '手牌.png', hand_image())
    image_bytes = path.read_bytes()
    manifest = tmp_path / 'manifest.json'
    row = {'filename': path.name, 'width': 320, 'height': 200,
           'sha256': hashlib.sha256(image_bytes).hexdigest(),
           'regions': {'hand': [10, 0, 300, 200]}, 'hand_rank_list': ['ignored']}
    manifest.write_text(json.dumps({'images': [row]}), encoding='utf-8')
    output = tmp_path / 'report.json'
    argv = ['--method', method, '--project-root', str(tmp_path), '--manifest', str(manifest),
            '--output', str(output)]
    assert main(argv) == 0
    saved = output.read_bytes()
    report = json.loads(saved)
    first = report['items'][0]['candidates'][0]
    assert first['box'][0] == 32 and first['image_box'][0] == 42
    assert report['formal_metrics'] is None
    assert report['method'] == method
    assert main(argv) == 2
    assert output.read_bytes() == saved
    assert path.read_bytes() == image_bytes
    row['sha256'] = '0' * 64
    manifest.write_text(json.dumps({'images': [row]}), encoding='utf-8')
    argv[-1] = str(tmp_path / 'incomplete.json')
    assert main(argv) == 1
    assert json.loads((tmp_path / 'incomplete.json').read_bytes())['items'][0]['status'] == 'error'


@pytest.mark.parametrize('scale', [1, 2])
@pytest.mark.parametrize('height', [160, 220])
def test_multiline_keeps_raised_and_flat_glyphs_and_filters_suit(scale, height):
    image = np.full((220, 260, 3), (101, 110, 30), dtype=np.uint8)
    image[24:149, 20:235] = 223
    image[:120, 72:122] = 223
    ink = (16, 16, 16)
    cv2.rectangle(image, (35, 35), (50, 68), ink, -1)
    cv2.rectangle(image, (81, 8), (95, 41), ink, -1)
    cv2.rectangle(image, (84, 49), (96, 65), ink, -1)  # 花色位于抬起牌的点数下方
    cv2.rectangle(image, (127, 35), (139, 68), ink, -1)
    cv2.rectangle(image, (143, 35), (157, 68), ink, -1)
    cv2.rectangle(image, (177, 35), (192, 68), (25, 20, 160), -1)
    hand = cv2.resize(image[:height], None, fx=scale, fy=scale, interpolation=cv2.INTER_NEAREST)
    result = locate_multiline(hand)
    expected = [[35, 35, 16, 34], [81, 8, 15, 34], [127, 35, 31, 34], [177, 35, 16, 34]]
    assert [row['box'] for row in result['candidates']] == [[p * scale for p in box] for box in expected]
    assert len(result['candidates'][2]['parts']) == 2
    assert len(locate(hand)['candidates']) < len(expected)


def test_multiline_rejects_ink_without_a_card():
    image = np.full((180, 260, 3), (101, 110, 30), dtype=np.uint8)
    cv2.rectangle(image, (44, 20), (62, 55), (25, 20, 160), -1)
    assert locate_multiline(image)['candidates'] == []

def test_overlay_filter_keeps_normal_red_and_rejects_amber_decoration():
    image = np.full((220, 260, 3), (101, 110, 30), dtype=np.uint8)
    image[:150, 22:235] = 223
    cv2.rectangle(image, (35, 16), (49, 48), (24, 20, 165), -1)
    cv2.rectangle(image, (147, 33), (164, 55), (25, 92, 171), -1)
    assert len(locate_multiline(image)['candidates']) == 2
    result = locate_without_warm_overlays(image)
    assert [row['box'] for row in result['candidates']] == [[35, 16, 15, 33]]
    assert result['rejections']['warm_overlay'] == 1