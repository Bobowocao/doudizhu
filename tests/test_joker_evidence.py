import cv2
import numpy as np
import pytest

from tools.joker_evidence import inspect_joker


DARK = (16, 15, 15)
RED = (25, 20, 160)


def stack(inks, scale):
    roi = np.full((140, 150, 3), 223, dtype=np.uint8)
    for i, color in enumerate(inks):
        top = 6 + round(i * 23.6)
        cv2.rectangle(roi, (34, top), (49, top + 19), color, -1)
    image = cv2.resize(roi, None, fx=scale, fy=scale, interpolation=cv2.INTER_NEAREST)
    return image, (34 * scale, 6 * scale, 16 * scale, 20 * scale)


@pytest.mark.parametrize("scale", [1, 2])
@pytest.mark.parametrize("ink, rank, status", [(RED, "BJ", "consistent_red"), (DARK, "SJ", "consistent_dark")])
def test_complete_joker_stack(scale, ink, rank, status):
    roi, box = stack([ink] * 5, scale)
    result = inspect_joker(roi, box)
    assert result["rank"] == rank
    assert result["status"] == status
    assert len(result["bands"]) == 5


def test_ordinary_red_j_with_suit_does_not_pass_as_joker():
    roi, box = stack([RED, RED], 1)
    assert inspect_joker(roi, box)["status"] == "incomplete_stack"


def test_mixed_ink_and_clipped_stack_are_rejected():
    roi, box = stack([RED, DARK, RED, DARK, RED], 1)
    result = inspect_joker(roi, box)
    assert result["status"] == "mixed_ink"
    assert result["rank"] is None
    assert inspect_joker(roi[:68], box)["rank"] is None


def test_warm_overlay_occluded_joker_is_recovered_without_false_positive():
    roi, box = stack([RED, RED], 1)
    # Paint warm golden-orange overlay (BGR: B=40, G=130, R=210) over missing band 2.
    top2 = 6 + round(2 * 23.6)
    cv2.rectangle(roi, (10, top2 - 2), (80, top2 + 25), (40, 130, 210), -1)
    res = inspect_joker(roi, box)
    assert res["rank"] == "BJ"
    assert res["status"] == "occluded_consistent_red"
    assert res["occlusion_evidence"]["warm_fraction"] >= 0.15

    # Mixed ink under occlusion must still be rejected.
    mixed_roi, mixed_box = stack([RED, DARK], 1)
    cv2.rectangle(mixed_roi, (10, top2 - 2), (80, top2 + 25), (40, 130, 210), -1)
    assert inspect_joker(mixed_roi, mixed_box)["rank"] is None
