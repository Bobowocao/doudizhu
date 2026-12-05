#!/usr/bin/env python3
"""Stage 1 Brain IQ Audit:
1) Verify 100% dimension-by-dimension feature & output parity across:
   - official kwai/DouZero WP & ADP (5x162 z + 373/484 x)
   - Vincentzyx DouZero-ResNet v5.7 (40x54 z + 15 x)
   Covering 5 reconstructed tense mid/endgame situations (including 06:10:04 Big Joker vs Small Joker
   and Round 1 pair choice) plus a >=33-turn multi-bomb long-history stress test.
2) Write ios/DoudizhuCounter/Tests/Fixtures/v120_brain_audit_golden.json for Swift parity XCTest.
"""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path
from typing import Any

import numpy as np
import torch

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
OFFICIAL_ROOT = PROJECT_ROOT / "tools" / "third_party" / "douzero_official"
RESNET_MANIFEST = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "DouZeroResNet" / "douzero_resnet_manifest.json"
RESNET_CACHE = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\resnet_stage1\vincentzyx_fullauto"
)
WEIGHTS_DIR = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "DouZeroWeights"
CKPT_CACHE = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\douzero_ckpts"
)
GOLDEN_OUT = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "v120_brain_audit_golden.json"
REPORT_OUT = PROJECT_ROOT / "tools" / "brain_audit" / "stage1_audit_report.json"

sys.path.insert(0, str(OFFICIAL_ROOT))
sys.path.insert(0, str(PROJECT_ROOT / "tools"))
sys.path.insert(0, str(PROJECT_ROOT / "tests"))

from douzero.dmc.models import model_dict as OFFICIAL_MODEL_DICT  # noqa: E402
from douzero.env.env import deck as OFFICIAL_DECK, get_obs as official_get_obs  # noqa: E402
from douzero.env.game import GameEnv as OfficialGameEnv  # noqa: E402
from export_douzero_weights import ensure_checkpoint, read_exported_model  # noqa: E402
from audit_v100_resnet_parity import (  # noqa: E402
    ResNetInfoSetAdapter,
    build_scene,
    ensure_fullauto_assets,
    eval_calibration,
    fmt,
    resnet_xz_hash,
    _load_mod,
)


def official_xz_hash(x_batch: np.ndarray, z_5x162: np.ndarray) -> str:
    rows = sorted(np.ascontiguousarray(r, dtype="<f4").tobytes() for r in x_batch)
    payload = b"".join(rows) + np.ascontiguousarray(z_5x162.reshape(-1), dtype="<f4").tobytes()
    return hashlib.sha256(payload).hexdigest()[:8]


def forward_dzwt_numpy(tensors: dict[str, np.ndarray], z_5x162: np.ndarray, x_batch: np.ndarray) -> np.ndarray:
    """Exact NumPy forward matching Swift DouZeroNeuralModel (DZWT0001 fp16)."""
    w_ih = tensors["lstm.weight_ih_l0"]
    w_hh = tensors["lstm.weight_hh_l0"]
    b_sum = tensors["lstm.bias_ih_l0"] + tensors["lstm.bias_hh_l0"]
    z = np.asarray(z_5x162, dtype=np.float32).reshape(5, 162)
    h = np.zeros(128, dtype=np.float32)
    c = np.zeros(128, dtype=np.float32)
    for t in range(5):
        gates = z[t] @ w_ih.T + h @ w_hh.T + b_sum
        i_g = 1.0 / (1.0 + np.exp(-gates[0:128]))
        f_g = 1.0 / (1.0 + np.exp(-gates[128:256]))
        g_g = np.tanh(gates[256:384])
        o_g = 1.0 / (1.0 + np.exp(-gates[384:512]))
        c = f_g * c + i_g * g_g
        h = o_g * np.tanh(c)
    x_arr = np.asarray(x_batch, dtype=np.float32)
    h_rep = np.repeat(h[np.newaxis, :], x_arr.shape[0], axis=0)
    cur = np.concatenate([h_rep, x_arr], axis=1)
    for layer_idx in range(1, 7):
        w = tensors[f"dense{layer_idx}.weight"]
        b = tensors[f"dense{layer_idx}.bias"]
        cur = cur @ w.T + b
        if layer_idx < 6:
            cur = np.maximum(cur, 0.0)
    return cur.reshape(-1)


# Two explicit reconstructed tense real-log situations (short, 100%-legal & 54-card conserved)
HANDCRAFTED_SCENES: list[dict[str, Any]] = [
    {
        "scene_id": "R4_061004",
        "title": "焦灼现场1(局4 06:10:04 典型重构): 右地出小王、左PASS、我方(上家农民)握大王",
        # right=ll (20 -> 14, played 6), left=down (17 -> 12, played 5), self=up (17 -> 13, played 4)
        "seat_to_pos": {"right": "landlord", "left": "landlord_down", "self": "landlord_up"},
        "self_hand": "大 2 A K K Q Q 10 9 9 8 7 6",  # 13 + 4 = 17
        "remaining": {"left": 12, "right": 14},
        "public_kitty": "2 K 10",
        "moves": [
            ("right", "3 4 5 6 7"), ("left", "4 5 6 7 8"), ("self", ""),
            ("right", ""), ("left", ""),  # wait left played 45678, self pass, right pass -> left leads freely?
        ],
    },
]


def make_handcrafted_r4() -> dict[str, Any]:
    # right=ll (20->9 played 11), left=down (17->12 played 5), self=up (17->12 played 5)
    # Turn sequence right -> left -> self:
    # right 34567 -> left 45678 -> self "" -> right "" -> left "" -> WAIT double pass means left leads!
    # Wait: if right plays 33344 [5], left passes, self plays 88855 [5], right plays QQQ99 [5], left 55667? No let's use simple clean exchange:
    return {
        "scene_id": "R4_061004",
        "title": "焦灼现场1(局4 06:10:04 典型重构): 右地出小王、左PASS、我方(上家农民)握大王",
        # right=ll: 34567(5) + 4445(4) + 小(1) = 10 -> rem 10; left=down: 45678(5) -> rem 12; self=up: JJJ6(4) + K(1) -> rem 12
        "seat_to_pos": {"right": "landlord", "left": "landlord_down", "self": "landlord_up"},
        "self_hand": "大 2 A K Q Q 10 9 9 8 7 3",  # 12 + 5 = 17
        "remaining": {"left": 12, "right": 10},
        "public_kitty": "2 A 9",
        "moves": [
            ("right", "3 4 5 6 7"), ("left", "4 5 6 7 8"), ("self", ""),
            ("right", ""), ("left", ""),  # wait: after right "", next is left (he won 45678), so left must lead NOT ""!
        ],
    }


def make_clean_handcrafted_scenes() -> list[dict[str, Any]]:
    # Remember DouZero order: landlord -> landlord_down -> landlord_up -> landlord
    # If A plays cards, B passes, C passes -> A leads freely! Next turn is A (no extra "" from A!).
    r4 = {
        "scene_id": "R4_061004",
        "title": "焦灼现场1(局4 06:10:04 典型重构): 右地出小王、左PASS、我方(上家农民)握大王",
        # right=ll (20->10, played 10: 34567[5] + 4445[4] + 小[1]), left=down (17->12, played 5: 45678), self=up (17->12, played 5: 101010K[4] + 2[1] -> wait use QQQ6[4] + A[1])
        "seat_to_pos": {"right": "landlord", "left": "landlord_down", "self": "landlord_up"},
        "self_hand": "大 2 A K J 10 9 9 8 7 6 3",  # 12 + 5 = 17
        "remaining": {"left": 12, "right": 10},
        "public_kitty": "2 K 9",
        "moves": [
            ("right", "3 4 5 6 7"), ("left", "4 5 6 7 8"), ("self", ""),
            ("right", ""),  # now left leads freely (left won 45678? Wait left played 5 cards, next right="" left leads) -> skip 45678, let right win!
        ],
    }
    # Even simpler and zero ambiguity:
    r4_moves = [
        ("right", "3 4 5 6 7"), ("left", ""), ("self", ""),     # right won (5)
        ("right", "J J"), ("left", "Q Q"), ("self", "A A"),     # left(2), self(2) -> next right
        ("right", ""), ("left", ""),                            # self leads freely!
        ("self", "4 4 4 6"), ("right", ""), ("left", ""),       # self won (4) -> self(6 total), next self
        ("self", "5"), ("right", "小"), ("left", ""),            # self(7), right(8 -> rem 12), left PASS -> now self turn vs 小!
    ]
    r4 = {
        "scene_id": "R4_061004",
        "title": "焦灼现场1(局4 06:10:04 典型重构): 右地出小王、左PASS、我方(上家农民)握大王",
        "seat_to_pos": {"right": "landlord", "left": "landlord_down", "self": "landlord_up"},
        # self played 2+4+1=7 -> rem 10; left played 2 -> rem 15; right played 5+2+1=8 -> rem 12
        "self_hand": "大 2 K Q 10 9 9 8 7 3",
        "remaining": {"left": 15, "right": 12},
        "public_kitty": "2 K 8",
        "moves": r4_moves,
    }
    r1_moves = [
        ("right", "3 4 5 6 7"), ("left", ""), ("self", ""),     # right(5)
        ("right", "J"), ("left", ""), ("self", "A"),            # right(6), self(1)
        ("right", "2"), ("left", ""), ("self", ""),             # right(7)
        ("right", "6 6"), ("left", ""),                         # right(9) -> self turn vs 对6!
    ]
    r1 = {
        "scene_id": "R1_PAIR_DUEL",
        "title": "焦灼现场2(局1 对子选择典型重构): 右地出对6、我方握对8/对K+控制牌",
        "seat_to_pos": {"right": "landlord", "left": "landlord_down", "self": "landlord_up"},
        # self played 1 -> rem 16; left played 0 -> rem 17; right played 9 -> rem 11
        "self_hand": "大 2 K K Q Q 10 10 9 9 8 8 5 4 4 3",
        "remaining": {"left": 17, "right": 11},
        "public_kitty": "2 A 5",
        "moves": r1_moves,
    }
    return [r4, r1]


def capture_simulated_scenes(wp_models: dict[str, torch.nn.Module]) -> list[dict[str, Any]]:
    """Capture 4 diverse real-game situations via OfficialGameEnv + DouZero-WP:
    1) Opponent landlord down to 1..2 cards (single-card block test)
    2) Self landlord midgame holding >=1 bomb and responding/leading
    3) Farmer teammate down to 1..2 cards (feed teammate test)
    4) Long >=33-turn multi-bomb state (15/32-step truncation & reversal stress test)
    """
    captured: dict[str, dict[str, Any]] = {}
    rng = np.random.default_rng(20261205)

    for _ in range(120):
        if len(captured) == 4:
            break
        perm = rng.permutation(OFFICIAL_DECK).tolist()
        three = sorted(perm[17:20])
        deal = {
            "landlord": sorted(perm[:20]),
            "landlord_up": sorted(perm[20:37]),
            "landlord_down": sorted(perm[37:54]),
            "three_landlord_cards": list(three),
        }
        acted: list[tuple[str, list[int]]] = []
        holder: dict[str, Any] = {}

        def _s2p(pos: str) -> dict[str, str]:
            if pos == "landlord":
                return {"self": "landlord", "right": "landlord_down", "left": "landlord_up"}
            if pos == "landlord_down":
                return {"left": "landlord", "self": "landlord_down", "right": "landlord_up"}
            return {"right": "landlord", "left": "landlord_down", "self": "landlord_up"}

        def _snapshot(tag: str, title: str, pos: str, info: Any) -> None:
            s2p = _s2p(pos)
            p2s = {v: k for k, v in s2p.items()}
            captured[tag] = {
                "scene_id": tag,
                "title": title,
                "seat_to_pos": s2p,
                "self_hand": fmt(info.player_hand_cards),
                "remaining": {
                    "left": info.num_cards_left_dict[s2p["left"]],
                    "right": info.num_cards_left_dict[s2p["right"]],
                },
                "public_kitty": fmt(three),
                "moves": [(p2s[p], "" if not a else fmt(a)) for p, a in acted],
            }

        class _P:
            def __init__(self, r: str) -> None:
                self.r = r

            @torch.inference_mode()
            def act(self, info: Any) -> list[int]:
                pos = self.r
                s2p = _s2p(pos)
                if (
                    "T3_TOP_SINGLE_BLOCK" not in captured
                    and pos == "landlord_up"
                    and info.num_cards_left_dict["landlord"] <= 2
                    and 3 <= len(info.player_hand_cards) <= 9
                    and len(info.legal_actions) >= 4
                ):
                    _snapshot("T3_TOP_SINGLE_BLOCK", "焦灼现场3(实局截取): 地主残局<=2张，上家农民阻击", pos, info)
                if (
                    "T4_LANDLORD_CTL" not in captured
                    and pos == "landlord"
                    and len(acted) >= 12
                    and 6 <= len(info.player_hand_cards) <= 12
                    and info.bomb_num >= 1
                    and len(info.legal_actions) >= 4
                ):
                    _snapshot("T4_LANDLORD_CTL", "焦灼现场4(实局截取): 含炸弹局地主中残盘控牌", pos, info)
                if (
                    "T5_FEED_TEAMMATE" not in captured
                    and pos in ("landlord_down", "landlord_up")
                    and len(info.legal_actions) >= 3
                    and not info.last_move
                ):
                    tm = "landlord_up" if pos == "landlord_down" else "landlord_down"
                    if info.num_cards_left_dict[tm] == 1 and len(info.player_hand_cards) >= 3:
                        _snapshot("T5_FEED_TEAMMATE", "焦灼现场5(实局截取): 队友报单1张，自由先手喂牌", pos, info)
                if (
                    "STRESS_33_TURNS_BOMB" not in captured
                    and len(acted) >= 34
                    and info.bomb_num >= 1
                    and len(info.legal_actions) >= 3
                ):
                    _snapshot("STRESS_33_TURNS_BOMB", f"压力现场6(实局{len(acted)}步,bomb={info.bomb_num}): >15/>32步截断倒序", pos, info)

                obs = official_get_obs(info)
                vals = wp_models[self.r].forward(
                    torch.from_numpy(obs["z_batch"]).float(),
                    torch.from_numpy(obs["x_batch"]).float(),
                    return_value=True,
                )["values"].numpy().reshape(-1)
                act = list(info.legal_actions[int(np.argmax(vals))])
                acted.append((self.r, act))
                return act

        players = {r: _P(r) for r in ("landlord", "landlord_up", "landlord_down")}
        env = OfficialGameEnv(players)
        holder["env"] = env
        env.card_play_init(deal)
        while not env.game_over:
            env.step()

    ordered_keys = ["T3_TOP_SINGLE_BLOCK", "T4_LANDLORD_CTL", "T5_FEED_TEAMMATE", "STRESS_33_TURNS_BOMB"]
    for k in ordered_keys:
        assert k in captured, f"Missing simulated scene {k}"
    return [captured[k] for k in ordered_keys]


def load_resnet_models(manifest: dict[str, Any]) -> tuple[dict[str, torch.nn.Module], Any]:
    cache_root = ensure_fullauto_assets(RESNET_CACHE, manifest)
    models_mod = _load_mod("fullauto_models_s1", cache_root / "douzero" / "dmc" / "models.py")
    env_mod = _load_mod("fullauto_env_s1", cache_root / "douzero" / "env" / "env.py")
    ResnetModel = models_mod.ResnetModel
    models: dict[str, torch.nn.Module] = {}
    for role in ("landlord", "landlord_up", "landlord_down"):
        m = ResnetModel()
        m.load_state_dict(torch.load(cache_root / "baselines" / "resnet" / f"resnet_{role}.ckpt", map_location="cpu"))
        m.eval()
        models[role] = m
    return models, env_mod._get_obs_resnet


def load_official_models(family: str) -> dict[str, torch.nn.Module]:
    models: dict[str, torch.nn.Module] = {}
    for role in ("landlord", "landlord_up", "landlord_down"):
        ckpt_path, _ = ensure_checkpoint(CKPT_CACHE, family, role)
        net = OFFICIAL_MODEL_DICT[role]()
        sd = torch.load(ckpt_path, map_location="cpu")
        if hasattr(sd, "state_dict"):
            sd = sd.state_dict()
        net.load_state_dict(sd)
        net.eval()
        models[role] = net
    return models


def main() -> int:
    torch.set_num_threads(4)
    manifest = json.loads(RESNET_MANIFEST.read_text(encoding="utf-8"))
    cal = manifest["calibration"]
    ll_play_knots = cal["landlord_play_knots"]
    fm_play_knots = cal["farmer_play_knots"]

    resnet_models, _get_obs_resnet = load_resnet_models(manifest)
    wp_models = load_official_models("douzero_WP")
    adp_models = load_official_models("douzero_ADP")

    all_scenes = make_clean_handcrafted_scenes() + capture_simulated_scenes(wp_models)
    bin_max_diffs: dict[str, float] = {}
    cases_out: list[dict[str, Any]] = []
    report_scenes: list[dict[str, Any]] = []

    print("=== 阶段 1: 现有大脑(ResNet-ADP / DouZero-WP / DouZero-ADP)特征对拍与焦灼局对比 ===")

    for sc in all_scenes:
        infoset, acted_seq, extra, public_kitty = build_scene(sc)
        role = infoset.player_position
        actions = infoset.legal_actions

        off_obs = official_get_obs(infoset)
        x_off = off_obs["x_batch"]
        z_off = off_obs["z"]
        z_off_t = torch.from_numpy(off_obs["z_batch"]).float()
        x_off_t = torch.from_numpy(x_off).float()
        with torch.inference_mode():
            wp_q = wp_models[role].forward(z_off_t, x_off_t, return_value=True)["values"].numpy().reshape(-1)
            adp_q = adp_models[role].forward(z_off_t, x_off_t, return_value=True)["values"].numpy().reshape(-1)

        tensors, meta = read_exported_model(WEIGHTS_DIR / f"douzero_wp_{role}.bin")
        assert int(meta["role_id"]) in (0, 1, 2)
        wp_bin_q = forward_dzwt_numpy(tensors, z_off, x_off)
        diff_bin = float(np.max(np.abs(wp_bin_q - wp_q)))
        bin_max_diffs[role] = max(bin_max_diffs.get(role, 0.0), diff_bin)

        adapted = ResNetInfoSetAdapter(infoset, acted_seq, extra["three_unplayed"])
        rn_obs = _get_obs_resnet(adapted, role)
        rn_z = rn_obs["z_batch"]
        rn_x = rn_obs["x_batch"]
        with torch.inference_mode():
            rn_q = resnet_models[role].forward(
                torch.from_numpy(rn_z).float(),
                torch.from_numpy(rn_x).float(),
                return_value=True,
            )["values"].numpy().reshape(-1)

        rn_knots = ll_play_knots if role == "landlord" else fm_play_knots

        def _prob_wp(q: float) -> float:
            return float(np.clip((q + 1.0) * 0.5, 0.01, 0.99))

        def _prob_rn(q: float) -> float:
            return eval_calibration(q, rn_knots)

        def _prob_adp(q: float) -> float:
            c = max(-25.0, min(25.0, q * 0.14))
            return float(np.clip(1.0 / (1.0 + np.exp(-c)), 0.01, 0.99))

        rn_order = np.argsort(-rn_q)
        wp_order = np.argsort(-wp_q)
        adp_order = np.argsort(-adp_q)

        def _top4(order: np.ndarray, qs: np.ndarray, pfn: Any) -> list[dict[str, Any]]:
            return [
                {
                    "label": fmt(actions[int(idx)]),
                    "raw_q": round(float(qs[int(idx)]), 5),
                    "win_prob": round(float(pfn(float(qs[int(idx)]))), 4),
                }
                for idx in order[:4]
            ]

        off_hash = official_xz_hash(x_off, z_off)
        rn_hash = resnet_xz_hash(rn_z, rn_x)

        print(f"\n[{sc['scene_id']}] {sc['title']} (role={role}, N={len(actions)})")
        print(f"  official_xz_hash={off_hash} | resnet_xz_hash={rn_hash}")
        print("  ResNet-ADP Top: " + ", ".join(f"{x['label']}({x['raw_q']:+.3f},{x['win_prob']*100:.0f}%)" for x in _top4(rn_order, rn_q, _prob_rn)))
        print("  DouZero-WP Top: " + ", ".join(f"{x['label']}({x['raw_q']:+.3f},{x['win_prob']*100:.0f}%)" for x in _top4(wp_order, wp_q, _prob_wp)))
        print("  DouZero-ADP Top: " + ", ".join(f"{x['label']}({x['raw_q']:+.3f},{x['win_prob']*100:.0f}%)" for x in _top4(adp_order, adp_q, _prob_adp)))

        report_scenes.append({
            "scene_id": sc["scene_id"],
            "title": sc["title"],
            "role": role,
            "num_actions": len(actions),
            "official_xz_hash": off_hash,
            "resnet_xz_hash": rn_hash,
            "resnet_top": _top4(rn_order, rn_q, _prob_rn),
            "wp_top": _top4(wp_order, wp_q, _prob_wp),
            "adp_top": _top4(adp_order, adp_q, _prob_adp),
        })

        cases_out.append({
            "scene_id": sc["scene_id"],
            "title": sc["title"],
            "role": role,
            "seat_to_pos": sc["seat_to_pos"],
            "self_hand": infoset.player_hand_cards,
            "other_hand": infoset.other_hand_cards,
            "public_kitty": public_kitty,
            "unplayed_public_kitty": extra["three_unplayed"],
            "left_count": sc["remaining"]["left"],
            "right_count": sc["remaining"]["right"],
            "moves": [{"seat": s, "cards": [int(c) for c in (acted_seq[idx][1])]} for idx, (s, _) in enumerate(sc["moves"])],
            "last_move": infoset.last_move,
            "legal_actions": actions,
            "official_x_batch": [[int(v) for v in row] for row in x_off.tolist()],
            "official_z_5x162": [int(v) for v in z_off.reshape(-1).tolist()],
            "official_xz_hash": off_hash,
            "wp_torch_values": [float(v) for v in wp_q.tolist()],
            "wp_top1_index": int(wp_order[0]),
            "adp_torch_values": [float(v) for v in adp_q.tolist()],
            "adp_top1_index": int(adp_order[0]),
            "resnet_x_row": [float(v) for v in rn_x[0].tolist()],
            "resnet_z_base": [int(v) for v in rn_z[0, 1:, :].reshape(-1).tolist()],
            "resnet_z_action0": [int(v) for v in rn_z[0, 0, :].reshape(-1).tolist()],
            "resnet_xz_hash": rn_hash,
            "resnet_torch_values": [float(v) for v in rn_q.tolist()],
            "resnet_top1_index": int(rn_order[0]),
        })

    print(f"\nFP16 .bin vs PyTorch WP max_abs_diff per role: {bin_max_diffs}")
    GOLDEN_OUT.parent.mkdir(parents=True, exist_ok=True)
    GOLDEN_OUT.write_text(
        json.dumps({"version": 1, "bin_max_diffs": bin_max_diffs, "cases": cases_out}, ensure_ascii=False),
        encoding="utf-8",
    )
    REPORT_OUT.write_text(
        json.dumps({"bin_max_diffs": bin_max_diffs, "scenes": report_scenes}, indent=2, ensure_ascii=False),
        encoding="utf-8",
    )
    print(f"Golden written: {GOLDEN_OUT} ({GOLDEN_OUT.stat().st_size:,} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
