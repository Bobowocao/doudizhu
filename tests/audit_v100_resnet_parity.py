#!/usr/bin/env python3
"""v1.0.0 DouZero ResNet (Vincentzyx v5.7) 五现场逐位对拍 & 25 组蒙特卡洛校准叫牌验证 + Golden 生成。"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import sys
import urllib.request
from pathlib import Path
from typing import Any

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
OFFICIAL_ROOT = PROJECT_ROOT / "tools" / "third_party" / "douzero_official"
MANIFEST_PATH = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "DouZeroResNet" / "douzero_resnet_manifest.json"
PARITY_GOLDEN_PATH = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "v100_resnet_parity_golden.json"
BIDDING_GOLDEN_PATH = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Tests" / "Fixtures" / "v100_resnet_bidding_mc_golden.json"
DEFAULT_CACHE_DIR = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\resnet_stage1\vincentzyx_fullauto"
)

SOURCE_REPO = "Vincentzyx/DouZero_For_HLDDZ_FullAuto"
SOURCE_COMMIT = "6d20491da216c989d23cf2883498758fb78e9f8d"

sys.path.insert(0, str(OFFICIAL_ROOT))
from douzero.env.env import deck as OFFICIAL_DECK  # noqa: E402
from douzero.env.game import GameEnv as OfficialGameEnv, InfoSet as OfficialInfoSet  # noqa: E402
from douzero.env.move_generator import MovesGener  # noqa: E402

STR2ENV = {
    "3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9, "10": 10,
    "J": 11, "Q": 12, "K": 13, "A": 14, "2": 17, "小": 20, "大": 30,
}
ENV2STR = {v: k for k, v in STR2ENV.items()}
GAME_ENV_BID_INFO = [[1, 0.5, 1], [1, 1, 1], [1, 1, -4], [1, 1, 1]]
GAME_ENV_MULTIPLY_INFO = [1, 1, 1]
MASK64 = (1 << 64) - 1
CALL_T, GRAB_T = 0.55, 0.65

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
    return sorted(STR2ENV[t] for t in text.split()) if text.strip() else []


def fmt(cards: list[int]) -> str:
    return " ".join(ENV2STR[c] for c in sorted(cards)) if cards else "不出"


def remove_cards(pool: list[int], cards: list[int]) -> list[int]:
    rest = list(pool)
    for c in cards:
        rest.remove(c)
    return rest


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


def sample_kitties(hand17: list[int], count: int = 25) -> tuple[str, int, list[int], list[list[int]]]:
    fingerprint = ",".join(str(c) for c in sorted(hand17))
    seed = fnv1a64(fingerprint.encode("utf-8"))
    pool = sorted(OFFICIAL_DECK)
    for c in hand17:
        pool.remove(c)
    assert len(pool) == 37
    rng = SplitMix64(seed)
    kitties: list[list[int]] = []
    for _ in range(count):
        arr = list(pool)
        n = len(arr)
        for i in range(3):
            j = i + rng.next() % (n - i)
            arr[i], arr[j] = arr[j], arr[i]
        kitties.append(sorted(arr[:3]))
    return fingerprint, seed, pool, kitties


def resnet_xz_hash(z_batch: np.ndarray, x_batch: np.ndarray) -> str:
    """与 Swift DouZeroResNetFeatureBuilder.xzHash 完全同构：按行字典序排列 (zRow || xRow) float32-LE。"""
    rows = sorted(
        np.ascontiguousarray(z_batch[i].reshape(-1), dtype="<f4").tobytes()
        + np.ascontiguousarray(x_batch[i].reshape(-1), dtype="<f4").tobytes()
        for i in range(len(z_batch))
    )
    return hashlib.sha256(b"".join(rows)).hexdigest()[:8]


def eval_calibration(raw_q: float, knots: list[list[float]]) -> float:
    kq = np.array([k[0] for k in knots], dtype=np.float64)
    kp = np.array([k[1] for k in knots], dtype=np.float64)
    return float(np.clip(np.interp(raw_q, kq, kp), 0.01, 0.99))


def ensure_fullauto_assets(cache_dir: Path, manifest: dict[str, Any]) -> Path:
    raw_base = f"https://raw.githubusercontent.com/{SOURCE_REPO}/{SOURCE_COMMIT}"
    needed = [
        ("douzero/dmc/models.py", None),
        ("douzero/env/env.py", None),
    ]
    for item in manifest["models"]:
        needed.append((f"baselines/resnet/{item['source_ckpt']}", item["source_ckpt_sha256"]))

    for rel, expected_sha in needed:
        dst = cache_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        if not dst.is_file() or dst.stat().st_size == 0:
            req = urllib.request.Request(f"{raw_base}/{rel}", headers={"User-Agent": "doudizhu-ci-audit/1.0"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                dst.write_bytes(resp.read())
        if expected_sha:
            actual = hashlib.sha256(dst.read_bytes()).hexdigest()
            if actual != expected_sha:
                raise RuntimeError(f"SHA256 mismatch for {dst}: got {actual}, expect {expected_sha}")
    return cache_dir


def _load_mod(name: str, file_path: Path) -> Any:
    spec = importlib.util.spec_from_file_location(name, str(file_path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class ResNetInfoSetAdapter:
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


class DummyDriver:
    def __init__(self) -> None:
        self.action: list[int] = []

    def set_action(self, act: list[int]) -> None:
        self.action = list(act)

    def act(self, _infoset: Any) -> list[int]:
        return list(self.action)


SCENES = [
    dict(
        scene_id="A",
        title="现场A 局2 15:09:27 我方地主开局自由先手",
        seat_to_pos={"self": "landlord", "right": "landlord_down", "left": "landlord_up"},
        self_hand="小 2 A A K K Q J 10 9 9 9 8 8 7 6 5 5 5 4",
        remaining={"left": 17, "right": 17},
        public_kitty="小 A 5",
        moves=[],
    ),
    dict(
        scene_id="B",
        title="现场B 局5 15:15:11 我方地主接左家KK（左3/右16）",
        seat_to_pos={"self": "landlord", "right": "landlord_down", "left": "landlord_up"},
        self_hand="2 2 K Q J J J 10 10 9 8 7 7 7 7 6 5 5",
        remaining={"left": 3, "right": 16},
        public_kitty="2 8 5",
        moves=[
            ("self", "8 8"), ("right", ""), ("left", "Q Q"), ("self", ""), ("right", ""),
            ("left", "5"), ("self", ""), ("right", "A"), ("left", "2"), ("self", ""), ("right", ""),
            ("left", "9 9 4 4 4 3 3 3"), ("self", ""), ("right", ""), ("left", "K K"),
        ],
    ),
    dict(
        scene_id="C",
        title="现场C 局1 15:08:11 左家地主 我方landlord_down 接左家3",
        seat_to_pos={"left": "landlord", "self": "landlord_down", "right": "landlord_up"},
        self_hand="2 A K K K J J 9 9 8 7 7 5 5 3 3 3",
        remaining={"left": 19, "right": 17},
        public_kitty="",
        moves=[("left", "3")],
    ),
    dict(
        scene_id="D",
        title="现场D 我方landlord_up 残局5张跟右家地主1010（含炸弹与明底牌）",
        seat_to_pos={"right": "landlord", "self": "landlord_up", "left": "landlord_down"},
        self_hand="2 K K Q J",
        remaining={"left": 4, "right": 6},
        public_kitty="5 10 A",
        moves=[
            ("right", "3 4 5 6 7 8"), ("left", ""), ("self", ""),
            ("right", "9 9 9 9"), ("left", ""), ("self", ""),
            ("right", "5 5"), ("left", "K K"), ("self", ""),
            ("right", ""), ("left", "4 5 6 7 8"), ("self", ""),
            ("right", ""), ("left", "A A A 3"), ("self", ""),
            ("right", ""), ("left", "J J"), ("self", "Q Q"),
            ("right", ""), ("left", ""), ("self", "6 6 7 7 8 8"),
            ("right", ""), ("left", ""), ("self", "3 3"),
            ("right", ""), ("left", ""), ("self", "4 4"),
            ("right", "10 10"), ("left", ""),
        ],
    ),
    dict(
        scene_id="E",
        title="现场E 我方landlord 残局6张自由先手（左4/右3）",
        seat_to_pos={"self": "landlord", "right": "landlord_down", "left": "landlord_up"},
        self_hand="大 2 A 9 9 5",
        remaining={"left": 4, "right": 3},
        public_kitty="A 9 3",
        moves=[
            ("self", "5 6 7 8 9 10"), ("right", ""), ("left", ""),
            ("self", "J J J 3"), ("right", "Q Q Q 3"), ("left", "A A A 3"),
            ("self", ""), ("right", ""),
            ("left", "5 5 6 6 7 7"), ("self", ""), ("right", ""),
            ("left", "10 10 10"), ("self", ""), ("right", "2 2 2"),
            ("left", ""), ("self", ""),
            ("right", "4 4 4 4"), ("left", ""), ("self", ""),
            ("right", "8 8"), ("left", ""), ("self", ""),
            ("right", "3"), ("left", ""), ("self", "K K K K"),
            ("right", ""), ("left", ""),
        ],
    ),
]


def build_scene(scene: dict[str, Any]) -> tuple[Any, list[tuple[str, list[int]]], dict[str, Any], list[int]]:
    pos_of = scene["seat_to_pos"]
    seat_of = {v: k for k, v in pos_of.items()}
    self_now = parse(scene["self_hand"])
    played = {"self": [], "left": [], "right": []}
    for seat, cards in scene["moves"]:
        played[seat] += parse(cards)
    rem_counts = {"self": len(self_now), **scene["remaining"]}

    pool = remove_cards(OFFICIAL_DECK, self_now)
    for seat in ("self", "left", "right"):
        pool = remove_cards(pool, played[seat])
    pool.sort()

    public_kitty = parse(scene["public_kitty"])
    ll_seat = seat_of["landlord"]
    # If public_kitty is specified and belongs to an opponent landlord, force remaining unplayed kitty cards into landlord's hand
    rem: dict[str, list[int]] = {"self": self_now}
    if public_kitty and ll_seat != "self":
        unplayed_kitty = list(public_kitty)
        for c in played[ll_seat]:
            if c in unplayed_kitty:
                unplayed_kitty.remove(c)
        rem_pool = remove_cards(pool, unplayed_kitty)
        other_seat = "left" if ll_seat == "right" else "right"
        need_ll = rem_counts[ll_seat] - len(unplayed_kitty)
        assert need_ll >= 0
        rem[ll_seat] = sorted(unplayed_kitty + rem_pool[:need_ll])
        rem[other_seat] = sorted(rem_pool[need_ll:need_ll + rem_counts[other_seat]])
        assert len(rem_pool) == need_ll + rem_counts[other_seat]
    else:
        cursor = 0
        for seat in ("left", "right"):
            n = rem_counts[seat]
            rem[seat] = pool[cursor:cursor + n]
            cursor += n
        assert cursor == len(pool)

    initial = {seat: sorted(rem[seat] + played[seat]) for seat in rem}
    assert len(initial[ll_seat]) == 20, f"{scene['scene_id']} landlord initial={len(initial[ll_seat])}"
    for k in public_kitty:
        assert initial[ll_seat].count(k) >= public_kitty.count(k), f"{scene['scene_id']} kitty {k} not in landlord initial!"

    card_play_data = {pos_of[seat]: list(initial[seat]) for seat in initial}
    card_play_data["three_landlord_cards"] = list(public_kitty)

    players = {pos: DummyDriver() for pos in ("landlord", "landlord_up", "landlord_down")}
    env = OfficialGameEnv(players)
    env.card_play_init(card_play_data)

    acted_seq: list[tuple[str, list[int]]] = []
    for seat, cards in scene["moves"]:
        pos = pos_of[seat]
        assert env.acting_player_position == pos, f"{scene['scene_id']} expect {pos}, got {env.acting_player_position}"
        act = parse(cards)
        players[pos].set_action(act)
        acted_seq.append((pos, act))
        env.step()

    assert env.acting_player_position == pos_of["self"], f"{scene['scene_id']} expected self turn"
    return env.game_infoset, acted_seq, dict(played=played, remaining=rem, three_unplayed=list(env.three_landlord_cards)), public_kitty


def tier_from_p(p: float) -> str:
    if p < CALL_T:
        return "不叫"
    if p < GRAB_T:
        return "可叫(不抢)"
    return "必抢"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR)
    ap.add_argument("--require-torch", action="store_true")
    ap.add_argument("--write-golden", action="store_true")
    args = ap.parse_args()

    try:
        import torch
    except ImportError as exc:
        if args.require_torch:
            raise RuntimeError("--require-torch 但未安装 torch") from exc
        print("未安装 torch，跳过脚本")
        return 0

    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    cal = manifest["calibration"]
    opening_knots = cal["landlord_opening_knots"]
    ll_play_knots = cal["landlord_play_knots"]
    fm_play_knots = cal["farmer_play_knots"]

    cache_root = ensure_fullauto_assets(args.cache_dir, manifest)
    models_mod = _load_mod("fullauto_models_audit", cache_root / "douzero" / "dmc" / "models.py")
    env_mod = _load_mod("fullauto_env_audit", cache_root / "douzero" / "env" / "env.py")
    ResnetModel = models_mod.ResnetModel
    _get_obs_resnet = env_mod._get_obs_resnet

    models: dict[str, Any] = {}
    for role in ("landlord", "landlord_up", "landlord_down"):
        m = ResnetModel()
        sd = torch.load(cache_root / "baselines" / "resnet" / f"resnet_{role}.ckpt", map_location="cpu")
        m.load_state_dict(sd)
        m.eval()
        models[role] = m

    parity_cases = []
    print("=== v1.0.0 DouZero ResNet 五现场官方 PyTorch 审计 ===")
    for scene in SCENES:
        infoset, acted_seq, meta, public_kitty = build_scene(scene)
        role = infoset.player_position
        adapted = ResNetInfoSetAdapter(infoset, acted_seq, list(meta["three_unplayed"]))
        obs = _get_obs_resnet(adapted, role)
        z_batch = obs["z_batch"].astype(np.float32)
        x_batch = obs["x_batch"].astype(np.float32)
        legal = [sorted(a) for a in obs["legal_actions"]]
        with torch.inference_mode():
            q_vals = models[role].forward(torch.from_numpy(z_batch), torch.from_numpy(x_batch), return_value=True)["values"]
            q_arr = q_vals.cpu().numpy().reshape(-1).astype(np.float64)

        knots = ll_play_knots if role == "landlord" else fm_play_knots
        order = np.argsort(-q_arr, kind="stable")
        xz = resnet_xz_hash(z_batch, x_batch)
        print(f"\n[{scene['scene_id']}] {scene['title']} | role={role} | 合法动作={len(legal)} | xz_hash={xz}")
        for rank_i, idx in enumerate(order[:5], 1):
            p_cal = eval_calibration(q_arr[idx], knots)
            print(f"    #{rank_i} {fmt(legal[idx]):16s} raw_q={q_arr[idx]:+.5f}  校准胜率={p_cal*100:5.1f}%")

        parity_cases.append(dict(
            scene_id=scene["scene_id"],
            title=scene["title"],
            role=role,
            seat_to_pos=scene["seat_to_pos"],
            self_hand=sorted(meta["remaining"]["self"]),
            other_hand=sorted(infoset.other_hand_cards),
            public_kitty=public_kitty,
            unplayed_public_kitty=sorted(meta["three_unplayed"]),
            left_count=len(meta["remaining"]["left"]),
            right_count=len(meta["remaining"]["right"]),
            moves=[dict(seat=s, cards=parse(c)) for s, c in scene["moves"]],
            last_move=sorted(infoset.last_move),
            legal_actions=legal,
            x_row=x_batch[0].tolist(),
            z_base=z_batch[0, 1:, :].astype(np.int8).reshape(-1).tolist(),
            z_action0=z_batch[0, 0, :].astype(np.int8).tolist(),
            xz_hash=xz,
            torch_values=[round(float(v), 7) for v in q_arr],
            top1_index=int(order[0]),
        ))

    # 7-hand 25-sample Monte Carlo bidding audit
    print("\n=== v1.0.0 DouZero ResNet (landlord) 25组蒙特卡洛叫地主评估表 ===")
    bidding_cases = []
    ll_model = models["landlord"]
    for cid, title, text in HANDS:
        hand17 = parse(text)
        fp, seed, pool, kitties = sample_kitties(hand17, count=25)
        all_z = []
        all_x = []
        slices = []
        cursor = 0
        for kitty in kitties:
            hand20 = sorted(hand17 + kitty)
            outside34 = remove_cards(pool, kitty)
            infoset = OfficialInfoSet("landlord")
            infoset.player_hand_cards = hand20
            infoset.other_hand_cards = sorted(outside34)
            infoset.played_cards = {"landlord": [], "landlord_up": [], "landlord_down": []}
            infoset.last_move = []
            infoset.last_move_dict = {"landlord": [], "landlord_up": [], "landlord_down": []}
            infoset.num_cards_left_dict = {"landlord": 20, "landlord_up": 17, "landlord_down": 17}
            infoset.bomb_num = 0
            infoset.card_play_action_seq = []
            infoset.all_handcards = {"landlord": hand20, "landlord_up": outside34[:17], "landlord_down": outside34[17:]}
            moves = MovesGener(hand20).gen_moves()
            uniq = []
            seen = set()
            for m in moves:
                k = tuple(sorted(m))
                if k not in seen:
                    seen.add(k)
                    uniq.append(sorted(m))
            infoset.legal_actions = uniq
            adapted = ResNetInfoSetAdapter(infoset, [], sorted(kitty))
            obs = _get_obs_resnet(adapted, "landlord")
            zb = obs["z_batch"].astype(np.float32)
            xb = obs["x_batch"].astype(np.float32)
            all_z.append(zb)
            all_x.append(xb)
            slices.append((cursor, cursor + len(zb)))
            cursor += len(zb)

        big_z = np.concatenate(all_z, axis=0)
        big_x = np.concatenate(all_x, axis=0)
        with torch.inference_mode():
            out_q = ll_model.forward(torch.from_numpy(big_z), torch.from_numpy(big_x), return_value=True)["values"].cpu().numpy().reshape(-1)
        sample_raw_q = []
        sample_probs = []
        for s, e in slices:
            qmax = float(np.max(out_q[s:e]))
            p_cal = eval_calibration(qmax, opening_knots)
            sample_raw_q.append(round(qmax, 6))
            sample_probs.append(round(p_cal, 6))
        p_hat = float(np.mean(sample_probs))
        tier = tier_from_p(p_hat)
        print(
            f"[{cid:<14}] {title:<10} p_hat={p_hat*100:5.2f}% ({tier}) | "
            f"raw_q[mean={np.mean(sample_raw_q):+.4f}, min={min(sample_raw_q):+.4f}, max={max(sample_raw_q):+.4f}] | "
            f"total_actions={cursor}"
        )
        bidding_cases.append(dict(
            case_id=cid,
            title=title,
            hand17=hand17,
            fingerprint=fp,
            seed_hex=f"{seed:016x}",
            kitties=kitties,
            sample_raw_q=sample_raw_q,
            sample_win_prob=sample_probs,
            p_hat=round(p_hat, 6),
            tier=tier,
        ))

    if args.write_golden:
        PARITY_GOLDEN_PATH.parent.mkdir(parents=True, exist_ok=True)
        PARITY_GOLDEN_PATH.write_text(
            json.dumps(dict(version=1, source_commit=SOURCE_COMMIT, cases=parity_cases), ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )
        BIDDING_GOLDEN_PATH.write_text(
            json.dumps(dict(version=1, samples=25, cases=bidding_cases), ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )
        print(f"\n[GOLDEN] 写出 {PARITY_GOLDEN_PATH.name} ({PARITY_GOLDEN_PATH.stat().st_size} B)")
        print(f"[GOLDEN] 写出 {BIDDING_GOLDEN_PATH.name} ({BIDDING_GOLDEN_PATH.stat().st_size} B)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
