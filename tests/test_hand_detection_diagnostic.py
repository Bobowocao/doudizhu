"""独立轮廓诊断的行为和输入完整性测试；全部使用合成图。"""
import hashlib
import json

import cv2
import numpy as np
import pytest

import tools.diagnose_hand_detection as diag
from vision.image_io import write_image


def _fixture(tmp_path):
    root = tmp_path / '工程'
    raw = root / 'dataset/raw'
    raw.mkdir(parents=True)
    image = np.zeros((180, 140, 3), dtype=np.uint8)
    cv2.rectangle(image, (30, 20), (100, 150), (255, 255, 255), -1)
    path = raw / '手牌.png'
    write_image(path, image)
    manifest = tmp_path / 'manifest.json'
    data = {'images': [dict(filename=path.name, path='ignored/untrusted/path.png',
                            sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                            width=140, height=180, regions={'hand': [0, 0, 140, 180]},
                            hand_rank_list=['不是人工真值'])]}
    manifest.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')
    return root, path, manifest, data


def _update(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')


def test_separate_card_is_retained_and_no_truth_invented():
    binary = np.zeros((200, 150), np.uint8)
    cv2.rectangle(binary, (30, 20), (100, 150), 255, -1)
    result = diag.diagnose_binary(binary)
    assert result['detector_box_count'] == 1
    assert result['contours'][0]['retained']
    assert result['contours'][0]['rejection_reasons'] == []


def test_wide_connected_hand_is_rejected_without_inserting_cards():
    binary = np.zeros((230, 1000), np.uint8)
    cv2.rectangle(binary, (20, 20), (950, 190), 255, -1)
    result = diag.diagnose_binary(binary)
    assert result['contour_count'] == 1
    assert result['detector_boxes'] == []
    assert set(result['contours'][0]['rejection_reasons']) == {'size', 'aspect'}


def test_low_fill_contour_is_explained():
    binary = np.zeros((200, 150), np.uint8)
    cv2.fillPoly(binary, [np.array([[30, 20], [100, 150], [30, 150]])], 255)
    result = diag.diagnose_binary(binary)
    assert result['detector_box_count'] == 0
    assert 'fill' in result['contours'][0]['rejection_reasons']


def test_blank_is_completed_zero_boxes_not_failure():
    result = diag.diagnose_binary(np.zeros((100, 100), np.uint8))
    assert result['contour_count'] == 0
    assert result['detector_boxes'] == []


@pytest.mark.parametrize('binary', [np.zeros((0, 0), np.uint8), np.zeros((10, 10), float),
                                    np.zeros((10, 10, 3), np.uint8), np.full((10, 10), 120, np.uint8)])
def test_non_binary_inputs_are_rejected(binary):
    with pytest.raises(ValueError):
        diag.diagnose_binary(binary)


@pytest.mark.parametrize('roi', [[True, 0, 10, 10], [0, 0, 0, 10], [-1, 0, 10, 10],
                                 [0, 0, 101, 10], [0, 0, 10.0, 10], None])
def test_invalid_roi_is_never_silently_clipped(roi):
    with pytest.raises(ValueError):
        diag.validate_roi(roi, 100, 100)


def test_unicode_inputs_unchanged_and_machine_ranks_unused(tmp_path):
    root, image, manifest, _ = _fixture(tmp_path)
    before = [image.read_bytes(), manifest.read_bytes()]
    report = diag.diagnose(root, manifest)
    assert report['status'] == 'completed'
    assert report['summary']['detector_boxes'] == 1
    assert report['integrity']['status'] == 'verified'
    assert report['formal_metrics'] is None
    assert '不是人工真值' not in json.dumps(report, ensure_ascii=False)
    assert before == [image.read_bytes(), manifest.read_bytes()]


@pytest.mark.parametrize('field,value', [('sha256', '0' * 64), ('width', 141)])
def test_identity_mismatch_is_excluded_and_report_incomplete(tmp_path, field, value):
    root, _, manifest, data = _fixture(tmp_path)
    data['images'][0][field] = value
    _update(manifest, data)
    report = diag.diagnose(root, manifest)
    assert report['status'] == 'incomplete'
    assert report['summary']['diagnosed'] == 0
    assert report['items'][0]['status'] == 'error'


@pytest.mark.parametrize('name', ['../escape.png', '..\\escape.png', 'D:escape.png'])
def test_manifest_cannot_escape_raw_directory(tmp_path, name):
    root, _, manifest, data = _fixture(tmp_path)
    data['images'][0]['filename'] = name
    _update(manifest, data)
    with pytest.raises(ValueError, match='图片名非法'):
        diag.diagnose(root, manifest)


def test_duplicate_images_are_not_double_counted(tmp_path):
    root, _, manifest, data = _fixture(tmp_path)
    data['images'].append(dict(data['images'][0]))
    _update(manifest, data)
    with pytest.raises(ValueError, match='重复'):
        diag.diagnose(root, manifest)


def test_main_writes_a_new_report_and_refuses_overwrite(tmp_path):
    root, _, manifest, _ = _fixture(tmp_path)
    output = tmp_path / 'report.json'
    argv = ['--project-root', str(root), '--manifest', str(manifest), '--output', str(output)]
    assert diag.main(argv) == 0
    before = output.read_bytes()
    assert json.loads(before)['status'] == 'completed'
    assert diag.main(argv) == 2
    assert before == output.read_bytes()


def test_changed_detector_rules_fail_closed(tmp_path, monkeypatch):
    root, _, manifest, _ = _fixture(tmp_path)
    monkeypatch.setattr(diag, 'detector_source_hash', lambda: 'changed')
    report = diag.diagnose(root, manifest)
    assert report['status'] == 'incomplete'
    assert report['summary']['diagnosed'] == 0
    assert '源码变化' in report['items'][0]['error']


def test_input_changed_during_diagnostic_is_reported(tmp_path, monkeypatch):
    root, image, manifest, _ = _fixture(tmp_path)
    original = diag.read_image
    def changed(path):
        result = original(path)
        image.write_bytes(image.read_bytes() + b'changed')
        return result
    monkeypatch.setattr(diag, 'read_image', changed)
    report = diag.diagnose(root, manifest)
    assert report['integrity']['status'] == 'changed'
    assert report['status'] == 'incomplete'


def test_main_returns_nonzero_for_incomplete_inputs(tmp_path):
    root, _, manifest, data = _fixture(tmp_path)
    data['images'][0]['regions']['hand'] = [0, 0, 500, 500]
    _update(manifest, data)
    output = tmp_path / 'incomplete.json'
    assert diag.main(['--project-root', str(root), '--manifest', str(manifest), '--output', str(output)]) == 1
    assert json.loads(output.read_text(encoding='utf-8'))['status'] == 'incomplete'
