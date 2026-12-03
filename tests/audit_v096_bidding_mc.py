#!/usr/bin/env python3
"""v0.9.6 真 WP 蒙特卡洛叫地主：官方 kwai/DouZero 参考实现 + Swift 对拍 golden。

与 iOS DouZeroBiddingMonteCarloEvaluator 完全同构：
- 指纹 = 17 张起手牌 env 码升序以逗号拼接；种子 = FNV-1a-64(指纹 UTF-8)；
- PRNG = SplitMix64；未知牌池 = 整副牌(env 码升序) 去掉起手 17 张 = 37 张；
- 每组：拷贝牌池，对前 3 位做部分 Fisher-Yates（j = i + next() % (n - i)），取前 3 张为模拟底牌；共 25 组，单一随机流；
- 每组：20 张地主手牌、外边 34 张、左右 17/17、z 全零，官方 get_obs 编码，官方 WP landlord 模型取全部合法先手动作最大 Q；
- 单组胜率 = clamp((Qmax+1)/2, 0, 1)；p_hat = 25 组算术平均；档位：<55% 不叫，55%~65% 可叫(不抢)，>=65% 必抢。
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PROJECT_ROOT / "tools" / "third_party" / "douzero_official"))
sys.path.insert(0, str(PROJECT_ROOT / "tools"))
sys.path.insert(0, str(PROJECT_ROOT / "tests"))

from douzero.env.env import deck as OFFICIAL_DECK, get_obs  # noqa: E402
from douzero.env.game import InfoSet  # noqa: E402
from douzero.env.move_generator import MovesGener  # noqa: E402
from export_douzero_weights import DEFAULT_CACHE_DIR, DEFAULT_OUT_DIR, ensure_checkpoint, load_ckpt_state_dict, read_exported_model  # noqa: E402
from verify_douzero_parity import forward_numpy  # noqa: E402

GOLDEN_PATH = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "v096_bidding_mc_golden.json"
MASK64 = (1 << 64) - 1
SAMPLES = 25
CALL_T, GRAB_T = 0.55, 0.65

STR2ENV = {"3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9, "10": 10, "J": 11, "Q": 12,
           "K": 13, "A": 14, "2": 17, "小": 20, "大": 30}
ENV2STR = {v: k for k, v in STR2ENV.items()}

HANDS = [
    ("round2", "局2 起手", "小 2 A K K Q J 10 9 9 9 8 7 6 5 5 4"),
    ("round3", "局3 起手", "2 2 2 A K Q J J 10 10 10 9 7 7 5 4 4"),
    ("round5", "局5 起手", "小 2 K Q J J J 10 9 8 7 7 7 7 6 5 4"),
    ("v090_borderline", "V090 临界牌", "2 2 A A K Q Q J 10 10 9 8 7 6 5 4 3"),
    ("v092_weak", "V092 弱牌", "2 A K Q J J 10 10 9 8 7 6 5 4 3 3 6"),
    ("v092_mediocre", "V092 平庸牌", "2 A A K K Q 10 9 8 7 6 5 4 4 3 8 Q"),
    ("v092_strong", "V092 强牌", "大 小 2 2 A A K Q J 10 10 10 10 9 8 7 6"),
]


def parse(text: str) -> list[int]:
    return sorted(STR2ENV[t] for t in text.split())


def fmt(cards: list[int]) -> str:
    return " ".join(ENV2STR[c] for c in sorted(cards)) if cards else "-"


def fnv1a64(data: bytes) -> int:
    h = 0xCBF29CE484222325
    for b in data:
        h ^= b
        h = (h * 0x100000001B3) & MASK64
    return h


class SplitMix64:
    def __init__(self, seed: int) -> None:
        self.state = seed & MASK64

    def next(self) -> int:
        self.state = (self.state + 0x9E3779B97F4A7C15) & MASK64
        z = self.state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
        return z ^ (z >> 31)


def sample_kitties(hand17: list[int]) -> tuple[str, int, list[int], list[list[int]]]:
    fingerprint = ",".join(str(c) for c in sorted(hand17))
    seed = fnv1a64(fingerprint.encode("utf-8"))
    pool = sorted(OFFICIAL_DECK)
    for c in hand17:
        pool.remove(c)
    assert len(pool) == 37
    rng = SplitMix64(seed)
    kitties = []
    for _ in range(SAMPLES):
        arr = list(pool)
        n = len(arr)
        for i in range(3):
            j = i + rng.next() % (n - i)
            arr[i], arr[j] = arr[j], arr[i]
        kitties.append(sorted(arr[:3]))
    return fingerprint, seed, pool, kitties


def opening_obs(hand20: list[int], outside34: list[int]) -> dict:
    infoset = InfoSet("landlord")
    infoset.player_hand_cards = sorted(hand20)
    infoset.other_hand_cards = sorted(outside34)
    infoset.played_cards = {"landlord": [], "landlord_up": [], "landlord_down": []}
    infoset.last_move = []
    infoset.last_move_dict = {"landlord": [], "landlord_up": [], "landlord_down": []}
    infoset.num_cards_left_dict = {"landlord": 20, "landlord_up": 17, "landlord_down": 17}
    infoset.bomb_num = 0
    infoset.card_play_action_seq = []
    moves = MovesGener(sorted(hand20)).gen_moves()
    uniq = []
    seen = set()
    for m in moves:
        k = tuple(sorted(m))
        if k not in seen:
            seen.add(k)
            uniq.append(sorted(m))
    infoset.legal_actions = uniq
    return get_obs(infoset)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR)
    ap.add_argument("--require-torch", action="store_true")
    ap.add_argument("--write-golden", action="store_true")
    args = ap.parse_args()

    ckpt, _ = ensure_checkpoint(args.cache_dir, "douzero_WP", "landlord")
    try:
        import torch
        from douzero.evaluation.deep_agent import _load_model
        model = _load_model("landlord", str(ckpt))
        ref_name = "torch(官方models.py)"

        def ref_forward(z: np.ndarray, x: np.ndarray) -> np.ndarray:
            with torch.no_grad():
                zb = torch.from_numpy(np.repeat(z[np.newaxis], x.shape[0], axis=0)).float()
                return model.forward(zb, torch.from_numpy(x).float(), return_value=True)["values"].numpy().reshape(-1)
    except ImportError:
        if args.require_torch:
            raise
        sd = load_ckpt_state_dict(ckpt)
        ref_name = "numpy-fp32(无torch)"

        def ref_forward(z: np.ndarray, x: np.ndarray) -> np.ndarray:
            return forward_numpy(sd, z, x)

    bin_t, _ = read_exported_model(DEFAULT_OUT_DIR / "douzero_wp_landlord.bin")
    cases = []
    print(f"参考引擎: {ref_name} ; 每手 {SAMPLES} 组模拟底牌 ; 档位 <{CALL_T:.0%} 不叫 / <{GRAB_T:.0%} 可叫(不抢) / 其余 必抢")
    for case_id, title, text in HANDS:
        hand17 = parse(text)
        assert len(hand17) == 17, case_id
        fingerprint, seed, pool, kitties = sample_kitties(hand17)
        ps_ref, ps_bin, best_moves, legal_counts = [], [], [], []
        for kitty in kitties:
            hand20 = sorted(hand17 + kitty)
            outside = list(pool)
            for c in kitty:
                outside.remove(c)
            obs = opening_obs(hand20, outside)
            z = obs["z_batch"][0]
            x = obs["x_batch"]
            q_ref = ref_forward(z, x)
            q_bin = forward_numpy(bin_t, z, x)
            i_best = int(np.argmax(q_ref))
            ps_ref.append(float(np.clip((q_ref.max() + 1.0) / 2.0, 0.0, 1.0)))
            ps_bin.append(float(np.clip((q_bin.max() + 1.0) / 2.0, 0.0, 1.0)))
            best_moves.append(obs["legal_actions"][i_best])
            legal_counts.append(len(obs["legal_actions"]))
        p_ref = float(np.mean(ps_ref))
        p_bin = float(np.mean(ps_bin))
        tier = "不叫" if p_ref < CALL_T else ("可叫(不抢)" if p_ref < GRAB_T else "必抢")
        print(f"[{case_id}] {title} [{fmt(hand17)}] seed=0x{seed:016x}")
        print(f"    p_hat(官方)={p_ref * 100:.2f}%  p_hat(iOS fp16权重)={p_bin * 100:.2f}%  min={min(ps_ref) * 100:.1f}% max={max(ps_ref) * 100:.1f}%  -> {tier}")
        print(f"    前3组底牌: {[fmt(k) for k in kitties[:3]]}  合法先手数范围={min(legal_counts)}~{max(legal_counts)}")
        cases.append(dict(case_id=case_id, title=title, hand17=hand17, fingerprint=fingerprint,
                          seed_hex=f"{seed:016x}", kitties=kitties, sample_win_ref=ps_ref,
                          sample_win_bin=ps_bin, p_hat_ref=p_ref, p_hat_bin=p_bin, tier=tier))

    if args.write_golden:
        GOLDEN_PATH.write_text(json.dumps(dict(version=1, samples=SAMPLES, ref_engine=ref_name,
                                               call_threshold=CALL_T, grab_threshold=GRAB_T, cases=cases),
                                          ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        print(f"[GOLDEN] {GOLDEN_PATH.relative_to(PROJECT_ROOT)} ({GOLDEN_PATH.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
