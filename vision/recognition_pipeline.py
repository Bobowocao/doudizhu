"""Task 5 识别管线（说明书 §8.3 单张截图流程）。

流程（按 §8.3 顺序，一步不少）：
  读原图 → 查分辨率 → 预处理 → 定位牌面区域 → 裁剪候选牌
  → 识别牌点数 → 输出点数和置信度 → 生成识别可视化
每条结果含：rank（Rank 枚举）、confidence（0~1 模板分）、
bbox（原图中的 [x, y, w, h]）、status（CONFIRMED/REVIEW/FAILED）。

调试信息（PipelineResult.debug）：图片路径与分辨率、找到的
框数、分类失败被丢弃的框数、每条结果的第二名与分差。
分类失败的框不编点数、不进结果，只在 debug 里计数。

边界：
- 本管线不导入、不调用 state/card_counter.py，任何状态的
  结果在本阶段都不会扣牌；低置信度尤其不会触发扣牌。
- 可视化是新函数（按新状态分色），不改旧 vision/visualize.py；
  默认调试图可写 output/debug/，测试里用显式路径避免污染仓库。
- 只做单张：批量、重复判断、事件确认是 Task 6，不在这里做。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

import cv2

from models.recognition import RecognitionResult
from vision.card_classifier import CardClassifier
from vision.card_detector import CardDetector
from vision.confidence import classify_status
from vision.preprocessor import preprocess_image
from vision.image_io import read_image, write_image

_STATUS_COLORS = {
    "CONFIRMED": (0, 180, 0),   # 绿
    "REVIEW": (0, 140, 255),    # 橙
    "FAILED": (0, 0, 255),      # 红
}


@dataclass
class PipelineResult:
    results: list[RecognitionResult] = field(default_factory=list)
    image_path: str = ""
    width: int = 0
    height: int = 0
    boxes_found: int = 0
    boxes_dropped: int = 0
    debug: list[dict] = field(default_factory=list)
    dropped_candidates: list[dict] = field(default_factory=list)

    @property
    def resolution(self) -> tuple[int, int]:
        return (self.width, self.height)

    def to_dict(self) -> dict:
        return {
            "image_path": self.image_path,
            "width": self.width,
            "height": self.height,
            "resolution": [self.width, self.height],
            "boxes_found": self.boxes_found,
            "boxes_dropped": self.boxes_dropped,
            "results": [
                {
                    "rank": r.rank.value if r.rank else None,
                    "confidence": r.confidence,
                    "bbox": list(r.bbox),
                    "status": r.status,
                }
                for r in self.results
            ],
            "debug": list(self.debug),
            "dropped_candidates": [dict(d) for d in self.dropped_candidates],
        }


class RecognitionPipeline:
    def __init__(
        self,
        detector: Optional[CardDetector] = None,
        classifier: Optional[CardClassifier] = None,
        auto_confirm: Optional[float] = None,
        review: Optional[float] = None,
    ) -> None:
        self.detector = detector if detector is not None else CardDetector()
        self.classifier = classifier if classifier is not None else CardClassifier()
        self.auto_confirm = auto_confirm
        self.review = review

    def recognize(self, image_path: str | Path) -> PipelineResult:
        pre = preprocess_image(image_path)
        boxes = self.detector.detect(pre.binary)
        results: list[RecognitionResult] = []
        debug: list[dict] = []
        dropped_candidates: list[dict] = []
        dropped = 0
        for box in boxes:
            cls = self.classifier.classify(pre.gray, box)
            if cls.rank is None:
                dropped += 1
                entry = {"box": list(box), "dropped": True, "reason": "classification_failed"}
                debug.append(entry)
                dropped_candidates.append(dict(entry))
                continue
            status = classify_status(cls.confidence, self.auto_confirm, self.review)
            results.append(
                RecognitionResult(
                    rank=cls.rank,
                    confidence=cls.confidence,
                    bbox=[int(box[0]), int(box[1]), int(box[2]), int(box[3])],
                    status=status,
                )
            )
            debug.append(
                {
                    "box": list(box),
                    "rank": cls.rank.value,
                    "confidence": cls.confidence,
                    "status": status,
                    "second_rank_code": cls.second_rank_code,
                    "second_score": cls.second_score,
                    "margin": cls.margin,
                }
            )
        return PipelineResult(
            results=results,
            image_path=str(pre.path),
            width=pre.width,
            height=pre.height,
            boxes_found=len(boxes),
            boxes_dropped=dropped,
            debug=debug,
            dropped_candidates=dropped_candidates,
        )

    def visualize(self, image_path: str | Path, result: PipelineResult, out_path: str | Path) -> Path:
        """把框 + 点数 + 置信度 + 状态画回原图副本，存到 out_path（不改原图）。"""
        img = read_image(image_path, cv2.IMREAD_COLOR)
        for r in result.results:
            if not r.bbox:
                continue
            x, y, w, h = r.bbox
            color = _STATUS_COLORS.get(r.status, (128, 128, 128))
            cv2.rectangle(img, (x, y), (x + w, y + h), color, 2)
            label = f"{r.rank.value} {r.confidence:.2f} {r.status}"
            cv2.putText(img, label, (x, max(15, y - 5)), cv2.FONT_HERSHEY_SIMPLEX,
                        0.6, color, 2, cv2.LINE_AA)
        out = Path(out_path)
        out.parent.mkdir(parents=True, exist_ok=True)
        write_image(out, img)
        return out

    def visualize_to_debug_dir(self, image_path: str | Path, result: PipelineResult) -> Path:
        """按 §8.4 把调试图写到 output/debug/；调用方不传路径时用它。"""
        debug_dir = Path(__file__).resolve().parents[1] / "output" / "debug"
        out = debug_dir / f"{Path(image_path).stem}_debug.png"
        return self.visualize(image_path, result, out)
