#!/usr/bin/env python3
"""Stage 3/2 calibration: 1,000-deal DouZero ResNet self-play isotonic win-probability calibration."""

from __future__ import annotations

import importlib.util
import json
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch

PROJECT_ROOT = Path(__file__).resolve().parent.parent
OFFICIAL_ROOT = PROJECT_ROOT / "tools" / "third_party" / "douzero_official"
STAGE1_ROOT = Path(r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\resnet_stage1")
FULLAUTO_ROOT = STAGE1_ROOT / "vincentzyx_fullauto"
CKPT_DIR = FULLAUTO_ROOT / "baselines" / "resnet"
DEFAULT_OUT = STAGE1_ROOT / "resnet_calibration.json"

sys.path.insert(0, str(OFFICIAL_ROOT))
from douzero.env.env import deck as OFFICIAL_DECK  # noqa: E402
from douzero.env.game import GameEnv as OfficialGameEnv  # noqa: E402


def _load_module(name: str, file_path: Path) -> Any:
    spec = importlib.util.spec_from_file_location(name, str(file_path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


_fullauto_models = _load_module("fullauto_models_cal", FULLAUTO_ROOT / "douzero" / "dmc" / "models.py")
_fullauto_env = _load_module("fullauto_env_cal", FULLAUTO_ROOT / "douzero" / "env" / "env.py")
ResnetModel = _fullauto_models.ResnetModel
_get_obs_resnet = _fullauto_env._get_obs_resnet

GAME_ENV_BID_INFO = [[1, 0.5, 1], [1, 1, 1], [1, 1, -4], [1, 1, 1]]
GAME_ENV_MULTIPLY_INFO = [1, 1, 1]
ROLES = ("landlord", "landlord_up", "landlord_down")


class InfoSetAdapter:
    def __init__(self, official_infoset: Any, acted_seq: list[tuple[str, list[int]]], three_cards: list[int]) -> None:
        self.player_position = official_infoset.player_position
        self.player_hand_cards = official_infoset.player_hand_cards
        self.num_cards_left_dict = official_infoset.num_cards_left_dict
        self.three_landlord_cards = three_cards
        self.card_play_action_seq = acted_seq
        self.other_hand_cards = official_infoset.other_hand_cards
        self.legal_actions = official_infoset.legal_actions
        self.last_move = official_infoset.last_move
        self.played_cards = official_infoset.played_cards
        self.bomb_num = official_infoset.bomb_num
        self.all_handcards = official_infoset.all_handcards
        self.bid_info = GAME_ENV_BID_INFO
        self.multiply_info = GAME_ENV_MULTIPLY_INFO


def pava_isotonic_knots(xs: np.ndarray, ys: np.ndarray, num_bins: int = 19) -> list[list[float]]:
    """Quantile-binned Pool Adjacent Violators isotonic fit -> strictly monotonic (q, p) knots."""
    order = np.argsort(xs, kind="mergesort")
    xs_s = xs[order]
    ys_s = ys[order]

    # Partition into equal-frequency bins first so knots cover dense regions cleanly
    bins = np.array_split(np.arange(len(xs_s)), num_bins)
    blocks: list[list[float]] = []  # [mean_x, sum_y, count]
    for idx in bins:
        if len(idx) == 0:
            continue
        blocks.append([float(np.mean(xs_s[idx])), float(np.sum(ys_s[idx])), float(len(idx))])

    # Pool Adjacent Violators to enforce non-decreasing probabilities
    changed = True
    while changed:
        changed = False
        i = 0
        while i < len(blocks) - 1:
            p_i = blocks[i][1] / blocks[i][2]
            p_j = blocks[i + 1][1] / blocks[i + 1][2]
            if p_i > p_j:
                w = blocks[i][2] + blocks[i + 1][2]
                mx = (blocks[i][0] * blocks[i][2] + blocks[i + 1][0] * blocks[i + 1][2]) / w
                sy = blocks[i][1] + blocks[i + 1][1]
                blocks[i : i + 2] = [[mx, sy, w]]
                changed = True
            else:
                i += 1

    # Mildly enforce strict monotonicity while staying faithful to empirical isotonic curve
    raw_q = [float(b[0]) for b in blocks]
    raw_p = [float(min(0.99, max(0.01, b[1] / b[2]))) for b in blocks]
    for i in range(1, len(raw_p)):
        if raw_p[i] <= raw_p[i - 1]:
            raw_p[i] = min(0.99, raw_p[i - 1] + 0.002)
        if raw_q[i] <= raw_q[i - 1]:
            raw_q[i] = raw_q[i - 1] + 1e-4

    # Clamp tail knots slightly beyond observed [min, max] for smooth extrapolation
    return [[round(q, 6), round(p, 6)] for q, p in zip(raw_q, raw_p)]


def eval_piecewise(q: np.ndarray, knots: list[list[float]]) -> np.ndarray:
    kq = np.array([k[0] for k in knots], dtype=np.float64)
    kp = np.array([k[1] for k in knots], dtype=np.float64)
    return np.clip(np.interp(q, kq, kp), 0.01, 0.99)


def calibration_metrics(xs: np.ndarray, ys: np.ndarray, knots: list[list[float]], n_bins: int = 10) -> dict[str, float]:
    preds = eval_piecewise(xs, knots)
    brier = float(np.mean((preds - ys) ** 2))
    edges = np.linspace(0.0, 1.0, n_bins + 1)
    ece = 0.0
    for b in range(n_bins):
        lo, hi = edges[b], edges[b + 1]
        mask = (preds >= lo) & (preds <= hi if b == n_bins - 1 else preds < hi)
        if np.any(mask):
            ece += float(np.mean(mask)) * abs(float(np.mean(preds[mask])) - float(np.mean(ys[mask])))
    corr = float(np.corrcoef(xs, ys)[0, 1]) if len(xs) > 2 else 0.0
    return {"brier": round(brier, 5), "ece": round(ece, 5), "pearson_r": round(corr, 4), "n": int(len(xs))}


def main() -> None:
    torch.set_num_threads(4)
    models: dict[str, torch.nn.Module] = {}
    for role in ROLES:
        m = ResnetModel()
        m.load_state_dict(torch.load(CKPT_DIR / f"resnet_{role}.ckpt", map_location="cpu"))
        m.eval()
        models[role] = m

    rng = np.random.default_rng(20261206)
    base = np.array(OFFICIAL_DECK, dtype=int)
    num_deals = 1000

    opening_q: list[float] = []
    opening_y: list[float] = []
    ll_play_q: list[float] = []
    ll_play_y: list[float] = []
    fm_play_q: list[float] = []
    fm_play_y: list[float] = []

    t0 = time.perf_counter()
    ll_wins = 0
    for idx in range(1, num_deals + 1):
        perm = rng.permutation(base).tolist()
        three = sorted(perm[:3])
        deal = {
            "landlord": sorted(perm[:20]),
            "landlord_up": sorted(perm[20:37]),
            "landlord_down": sorted(perm[37:54]),
            "three_landlord_cards": three,
        }
        acted_seq: list[tuple[str, list[int]]] = []
        game_ll_qs: list[float] = []
        game_fm_qs: list[float] = []
        first_ll_q: float | None = None

        class _Driver:
            def __init__(self, role: str, env_box: dict[str, Any]) -> None:
                self.role = role
                self.env_box = env_box

            @torch.inference_mode()
            def act(self, infoset: Any) -> list[int]:
                nonlocal first_ll_q
                adapted = InfoSetAdapter(infoset, acted_seq, self.env_box["env"].three_landlord_cards)
                obs = _get_obs_resnet(adapted, self.role)
                z_b = torch.from_numpy(obs["z_batch"]).float()
                x_b = torch.from_numpy(obs["x_batch"]).float()
                y_pred = models[self.role].forward(z_b, x_b, return_value=True)["values"].numpy().reshape(-1)
                best_idx = int(np.argmax(y_pred))
                best_q = float(y_pred[best_idx])
                act = infoset.legal_actions[best_idx]
                if self.role == "landlord":
                    if first_ll_q is None:
                        first_ll_q = best_q
                    if len(infoset.legal_actions) > 1:
                        game_ll_qs.append(best_q)
                else:
                    if len(infoset.legal_actions) > 1:
                        game_fm_qs.append(best_q)
                acted_seq.append((self.role, list(act)))
                return act

        env_box: dict[str, Any] = {}
        players = {r: _Driver(r, env_box) for r in ROLES}
        env = OfficialGameEnv(players)
        env_box["env"] = env
        env.card_play_init(deal)
        while not env.game_over:
            env.step()

        ll_won = 1.0 if env.winner == "landlord" else 0.0
        ll_wins += int(ll_won)
        if first_ll_q is not None:
            opening_q.append(first_ll_q)
            opening_y.append(ll_won)
        for q in game_ll_qs:
            ll_play_q.append(q)
            ll_play_y.append(ll_won)
        for q in game_fm_qs:
            fm_play_q.append(q)
            fm_play_y.append(1.0 - ll_won)

        if idx % 100 == 0:
            print(
                f"  [Calibrate] {idx}/{num_deals} deals | 地主胜率={ll_wins/idx*100:.1f}% | "
                f"样本: 开局={len(opening_q)}, 地主步={len(ll_play_q)}, 农民步={len(fm_play_q)} | "
                f"{time.perf_counter()-t0:.1f}s",
                flush=True,
            )

    op_q = np.array(opening_q, dtype=np.float64)
    op_y = np.array(opening_y, dtype=np.float64)
    lp_q = np.array(ll_play_q, dtype=np.float64)
    lp_y = np.array(ll_play_y, dtype=np.float64)
    fp_q = np.array(fm_play_q, dtype=np.float64)
    fp_y = np.array(fm_play_y, dtype=np.float64)

    # Holdout validation (first 800 train / last 200 test) for landlord opening calibration
    split = 800
    op_knots_train = pava_isotonic_knots(op_q[:split], op_y[:split], num_bins=15)
    holdout_metrics = calibration_metrics(op_q[split:], op_y[split:], op_knots_train, n_bins=8)

    # Full 1,000-deal fit for deployment
    opening_knots = pava_isotonic_knots(op_q, op_y, num_bins=17)
    landlord_play_knots = pava_isotonic_knots(lp_q, lp_y, num_bins=21)
    farmer_play_knots = pava_isotonic_knots(fp_q, fp_y, num_bins=21)

    full_op_metrics = calibration_metrics(op_q, op_y, opening_knots, n_bins=10)
    full_lp_metrics = calibration_metrics(lp_q, lp_y, landlord_play_knots, n_bins=10)
    full_fp_metrics = calibration_metrics(fp_q, fp_y, farmer_play_knots, n_bins=10)

    print("\n=== 1000 局 ResNet 胜率校准汇总 ===")
    print(f"自对弈地主基础胜率: {ll_wins}/{num_deals} ({ll_wins/num_deals*100:.2f}%)")
    print(f"开局校准 全量: {full_op_metrics} | 800/200留出验证: {holdout_metrics}")
    print(f"地主打牌校准: {full_lp_metrics}")
    print(f"农民打牌校准: {full_fp_metrics}")
    print("\n开局校准节点 (raw_q -> 期望胜率):")
    for q_val, p_val in opening_knots:
        print(f"  q={q_val:+.5f} -> p={p_val*100:5.1f}%")

    out = {
        "deals": num_deals,
        "seed": 20261206,
        "landlord_base_win_rate": ll_wins / num_deals,
        "bid_info": GAME_ENV_BID_INFO,
        "multiply_info": GAME_ENV_MULTIPLY_INFO,
        "metrics": {
            "opening_full": full_op_metrics,
            "opening_holdout_200": holdout_metrics,
            "landlord_play": full_lp_metrics,
            "farmer_play": full_fp_metrics,
        },
        "landlord_opening_knots": opening_knots,
        "landlord_play_knots": landlord_play_knots,
        "farmer_play_knots": farmer_play_knots,
    }
    DEFAULT_OUT.write_text(json.dumps(out, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"\n已写入校准数据: {DEFAULT_OUT}")


if __name__ == "__main__":
    main()
