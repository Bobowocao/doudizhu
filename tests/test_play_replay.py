import pytest

from tracking.play_replay import FrameObservation, PlayIdentity, PlayReplay


ROUND = "room879382-round1"


def observation(frame, identity, cards=(), *, action="play", region="table", verified=True):
    return FrameObservation(ROUND, frame, region, action, cards, identity, verified)


def test_multi_frame_same_event_and_same_rank_next_turn_are_distinct():
    replay = PlayReplay(ROUND)
    first = PlayIdentity(ROUND, 1, "left")
    second = PlayIdentity(ROUND, 2, "right")
    assert replay.observe(observation("pixel-stamp-1", first, ("K",))).status == "READY"
    assert replay.observe(observation("pixel-stamp-2", first, ("K",))).status == "DUPLICATE"
    assert replay.get_remaining()["K"] == 4
    assert replay.confirm(first).status == "CONFIRMED"
    assert replay.confirm(first).status == "DUPLICATE"
    assert replay.observe(observation("pixel-stamp-3", first, ("K",))).status == "DUPLICATE"
    assert replay.get_remaining()["K"] == 3
    assert replay.observe(observation("pixel-stamp-4", second, ("K",))).status == "READY"
    assert replay.confirm(second).status == "CONFIRMED"
    assert replay.get_remaining()["K"] == 2
    assert [event.event_id for event in replay.get_history()] == [first.event_id, second.event_id]


@pytest.mark.parametrize("region", ["hand", "settlement", "unknown"])
def test_non_table_never_proposes_or_deducts(region):
    replay = PlayReplay(ROUND)
    key = PlayIdentity(ROUND, 1, "self")
    assert replay.observe(observation("frame-1", key, ("2",), region=region)).status == "OBSERVATION_ONLY"
    assert replay.observe(observation("frame-2", key, (), action="empty", region=region)).status == "OBSERVATION_ONLY"
    assert replay.confirm(key).status == "REVIEW"
    assert replay.get_remaining()["2"] == 4 and replay.get_history() == []


def test_pass_and_empty_table_do_not_deduct_or_forget_prior_identity():
    replay = PlayReplay(ROUND)
    played = PlayIdentity(ROUND, 1, "left")
    passed = PlayIdentity(ROUND, 2, "self")
    assert replay.observe(observation("played", played, ("9",))).status == "READY"
    assert replay.confirm(played).status == "CONFIRMED"
    assert replay.observe(observation("pass", passed, action="pass")).status == "PASSED"
    assert replay.confirm(passed).status == "PASSED"
    assert replay.observe(observation("cleared", None, action="empty", verified=False)).status == "NO_PLAY"
    assert replay.observe(observation("old-rank-visible", played, ("9",))).status == "DUPLICATE"
    assert replay.get_remaining()["9"] == 3 and len(replay.get_history()) == 1


def test_incomplete_or_ambiguous_identity_requires_review():
    replay = PlayReplay(ROUND)
    key = PlayIdentity(ROUND, 1, "right")
    for row in (
        observation("unknown", None, ("Q",)),
        observation("uncertain", key, ("Q",), verified=False),
        observation("bad-verified", key, ("Q",), verified="false"),
        observation("", key, ("Q",)),
        observation("malformed-cards", key, "QQ"),
        observation("wrong-round", PlayIdentity("different-round", 1, "right"), ("Q",)),
        observation("bool-turn", PlayIdentity(ROUND, True, "right"), ("Q",)),
        observation("bad-rank", key, ("unknown",)),
        observation("invalid-pass", key, ("Q",), action="pass"),
        FrameObservation("next round", "noncurrent", "table", "play", ("Q",), key, True),
    ):
        assert replay.observe(row).status == "REVIEW"
    assert replay.confirm(key).status == "REVIEW"
    assert replay.get_remaining()["Q"] == 4
    assert replay.observe(observation("now-verified", key, ("Q",))).status == "READY"


@pytest.mark.parametrize("conflict", ["seat", "ranks", "frame_reused"])
def test_conflicting_evidence_freezes_confirmation(conflict):
    replay = PlayReplay(ROUND)
    key = PlayIdentity(ROUND, 1, "self")
    assert replay.observe(observation("frame-a", key, ("J",))).status == "READY"
    other = {
        "seat": observation("frame-b", PlayIdentity(ROUND, 1, "left"), ("J",)),
        "ranks": observation("frame-b", key, ("K",)),
        "frame_reused": observation("frame-a", PlayIdentity(ROUND, 2, "self"), ("J",)),
    }[conflict]
    assert replay.observe(other).status == "CONFLICT"
    assert replay.confirm(key).status == "CONFLICT"
    assert replay.get_remaining()["J"] == replay.get_remaining()["K"] == 4


def test_aliases_and_order_match_same_event():
    replay = PlayReplay(ROUND)
    key = PlayIdentity(ROUND, 1, "self")
    assert replay.observe(observation("one", key, ("BJ", "小王"))).status == "READY"
    assert replay.observe(observation("two", key, ("SJ", "大王"))).status == "DUPLICATE"
    assert replay.confirm(key).status == "CONFIRMED"
    assert replay.get_remaining()["大王"] == replay.get_remaining()["小王"] == 0


def test_counter_rejects_impossible_deduction_atomically():
    replay = PlayReplay(ROUND)
    key = PlayIdentity(ROUND, 1, "self")
    original = replay.get_remaining()
    assert replay.observe(observation("one", key, ("2", "BJ", "BJ"))).status == "READY"
    assert replay.confirm(key).status == "INCONSISTENT"
    assert replay.get_remaining() == original and replay.get_history() == []
