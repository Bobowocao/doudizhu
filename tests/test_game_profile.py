import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.settings import load_settings
from game_profiles.registry import load_profile
from game_profiles.doudizhu import initial_counts as old_initial_counts, normalize_rank


def test_profile_loads_and_sums_54():
    p = load_profile()
    assert p["game_id"] == "doudizhu"
    assert p["total_cards"] == 54
    assert sum(p["initial_counts"].values()) == 54
    assert p["ranks"] == ["大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
    assert p["player_count"] == 3 and p["landlord_cards"] == 20 and p["farmer_cards"] == 17


def test_profile_invalid_sum_raises(tmp_path):
    bad = json.loads(Path(__file__).resolve().parents[1].joinpath(
        "game_profiles", "doudizhu.json").read_text(encoding="utf-8"))
    bad["initial_counts"]["A"] = 5  # 和变成 55
    p = tmp_path / "bad.json"
    p.write_text(json.dumps(bad, ensure_ascii=False), encoding="utf-8")
    with pytest.raises(ValueError):
        load_profile(p)


def test_profile_matches_old_module_no_drift():
    """JSON 与旧的 doudizhu.py 口径一致，防止两处写死牌数漂移。"""
    json_counts = load_profile()["initial_counts"]
    converted = {normalize_rank(k): v for k, v in json_counts.items()}
    assert converted == old_initial_counts()


def test_settings_loads_spec_thresholds():
    s = load_settings()
    assert s.confidence.auto_confirm == 0.90
    assert s.confidence.review == 0.70
    assert "webp" in s.image_formats and "png" in s.image_formats
