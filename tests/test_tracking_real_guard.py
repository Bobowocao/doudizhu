"""Task 6：真实样本守门测试（区分单张识别与跨截图推断）。

本文件不证明真实对局推断准确，只证明一条安全底线：
真实管线输出全是 FAILED 时，跟踪器必须一律不自动扣牌。
- 合成 FAILED 快照部分：不依赖任何图片文件，永远可跑。
- 真实图片部分：仅当 dataset/raw/ 里有本次提供的 10 张
  真实截图时才跑，否则自动跳过；跳过不算通过，也不算失败。
真实图片部分的结论与合成逻辑测试分别报告，不混合计算。
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest

from state.card_counter import CardCounter
from tracking.event_detector import EventDetector
from tracking.snapshot import make_snapshot_from_cards, make_snapshot_from_pipeline


def test_real_like_failed_snapshots_never_auto_deduct():
    d = EventDetector(counter=CardCounter())
    d.ingest(make_snapshot_from_cards([], "real-h0", timestamp=1.0))
    # 模拟真实管线输出：框里全是 FAILED 低分，即使点数看着像牌也不扣。
    d.ingest(make_snapshot_from_cards([("10", "FAILED"), ("K", "FAILED")], "real-h1", timestamp=2.0))
    assert d.get_counter_remaining()["10"] == 4
    assert d.get_counter_remaining()["K"] == 4
    assert d.get_history() == []
    assert d.is_incomplete is True


REAL_FILES = ["photo-5.jpg", "photo_1-2.jpg", "photo_2.jpg"]


@pytest.mark.skipif(
    not all((Path(__file__).resolve().parents[1] / "dataset" / "raw" / f).exists() for f in REAL_FILES),
    reason="dataset/raw/ 里没有本次真实截图，跳过真实图片守门测试",
)
def test_real_pipeline_outputs_block_tracker(tmp_path):
    from vision.recognition_pipeline import RecognitionPipeline
    from tracking.dedup import file_sha256

    root = Path(__file__).resolve().parents[1]
    pipe = RecognitionPipeline()
    d = EventDetector(counter=CardCounter())
    for i, name in enumerate(REAL_FILES):
        path = root / "dataset" / "raw" / name
        result = pipe.recognize(path)
        snap = make_snapshot_from_pipeline(result, file_sha256(path), timestamp=float(i))
        inference = d.ingest(snap)
        # 真实管线输出全 FAILED 时，第一张是基准，之后一律不自动扣牌。
        assert inference.status in ("BASELINE", "UNCERTAIN"), (name, inference.status)
    assert d.get_counter_remaining()["10"] == 4
    assert d.get_history() == []
