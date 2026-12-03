import numpy as np
import pytest

from vision.known_layout import KnownLayoutRecognizer


def test_empty_frame_reports_neither_hand_nor_table():
    result = KnownLayoutRecognizer().recognize(np.zeros((1179, 2556, 3), dtype=np.uint8))
    assert result["hand"] == []
    assert result["table"] == {"status": "empty", "cards": []}


def test_unsupported_geometry_is_rejected():
    with pytest.raises(ValueError, match="2556x1179"):
        KnownLayoutRecognizer().recognize(np.zeros((544, 1179, 3), dtype=np.uint8))
