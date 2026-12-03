from copy import deepcopy

import pytest

from tracking.frame_comparison import compare_frames


def frame(hand, cards=(), status="visible", fingerprint=None):
    return {"hand": [{"rank": rank} for rank in hand],
            "table": {"status": status, "cards": list(cards), "fingerprint": fingerprint}}


def test_candidate_requires_exact_removed_multiset_and_preserves_inputs():
    previous = frame(["2", "2", "Q", "10"])
    current = frame(["10"], ["Q", "2", "2"])
    before = deepcopy((previous, current))
    assert compare_frames(previous, current) == {
        "status": "self_candidate", "removed": ["2", "2", "Q"], "added": [],
    }
    assert (previous, current) == before
    current["table"]["cards"] = ["2"]
    assert compare_frames(previous, current)["status"] == "gap"


def test_same_rank_alone_does_not_link_two_events():
    assert compare_frames(frame(["2", "2"], ["2"], fingerprint="old"),
                          frame(["2"], ["2"], fingerprint="new"))["status"] == "self_candidate"
    assert compare_frames(frame(["2"], ["K"], fingerprint="old"),
                          frame(["2"], ["K"], fingerprint="new"))["status"] == "unresolved"


def test_repeat_requires_same_hand_and_nonempty_table_fingerprint():
    before = frame(["2"], ["K"], fingerprint="same")
    assert compare_frames(before, deepcopy(before))["status"] == "repeated_candidate"
    assert compare_frames(frame(["2"], ["K"]), frame(["2"], ["K"]))["status"] == "unresolved"
    assert compare_frames(before, frame([], ["K"], fingerprint="same"))["status"] == "gap"


@pytest.mark.parametrize("before,after,status", [
    (None, frame([]), "unavailable"),
    (frame([]), None, "unavailable"),
    (frame([None]), frame([]), "unreadable_hand"),
    (frame(["2"]), frame([None]), "unreadable_hand"),
    (frame([], status="settlement"), frame(["2"]), "round_boundary"),
    (frame(["2"]), frame(["2", "A"]), "hand_growth"),
    (frame(["2"]), frame([], status="obscured"), "obscured"),
    (frame(["2"]), frame([], status="settlement"), "settlement"),
    (frame(["2"]), frame([], status="empty"), "empty"),
])
def test_incomplete_and_boundary_frames_never_propose_an_identity(before, after, status):
    result = compare_frames(before, after)
    assert result["status"] == status
    assert "turn" not in result and "player" not in result
