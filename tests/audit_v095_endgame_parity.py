#!/usr/bin/env python3
"""Bit-exact Python audit & golden fixture generator for v0.9.5 Scene 1 (08:20:23) and Scene 2 (08:19:26)."""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path
from typing import Any

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PROJECT_ROOT / "tools"))
sys.path.insert(0, str(PROJECT_ROOT / "tests"))

from export_douzero_weights import DEFAULT_OUT_DIR, read_exported_model  # noqa: E402
from verify_douzero_parity import build_obs, forward_numpy  # noqa: E402

OUT_GOLDEN = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "v095_endgame_audit_golden.json"


def _win_pct(family: str, raw: float) -> int:
    if family == "wp":
        prob = min(0.99, max(0.01, (raw + 1.0) * 0.5))
    else:
        clamped = max(-25.0, min(25.0, raw * 0.14))
        prob = min(0.99, max(0.01, 1.0 / (1.0 + math.exp(-clamped))))
    return int(round(prob * 100.0))


def _eval_case(
    *,
    case_id: str,
    title: str,
    family: str,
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
    action_labels: list[str],
) -> dict[str, Any]:
    tensors, _ = read_exported_model(DEFAULT_OUT_DIR / f"douzero_{family}_{role}.bin")
    z, x_batch = build_obs(
        role=role,
        my_hand=my_hand,
        other_hand=other_hand,
        played_by_seat=played_by_seat,
        last_move_global=last_move_global,
        last_move_by_seat=last_move_by_seat,
        cards_left_by_seat=cards_left_by_seat,
        bomb_num=bomb_num,
        history_moves=history_moves,
        legal_actions=legal_actions,
    )
    vals = forward_numpy(tensors, z, x_batch)
    order = np.argsort(-vals)
    ranked = [
        {
            "index": int(idx),
            "label": action_labels[int(idx)],
            "cards": legal_actions[int(idx)],
            "raw_score": round(float(vals[int(idx)]), 6),
            "win_percent": _win_pct(family, float(vals[int(idx)])),
        }
        for idx in order
    ]
    return {
        "case_id": case_id,
        "title": title,
        "family": family,
        "role": role,
        "my_hand": my_hand,
        "other_hand": other_hand,
        "played_by_seat": played_by_seat,
        "last_move_global": last_move_global,
        "last_move_by_seat": last_move_by_seat,
        "cards_left_by_seat": cards_left_by_seat,
        "bomb_num": bomb_num,
        "history_moves": history_moves,
        "legal_actions": legal_actions,
        "action_labels": action_labels,
        "z_5x162": [[round(float(v), 1) for v in row] for row in z],
        "x_batch": [[round(float(v), 1) for v in row] for row in x_batch],
        "ref_values": [round(float(v), 6) for v in vals],
        "top3": ranked[:3],
    }


def main() -> int:
    deck = [r for r in range(3, 15) for _ in range(4)] + [17] * 4 + [20, 30]

    # Scene 1 (局4 08:20:23): 农民自由先手 [10, 10, 3, 3, 3]
    s1_hand = [3, 3, 3, 10, 10]
    s1_actions = [[3], [10], [3, 3], [10, 10], [3, 3, 3], [3, 3, 3, 10], [3, 3, 3, 10, 10]]
    s1_labels = ["单3", "单10", "对3", "对10", "三3", "333带10", "三3带对10"]
    s1_other = [4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 17, 17, 20]
    s1_rem = deck.copy()
    for c in s1_hand + s1_other:
        s1_rem.remove(c)
    s1_ll_played = s1_rem[:12]  # 20 - 8 = 12
    s1_tm_played = s1_rem[12:24]  # 17 - 5 = 12

    cases: list[dict[str, Any]] = []
    for fam in ("wp", "adp"):
        cases.append(
            _eval_case(
                case_id=f"scene1_farmer_down_{fam}",
                title="现场1(局4 08:20:23): 农民[10 10 3 3 3]自由先手 (landlord_down)",
                family=fam,
                role="landlord_down",
                my_hand=s1_hand,
                other_hand=s1_other,
                played_by_seat={"landlord": s1_ll_played, "landlord_up": s1_tm_played},
                last_move_global=[],
                last_move_by_seat={"landlord": [], "landlord_up": []},
                cards_left_by_seat={"landlord": 8, "landlord_up": 5},
                bomb_num=0,
                history_moves=[[14, 14], [], []],
                legal_actions=s1_actions,
                action_labels=s1_labels,
            )
        )
    cases.append(
        _eval_case(
            case_id="scene1_farmer_up_adp",
            title="现场1(局4 08:20:23): 农民[10 10 3 3 3]自由先手 (landlord_up ADP模型拆牌对照)",
            family="adp",
            role="landlord_up",
            my_hand=s1_hand,
            other_hand=s1_other,
            played_by_seat={"landlord": s1_ll_played, "landlord_down": s1_tm_played},
            last_move_global=[],
            last_move_by_seat={"landlord": [], "landlord_down": []},
            cards_left_by_seat={"landlord": 8, "landlord_down": 5},
            bomb_num=0,
            history_moves=[[14, 14], [], []],
            legal_actions=s1_actions,
            action_labels=s1_labels,
        )
    )

    # Scene 2 (局3 08:19:26): 地主 [大 2 A A A A Q J]，左家农民(landlord_up)剩2张打出 [3, 11, 11, 11]
    s2_hand = [11, 12, 14, 14, 14, 14, 17, 30]
    s2_other = [4, 4, 8, 8, 10, 10, 13, 13, 17, 17]  # 10 cards left (up=2, down=8)
    s2_rem = deck.copy()
    for c in s2_hand + s2_other:
        s2_rem.remove(c)
    s2_up_played = [3, 11, 11, 11]
    for c in s2_up_played:
        s2_rem.remove(c)
    s2_up_played += s2_rem[:11]  # total 15 played -> 2 left
    s2_dn_played = s2_rem[11:20]  # total 9 played -> 8 left
    s2_actions = [[], [14, 14, 14, 14], [14, 14, 14, 11], [14, 14, 14, 12], [14, 14, 14, 17], [14, 14, 14, 30]]
    s2_labels = ["不出", "炸弹A", "AAA带J", "AAA带Q", "AAA带2", "AAA带大王"]

    for fam in ("wp", "adp"):
        cases.append(
            _eval_case(
                case_id=f"scene2_landlord_left2_{fam}",
                title="现场2(局3 08:19:26): 地主[大 2 AAAA Q J]对左家剩2张出JJJ3",
                family=fam,
                role="landlord",
                my_hand=s2_hand,
                other_hand=s2_other,
                played_by_seat={"landlord_up": s2_up_played, "landlord_down": s2_dn_played},
                last_move_global=[3, 11, 11, 11],
                last_move_by_seat={"landlord_up": [3, 11, 11, 11], "landlord_down": []},
                cards_left_by_seat={"landlord_up": 2, "landlord_down": 8},
                bomb_num=0,
                history_moves=[[5, 5, 5, 6], [], [], [13, 13], [], [3, 11, 11, 11]],
                legal_actions=s2_actions,
                action_labels=s2_labels,
            )
        )

    OUT_GOLDEN.parent.mkdir(parents=True, exist_ok=True)
    OUT_GOLDEN.write_text(json.dumps({"cases": cases}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    for c in cases:
        top3_str = " | ".join(f"#{i+1}:{m['label']}({m['raw_score']:.3f},{m['win_percent']}%)" for i, m in enumerate(c["top3"]))
        print(f"[{c['case_id']}] {c['title']}\n  Python Raw Top3 -> {top3_str}")
    print(f"[SAVED] {OUT_GOLDEN}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
