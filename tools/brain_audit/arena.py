#!/usr/bin/env python3
"""Stage 2 Duplicate Deal Arena (200 deals x 2 swapped sides = 400 games per matchup).

Benchmarks:
  1) GreedyHint (simulating WeChat built-in '提示' greedy smallest-beat heuristic)
  2) DouZero-ADP (official kwai/DouZero ADP)
  3) DouZero-ResNet (Vincentzyx v5.7 ADP ResNet)
  4) DouZero-WP (official kwai/DouZero WP)
  5) WP+ResNet Fusion (calibrated WP + ResNet fusion)
"""

from __future__ import annotations

import json
import sys
import time
from pathlib import Path
from typing import Any, Callable

import numpy as np
import torch

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
OFFICIAL_ROOT = PROJECT_ROOT / "tools" / "third_party" / "douzero_official"
RESNET_MANIFEST = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "DouZeroResNet" / "douzero_resnet_manifest.json"
RESNET_CACHE = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\resnet_stage1\vincentzyx_fullauto"
)
CKPT_CACHE = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\douzero_ckpts"
)
OUT_JSON = PROJECT_ROOT / "tools" / "brain_audit" / "arena_400_results.json"

sys.path.insert(0, str(OFFICIAL_ROOT))
sys.path.insert(0, str(PROJECT_ROOT / "tools"))
sys.path.insert(0, str(PROJECT_ROOT / "tests"))

from douzero.dmc.models import model_dict as OFFICIAL_MODEL_DICT  # noqa: E402
from douzero.env.env import deck as OFFICIAL_DECK, get_obs as official_get_obs  # noqa: E402
from douzero.env.game import GameEnv as OfficialGameEnv  # noqa: E402
from export_douzero_weights import ensure_checkpoint  # noqa: E402
from audit_v100_resnet_parity import (  # noqa: E402
    GAME_ENV_BID_INFO,
    GAME_ENV_MULTIPLY_INFO,
    ResNetInfoSetAdapter,
    ensure_fullauto_assets,
    _load_mod,
)


class AgentWrapper:
    def __init__(self, choose_fn: Callable[[Any, list[tuple[str, list[int]]], list[int]], list[int]], stats: dict[str, float]) -> None:
        self.choose_fn = choose_fn
        self.stats = stats
        self.acted_seq_ref: list[tuple[str, list[int]]] = []
        self.three_ref: Any = None
        self.pos = ""

    def bind(self, pos: str, acted_seq_ref: list[tuple[str, list[int]]], three_ref: Any) -> "AgentWrapper":
        self.pos = pos
        self.acted_seq_ref = acted_seq_ref
        self.three_ref = three_ref
        return self

    def act(self, infoset: Any) -> list[int]:
        t0 = time.perf_counter()
        act = self.choose_fn(infoset, self.acted_seq_ref, self.three_ref["cards"])
        dt_ms = (time.perf_counter() - t0) * 1000.0
        self.stats["time_ms"] += dt_ms
        self.stats["steps"] += 1
        self.acted_seq_ref.append((infoset.player_position, list(act)))
        return act


def greedy_hint_choose(infoset: Any, _acted: Any, _three: Any) -> list[int]:
    """Simulate WeChat built-in '提示' greedy script:
    - When leading freely: pick smallest non-bomb move that clears more cards or lowest rank.
    - When following: always pick non-pass smallest legal move (preferring non-bomb), never cooperating or saving.
    """
    actions = infoset.legal_actions
    if len(actions) == 1:
        return actions[0]
    non_pass = [a for a in actions if len(a) > 0]
    if not non_pass:
        return []
    is_free = len(infoset.last_move) == 0
    def _is_bomb(a: list[int]) -> bool:
        return (len(a) == 2 and sorted(a) == [20, 30]) or (len(a) == 4 and len(set(a)) == 1)

    if is_free:
        # Prefer clearing multi-card non-bomb combos first, then smallest rank
        non_pass.sort(key=lambda a: (1 if _is_bomb(a) else 0, -len(a), max(a), sum(a)))
        return non_pass[0]
    else:
        # Follow greedily: non-bomb smallest beat first; only use bomb if no non-bomb beats
        non_pass.sort(key=lambda a: (1 if _is_bomb(a) else 0, max(a), len(a), sum(a)))
        return non_pass[0]


def make_official_chooser(models: dict[str, torch.nn.Module]) -> Callable[..., list[int]]:
    @torch.inference_mode()
    def _choose(infoset: Any, _acted: Any, _three: Any) -> list[int]:
        if len(infoset.legal_actions) == 1:
            return infoset.legal_actions[0]
        obs = official_get_obs(infoset)
        vals = models[infoset.player_position].forward(
            torch.from_numpy(obs["z_batch"]).float(),
            torch.from_numpy(obs["x_batch"]).float(),
            return_value=True,
        )["values"].numpy().reshape(-1)
        return infoset.legal_actions[int(np.argmax(vals))]

    return _choose


def make_resnet_chooser(models: dict[str, torch.nn.Module], _get_obs_resnet: Any) -> Callable[..., list[int]]:
    @torch.inference_mode()
    def _choose(infoset: Any, acted_seq: list[tuple[str, list[int]]], three_cards: list[int]) -> list[int]:
        if len(infoset.legal_actions) == 1:
            return infoset.legal_actions[0]
        role = infoset.player_position
        adapted = ResNetInfoSetAdapter(infoset, acted_seq, three_cards)
        obs = _get_obs_resnet(adapted, role)
        vals = models[role].forward(
            torch.from_numpy(obs["z_batch"]).float(),
            torch.from_numpy(obs["x_batch"]).float(),
            return_value=True,
        )["values"].numpy().reshape(-1)
        return infoset.legal_actions[int(np.argmax(vals))]

    return _choose


def make_fusion_chooser(
    wp_models: dict[str, torch.nn.Module],
    rn_models: dict[str, torch.nn.Module],
    _get_obs_resnet: Any,
    ll_knots: list[list[float]],
    fm_knots: list[list[float]],
    w_resnet: float,
) -> Callable[..., list[int]]:
    ll_q = np.array([k[0] for k in ll_knots], dtype=np.float64)
    ll_p = np.array([k[1] for k in ll_knots], dtype=np.float64)
    fm_q = np.array([k[0] for k in fm_knots], dtype=np.float64)
    fm_p = np.array([k[1] for k in fm_knots], dtype=np.float64)

    @torch.inference_mode()
    def _choose(infoset: Any, acted_seq: list[tuple[str, list[int]]], three_cards: list[int]) -> list[int]:
        if len(infoset.legal_actions) == 1:
            return infoset.legal_actions[0]
        role = infoset.player_position
        off_obs = official_get_obs(infoset)
        wp_q = wp_models[role].forward(
            torch.from_numpy(off_obs["z_batch"]).float(),
            torch.from_numpy(off_obs["x_batch"]).float(),
            return_value=True,
        )["values"].numpy().reshape(-1)
        wp_prob = np.clip((wp_q + 1.0) * 0.5, 0.01, 0.99)

        adapted = ResNetInfoSetAdapter(infoset, acted_seq, three_cards)
        rn_obs = _get_obs_resnet(adapted, role)
        rn_q = rn_models[role].forward(
            torch.from_numpy(rn_obs["z_batch"]).float(),
            torch.from_numpy(rn_obs["x_batch"]).float(),
            return_value=True,
        )["values"].numpy().reshape(-1)
        if role == "landlord":
            rn_prob = np.clip(np.interp(rn_q, ll_q, ll_p), 0.01, 0.99)
        else:
            rn_prob = np.clip(np.interp(rn_q, fm_q, fm_p), 0.01, 0.99)

        fused = (1.0 - w_resnet) * wp_prob + w_resnet * rn_prob
        return infoset.legal_actions[int(np.argmax(fused))]

    return _choose


def play_single_game(
    deal: dict[str, list[int]],
    ll_fn: Callable[..., list[int]],
    fm_fn: Callable[..., list[int]],
    ll_stats: dict[str, float],
    fm_stats: dict[str, float],
) -> tuple[bool, int]:
    """Play 1 game; returns (landlord_won, bomb_num)."""
    acted_seq: list[tuple[str, list[int]]] = []
    three_ref = {"cards": list(deal["three_landlord_cards"])}
    players = {
        "landlord": AgentWrapper(ll_fn, ll_stats).bind("landlord", acted_seq, three_ref),
        "landlord_up": AgentWrapper(fm_fn, fm_stats).bind("landlord_up", acted_seq, three_ref),
        "landlord_down": AgentWrapper(fm_fn, fm_stats).bind("landlord_down", acted_seq, three_ref),
    }
    env = OfficialGameEnv(players)
    env.card_play_init({
        "landlord": list(deal["landlord"]),
        "landlord_up": list(deal["landlord_up"]),
        "landlord_down": list(deal["landlord_down"]),
        "three_landlord_cards": list(deal["three_landlord_cards"]),
    })
    # Keep three_ref updated as env removes played landlord kitty cards
    while not env.game_over:
        three_ref["cards"] = env.three_landlord_cards
        env.step()
    return (env.winner == "landlord"), int(env.bomb_num)


def run_duplicate_matchup(
    deals: list[dict[str, list[int]]],
    name_a: str,
    fn_a: Callable[..., list[int]],
    name_b: str,
    fn_b: Callable[..., list[int]],
) -> dict[str, Any]:
    """200 deals x 2 swapped sides = 400 games."""
    t0 = time.perf_counter()
    a_stats = {"time_ms": 0.0, "steps": 0.0}
    b_stats = {"time_ms": 0.0, "steps": 0.0}
    a_ll_wins = 0
    a_fm_wins = 0
    a_ll_score = 0.0
    a_fm_score = 0.0
    n = len(deals)

    for idx, deal in enumerate(deals, 1):
        # Leg 1: A = Landlord, B = Farmers
        ll_won, bombs = play_single_game(deal, fn_a, fn_b, a_stats, b_stats)
        mult = float(2**bombs)
        if ll_won:
            a_ll_wins += 1
            a_ll_score += 2.0 * mult
        else:
            a_ll_score -= 2.0 * mult

        # Leg 2: B = Landlord, A = Farmers
        ll_won2, bombs2 = play_single_game(deal, fn_b, fn_a, b_stats, a_stats)
        mult2 = float(2**bombs2)
        if not ll_won2:
            a_fm_wins += 1
            a_fm_score += 2.0 * mult2
        else:
            a_fm_score -= 2.0 * mult2

        if idx % 50 == 0:
            cur_wp = (a_ll_wins + a_fm_wins) / (2 * idx) * 100
            print(f"    [{name_a} vs {name_b}] {idx}/{n} 副({2*idx}局) -> {name_a}综合胜率={cur_wp:.1f}%", flush=True)

    elapsed = time.perf_counter() - t0
    games = 2 * n
    a_wins = a_ll_wins + a_fm_wins
    b_wins = games - a_wins
    a_total_adp = (a_ll_score + a_fm_score) / games

    res = {
        "matchup": f"{name_a} vs {name_b}",
        "deals": n,
        "games": games,
        "elapsed_s": round(elapsed, 2),
        "agent_a": {
            "name": name_a,
            "ll_wins": a_ll_wins,
            "ll_wp": round(a_ll_wins / n, 4),
            "ll_avg_score": round(a_ll_score / n, 4),
            "fm_wins": a_fm_wins,
            "fm_wp": round(a_fm_wins / n, 4),
            "fm_avg_score": round(a_fm_score / n, 4),
            "total_wins": a_wins,
            "total_wp": round(a_wins / games, 4),
            "total_avg_score": round(a_total_adp, 4),
            "ms_per_step": round(a_stats["time_ms"] / max(1.0, a_stats["steps"]), 3),
        },
        "agent_b": {
            "name": name_b,
            "ll_wins": n - a_fm_wins,
            "ll_wp": round((n - a_fm_wins) / n, 4),
            "fm_wins": n - a_ll_wins,
            "fm_wp": round((n - a_ll_wins) / n, 4),
            "total_wins": b_wins,
            "total_wp": round(b_wins / games, 4),
            "total_avg_score": round(-a_total_adp, 4),
            "ms_per_step": round(b_stats["time_ms"] / max(1.0, b_stats["steps"]), 3),
        },
    }
    print(
        f"  => {name_a} vs {name_b} (400局): {name_a} 综合 {res['agent_a']['total_wp']*100:.2f}% "
        f"(地主{res['agent_a']['ll_wp']*100:.1f}%/农民{res['agent_a']['fm_wp']*100:.1f}%, 均分{res['agent_a']['total_avg_score']:+.3f}, {res['agent_a']['ms_per_step']:.2f}ms/步) | "
        f"{name_b} 综合 {res['agent_b']['total_wp']*100:.2f}% ({res['agent_b']['ms_per_step']:.2f}ms/步)"
    )
    return res


def main() -> int:
    torch.set_num_threads(4)
    manifest = json.loads(RESNET_MANIFEST.read_text(encoding="utf-8"))
    cal = manifest["calibration"]
    ll_knots = cal["landlord_play_knots"]
    fm_knots = cal["farmer_play_knots"]

    cache_root = ensure_fullauto_assets(RESNET_CACHE, manifest)
    models_mod = _load_mod("fullauto_models_arena", cache_root / "douzero" / "dmc" / "models.py")
    env_mod = _load_mod("fullauto_env_arena", cache_root / "douzero" / "env" / "env.py")
    ResnetModel = models_mod.ResnetModel
    _get_obs_resnet = env_mod._get_obs_resnet

    rn_models: dict[str, torch.nn.Module] = {}
    wp_models: dict[str, torch.nn.Module] = {}
    adp_models: dict[str, torch.nn.Module] = {}
    for role in ("landlord", "landlord_up", "landlord_down"):
        rm = ResnetModel()
        rm.load_state_dict(torch.load(cache_root / "baselines" / "resnet" / f"resnet_{role}.ckpt", map_location="cpu"))
        rm.eval()
        rn_models[role] = rm

        for fam, dst in (("douzero_WP", wp_models), ("douzero_ADP", adp_models)):
            ckpt, _ = ensure_checkpoint(CKPT_CACHE, fam, role)
            om = OFFICIAL_MODEL_DICT[role]()
            sd = torch.load(ckpt, map_location="cpu")
            if hasattr(sd, "state_dict"):
                sd = sd.state_dict()
            om.load_state_dict(sd)
            om.eval()
            dst[role] = om

    # Fixed 200 duplicate deals => 400 games per pair
    rng = np.random.default_rng(20261205)
    base = np.array(OFFICIAL_DECK, dtype=int)
    deals: list[dict[str, list[int]]] = []
    for _ in range(200):
        perm = rng.permutation(base).tolist()
        deals.append({
            "landlord": sorted(perm[:20]),
            "landlord_up": sorted(perm[20:37]),
            "landlord_down": sorted(perm[37:54]),
            "three_landlord_cards": sorted(perm[17:20]),
        })

    agents = {
        "GreedyHint": greedy_hint_choose,
        "DouZero-ADP": make_official_chooser(adp_models),
        "ResNet-ADP(v5.7)": make_resnet_chooser(rn_models, _get_obs_resnet),
        "DouZero-WP": make_official_chooser(wp_models),
        "WP+ResNet(0.35)": make_fusion_chooser(wp_models, rn_models, _get_obs_resnet, ll_knots, fm_knots, 0.35),
        "WP+ResNet(0.50)": make_fusion_chooser(wp_models, rn_models, _get_obs_resnet, ll_knots, fm_knots, 0.50),
    }

    matchups = [
        ("ResNet-ADP(v5.7)", "GreedyHint"),
        ("DouZero-WP", "GreedyHint"),
        ("DouZero-WP", "DouZero-ADP"),
        ("DouZero-WP", "ResNet-ADP(v5.7)"),
        ("WP+ResNet(0.35)", "ResNet-ADP(v5.7)"),
        ("WP+ResNet(0.35)", "DouZero-WP"),
        ("WP+ResNet(0.50)", "ResNet-ADP(v5.7)"),
        ("WP+ResNet(0.50)", "DouZero-WP"),
    ]

    print(f"=== 阶段 2: {len(deals)} 副固定发牌镜像对战 (每组 {len(deals)*2} 局, seed=20261205) ===")
    results = []
    for a, b in matchups:
        results.append(run_duplicate_matchup(deals, a, agents[a], b, agents[b]))

    OUT_JSON.write_text(json.dumps({"seed": 20261205, "deals": len(deals), "results": results}, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"\nSaved arena results to {OUT_JSON}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
