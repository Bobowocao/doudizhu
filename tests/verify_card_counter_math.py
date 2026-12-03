#!/usr/bin/env python3
"""
斗地主智能记牌器核心数学引擎 & 10,000局深度对抗实验套件
零第三方依赖，直接 python verify_card_counter_math.py 运行
"""
from __future__ import annotations
import random
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

RANKS = ["大", "小", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
RANK_IDX = {r: i for i, r in enumerate(RANKS)}
# 牌力值：3=0 .. A=11, 2=12, 小=13, 大=14
POWER = [14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]
DECK = (1, 1, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4)


def vec_from_ranks(cards: List[str]) -> Tuple[int, ...]:
    v = [0] * 15
    for c in cards:
        v[RANK_IDX[c]] += 1
    return tuple(v)


def vec_add(a: Tuple[int, ...], b: Tuple[int, ...]) -> Tuple[int, ...]:
    return tuple(x + y for x, y in zip(a, b))


def vec_sub(a: Tuple[int, ...], b: Tuple[int, ...]) -> Tuple[int, ...]:
    return tuple(x - y for x, y in zip(a, b))


def vec_le(a: Tuple[int, ...], b: Tuple[int, ...]) -> bool:
    return all(x <= y for x, y in zip(a, b))


def vec_sum(a: Tuple[int, ...]) -> int:
    return sum(a)


# ---------------- 第三层：斗地主合法牌型代数 & 压牌偏序 ----------------

@dataclass(frozen=True)
class MoveSignature:
    kind: str       # single, pair, triple, triple_1, triple_2, bomb, rocket, straight, double_straight, airplane, four_2
    main_power: int # 主牌力（用于同牌型比较）
    length: int     # 总张数


def classify_move(v: Tuple[int, ...]) -> Optional[MoveSignature]:
    """严格判定向量 v 是否为斗地主合法牌型，不合法返回 None"""
    n = sum(v)
    if n == 0:
        return None
    if n == 2 and v[0] == 1 and v[1] == 1:
        return MoveSignature("rocket", 100, 2)

    nonzero = [(i, c) for i, c in enumerate(v) if c > 0]
    counts = sorted([c for _, c in nonzero], reverse=True)

    if n == 1:
        return MoveSignature("single", POWER[nonzero[0][0]], 1)
    if n == 2:
        if counts == [2]:
            return MoveSignature("pair", POWER[nonzero[0][0]], 2)
        return None
    if n == 3:
        if counts == [3]:
            return MoveSignature("triple", POWER[nonzero[0][0]], 3)
        return None
    if n == 4:
        if counts == [4]:
            return MoveSignature("bomb", POWER[nonzero[0][0]], 4)
        if counts == [3, 1]:
            main_i = next(i for i, c in nonzero if c == 3)
            return MoveSignature("triple_1", POWER[main_i], 4)
        return None
    if n == 5 and counts == [3, 2]:
        main_i = next(i for i, c in nonzero if c == 3)
        return MoveSignature("triple_2", POWER[main_i], 5)

    # 顺子 (>=5张，不能含2/小王/大王，即索引必须 >= 3)
    if n >= 5 and all(c == 1 for _, c in nonzero):
        idxs = [i for i, _ in nonzero]
        if min(idxs) >= 3 and idxs[-1] - idxs[0] == n - 1:
            return MoveSignature("straight", POWER[idxs[0]], n)

    # 连对 (>=3对，索引 >= 3)
    if n >= 6 and n % 2 == 0 and all(c == 2 for _, c in nonzero):
        idxs = [i for i, _ in nonzero]
        k = n // 2
        if min(idxs) >= 3 and idxs[-1] - idxs[0] == k - 1:
            return MoveSignature("double_straight", POWER[idxs[0]], n)

    # 四带二单 (6) / 四带二对 (8)
    if n == 6 and (counts == [4, 1, 1] or counts == [4, 2]):
        main_i = next(i for i, c in nonzero if c == 4)
        return MoveSignature("four_2s", POWER[main_i], 6)
    if n == 8 and counts == [4, 2, 2]:
        main_i = next(i for i, c in nonzero if c == 4)
        return MoveSignature("four_2p", POWER[main_i], 8)

    # 飞机（纯飞机 / 飞机带单 / 飞机带对）
    triple_idxs = [i for i, c in nonzero if c >= 3 and i >= 3]
    if len(triple_idxs) >= 2:
        # 寻找最长连续三张段
        for k in range(len(triple_idxs), 1, -1):
            for start in range(len(triple_idxs) - k + 1):
                seg = triple_idxs[start : start + k]
                if seg[-1] - seg[0] == k - 1:
                    rem = list(v)
                    for i in seg:
                        rem[i] -= 3
                    rem_sum = sum(rem)
                    if rem_sum == 0:
                        return MoveSignature("airplane_0", POWER[seg[0]], n)
                    if rem_sum == k:
                        return MoveSignature("airplane_1", POWER[seg[0]], n)
                    if rem_sum == 2 * k and all(x % 2 == 0 for x in rem):
                        return MoveSignature("airplane_2", POWER[seg[0]], n)
    return None


def can_beat(curr: MoveSignature, prev: Optional[MoveSignature]) -> bool:
    """压牌偏序判定"""
    if prev is None:
        return True
    if curr.kind == "rocket":
        return True
    if prev.kind == "rocket":
        return False
    if curr.kind == "bomb":
        if prev.kind != "bomb":
            return True
        return curr.main_power > prev.main_power
    if curr.kind == prev.kind and curr.length == prev.length:
        return curr.main_power > prev.main_power
    return False


# ---------------- 核心引擎：第一/二/四层 原子账本 + 唯一解求解器 ----------------

@dataclass
class PendingTx:
    player: str
    c_before: int
    c_after: int
    size: int
    single_turn_guaranteed: bool  # 仅当帧间隔 < 1.5s 时为 True，确保不错误收紧多手牌
    prev_move: Optional[MoveSignature]
    resolved_vec: Optional[Tuple[int, ...]] = None


class AtomicCardLedger:
    def __init__(
        self,
        my_initial_hand: Tuple[int, ...],
        my_role: str,           # "landlord" | "peasant"
        left_init_count: int,
        right_init_count: int,
        bottom_3: Optional[Tuple[int, ...]] = None,
    ):
        expected_me = 20 if my_role == "landlord" else 17
        assert vec_sum(my_initial_hand) == expected_me, "己方初始手牌张数不合法"
        assert left_init_count + right_init_count + expected_me == 54, "总张数不守恒"

        self.O0 = vec_sub(DECK, my_initial_hand)
        assert all(x >= 0 for x in self.O0), "初始手牌超过54张牌库上限"
        if my_role == "peasant" and bottom_3 is not None:
            assert vec_le(bottom_3, self.O0), "地主底牌与己方初始手牌冲突(OCR需重检)"

        self.W = self.O0  # 未扣池 = O(0) - 已确认对手出牌
        self.counts: Dict[str, int] = {"L": left_init_count, "R": right_init_count}
        self.active_tx: Dict[str, Optional[PendingTx]] = {"L": None, "R": None}
        self.unresolved_txs: List[PendingTx] = []
        self.committed_keys: set = set()
        self.last_table_move: Optional[Tuple[str, MoveSignature]] = None  # (player, sig)
        self.last_frame_ts: float = 0.0

    def observe_frame(
        self,
        ts: float,
        c_left: int,
        c_right: int,
        table_left: Optional[Tuple[int, ...]],
        table_right: Optional[Tuple[int, ...]],
        my_played_sig: Optional[MoveSignature] = None,
    ) -> None:
        """
        处理一帧截图数据：
        - 严格单调角标过滤，杜绝抖动
        - 角标一下降即开启唯一事务 (player, c_before -> c_after)
        - 当帧匹配合法牌型且满足压牌偏序 -> 立刻扣减，0延迟、0重复扣
        """
        dt = ts - self.last_frame_ts if self.last_frame_ts > 0 else 0.0
        self.last_frame_ts = ts
        single_turn = dt <= 1.5

        if my_played_sig is not None:
            self.last_table_move = ("ME", my_played_sig)

        obs_counts = {"L": c_left, "R": c_right}
        obs_tables = {"L": table_left, "R": table_right}

        seat_order: Tuple[str, str] = ("L", "R")
        if table_left is not None and table_right is not None:
            sig_l = classify_move(table_left)
            sig_r = classify_move(table_right)
            if sig_l is not None and sig_r is not None and can_beat(sig_l, sig_r) and not can_beat(sig_r, sig_l):
                seat_order = ("R", "L")

        dirty_visible = False
        for p in seat_order:
            new_c = obs_counts[p]
            old_c = self.counts[p]
            if new_c > old_c or new_c < 0:
                continue  # 忽略单帧角标OCR向上跳变噪声

            if new_c < old_c:
                # 若该玩家有尚未闭合的旧事务，转入漏记池
                if self.active_tx[p] is not None and self.active_tx[p].resolved_vec is None:
                    self.unresolved_txs.append(self.active_tx[p])
                key = (p, old_c, new_c)
                if key not in self.committed_keys:
                    prev_sig = None
                    if self.last_table_move is not None and self.last_table_move[0] != p and not self.unresolved_txs:
                        prev_sig = self.last_table_move[1]
                    self.active_tx[p] = PendingTx(
                        player=p,
                        c_before=old_c,
                        c_after=new_c,
                        size=old_c - new_c,
                        single_turn_guaranteed=single_turn and not self.unresolved_txs,
                        prev_move=prev_sig,
                    )
                self.counts[p] = new_c

            # 尝试立即闭合当前活跃事务（当帧实时扣牌；合法完整出牌且匹配角标降幅与库存为直接视觉实据）
            tx = self.active_tx[p]
            tbl = obs_tables[p]
            if tx is not None and tx.resolved_vec is None and tbl is not None:
                if vec_sum(tbl) == tx.size and vec_le(tbl, self.W):
                    sig = classify_move(tbl)
                    if sig is not None:
                        self.W = vec_sub(self.W, tbl)
                        tx.resolved_vec = tbl
                        self.committed_keys.add((p, tx.c_before, tx.c_after))
                        self.active_tx[p] = None
                        self.last_table_move = (p, sig)
                    else:
                        dirty_visible = True
                else:
                    dirty_visible = True
            elif tx is not None and tx.resolved_vec is None and tbl is None and dt > 1.0:
                # 桌面已清空但未抓到牌 -> 确认转入漏记池
                self.unresolved_txs.append(tx)
                self.active_tx[p] = None

        if not dirty_visible:
            self._try_exact_unique_deduction()

    def audit(self) -> Dict[str, object]:
        """实时精确对账"""
        c_out = self.counts["L"] + self.counts["R"]
        delta = vec_sum(self.W) - c_out
        return {
            "W": self.W,
            "outside_true_total": c_out,
            "pool_total": vec_sum(self.W),
            "missing_delta": delta,
            "status": "EXACT" if delta == 0 else (f"漏{delta}张" if delta > 0 else f"多扣{-delta}张"),
        }

    def _try_exact_unique_deduction(self) -> None:
        """
        严格唯一解求解器：仅在数学上 100% 唯一时才自动补扣，绝不猜测！
        """
        c_out = self.counts["L"] + self.counts["R"]
        delta = vec_sum(self.W) - c_out
        if delta <= 0:
            return

        # 定理 1：外边已出光（c_out == 0），未扣池即为全部漏记牌
        if c_out == 0:
            self.W = (0,) * 15
            self.unresolved_txs.clear()
            self.active_tx = {"L": None, "R": None}
            return

        # 定理 2：未扣池中仅剩 1 种非零点数，则所有漏记牌必全属该点数
        nonzero_ranks = [i for i, x in enumerate(self.W) if x > 0]
        if len(nonzero_ranks) == 1:
            r = nonzero_ranks[0]
            w_list = list(self.W)
            w_list[r] -= delta
            self.W = tuple(w_list)
            self.unresolved_txs.clear()
            self.active_tx = {"L": None, "R": None}
            return

        # 定理 3：仅存在 1 笔确认单手的未闭合漏记事务，且在当前未扣池 W 内合法牌型可行解唯一
        pending_all = list(self.unresolved_txs) + [
            t for t in self.active_tx.values() if t is not None and t.resolved_vec is None
        ]
        if len(pending_all) == 1 and pending_all[0].single_turn_guaranteed:
            tx = pending_all[0]
            if tx.size == delta and tx.size in (1, 2, 3, 4):
                cands = self._enumerate_legal_candidates(self.W, tx.size, tx.prev_move)
                if len(cands) == 1:
                    sol = cands[0]
                    self.W = vec_sub(self.W, sol)
                    tx.resolved_vec = sol
                    self.committed_keys.add((tx.player, tx.c_before, tx.c_after))
                    self.unresolved_txs.clear()
                    self.active_tx[tx.player] = None
                    sig_sol = classify_move(sol)
                    if sig_sol is not None:
                        self.last_table_move = (tx.player, sig_sol)

    @staticmethod
    def _enumerate_legal_candidates(
        W: Tuple[int, ...], m: int, prev: Optional[MoveSignature]
    ) -> List[Tuple[int, ...]]:
        """在未扣池 W 内枚举所有张数为 m 且满足合法牌型与压牌偏序的候选解（超过 2 个即提前剪枝返回）"""
        cands: List[Tuple[int, ...]] = []
        if m == 1:
            for i in range(15):
                if W[i] >= 1:
                    v = tuple(1 if j == i else 0 for j in range(15))
                    if can_beat(MoveSignature("single", POWER[i], 1), prev):
                        cands.append(v)
                        if len(cands) > 1:
                            return cands
        elif m == 2:
            if W[0] >= 1 and W[1] >= 1:
                cands.append((1, 1) + (0,) * 13)
            for i in range(2, 15):
                if W[i] >= 2:
                    v = tuple(2 if j == i else 0 for j in range(15))
                    if can_beat(MoveSignature("pair", POWER[i], 2), prev):
                        cands.append(v)
                        if len(cands) > 1:
                            return cands
        elif m == 3:
            for i in range(2, 15):
                if W[i] >= 3:
                    v = tuple(3 if j == i else 0 for j in range(15))
                    if can_beat(MoveSignature("triple", POWER[i], 3), prev):
                        cands.append(v)
                        if len(cands) > 1:
                            return cands
        elif m == 4:
            for i in range(2, 15):
                if W[i] >= 4:
                    v = tuple(4 if j == i else 0 for j in range(15))
                    if can_beat(MoveSignature("bomb", POWER[i], 4), prev):
                        cands.append(v)
                        if len(cands) > 1:
                            return cands
                if W[i] >= 3:
                    for k in range(15):
                        if k != i and W[k] >= 1:
                            v = tuple(3 if j == i else (1 if j == k else 0) for j in range(15))
                            if can_beat(MoveSignature("triple_1", POWER[i], 4), prev):
                                cands.append(v)
                                if len(cands) > 1:
                                    return cands
        return cands


# ---------------- 深度数学对抗实验（10,000 局模拟） ----------------

def generate_legal_play(hand: List[int], prev: Optional[MoveSignature], rng: random.Random) -> Optional[Tuple[Tuple[int, ...], MoveSignature]]:
    """从手牌中随机挑一个合法的斗地主出牌（单/对/三/炸/王炸/三带一/三带二/顺子）"""
    candidates: List[Tuple[Tuple[int, ...], MoveSignature]] = []
    for i in range(15):
        if hand[i] >= 1:
            s = MoveSignature("single", POWER[i], 1)
            if can_beat(s, prev):
                candidates.append((tuple(1 if j == i else 0 for j in range(15)), s))
        if hand[i] >= 2:
            s = MoveSignature("pair", POWER[i], 2)
            if can_beat(s, prev):
                candidates.append((tuple(2 if j == i else 0 for j in range(15)), s))
        if hand[i] >= 3:
            s = MoveSignature("triple", POWER[i], 3)
            if can_beat(s, prev):
                candidates.append((tuple(3 if j == i else 0 for j in range(15)), s))
            for k in range(15):
                if k != i and hand[k] >= 1:
                    s1 = MoveSignature("triple_1", POWER[i], 4)
                    if can_beat(s1, prev):
                        candidates.append((tuple(3 if j == i else (1 if j == k else 0) for j in range(15)), s1))
                if k != i and hand[k] >= 2:
                    s2 = MoveSignature("triple_2", POWER[i], 5)
                    if can_beat(s2, prev):
                        candidates.append((tuple(3 if j == i else (2 if j == k else 0) for j in range(15)), s2))
        if hand[i] >= 4:
            sb = MoveSignature("bomb", POWER[i], 4)
            if can_beat(sb, prev):
                candidates.append((tuple(4 if j == i else 0 for j in range(15)), sb))
    if hand[0] >= 1 and hand[1] >= 1:
        sr = MoveSignature("rocket", 100, 2)
        if can_beat(sr, prev):
            candidates.append(((1, 1) + (0,) * 13, sr))
    for i in range(3, 11):
        if all(hand[j] >= 1 for j in range(i, i + 5)):
            ss = MoveSignature("straight", POWER[i], 5)
            if can_beat(ss, prev):
                candidates.append((tuple(1 if i <= j < i + 5 else 0 for j in range(15)), ss))
    if not candidates:
        return None
    return rng.choice(candidates)


def deal_game(rng: random.Random):
    cards = []
    for idx, cnt in enumerate(DECK):
        cards.extend([idx] * cnt)
    rng.shuffle(cards)
    role = rng.choice(["landlord", "peasant"])
    if role == "landlord":
        me_c, l_c, r_c = cards[:20], cards[20:37], cards[37:54]
        bottom3 = None
    else:
        me_c, l_c, r_c = cards[:17], cards[17:34], cards[34:54]
        bottom3 = cards[51:54]
    def to_list(cs):
        v = [0] * 15
        for c in cs:
            v[c] += 1
        return v
    b3 = tuple(to_list(bottom3)) if bottom3 else None
    return role, to_list(me_c), to_list(l_c), to_list(r_c), b3


def exp1_replay_real_screenshots():
    """实验 1：精确重放用户微乐斗地主实拍对局（验证 37 -> 35 -> 34 零延迟）"""
    my_hand = vec_from_ranks(["大", "2", "A", "K", "Q", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "4", "4", "3"])
    ledger = AtomicCardLedger(my_hand, "peasant", left_init_count=17, right_init_count=20)
    assert ledger.audit()["outside_true_total"] == 37 and ledger.audit()["missing_delta"] == 0

    ledger.observe_frame(1.0, 16, 19, vec_from_ranks(["7"]), vec_from_ranks(["3"]))
    for k in range(5):
        ledger.observe_frame(1.2 + 0.1 * k, 16, 19, vec_from_ranks(["7"]), vec_from_ranks(["3"]))
    a2 = ledger.audit()
    assert a2["outside_true_total"] == 35 and a2["pool_total"] == 35 and a2["missing_delta"] == 0

    ledger.observe_frame(2.5, 16, 18, None, vec_from_ranks(["A"]))
    a3 = ledger.audit()
    assert a3["outside_true_total"] == 34 and a3["pool_total"] == 34 and a3["missing_delta"] == 0
    assert a3["W"][RANK_IDX["A"]] == 2, "外边A必须立刻扣到2张，绝不滞后为3张"
    print("[PASS] 实验 1（实拍序列复盘）：37 -> 35 -> 34 零延迟、0重复扣、A精确扣至2张")


def run_stress_suite():
    rng = random.Random(20261130)

    errors_exp2 = 0
    for _ in range(5000):
        role, me, left, right, b3 = deal_game(rng)
        ledger = AtomicCardLedger(tuple(me), role, sum(left), sum(right), b3)
        hands = {"ME": me, "L": left, "R": right}
        order = ["R", "ME", "L"] if role == "peasant" else ["ME", "L", "R"]
        turn, passes, prev_sig, ts = 0, 0, None, 1.0
        while sum(me) > 0 and sum(left) > 0 and sum(right) > 0:
            p = order[turn % 3]
            play = generate_legal_play(hands[p], prev_sig, rng)
            if play is None:
                passes += 1
                if passes >= 2:
                    prev_sig = None
                    passes = 0
            else:
                vec, sig = play
                for i in range(15):
                    hands[p][i] -= vec[i]
                prev_sig = sig
                passes = 0
                for _ in range(rng.randint(1, 5)):
                    ts += 0.2
                    ledger.observe_frame(
                        ts,
                        sum(left),
                        sum(right),
                        vec if p == "L" else None,
                        vec if p == "R" else None,
                        my_played_sig=sig if p == "ME" else None,
                    )
                    true_outside = vec_add(tuple(left), tuple(right))
                    if ledger.W != true_outside or ledger.audit()["missing_delta"] != 0:
                        errors_exp2 += 1
                        break
            turn += 1
            if turn > 200:
                break
    assert errors_exp2 == 0, f"实验 2 出现错误: {errors_exp2}"
    print("[PASS] 实验 2（5,000局完整对局 + 重复帧 + 己方零依赖）：0 / 5,000 错账（100.00% 精确）")

    errors_exp3 = 0
    blocked_dirty = 0
    for _ in range(2500):
        role, me, left, right, b3 = deal_game(rng)
        ledger = AtomicCardLedger(tuple(me), role, sum(left), sum(right), b3)
        hands = {"ME": me, "L": left, "R": right}
        ts = 1.0
        for p in ("L", "R"):
            play = generate_legal_play(hands[p], None, rng)
            if play is None:
                continue
            vec, sig = play
            for i in range(15):
                hands[p][i] -= vec[i]
            dirty = list(vec)
            nz = [i for i, x in enumerate(dirty) if x > 0]
            if sig.length >= 2:
                dirty[nz[0]] -= 1
                bad_vec = tuple(dirty)
                ts += 0.3
                ledger.observe_frame(ts, sum(left), sum(right), bad_vec if p == "L" else None, bad_vec if p == "R" else None)
                if ledger.active_tx[p] is not None:
                    blocked_dirty += 1
            ts += 0.3
            ledger.observe_frame(ts, sum(left), sum(right), vec if p == "L" else None, vec if p == "R" else None)
            if ledger.W != vec_add(tuple(left), tuple(right)):
                errors_exp3 += 1
    assert errors_exp3 == 0, f"实验 3 出现错误: {errors_exp3}"
    print(f"[PASS] 实验 3（2,500局 OCR 错帧对抗）：成功拦截 {blocked_dirty} 次脏帧，最终 0 / 2,500 错账")

    false_deductions = 0
    unique_recoveries = 0
    delta_violations = 0
    for _ in range(2500):
        role, me, left, right, b3 = deal_game(rng)
        ledger = AtomicCardLedger(tuple(me), role, sum(left), sum(right), b3)
        hands = {"ME": me, "L": left, "R": right}
        order = ["R", "ME", "L"] if role == "peasant" else ["ME", "L", "R"]
        turn, passes, prev_sig, ts = 0, 0, None, 1.0
        while sum(me) > 0 and sum(left) > 0 and sum(right) > 0 and turn < 120:
            p = order[turn % 3]
            play = generate_legal_play(hands[p], prev_sig, rng)
            if play is None:
                passes += 1
                if passes >= 2:
                    prev_sig, passes = None, 0
            else:
                vec, sig = play
                for i in range(15):
                    hands[p][i] -= vec[i]
                prev_sig, passes = sig, 0
                drop_shot = (p in ("L", "R")) and (rng.random() < 0.08)
                ts += 0.5
                ledger.observe_frame(
                    ts,
                    sum(left),
                    sum(right),
                    None if drop_shot else (vec if p == "L" else None),
                    None if drop_shot else (vec if p == "R" else None),
                    my_played_sig=sig if p == "ME" else None,
                )
                true_outside = vec_add(tuple(left), tuple(right))
                aud = ledger.audit()
                if not vec_le(true_outside, ledger.W):
                    false_deductions += 1
                if aud["missing_delta"] != vec_sum(ledger.W) - vec_sum(true_outside):
                    delta_violations += 1
                if drop_shot and aud["missing_delta"] == 0 and ledger.W == true_outside:
                    unique_recoveries += 1
            turn += 1
    assert false_deductions == 0 and delta_violations == 0
    print(
        f"[PASS] 实验 4（2,500局随机8%漏截屏对抗）："
        f"Δ守恒违背 0 次，误推算 0 次（100%零误扣），唯一解精确自动补回 {unique_recoveries} 次！"
    )


if __name__ == "__main__":
    exp1_replay_real_screenshots()
    run_stress_suite()
    print("\n=== 全部 10,000+ 局数学压测 0 误差通过 ===")
