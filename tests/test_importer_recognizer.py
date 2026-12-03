import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest
from capture.importer import Importer
from dataset.synthetic import make_sheet
from state.counter import CardCounter, Detection
from vision.recognizer import TemplateRecognizer
from vision.visualize import visualize


def _sheet(tmp_path, ranks, name="sheet.png"):
    p = tmp_path / name
    make_sheet(ranks, p)
    return p


def test_batch_import(tmp_path):
    out = tmp_path / "out"
    imp = Importer(out)
    a = _sheet(tmp_path, ["2", "A"], "a.png")
    b = _sheet(tmp_path, ["K", "Q"], "b.png")
    recs = imp.import_batch([a, b])
    assert len(recs) == 2
    assert all((out / "imported").exists() for _ in recs)
    assert (out / "records.jsonl").exists()


def test_folder_import(tmp_path):
    folder = tmp_path / "imgs"
    folder.mkdir()
    _sheet(tmp_path, ["2"], "x.png")  # 不在文件夹里，不应被导入
    make_sheet(["3"], folder / "f1.png")
    make_sheet(["4"], folder / "f2.jpg")
    (folder / "note.txt").write_text("not an image")
    imp = Importer(tmp_path / "out2")
    recs = imp.import_folder(folder)
    assert len(recs) == 2


def test_import_missing_and_bad_format(tmp_path):
    imp = Importer(tmp_path / "out3")
    with pytest.raises(FileNotFoundError):
        imp.import_single(tmp_path / "nope.png")
    bad = tmp_path / "bad.txt"
    bad.write_text("hi")
    with pytest.raises(ValueError):
        imp.import_single(bad)


def test_recognizer_on_synthetic():
    # 合成图口径与模板一致，期望全认对；这只是合成准确率，不是真实截图准确率。
    import tempfile, os
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "s.png"
        make_sheet(["大", "2", "A", "10", "3"], p)
        dets = TemplateRecognizer().recognize(str(p))
        got = [d.rank for d in dets]
        assert got == ["BJ", "2", "A", "10", "3"], got
        assert all(d.confidence >= 0.60 for d in dets), [(d.rank, d.confidence) for d in dets]


def test_recognizer_empty_image_returns_empty(tmp_path):
    import numpy as np
    from vision.image_io import write_image
    p = tmp_path / "blank.png"
    write_image(p, np.full((200, 300, 3), 40, dtype=np.uint8))
    assert TemplateRecognizer().recognize(str(p)) == []


def test_visualize_creates_file(tmp_path):
    p = _sheet(tmp_path, ["2", "A"], "v.png")
    dets = TemplateRecognizer().recognize(str(p))
    out = tmp_path / "vis.png"
    visualize(str(p), dets, out)
    assert out.exists() and out.stat().st_size > 0


def test_full_pipeline_synthetic_to_counter(tmp_path):
    p = _sheet(tmp_path, ["大", "小", "2", "2"], "full.png")
    imp = Importer(tmp_path / "out4")
    rec = imp.import_single(p)
    dets = TemplateRecognizer().recognize(str(rec.stored))
    c = CardCounter()
    r = c.apply([Detection(d.rank, d.confidence, d.bbox) for d in dets],
                source="full.png", image_hash=rec.sha256)
    assert c.remaining["BJ"] == 0 and c.remaining["SJ"] == 0 and c.remaining["2"] == 2
    assert r.pending == []
