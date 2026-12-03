"""Screenshot-only recognizer for the calibrated 2556x1179 Dou Dizhu layout."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path

import cv2
import numpy as np

from tools.experiment_hand_glyphs import locate_without_warm_overlays
from tools.joker_evidence import inspect_joker
from tracking.dedup import file_sha256, pixel_sha256
from vision.image_io import read_image

VERSION = "known-layout-v1"
TEMPLATES = Path(__file__).resolve().parents[1] / "dataset" / "known_layout_v1.npz"
CALIBRATED_WIDTH = 2556
CALIBRATED_HEIGHT = 1179
CALIBRATED_ASPECT = CALIBRATED_WIDTH / CALIBRATED_HEIGHT
MIN_COMPATIBLE_WIDTH = 800
MIN_COMPATIBLE_HEIGHT = 360
ASPECT_TOLERANCE = 0.025
TABLE_GUIDE_CALIBRATED = (350, 195, 1870, 423)


def is_compatible_layout(image: np.ndarray) -> bool:
    """Return True if image matches 2556x1179 or shares its aspect ratio above min size."""
    if not isinstance(image, np.ndarray) or image.ndim != 3 or image.shape[2] != 3 or image.dtype != np.uint8:
        return False
    height, width = image.shape[:2]
    if (height, width) == (CALIBRATED_HEIGHT, CALIBRATED_WIDTH):
        return True
    if width < MIN_COMPATIBLE_WIDTH or height < MIN_COMPATIBLE_HEIGHT:
        return False
    return abs((width / height) - CALIBRATED_ASPECT) <= ASPECT_TOLERANCE


def _scale_box(
    box: list[int] | tuple[int, int, int, int],
    sx: float,
    sy: float,
    max_w: int,
    max_h: int,
    bounds: tuple[int, int, int, int] | None = None,
) -> list[int]:
    """Map a calibrated [x, y, w, h] box back to source image pixel coordinates."""
    bx, by, bw, bh = box
    x0 = max(0, min(max_w - 1, round(bx * sx)))
    y0 = max(0, min(max_h - 1, round(by * sy)))
    x1 = max(x0 + 1, min(max_w, round((bx + bw) * sx)))
    y1 = max(y0 + 1, min(max_h, round((by + bh) * sy)))
    if bounds is not None:
        gx, gy, gw, gh = bounds
        x0 = max(gx, min(gx + gw - 1, x0))
        y0 = max(gy, min(gy + gh - 1, y0))
        x1 = max(x0 + 1, min(gx + gw, x1))
        y1 = max(y0 + 1, min(gy + gh, y1))
    return [int(x0), int(y0), int(x1 - x0), int(y1 - y0)]


def _feature(crop):
    blue, green, red = np.moveaxis(crop.astype(np.int16), -1, 0)
    ink = (crop.max(axis=2) < 130) | ((red-green > 45) & (red-blue > 35) & (green < 150))
    ys, xs = np.where(ink)
    if not len(ys):
        raise ValueError("No glyph ink")
    tight = ink[ys.min():ys.max()+1, xs.min():xs.max()+1].astype(np.float32)
    height, width = tight.shape
    scale = min(36 / height, 28 / width)
    width, height = max(1, round(width * scale)), max(1, round(height * scale))
    resized = cv2.resize(tight, (width, height), interpolation=cv2.INTER_AREA)
    canvas = np.zeros((40, 32), dtype=np.float32)
    top, left = (40-height)//2, (32-width)//2
    canvas[top:top+height, left:left+width] = resized
    vector = canvas.ravel()
    return vector / np.linalg.norm(vector)


def _pale(image):
    data = image.astype(np.int16)
    return (data.min(2) > 145) & (data.max(2)-data.min(2) < 43)


class KnownLayoutRecognizer:
    """Separate hand and table readings; the output carries no authority to deduct cards."""

    def __init__(self, template_path=TEMPLATES):
        with np.load(template_path, allow_pickle=False) as data:
            ranks, vectors = data["ranks"], data["vectors"]
            if (vectors.shape != (len(ranks), 1280) or not np.isfinite(vectors).all()
                    or not np.allclose(np.linalg.norm(vectors, axis=1), 1, atol=1e-5)
                    or set(ranks) != set("3 4 5 6 7 8 9 10 J Q K A 2 BJ SJ".split())):
                raise ValueError("Invalid known-layout glyph bank")
            self._templates = {str(rank): vectors[ranks == rank] for rank in sorted(set(ranks))}

    def _glyphs(self, roi, offset):
        glyphs = []
        for candidate in locate_without_warm_overlays(roi)["candidates"]:
            x, y, w, h = box = candidate["box"]
            item = {"box": [x+offset[0], y+offset[1], w, h], "rank": None}
            try:
                vector = _feature(roi[y:y+h, x:x+w])
            except ValueError:
                glyphs.append(item)
                continue
            scores = sorted(
                ((rank, max(float(vector @ reference) for reference in templates))
                 for rank, templates in self._templates.items()),
                key=lambda result: (-result[1], result[0]),
            )
            (best, score), (second, second_score) = scores[:2]
            margin = score-second_score
            item.update(best=best, score=score, second=second, margin=margin)
            if best in ("BJ", "SJ"):
                item["rank"] = inspect_joker(roi, box)["rank"]
            elif margin >= 0.10:
                item["rank"] = best
            glyphs.append(item)
        return glyphs

    @staticmethod
    def _classify_table_seat(x: int, w: int) -> str:
        mid_x = x + w / 2.0
        if x <= 560 or mid_x < 920:
            return "left"
        if x + w >= 2000 or mid_x > 1640:
            return "right"
        return "self"

    @staticmethod
    def _filter_table_glyphs(glyphs: list[dict], group_x: int, group_y: int, group_w: int) -> list[dict]:
        """Keep only glyphs inside the upper-left rank strip of cards in a table play group."""
        max_rel_x = max(60, group_w - 115)
        return [
            item
            for item in glyphs
            if 0 <= (item["box"][0] - group_x) <= max_rel_x
            and 0 <= (item["box"][1] - group_y) <= 30
        ]

    def _table(self, image):
        if _pale(image[30:175, 850:1690]).mean() >= 0.30:
            return {"status": "settlement", "cards": []}
        left, top, right, bottom = 350, 195, 2220, 618
        mask = cv2.morphologyEx(
            _pale(image[top:bottom, left:right]).astype(np.uint8),
            cv2.MORPH_CLOSE, np.ones((13, 15), np.uint8),
        )
        contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        groups = []
        for contour in contours:
            x, y, w, h = cv2.boundingRect(contour)
            if w >= 75 and h >= 120 and cv2.contourArea(contour)/(w*h) >= 0.40:
                groups.append((x+left, y+top, w, h))
        if not groups:
            return {"status": "empty", "cards": []}
        groups.sort(key=lambda box: (box[0], box[1]))

        plays = []
        for x, y, w, h in groups:
            gx, gy = x-4, y-9
            raw_glyphs = self._glyphs(image[gy:gy+260, gx:gx+w+8], (gx, gy))
            glyphs = self._filter_table_glyphs(raw_glyphs, x, y, w)
            cards = [item["rank"] for item in glyphs]
            seat = self._classify_table_seat(x, w)
            is_visible = bool(cards) and None not in cards
            fp = pixel_sha256(image[y:y+min(h, 200), x:x+w]) if is_visible else None
            plays.append({
                "seat": seat,
                "status": "visible" if is_visible else "obscured",
                "cards": cards if is_visible else [],
                "glyphs": glyphs,
                "box": (x, y, w, h),
                **({"fingerprint": fp} if fp is not None else {}),
            })

        if len(plays) == 1:
            only = plays[0]
            if only["status"] != "visible":
                return {
                    "status": "obscured",
                    "cards": [],
                    "glyphs": only["glyphs"],
                    "box": only["box"],
                    "plays": plays,
                }
            return {
                "status": "visible",
                "cards": only["cards"],
                "glyphs": only["glyphs"],
                "box": only["box"],
                "fingerprint": only["fingerprint"],
                "plays": plays,
            }

        visible_plays = [p for p in plays if p["status"] == "visible"]
        if not visible_plays:
            return {
                "status": "obscured",
                "cards": [],
                "groups": groups,
                "plays": plays,
            }

        merged_cards = [card for p in visible_plays for card in p["cards"]]
        merged_glyphs = [g for p in visible_plays for g in p["glyphs"]]
        combined_seed = "\n".join(f"{p['seat']}:{p['fingerprint']}" for p in visible_plays)
        combined_fp = hashlib.sha256(combined_seed.encode("utf-8")).hexdigest()
        return {
            "status": "visible",
            "cards": merged_cards,
            "glyphs": merged_glyphs,
            "box": visible_plays[0]["box"],
            "fingerprint": combined_fp,
            "groups": groups,
            "plays": plays,
        }

    def recognize(self, image):
        if image.shape != (1179, 2556, 3) or image.dtype != np.uint8:
            raise ValueError("Known layout requires an original 2556x1179 screenshot")
        hand = self._glyphs(image[622:1063, 80:2500], (80, 622))
        return {"hand": hand, "table": self._table(image)}

    def recognize_compatible(self, image: np.ndarray) -> dict:
        """Recognize 2556x1179 or same-aspect-ratio screenshots and map boxes back to source size."""
        if not is_compatible_layout(image):
            raise ValueError("Known layout requires a 2556x1179 or same-aspect-ratio screenshot")
        height, width = image.shape[:2]
        if (height, width) == (CALIBRATED_HEIGHT, CALIBRATED_WIDTH):
            result = self.recognize(image)
            result["normalized"] = False
            result["source_size"] = [width, height]
            result["table_guide"] = list(TABLE_GUIDE_CALIBRATED)
            return result

        interp = (
            cv2.INTER_CUBIC
            if width < CALIBRATED_WIDTH or height < CALIBRATED_HEIGHT
            else cv2.INTER_AREA
        )
        scaled = cv2.resize(image, (CALIBRATED_WIDTH, CALIBRATED_HEIGHT), interpolation=interp)
        raw = self.recognize(scaled)
        sx = width / CALIBRATED_WIDTH
        sy = height / CALIBRATED_HEIGHT

        gx, gy, gw, gh = TABLE_GUIDE_CALIBRATED
        gx0 = max(0, min(width - 1, math.floor(gx * sx)))
        gy0 = max(0, min(height - 1, math.floor(gy * sy)))
        gx1 = max(gx0 + 1, min(width, math.ceil((gx + gw) * sx)))
        gy1 = max(gy0 + 1, min(height, math.ceil((gy + gh) * sy)))
        guide = (int(gx0), int(gy0), int(gx1 - gx0), int(gy1 - gy0))

        hand = [
            {**item, "box": _scale_box(item["box"], sx, sy, width, height)}
            for item in raw["hand"]
        ]
        table = dict(raw["table"])
        if "box" in table:
            table["box"] = tuple(_scale_box(table["box"], sx, sy, width, height, bounds=guide))
        if "glyphs" in table:
            table["glyphs"] = [
                {**item, "box": _scale_box(item["box"], sx, sy, width, height)}
                for item in table["glyphs"]
            ]
        if "groups" in table:
            table["groups"] = [
                tuple(_scale_box(group, sx, sy, width, height, bounds=guide))
                for group in table["groups"]
            ]
        if "plays" in table:
            table["plays"] = [
                {
                    **play,
                    "box": tuple(_scale_box(play["box"], sx, sy, width, height, bounds=guide)),
                    "glyphs": [
                        {**item, "box": _scale_box(item["box"], sx, sy, width, height)}
                        for item in play.get("glyphs", [])
                    ],
                }
                for play in table["plays"]
            ]
        return {
            "hand": hand,
            "table": table,
            "normalized": True,
            "source_size": [int(width), int(height)],
            "table_guide": list(guide),
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", type=Path, nargs="+")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    reader = KnownLayoutRecognizer()
    data = [{
        "file": path.name, "sha256": file_sha256(path), **reader.recognize(read_image(path)),
    } for path in args.images]
    with args.output.open("x", encoding="utf-8") as stream:
        json.dump({"version": VERSION, "frames": data}, stream, ensure_ascii=False, indent=2, allow_nan=False)
        stream.write("\n")


if __name__ == "__main__":
    main()
