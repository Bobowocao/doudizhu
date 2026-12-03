import sys
from dataclasses import FrozenInstanceError
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from models.card import Card, Rank, RANK_ORDER
from models.game_state import GameState


def test_all_ranks_exist_and_jokers_distinct():
    assert len(Rank) == 15
    assert Rank.BIG_JOKER.value == "大王"
    assert Rank.SMALL_JOKER.value == "小王"
    assert Rank.BIG_JOKER != Rank.SMALL_JOKER
    assert RANK_ORDER[0] == "大王" and RANK_ORDER[-1] == "3"


def test_card_creation_and_comparison():
    a = Card(rank=Rank.ACE)
    assert a.rank == Rank.ACE and a.suit is None
    assert Card(rank=Rank.ACE) == Card(rank=Rank.ACE)
    assert Card(rank=Rank.ACE) != Card(rank=Rank.KING)
    assert Card(rank=Rank.TWO, suit="红桃").suit == "红桃"


def test_card_is_frozen():
    c = Card(rank=Rank.ACE)
    with pytest.raises(FrozenInstanceError):
        c.rank = Rank.KING  # type: ignore[misc]


def test_game_state_defaults():
    s = GameState(session_id="t1")
    assert s.game_id == "doudizhu" and s.status == "ACTIVE"
    assert s.snapshot_version == 0 and s.events == []
