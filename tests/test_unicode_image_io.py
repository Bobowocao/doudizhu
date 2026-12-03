"""Chinese-path OpenCV image I/O compatibility.

On Windows, cv2.imread()/cv2.imwrite() fail for non-ASCII paths. The
unified vision.image_io module reads raw bytes with Python and decodes
with cv2.imdecode(), and encodes with cv2.imencode() then writes bytes
with Python, so Chinese directories and filenames work.

These tests:
- drive the existing public entry points through Chinese paths;
- verify the unified read/write contract (flags, params, errors);
- prepare at least one read sample via cv2.imencode + Path.write_bytes,
  and verify at least one output via Path.read_bytes + cv2.imdecode,
  so they never rely on "my writer can be read by my reader".
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import cv2
import numpy as np
import pytest
from unittest.mock import MagicMock

from dataset.synthetic import make_sheet
from tools.create_templates import create_template
from tracking.dedup import file_sha256
from vision.image_io import read_image, write_image
from vision.preprocess import load_color, load_gray
from vision.recognizer import TemplateRecognizer
from vision.visualize import visualize


def _write_independent(path, image):
    """Prepare a read sample independently of the code under test."""
    ok, encoded = cv2.imencode(".png", image)
    assert ok
    Path(path).write_bytes(encoded.tobytes())


def _read_independent(path, flags=cv2.IMREAD_COLOR):
    """Independently decode a written file to verify the output bytes."""
    data = np.frombuffer(Path(path).read_bytes(), dtype=np.uint8)
    return cv2.imdecode(data, flags)


# ---- reproduction: existing public entry points on Chinese paths ----

def test_load_color_reads_chinese_directory_and_filename(tmp_path):
    folder = tmp_path / "中文目录"
    folder.mkdir()
    path = folder / "测试图片.png"

    expected = np.zeros((12, 18, 3), dtype=np.uint8)
    expected[:, :, 0] = 17
    expected[:, :, 1] = 83
    expected[:, :, 2] = 191
    _write_independent(path, expected)

    actual = load_color(str(path))
    np.testing.assert_array_equal(actual, expected)


def test_make_sheet_writes_chinese_directory_and_filename(tmp_path):
    folder = tmp_path / "输出中文目录"
    folder.mkdir()
    out = folder / "合成图.png"

    written = make_sheet(["A", "K"], out)

    assert written == out
    assert out.exists() and out.stat().st_size > 0
    decoded = _read_independent(out)
    assert decoded is not None and decoded.shape[0] > 0


def test_visualize_reads_chinese_input(tmp_path):
    folder = tmp_path / "输入中文目录"
    folder.mkdir()
    src = folder / "输入图.png"
    _write_independent(src, np.zeros((40, 60, 3), dtype=np.uint8))

    out = tmp_path / "out.png"
    visualize(str(src), [], out)
    assert out.exists() and out.stat().st_size > 0


def test_visualize_writes_chinese_output(tmp_path):
    src = tmp_path / "src.png"
    make_sheet(["2", "A"], src)
    dets = TemplateRecognizer().recognize(str(src))

    folder = tmp_path / "可视化中文目录"
    folder.mkdir()
    out = folder / "可视化.png"
    visualize(str(src), dets, out)
    assert out.exists() and out.stat().st_size > 0


def test_create_template_chinese_input_and_output(tmp_path):
    folder = tmp_path / "模板中文目录"
    folder.mkdir()
    src = folder / "源图.png"
    _write_independent(src, np.full((200, 300, 3), 255, dtype=np.uint8))

    out = create_template(src, [10, 20, 56, 56], "A", templates_dir=tmp_path / "输出模板中文目录")
    assert out.exists() and out.stat().st_size > 0
    saved = _read_independent(out)
    assert saved.shape[1] == 56 and saved.shape[0] == 56


def test_recognition_pipeline_visualize_chinese_output(tmp_path):
    from vision.recognition_pipeline import RecognitionPipeline

    src = tmp_path / "src.png"
    make_sheet(["A"], src)
    result = RecognitionPipeline().recognize(src)

    folder = tmp_path / "管线中文目录"
    folder.mkdir()
    out = folder / "调试.png"
    RecognitionPipeline().visualize(src, result, out)
    assert out.exists() and out.stat().st_size > 0


# ---- unified read/write contract ----

@pytest.mark.parametrize("variant", ["ascii", "chinese_dir", "chinese_filename", "chinese_both"])
def test_read_write_path_variants_str_and_path(tmp_path, variant):
    if variant == "ascii":
        p = tmp_path / "plain.png"
    elif variant == "chinese_dir":
        (tmp_path / "目录").mkdir()
        p = tmp_path / "目录" / "plain.png"
    elif variant == "chinese_filename":
        p = tmp_path / "图片.png"
    else:
        (tmp_path / "目录").mkdir()
        p = tmp_path / "目录" / "图片.png"

    img = np.full((6, 8, 3), (1, 2, 3), dtype=np.uint8)
    write_image(p, img)
    np.testing.assert_array_equal(read_image(str(p)), img)
    np.testing.assert_array_equal(read_image(p), img)


def test_read_image_relative_path(monkeypatch, tmp_path):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "rel").mkdir()
    p = tmp_path / "rel" / "r.png"
    img = np.full((5, 7, 3), (9, 8, 7), dtype=np.uint8)
    write_image(p, img)
    np.testing.assert_array_equal(read_image(Path("rel") / "r.png"), img)


def test_png_roundtrip_lossless_pixel_exact(tmp_path):
    p = tmp_path / "r.png"
    img = np.random.default_rng(0).integers(0, 256, (40, 60, 3), dtype=np.uint8)
    write_image(p, img)
    back = read_image(p, cv2.IMREAD_COLOR)
    assert back.dtype == np.uint8
    assert back.shape == (40, 60, 3)
    np.testing.assert_array_equal(back, img)


@pytest.mark.parametrize("ext", [".jpg", ".jpeg"])
def test_lossy_roundtrip_size_correct(tmp_path, ext):
    p = tmp_path / ("r" + ext)
    img = np.full((30, 50, 3), (10, 200, 100), dtype=np.uint8)
    write_image(p, img)
    back = read_image(p, cv2.IMREAD_COLOR)
    assert back.dtype == np.uint8
    assert back.shape == (30, 50, 3)


def test_read_image_flags_and_load_gray_behavior(tmp_path):
    p = tmp_path / "img.png"
    img = np.zeros((10, 20, 3), dtype=np.uint8)
    img[:, :, 2] = 200  # BGR red channel high
    write_image(p, img)

    gray = read_image(p, cv2.IMREAD_GRAYSCALE)
    assert gray.ndim == 2 and gray.shape == (10, 20)

    color = read_image(p, cv2.IMREAD_COLOR)
    assert color.ndim == 3 and color.shape == (10, 20, 3)

    g = load_gray(str(p))
    np.testing.assert_array_equal(g, cv2.cvtColor(color, cv2.COLOR_BGR2GRAY))


def test_read_image_invalid_inputs_fail(tmp_path):
    with pytest.raises(FileNotFoundError):
        read_image(tmp_path / "nope.png")

    zero = tmp_path / "zero.png"
    zero.write_bytes(b"")
    with pytest.raises(ValueError):
        read_image(zero)

    bad = tmp_path / "bad.png"
    bad.write_bytes(b"this is not an image")
    with pytest.raises(ValueError):
        read_image(bad)

    not_file = tmp_path / "adir"
    not_file.mkdir()
    with pytest.raises(FileNotFoundError):
        read_image(not_file)


def test_write_image_unsupported_extension_fails(tmp_path):
    with pytest.raises(ValueError):
        write_image(tmp_path / "x.bmp", np.zeros((4, 4, 3), dtype=np.uint8))


def test_write_image_passes_encode_params(monkeypatch, tmp_path):
    captured = {}
    real_encode = cv2.imencode

    def spy(ext, image, params=None):
        captured["params"] = params
        return real_encode(ext, image, params)

    monkeypatch.setattr(cv2, "imencode", spy)
    out = tmp_path / "q.jpg"
    write_image(out, np.zeros((10, 10, 3), dtype=np.uint8), params=[cv2.IMWRITE_JPEG_QUALITY, 85])
    assert captured["params"] == [cv2.IMWRITE_JPEG_QUALITY, 85]
    assert out.exists()


def test_write_image_encode_failure_writes_nothing(monkeypatch, tmp_path):
    def fail_encode(ext, image, params=None):
        return False, None

    monkeypatch.setattr(cv2, "imencode", fail_encode)
    out = tmp_path / "x.png"
    with pytest.raises(ValueError):
        write_image(out, np.zeros((4, 4, 3), dtype=np.uint8))
    assert not out.exists()


def test_write_image_write_failure_propagates(monkeypatch, tmp_path):
    def boom(self, data):
        raise PermissionError("denied")

    monkeypatch.setattr(Path, "write_bytes", boom)
    out = tmp_path / "x.png"
    with pytest.raises(PermissionError):
        write_image(out, np.zeros((4, 4, 3), dtype=np.uint8))


def test_write_image_zero_length_encoded_no_file_created(monkeypatch, tmp_path):
    def empty_encode(ext, image, params=None):
        return True, np.array([], dtype=np.uint8)

    monkeypatch.setattr(cv2, "imencode", empty_encode)
    out = tmp_path / "x.png"
    spy = MagicMock()
    monkeypatch.setattr(Path, "write_bytes", spy)
    with pytest.raises(ValueError):
        write_image(out, np.zeros((4, 4, 3), dtype=np.uint8))
    spy.assert_not_called()
    assert not out.exists()


def test_write_image_zero_length_encoded_preserves_existing_target(monkeypatch, tmp_path):
    out = tmp_path / "x.png"
    original = b"ORIGINAL_BYTES"
    out.write_bytes(original)

    def empty_encode(ext, image, params=None):
        return True, np.array([], dtype=np.uint8)

    monkeypatch.setattr(cv2, "imencode", empty_encode)
    spy = MagicMock()
    monkeypatch.setattr(Path, "write_bytes", spy)
    with pytest.raises(ValueError):
        write_image(out, np.zeros((4, 4, 3), dtype=np.uint8))
    spy.assert_not_called()
    assert out.read_bytes() == original


def test_write_image_encoder_error_propagates_no_write(monkeypatch, tmp_path):
    out = tmp_path / "x.png"
    original = b"KEEP_ME"
    out.write_bytes(original)

    def raise_encode(ext, image, params=None):
        raise cv2.error("encode boom")

    monkeypatch.setattr(cv2, "imencode", raise_encode)
    spy = MagicMock()
    monkeypatch.setattr(Path, "write_bytes", spy)
    with pytest.raises(cv2.error):
        write_image(out, np.zeros((4, 4, 3), dtype=np.uint8))
    spy.assert_not_called()
    assert out.read_bytes() == original

# ---- production entries end-to-end on Chinese paths ----

def test_synthetic_chinese_path_readable_by_old_and_new_entry(tmp_path):
    from vision.recognition_pipeline import RecognitionPipeline

    folder = tmp_path / "合成中文目录"
    folder.mkdir()
    out = folder / "合成图.png"
    make_sheet(["2", "A", "10"], out)

    dets = TemplateRecognizer().recognize(str(out))
    assert [d.rank for d in dets] == ["2", "A", "10"]

    result = RecognitionPipeline().recognize(out)
    assert [r.rank.value for r in result.results] == ["2", "A", "10"]


def test_visualize_old_and_new_chinese_in_out_hash_unchanged(tmp_path):
    from vision.recognition_pipeline import RecognitionPipeline

    folder = tmp_path / "输入中文目录"
    folder.mkdir()
    src = folder / "源图.png"
    make_sheet(["2", "A"], src)
    before = file_sha256(src)

    dets = TemplateRecognizer().recognize(str(src))
    out_dir = tmp_path / "可视化输出中文目录"
    out_dir.mkdir()

    out_old = out_dir / "旧可视化.png"
    visualize(str(src), dets, out_old)
    assert out_old.exists() and file_sha256(src) == before

    result = RecognitionPipeline().recognize(src)
    out_new = out_dir / "新可视化.png"
    RecognitionPipeline().visualize(src, result, out_new)
    assert out_new.exists() and file_sha256(src) == before


def test_create_template_chinese_same_name_suffix(tmp_path):
    folder = tmp_path / "模板源中文目录"
    folder.mkdir()
    src = folder / "源图.png"
    _write_independent(src, np.full((200, 300, 3), 255, dtype=np.uint8))

    out_dir = tmp_path / "模板输出中文目录"
    o1 = create_template(src, [0, 0, 30, 40], "大王", templates_dir=out_dir)
    o2 = create_template(src, [0, 0, 30, 40], "大王", templates_dir=out_dir)
    assert o1.name == "BJ_30x40.png"
    assert o2.name == "BJ_30x40_2.png"
    assert o1.exists() and o2.exists()


def test_vlm_annotate_preview_chinese_in_out_hash_unchanged(tmp_path):
    from tools.vlm_annotate import visualize_preview
    from vision.vlm_annotation import ImageVLMAnnotation, VLMInstance

    folder = tmp_path / "标注中文目录"
    folder.mkdir()
    src = folder / "标注源图.png"
    _write_independent(src, np.full((300, 400, 3), 200, dtype=np.uint8))
    before = file_sha256(src)

    ann = ImageVLMAnnotation(
        image_id="t", filename="t.png", width=400, height=300, sha256="x" * 64,
        game_id="g", instances=[VLMInstance(
            game_id="g", image_id="t", hand_id="h", entity_id="e1",
            rank="A", suit="spade", visibility="full", glyph_bbox=[100, 100, 30, 30],
        )],
    )
    validated = {"instances": [{"entity_id": "e1", "review_status": "candidate"}]}
    out_dir = tmp_path / "标注输出中文目录"
    out = visualize_preview(ann, validated, src, out_dir / "预览.png")
    assert out.exists() and out.stat().st_size > 0
    assert file_sha256(src) == before


def test_real_screenshot_copied_to_chinese_path_reads_identically(tmp_path):
    root = Path(__file__).resolve().parents[1]
    src = root / "dataset" / "raw" / "photo-5.jpg"
    if not src.exists():
        src = root / "dataset" / "raw" / "photo_1-2.jpg"
    assert src.exists(), "no real screenshot available"

    src_bytes = src.read_bytes()
    folder = tmp_path / "真实截图中文目录"
    folder.mkdir()
    dst = folder / "真实截图副本.jpg"
    dst.write_bytes(src_bytes)
    assert file_sha256(dst) == file_sha256(src)

    img = load_color(str(dst))
    assert img is not None and img.ndim == 3 and img.size > 0