#!/usr/bin/env python3
"""Numerical parity verification between official kwai/DouZero checkpoints and exported DZWT0001 fp16 binaries."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PROJECT_ROOT / "tools"))

from export_douzero_weights import (  # noqa: E402
    DEFAULT_CACHE_DIR,
    DEFAULT_OUT_DIR,
    ensure_checkpoint,
    load_ckpt_state_dict,
    read_exported_model,
)

GOLDEN_PATH = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "douzero_parity_golden.json"

Card2Column = {
    3: 0, 4: 1, 5: 2, 6: 3, 7: 4, 8: 5, 9: 6, 10: 7,
    11: 8, 12: 9, 13: 10, 14: 11, 17: 12,
}


def cards2array(cards: list[int]) -> np.ndarray:
    vec = np.zeros(54, dtype=np.float32)
    if not cards:
        return vec
    counts: dict[int, int] = {}
    for c in cards:
        counts[c] = counts.get(c, 0) + 1
    for c, cnt in counts.items():
        if c < 20:
            col = Card2Column[c]
            for s in range(min(4, cnt)):
                vec[col * 4 + s] = 1.0
        elif c == 20:
            vec[52] = 1.0
        elif c == 30:
            vec[53] = 1.0
    return vec


def one_hot_cards_left(num_left: int, max_cards: int) -> np.ndarray:
    vec = np.zeros(max_cards, dtype=np.float32)
    if 1 <= num_left <= max_cards:
        vec[num_left - 1] = 1.0
    return vec


def one_hot_bomb(bomb_num: int) -> np.ndarray:
    vec = np.zeros(15, dtype=np.float32)
    idx = min(14, max(0, bomb_num))
    vec[idx] = 1.0
    return vec


def encode_action_seq(history_moves: list[list[int]]) -> np.ndarray:
    seq = list(history_moves[-15:])
    if len(seq) < 15:
        seq = [[] for _ in range(15 - len(seq))] + seq
    arr = np.zeros((15, 54), dtype=np.float32)
    for idx, mv in enumerate(seq):
        arr[idx] = cards2array(mv)
    return arr.reshape((5, 162))


def build_obs(
    role: str,
    my_hand: list[int],
    other_hand: list[int],
    played_by_seat: dict[str, list[int]],
    last_move_global: list[int],
    last_move_by_seat: dict[str, list[int]],
    cards_left_by_seat: dict[str, int],
    bomb_num: int,
    history_moves: list[list[int]],
    legal_actions: list[list[int]],
) -> tuple[np.ndarray, np.ndarray]:
    n = len(legal_actions)
    my_v = cards2array(my_hand)
    oth_v = cards2array(other_hand)
    last_v = cards2array(last_move_global)
    bomb_v = one_hot_bomb(bomb_num)
    z = encode_action_seq(history_moves)

    if role == "landlord":
        up_p = cards2array(played_by_seat.get("landlord_up", []))
        dn_p = cards2array(played_by_seat.get("landlord_down", []))
        up_l = one_hot_cards_left(cards_left_by_seat.get("landlord_up", 17), 17)
        dn_l = one_hot_cards_left(cards_left_by_seat.get("landlord_down", 17), 17)
        base = np.concatenate([my_v, oth_v, last_v, up_p, dn_p, up_l, dn_l, bomb_v])
        assert base.shape == (319,)
    elif role in ("landlord_up", "landlord_down"):
        teammate = "landlord_down" if role == "landlord_up" else "landlord_up"
        ll_p = cards2array(played_by_seat.get("landlord", []))
        tm_p = cards2array(played_by_seat.get(teammate, []))
        ll_last = cards2array(last_move_by_seat.get("landlord", []))
        tm_last = cards2array(last_move_by_seat.get(teammate, []))
        ll_l = one_hot_cards_left(cards_left_by_seat.get("landlord", 20), 20)
        tm_l = one_hot_cards_left(cards_left_by_seat.get(teammate, 17), 17)
        base = np.concatenate([my_v, oth_v, ll_p, tm_p, last_v, ll_last, tm_last, ll_l, tm_l, bomb_v])
        assert base.shape == (430,)
    else:
        raise ValueError(f"Unknown role: {role}")

    base_batch = np.repeat(base[np.newaxis, :], n, axis=0)
    act_batch = np.stack([cards2array(a) for a in legal_actions], axis=0)
    x_batch = np.concatenate([base_batch, act_batch], axis=1).astype(np.float32)
    return z.astype(np.float32), x_batch


def sigmoid(v: np.ndarray) -> np.ndarray:
    return np.where(v >= 0, 1.0 / (1.0 + np.exp(-v)), np.exp(v) / (1.0 + np.exp(v)))


def forward_numpy(tensors: dict[str, np.ndarray], z: np.ndarray, x_batch: np.ndarray) -> np.ndarray:
    """Exact NumPy forward matching kwai/DouZero LandlordLstmModel / FarmerLstmModel."""
    w_ih = tensors["lstm.weight_ih_l0"]  # (512, 162)
    w_hh = tensors["lstm.weight_hh_l0"]  # (512, 128)
    b_ih = tensors["lstm.bias_ih_l0"]    # (512,)
    b_hh = tensors["lstm.bias_hh_l0"]    # (512,)

    h = np.zeros(128, dtype=np.float32)
    c = np.zeros(128, dtype=np.float32)
    for t in range(z.shape[0]):
        gates = z[t] @ w_ih.T + b_ih + h @ w_hh.T + b_hh
        i = sigmoid(gates[0:128])
        f = sigmoid(gates[128:256])
        g = np.tanh(gates[256:384])
        o = sigmoid(gates[384:512])
        c = f * c + i * g
        h = o * np.tanh(c)

    lstm_batch = np.repeat(h[np.newaxis, :], x_batch.shape[0], axis=0)
    feat = np.concatenate([lstm_batch, x_batch], axis=1).astype(np.float32)
    for layer_idx in range(1, 7):
        w = tensors[f"dense{layer_idx}.weight"]
        b = tensors[f"dense{layer_idx}.bias"]
        feat = feat @ w.T + b
        if layer_idx < 6:
            feat = np.maximum(feat, 0.0)
    return feat.reshape(-1)


def forward_pytorch(state_dict_ckpt: Path, role: str, z: np.ndarray, x_batch: np.ndarray) -> np.ndarray:
    import torch
    from torch import nn

    x_dim = 373 if role == "landlord" else 484

    class DouZeroNet(nn.Module):
        def __init__(self) -> None:
            super().__init__()
            self.lstm = nn.LSTM(162, 128, batch_first=True)
            self.dense1 = nn.Linear(x_dim + 128, 512)
            self.dense2 = nn.Linear(512, 512)
            self.dense3 = nn.Linear(512, 512)
            self.dense4 = nn.Linear(512, 512)
            self.dense5 = nn.Linear(512, 512)
            self.dense6 = nn.Linear(512, 1)

        def forward(self, z_t: torch.Tensor, x_t: torch.Tensor) -> torch.Tensor:
            lstm_out, _ = self.lstm(z_t)
            feat = torch.cat([lstm_out[:, -1, :], x_t], dim=-1)
            feat = torch.relu(self.dense1(feat))
            feat = torch.relu(self.dense2(feat))
            feat = torch.relu(self.dense3(feat))
            feat = torch.relu(self.dense4(feat))
            feat = torch.relu(self.dense5(feat))
            return self.dense6(feat).squeeze(-1)

    model = DouZeroNet()
    raw = torch.load(str(state_dict_ckpt), map_location="cpu")
    model.load_state_dict(raw)
    model.eval()
    with torch.no_grad():
        z_t = torch.from_numpy(np.repeat(z[np.newaxis, :, :], x_batch.shape[0], axis=0))
        x_t = torch.from_numpy(x_batch)
        return model(z_t, x_t).cpu().numpy()


def generate_scenarios() -> list[dict[str, Any]]:
    """Create 30 diverse realistic DouDizhu scenarios (10 per role)."""
    scenarios: list[dict[str, Any]] = []

    # 10 Landlord scenarios
    ll_specs = [
        ("ll_open_1", [3, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 14, 17, 17, 20, 30, 8, 9],
         [4, 4, 5, 6, 7, 10, 11, 12, 13, 14, 17, 3, 4, 5, 6], {}, [], {}, {"landlord_up": 17, "landlord_down": 17}, 0, [],
         [[3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14], [3, 3], [8, 8], [17, 17], [20, 30], [3], [20]]),
        ("ll_follow_pair", [4, 4, 9, 9, 13, 13, 14, 17, 17, 20], [5, 5, 7, 8, 10, 11, 12, 30],
         {"landlord_up": [6, 6], "landlord_down": [3, 3]}, [6, 6], {"landlord_up": [6, 6], "landlord_down": []},
         {"landlord_up": 12, "landlord_down": 10}, 0, [[3, 3], [6, 6]],
         [[], [9, 9], [13, 13], [17, 17]]),
        ("ll_endgame_singles", [14, 17, 30], [10, 12, 13, 20],
         {"landlord_up": [3, 4, 5, 6, 7, 8, 9], "landlord_down": [3, 3, 4, 4, 5, 5, 6, 6]}, [11],
         {"landlord_up": [11], "landlord_down": []}, {"landlord_up": 2, "landlord_down": 3}, 0, [[8], [11]],
         [[], [14], [17], [30]]),
        ("ll_bomb_choice", [7, 7, 7, 7, 9, 12, 14, 17], [4, 5, 8, 10, 11, 13, 20, 30],
         {"landlord_up": [6, 6, 6, 6], "landlord_down": [3, 3, 3, 5]}, [6, 6, 6, 6],
         {"landlord_up": [6, 6, 6, 6], "landlord_down": []}, {"landlord_up": 4, "landlord_down": 6}, 1, [[6, 6, 6, 6]],
         [[], [7, 7, 7, 7]]),
        ("ll_triple_lead", [5, 5, 5, 8, 9, 9, 12, 12, 14, 17], [6, 7, 10, 11, 13, 17, 20],
         {"landlord_up": [3, 4, 4], "landlord_down": [7, 7, 10, 11]}, [], {},
         {"landlord_up": 7, "landlord_down": 7}, 0, [[4, 4], [], []],
         [[5, 5, 5], [5, 5, 5, 8], [5, 5, 5, 9, 9], [8], [9, 9], [14], [17]]),
        ("ll_straight_follow", [4, 5, 6, 7, 8, 9, 10, 11, 17, 30], [3, 4, 5, 6, 7, 12, 13, 14],
         {"landlord_up": [3, 4, 5, 6, 7], "landlord_down": []}, [3, 4, 5, 6, 7],
         {"landlord_up": [3, 4, 5, 6, 7], "landlord_down": []}, {"landlord_up": 6, "landlord_down": 9}, 0, [[3, 4, 5, 6, 7]],
         [[], [4, 5, 6, 7, 8], [5, 6, 7, 8, 9], [6, 7, 8, 9, 10], [7, 8, 9, 10, 11]]),
        ("ll_rocket_block", [3, 9, 13, 20, 30], [10, 11, 12, 14, 17, 17],
         {"landlord_up": [8, 8, 8, 8], "landlord_down": [4, 5, 6]}, [17, 17],
         {"landlord_up": [17, 17], "landlord_down": []}, {"landlord_up": 1, "landlord_down": 8}, 1, [[8, 8, 8, 8], [17, 17]],
         [[], [20, 30]]),
        ("ll_low_control", [3, 6, 6, 10, 10, 10, 14, 14, 17], [4, 5, 7, 8, 9, 11, 12, 13, 20],
         {"landlord_up": [3, 4, 5], "landlord_down": [7, 8, 9]}, [], {},
         {"landlord_up": 11, "landlord_down": 10}, 0, [[11], [13], [], []],
         [[3], [6, 6], [10, 10, 10, 3], [14, 14], [17]]),
        ("ll_two_cards_left", [13, 17], [10, 12, 14, 17, 20],
         {"landlord_up": [4, 5, 6, 7, 8], "landlord_down": [3, 3, 9, 9]}, [12],
         {"landlord_up": [], "landlord_down": [12]}, {"landlord_up": 5, "landlord_down": 4}, 0, [[12]],
         [[], [13], [17]]),
        ("ll_late_plane", [6, 6, 6, 7, 7, 7, 3, 4, 17], [5, 8, 9, 11, 12, 14, 20],
         {"landlord_up": [10, 10, 13], "landlord_down": [4, 5, 9]}, [], {},
         {"landlord_up": 4, "landlord_down": 3}, 0, [[10, 10], [], []],
         [[6, 6, 6, 7, 7, 7], [6, 6, 6, 7, 7, 7, 3, 4], [3], [4], [17]]),
    ]
    for name, my_h, oth_h, played, last_g, last_d, left_d, bn, hist, acts in ll_specs:
        scenarios.append(
            dict(name=name, role="landlord", my_hand=my_h, other_hand=oth_h,
                 played_by_seat=played, last_move_global=last_g, last_move_by_seat=last_d,
                 cards_left_by_seat=left_d, bomb_num=bn, history_moves=hist, legal_actions=acts)
        )

    # 10 Landlord_up & 10 Landlord_down scenarios
    farmer_roles = ["landlord_up", "landlord_down"]
    for role in farmer_roles:
        teammate = "landlord_down" if role == "landlord_up" else "landlord_up"
        specs = [
            (f"{role}_beat_ten_pair", [3, 6, 7, 8, 12, 12, 14, 17], [5, 9, 10, 11, 13, 13, 17, 20, 30],
             {"landlord": [4, 4, 10, 10], teammate: [5, 6, 7, 8, 9]}, [10, 10],
             {"landlord": [10, 10], teammate: []}, {"landlord": 6, teammate: 4}, 0,
             [[4, 4], [10, 10]], [[], [12, 12]]),
            (f"{role}_yield_teammate_two", [4, 5, 8, 11, 14, 17, 30], [3, 6, 9, 10, 12, 13],
             {"landlord": [7, 8, 9], teammate: [17, 17]}, [17],
             {"landlord": [], teammate: [17]}, {"landlord": 6, teammate: 2}, 0,
             [[13], [17]], [[], [30]]),
            (f"{role}_lead_straight", [5, 6, 7, 8, 9, 10, 12, 14, 17], [3, 4, 8, 11, 13, 20, 30],
             {"landlord": [4, 4, 7], teammate: [3, 3, 6, 6]}, [], {},
             {"landlord": 11, teammate: 9}, 0, [[6, 6], [], []],
             [[5, 6, 7, 8, 9], [5, 6, 7, 8, 9, 10], [12], [14], [17]]),
            (f"{role}_block_landlord_1", [4, 7, 11, 13, 17, 20], [5, 6, 8, 9, 10, 14],
             {"landlord": [12, 13, 14, 17], teammate: [3, 4, 5]}, [12],
             {"landlord": [12], teammate: []}, {"landlord": 1, teammate: 6}, 0,
             [[12]], [[], [13], [17], [20]]),
            (f"{role}_bomb_emergency", [6, 6, 6, 6, 9, 11], [3, 4, 5, 7, 8, 12, 14, 17, 20],
             {"landlord": [10, 10, 13, 13], teammate: [5, 5]}, [13, 13],
             {"landlord": [13, 13], teammate: []}, {"landlord": 2, teammate: 7}, 0,
             [[10, 10], [13, 13]], [[], [6, 6, 6, 6]]),
            (f"{role}_double_straight_lead", [3, 3, 4, 4, 5, 5, 9, 13, 14], [6, 7, 8, 10, 11, 12, 17, 20],
             {"landlord": [7, 8, 10, 11], teammate: [4, 6]}, [], {},
             {"landlord": 10, teammate: 8}, 0, [[8], [], []],
             [[3, 3, 4, 4, 5, 5], [3, 3], [4, 4], [5, 5], [9], [13], [14]]),
            (f"{role}_triple_wing", [7, 7, 7, 3, 4, 12, 12, 17], [5, 6, 8, 9, 10, 11, 14, 20],
             {"landlord": [8, 9, 13], teammate: [4, 5, 6]}, [], {},
             {"landlord": 9, teammate: 5}, 0, [[9], [], []],
             [[7, 7, 7], [7, 7, 7, 3], [7, 7, 7, 4], [7, 7, 7, 12, 12], [12, 12], [17]]),
            (f"{role}_endgame_win", [14, 17], [3, 5, 8, 10, 12, 13, 20],
             {"landlord": [6, 7, 9, 11], teammate: [4, 4, 8, 8]}, [13],
             {"landlord": [13], teammate: []}, {"landlord": 3, teammate: 2}, 0,
             [[13]], [[], [14], [17]]),
            (f"{role}_opening_high_hand", [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 17, 17, 20, 30, 5],
             [3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 14, 17, 17],
             {"landlord": [3, 3], teammate: []}, [3, 3],
             {"landlord": [3, 3], teammate: []}, {"landlord": 18, teammate: 17}, 0,
             [[3, 3]], [[], [5, 5], [17, 17], [20, 30]]),
            (f"{role}_follow_triple_single", [4, 9, 9, 9, 13, 13, 13, 3, 14], [5, 6, 7, 8, 10, 11, 12, 17, 20],
             {"landlord": [8, 8, 8, 5], teammate: []}, [8, 8, 8, 5],
             {"landlord": [8, 8, 8, 5], teammate: []}, {"landlord": 5, teammate: 6}, 0,
             [[8, 8, 8, 5]], [[], [9, 9, 9, 3], [9, 9, 9, 4], [13, 13, 13, 3], [13, 13, 13, 4]]),
        ]
        for name, my_h, oth_h, played, last_g, last_d, left_d, bn, hist, acts in specs:
            scenarios.append(
                dict(name=name, role=role, my_hand=my_h, other_hand=oth_h,
                     played_by_seat=played, last_move_global=last_g, last_move_by_seat=last_d,
                     cards_left_by_seat=left_d, bomb_num=bn, history_moves=hist, legal_actions=acts)
            )
    return scenarios


def main() -> int:
    parser = argparse.ArgumentParser(description="校验 kwai/DouZero 官方 PyTorch 模型与导出 DZWT0001 fp16 二进制数值一致性")
    parser.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR)
    parser.add_argument("--weights-dir", type=Path, default=DEFAULT_OUT_DIR)
    parser.add_argument("--golden-out", type=Path, default=GOLDEN_PATH)
    parser.add_argument("--require-torch", action="store_true")
    parser.add_argument("--max-diff-threshold", type=float, default=1e-2)
    args = parser.parse_args()

    has_torch = False
    try:
        import torch  # noqa: F401
        has_torch = True
    except ImportError:
        if args.require_torch:
            raise RuntimeError("--require-torch specified, but torch is not installed.")

    scenarios = generate_scenarios()
    golden_records: list[dict[str, Any]] = []
    overall_max_diff = 0.0
    total_cases = 0
    top1_matches = 0

    # Cache loaded models
    ckpt_fp32_cache: dict[tuple[str, str], dict[str, np.ndarray]] = {}
    ckpt_path_cache: dict[tuple[str, str], Path] = {}
    bin_cache: dict[tuple[str, str], dict[str, np.ndarray]] = {}

    for family, short_f in [("douzero_WP", "wp"), ("douzero_ADP", "adp")]:
        for role in ("landlord", "landlord_up", "landlord_down"):
            ckpt_path, _ = ensure_checkpoint(args.cache_dir, family, role)
            ckpt_path_cache[(short_f, role)] = ckpt_path
            ckpt_fp32_cache[(short_f, role)] = load_ckpt_state_dict(ckpt_path, require_torch=args.require_torch)
            bin_tensors, _ = read_exported_model(args.weights_dir / f"douzero_{short_f}_{role}.bin")
            bin_cache[(short_f, role)] = bin_tensors

    for sc in scenarios:
        role = sc["role"]
        z, x_batch = build_obs(
            role=role,
            my_hand=sc["my_hand"],
            other_hand=sc["other_hand"],
            played_by_seat=sc["played_by_seat"],
            last_move_global=sc["last_move_global"],
            last_move_by_seat=sc["last_move_by_seat"],
            cards_left_by_seat=sc["cards_left_by_seat"],
            bomb_num=sc["bomb_num"],
            history_moves=sc["history_moves"],
            legal_actions=sc["legal_actions"],
        )

        entry: dict[str, Any] = {
            "name": sc["name"],
            "role": role,
            "candidate_count": len(sc["legal_actions"]),
            "z_5x162": [[round(float(v), 1) for v in row] for row in z],
            "x_batch": [[round(float(v), 1) for v in row] for row in x_batch],
        }

        for short_f in ("wp", "adp"):
            if has_torch:
                ref_vals = forward_pytorch(ckpt_path_cache[(short_f, role)], role, z, x_batch)
            else:
                ref_vals = forward_numpy(ckpt_fp32_cache[(short_f, role)], z, x_batch)
            bin_vals = forward_numpy(bin_cache[(short_f, role)], z, x_batch)

            abs_diff = float(np.max(np.abs(ref_vals - bin_vals)))
            overall_max_diff = max(overall_max_diff, abs_diff)
            ref_top1 = int(np.argmax(ref_vals))
            bin_top1 = int(np.argmax(bin_vals))
            total_cases += 1
            if ref_top1 == bin_top1:
                top1_matches += 1

            if abs_diff >= args.max_diff_threshold:
                raise AssertionError(
                    f"Parity failed for {sc['name']} ({short_f}): max_abs_diff={abs_diff:.6f} >= {args.max_diff_threshold}"
                )
            if ref_top1 != bin_top1:
                raise AssertionError(
                    f"Top-1 mismatch for {sc['name']} ({short_f}): ref={ref_top1} vs bin={bin_top1} "
                    f"(vals={ref_vals.tolist()} vs {bin_vals.tolist()})"
                )

            entry[f"{short_f}_ref_values"] = [round(float(v), 6) for v in ref_vals]
            entry[f"{short_f}_bin_values"] = [round(float(v), 6) for v in bin_vals]
            entry[f"{short_f}_top1_index"] = bin_top1

        golden_records.append(entry)

    args.golden_out.parent.mkdir(parents=True, exist_ok=True)
    golden_payload = {
        "schema_version": 1,
        "engine": "pytorch_vs_dzwt0001_fp16" if has_torch else "fp32_ckpt_vs_dzwt0001_fp16",
        "scenarios_count": len(golden_records),
        "evaluations_count": total_cases,
        "max_abs_diff": overall_max_diff,
        "top1_match_rate": float(top1_matches) / float(max(1, total_cases)),
        "scenarios": golden_records,
    }
    args.golden_out.write_text(json.dumps(golden_payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(
        f"[PARITY PASS] engine={golden_payload['engine']}, scenarios={len(golden_records)} "
        f"(evals={total_cases}), max_abs_diff={overall_max_diff:.6f} (< {args.max_diff_threshold}), "
        f"Top-1 agreement={top1_matches}/{total_cases} ({golden_payload['top1_match_rate']*100:.1f}%)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
