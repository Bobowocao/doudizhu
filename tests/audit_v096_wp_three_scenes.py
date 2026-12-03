#!/usr/bin/env python3
"""v0.9.6 WP 三现场逐位真伪体检：官方 kwai/DouZero 源码 + 官方 douzero_WP 权重。

做法（零手写 mock）：
1. 用仓库内原样 vendored 的官方源码（tools/third_party/douzero_official，固定 commit）
   构造官方 GameEnv，按真实轮转顺序逐步回放出牌序列（官方 step() 会对每一步做合法性断言）。
2. 由官方 get_obs(infoset) 生成 x_batch / z_batch / legal_actions。
3. 官方 torch 模型（douzero/dmc/models.py + deep_agent._load_model）加载官方 WP ckpt 推理原始 Q 值；
   同时用 NumPy 对 iOS 打包的 DZWT0001(fp16) 权重做前向，得到导出权重误差。
4. 写出 Swift 端逐元素对拍所需的 golden fixture。
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
OFFICIAL_ROOT = PROJECT_ROOT / "tools" / "third_party" / "douzero_official"
sys.path.insert(0, str(OFFICIAL_ROOT))
sys.path.insert(0, str(PROJECT_ROOT / "tools"))
sys.path.insert(0, str(PROJECT_ROOT / "tests"))

from douzero.env.env import DummyAgent, deck as OFFICIAL_DECK, get_obs  # noqa: E402
from douzero.env.game import GameEnv  # noqa: E402
from export_douzero_weights import (  # noqa: E402
    DEFAULT_CACHE_DIR,
    DEFAULT_OUT_DIR,
    ensure_checkpoint,
    load_ckpt_state_dict,
    read_exported_model,
)
from verify_douzero_parity import forward_numpy  # noqa: E402

GOLDEN_PATH = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "v096_wp_three_scene_golden.json"

STR2ENV = {"3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9, "10": 10, "J": 11, "Q": 12,
           "K": 13, "A": 14, "2": 17, "小": 20, "大": 30}
ENV2STR = {v: k for k, v in STR2ENV.items()}

LANDLORD_SEGMENTS = [("my_handcards", 54), ("other_handcards", 54), ("last_action", 54),
                     ("landlord_up_played_cards", 54), ("landlord_down_played_cards", 54),
                     ("landlord_up_num_cards_left", 17), ("landlord_down_num_cards_left", 17),
                     ("bomb_num", 15), ("action", 54)]
FARMER_SEGMENTS = [("my_handcards", 54), ("other_handcards", 54), ("landlord_played_cards", 54),
                   ("teammate_played_cards", 54), ("last_action", 54), ("last_landlord_action", 54),
                   ("last_teammate_action", 54), ("landlord_num_cards_left", 20),
                   ("teammate_num_cards_left", 17), ("bomb_num", 15), ("action", 54)]


def parse(text: str) -> list[int]:
    return sorted(STR2ENV[t] for t in text.split()) if text.strip() else []


def fmt(cards: list[int]) -> str:
    return " ".join(ENV2STR[c] for c in sorted(cards)) if cards else "不出"


def remove_cards(pool: list[int], cards: list[int]) -> list[int]:
    rest = list(pool)
    for c in cards:
        rest.remove(c)
    return rest


# ---- 三个真机现场（座位 self/left/right；iOS 轮转 self -> right -> left -> self）----
# seat_to_pos: 真机座位 -> 官方位置。地主下家=右手边先出(landlord_down)，地主上家=landlord_up。
SCENES = [
    dict(
        scene_id="A",
        title="现场A 局2 15:09:27 我方地主开局自由先手",
        seat_to_pos={"self": "landlord", "right": "landlord_down", "left": "landlord_up"},
        self_hand="小 2 A A K K Q J 10 9 9 9 8 8 7 6 5 5 5 4",
        remaining={"left": 17, "right": 17},
        moves=[],
        ios_device_top3=[("对9", -0.333, 33), ("单8", -0.337, None), ("4-8顺", -0.346, None)],
    ),
    dict(
        scene_id="B",
        title="现场B 局5 15:15:11 我方地主接左家KK（左3/右16）",
        seat_to_pos={"self": "landlord", "right": "landlord_down", "left": "landlord_up"},
        self_hand="2 2 K Q J J J 10 10 9 8 7 7 7 7 6 5 5",
        remaining={"left": 3, "right": 16},
        # 一条与日志完全一致的完整官方合法序列：末 6 手 = 己PASS 右PASS 左99444333 己PASS 右PASS 左KK
        moves=[("self", "8 8"), ("right", ""), ("left", "Q Q"), ("self", ""), ("right", ""),
               ("left", "5"), ("self", ""), ("right", "A"), ("left", "2"), ("self", ""), ("right", ""),
               ("left", "9 9 4 4 4 3 3 3"), ("self", ""), ("right", ""), ("left", "K K")],
        ios_device_top3=[("不出", -0.861, 7), ("对2", -0.864, 7), ("炸弹7", -0.927, 4)],
    ),
    dict(
        scene_id="C",
        title="现场C 局1 15:08:11 左家地主 我方landlord_down 接左家3",
        seat_to_pos={"left": "landlord", "self": "landlord_down", "right": "landlord_up"},
        self_hand="2 A K K K J J 9 9 8 7 7 5 5 3 3 3",
        remaining={"left": 19, "right": 17},
        moves=[("left", "3")],
        ios_device_top3=[("单7", 0.410, 71), ("单A", 0.403, None), ("单8", 0.400, None)],
    ),
]


def xz_hash(x_batch: np.ndarray, z: np.ndarray) -> str:
    """与 iOS DouZeroXZHasher 同构：x 行字节(float32-LE)字典序排序后拼接 ‖ z(float32-LE)，SHA256 取前 8 位。"""
    import hashlib

    rows = sorted(np.ascontiguousarray(r, dtype="<f4").tobytes() for r in x_batch)
    payload = b"".join(rows) + np.ascontiguousarray(z.reshape(-1), dtype="<f4").tobytes()
    return hashlib.sha256(payload).hexdigest()[:8]


def build_official_infoset(scene: dict) -> tuple[object, dict]:
    pos_of = scene["seat_to_pos"]
    seat_of = {v: k for k, v in pos_of.items()}
    self_now = parse(scene["self_hand"])
    played = {"self": [], "left": [], "right": []}
    for seat, cards in scene["moves"]:
        played[seat] += parse(cards)
    remaining_count = {"self": len(self_now), **scene["remaining"]}

    pool = remove_cards(OFFICIAL_DECK, self_now)
    for seat in ("self", "left", "right"):
        pool = remove_cards(pool, played[seat])
    pool.sort()
    # 对手剩余手牌的具体分配不影响我方观测（官方 other_hand_cards 只取并集），按升序切分即可。
    rem = {"self": self_now}
    cursor = 0
    for seat in ("left", "right"):
        n = remaining_count[seat]
        rem[seat] = pool[cursor:cursor + n]
        cursor += n
    assert cursor == len(pool), f"{scene['scene_id']}: 牌数不守恒 pool={len(pool)} used={cursor}"

    initial = {seat: sorted(rem[seat] + played[seat]) for seat in rem}
    ll_seat = seat_of["landlord"]
    assert len(initial[ll_seat]) == 20, f"{scene['scene_id']}: 地主初始手牌应为 20 张"
    card_play_data = {pos_of[seat]: list(initial[seat]) for seat in initial}
    card_play_data["three_landlord_cards"] = list(initial[ll_seat][:3])

    players = {pos: DummyAgent(pos) for pos in ("landlord", "landlord_up", "landlord_down")}
    env = GameEnv(players)
    env.card_play_init(card_play_data)
    for seat, cards in scene["moves"]:
        assert env.acting_player_position == pos_of[seat], (
            f"{scene['scene_id']}: 轮转不符 expect {pos_of[seat]} got {env.acting_player_position}")
        action = parse(cards)
        players[pos_of[seat]].set_action(action)
        env.step()  # 官方 step 内部 assert action in legal_actions
    assert env.acting_player_position == pos_of["self"], f"{scene['scene_id']}: 当前应轮到我方"
    meta = dict(initial=initial, played=played, remaining=rem)
    return env.game_infoset, meta


def official_torch_q(role: str, ckpt: Path, z_batch: np.ndarray, x_batch: np.ndarray) -> np.ndarray | None:
    try:
        import torch
    except ImportError:
        return None
    from douzero.evaluation.deep_agent import _load_model

    model = _load_model(role, str(ckpt))
    with torch.no_grad():
        out = model.forward(torch.from_numpy(z_batch).float(), torch.from_numpy(x_batch).float(),
                            return_value=True)["values"]
    return out.detach().cpu().numpy().reshape(-1).astype(np.float64)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR)
    ap.add_argument("--require-torch", action="store_true")
    ap.add_argument("--write-golden", action="store_true")
    args = ap.parse_args()

    golden_cases = []
    overall_ok = True
    for scene in SCENES:
        infoset, meta = build_official_infoset(scene)
        obs = get_obs(infoset)
        role = obs["position"]
        x_batch = obs["x_batch"]
        z_batch = obs["z_batch"]
        legal = [sorted(a) for a in obs["legal_actions"]]

        ckpt, _ = ensure_checkpoint(args.cache_dir, "douzero_WP", role)
        q_torch = official_torch_q(role, ckpt, z_batch, x_batch)
        if q_torch is None and args.require_torch:
            raise RuntimeError("--require-torch 但未安装 torch")
        q_fp32_np = forward_numpy(load_ckpt_state_dict(ckpt), z_batch[0], x_batch).astype(np.float64)
        bin_tensors, _ = read_exported_model(DEFAULT_OUT_DIR / f"douzero_wp_{role}.bin")
        q_bin = forward_numpy(bin_tensors, z_batch[0], x_batch).astype(np.float64)
        q_ref = q_torch if q_torch is not None else q_fp32_np
        ref_name = "torch(官方models.py)" if q_torch is not None else "numpy-fp32(无torch)"

        diff_bin = float(np.max(np.abs(q_ref - q_bin)))
        diff_np_torch = float(np.max(np.abs(q_torch - q_fp32_np))) if q_torch is not None else float("nan")
        order = np.argsort(-q_ref, kind="stable")
        print(f"\n=== {scene['title']} | role={role} | 合法动作={len(legal)} | 参考={ref_name} ===")
        print(f"    max|官方torch - numpy_fp32| = {diff_np_torch:.7f} ; max|官方 - iOS打包fp16权重| = {diff_bin:.6f} ; xz_hash={xz_hash(x_batch, z_batch[0])}")
        print("    官方 Top5:")
        for r, idx in enumerate(order[:5], 1):
            print(f"      #{r} {fmt(legal[idx]):18s} Q={q_ref[idx]:+.4f}  (iOS权重前向 {q_bin[idx]:+.4f})  (Q+1)/2={(q_ref[idx] + 1) * 50:.1f}%")
        print("    真机 iOS 日志 Top3: " + "; ".join(f"{lab}({sc:+.3f})" for lab, sc, _ in scene["ios_device_top3"]))
        if diff_bin >= 0.001:
            overall_ok = False

        golden_cases.append(dict(
            scene_id=scene["scene_id"],
            title=scene["title"],
            role=role,
            seat_to_pos=scene["seat_to_pos"],
            self_hand=sorted(meta["remaining"]["self"]),
            other_hand=sorted(infoset.other_hand_cards),
            left_count=len(meta["remaining"]["left"]),
            right_count=len(meta["remaining"]["right"]),
            moves=[dict(seat=s, cards=parse(c)) for s, c in scene["moves"]],
            last_move=sorted(infoset.last_move),
            legal_actions=legal,
            segments=[dict(name=n, length=l) for n, l in (LANDLORD_SEGMENTS if role == "landlord" else FARMER_SEGMENTS)],
            x_batch=x_batch.astype(np.int8).tolist(),
            z_5x162=z_batch[0].astype(np.int8).reshape(-1).tolist(),
            xz_hash=xz_hash(x_batch, z_batch[0]),
            ref_values=[float(v) for v in q_ref],
            ref_engine=ref_name,
            bin_numpy_values=[float(v) for v in q_bin],
            ios_device_top3=[dict(label=l, score=s) for l, s, _ in scene["ios_device_top3"]],
        ))

    if args.write_golden:
        GOLDEN_PATH.parent.mkdir(parents=True, exist_ok=True)
        GOLDEN_PATH.write_text(json.dumps(dict(version=1, family="douzero_WP", cases=golden_cases),
                                          ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        print(f"\n[GOLDEN] 已写出 {GOLDEN_PATH.relative_to(PROJECT_ROOT)} ({GOLDEN_PATH.stat().st_size} bytes)")
    print("\n[AUDIT PASS] 官方 vs iOS 打包权重最大误差均 < 0.001" if overall_ok else "\n[AUDIT FAIL] 存在 >= 0.001 的权重误差")
    return 0 if overall_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
