#!/usr/bin/env python3
"""
将历史项目（D:\\记牌精灵）中的明文配置数据迁移为当前 Swift 工程的统一多游戏配置底座（GameCatalog.json）。

安全边界：
- 严格仅读取明文配置文件（D:\\记牌精灵\\extracted\\Payload\\Marker.app\\i_677.txt），不触碰或反编译任何二进制文件。
- 同步对齐当前工程已实现的 3 套玩法（doudizhu / wakeng / sandai）及既有 PlatformPreset 标识。
- 支持 `--verify` 模式进行全量 JSON 结构、牌库守恒、ROI 归一化边界与外键闭合校验。
"""

from __future__ import annotations

import argparse
import base64
import json
import re
import sys
from collections import OrderedDict
from pathlib import Path
from typing import Any

DEFAULT_I677_PATH = Path(r"D:\记牌精灵\extracted\Payload\Marker.app\i_677.txt")
REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT_PATH = REPO_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "GameCatalog.json"

ALL_RANKS = ["BJ", "SJ", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
STANDARD_DISPLAY_RANKS = ALL_RANKS[:]
SHAANXI_DISPLAY_RANKS = ["3", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4"]

RECT_RE = re.compile(
    r"\{\{\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*\}\s*,\s*\{\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*\}\}"
)


def make_rank_caps(
    decks: int,
    big_joker: int,
    small_joker: int,
    excluded_ranks: list[str] | None = None,
    overrides: dict[str, int] | None = None,
) -> dict[str, int]:
    excluded = set(excluded_ranks or [])
    overrides = overrides or {}
    caps: dict[str, int] = {}
    for rank in ALL_RANKS:
        if rank == "BJ":
            caps[rank] = big_joker
        elif rank == "SJ":
            caps[rank] = small_joker
        elif rank in excluded:
            caps[rank] = 0
        else:
            caps[rank] = 4 * decks
    for rank, count in overrides.items():
        caps[rank] = count
    return caps


def build_legacy_type_mappings() -> list[dict[str, Any]]:
    return [
        {
            "legacyTypeId": 0,
            "defaultGameId": "doudizhu_classic_3p",
            "seatCount": 3,
            "label": "经典三人斗地主",
            "inferenceNote": "依据 i_677.txt 中同品牌 0/1/3 分组及左右出牌 ROI（无顶家出牌区）与 teardown_report.md 实证归纳。",
        },
        {
            "legacyTypeId": 1,
            "defaultGameId": "doudizhu_4p_2deck",
            "seatCount": 4,
            "label": "四人斗地主（两副牌）",
            "inferenceNote": "依据 #36「哈灵 普通4人斗地主」、#50「闲逸斗地主」及含顶家出牌 ROI 归类。",
        },
        {
            "legacyTypeId": 2,
            "defaultGameId": "paodekuai_3p_15",
            "seatCount": 3,
            "label": "三人跑得快（15张）",
            "inferenceNote": "依据多乐/闲逸/乐驿茶坊/牵手跑得快 3 人缺顶家 ROI 分组及二进制规则文案实证归纳。",
        },
        {
            "legacyTypeId": 3,
            "defaultGameId": "paodekuai_3p_16",
            "seatCount": 3,
            "label": "三人跑得快（16张）",
            "inferenceNote": "依据微乐/JJ/多乐/皮皮跑得快/陕麻圈 3 人无顶家 ROI 分组（含微乐 tid=3）实证归纳。",
        },
        {
            "legacyTypeId": 4,
            "defaultGameId": "paodekuai_4p_13",
            "seatCount": 4,
            "label": "四人跑得快",
            "inferenceNote": "依据 #123「天天·泸州跑得快」关键词「天天·泸州跑得快·4人」及 4 人全向 ROI 直接对应。",
        },
        {
            "legacyTypeId": 8,
            "defaultGameId": "free_custom",
            "seatCount": 4,
            "label": "自由自定义 / 地方特色扑克",
            "inferenceNote": "依据 #71「平潭岛竞技自定义」、#109「大治麻将·A包·自定义」、打码子/刨幺/拖三/牛鬼/包王等 23 条地方玩法直接对应。",
        },
        {
            "legacyTypeId": 12,
            "defaultGameId": "pk510k_4p_2deck",
            "seatCount": 4,
            "label": "五十K（510K）",
            "inferenceNote": "依据 #70「平潭岛竞技510k」、#101「天天黄石麻将·510K」、#110「天天仙桃麻将·510K」、#115「宝宝浙江游戏510k」直接对应。",
        },
        {
            "legacyTypeId": 14,
            "defaultGameId": "doudizhu_2p_classic",
            "seatCount": 2,
            "label": "二人斗地主",
            "inferenceNote": "依据 #3 微乐条目仅设顶家与己方出牌 ROI（左右出牌为0）及微乐二人斗地主布局归纳。",
        },
        {
            "legacyTypeId": 15,
            "defaultGameId": "paodekuai_2p_16",
            "seatCount": 2,
            "label": "二人跑得快（16张）",
            "inferenceNote": "依据 #119「乐驿茶坊2人」、#128「小玩跑得快」及仅含顶/己方双人 ROI 布局归纳。",
        },
        {
            "legacyTypeId": 17,
            "defaultGameId": "guandan_4p_2deck",
            "seatCount": 4,
            "label": "掼蛋",
            "inferenceNote": "依据 #117「多乐」关键词「多乐微信小程序掼蛋」及微乐/边锋 4 人布局直接对应。",
        },
        {
            "legacyTypeId": 18,
            "defaultGameId": "shuangkou_4p_2deck",
            "seatCount": 4,
            "label": "双扣",
            "inferenceNote": "依据 #98「癞子双扣·小程序」、#99「哈灵双扣」、#140「奉化双扣」及微乐/边锋 4 人双扣布局直接对应。",
        },
        {
            "legacyTypeId": 21,
            "defaultGameId": "paodekuai_2p_15",
            "seatCount": 2,
            "label": "二人跑得快（15张）",
            "inferenceNote": "依据 #118「乐驿茶坊2人」、#129「小玩跑得快」与 tid=15 配对的双人跑得快布局归纳。",
        },
        {
            "legacyTypeId": 22,
            "defaultGameId": "hongshi_4p_classic",
            "seatCount": 4,
            "label": "红十",
            "inferenceNote": "依据 #61「丹东红十」、#82「宝宝浙江游戏(红十)」、#86「宝宝吃吃吃(红十)」直接对应。",
        },
        {
            "legacyTypeId": 24,
            "defaultGameId": "dagong_4p_2deck",
            "seatCount": 4,
            "label": "打拱",
            "inferenceNote": "依据 #93「大众互娱」关键词「大众互娱打拱通山」直接对应。",
        },
    ]


def build_games() -> list[dict[str, Any]]:
    def game_entry(
        *,
        gid: str,
        name: str,
        category: str,
        legacy_type_ids: list[int],
        built_in_variant_id: str | None,
        decks: int,
        total_cards: int,
        player_count: int,
        hand_size_per_player: int | None,
        kitty_count: int,
        undealt_reserve_count: int = 0,
        big_joker: int,
        small_joker: int,
        excluded_ranks: list[str] | None = None,
        overrides: dict[str, int] | None = None,
        extra_wildcard_count: int = 0,
        has_wildcard: bool = False,
        wildcard_count: int = 0,
        wildcard_mode: str = "none",
        wildcard_description: str | None = None,
        has_feng_ren_pei: bool = False,
        has_level_card: bool = False,
        has_trump_suit: bool = False,
        has_score_cards_510k: bool = False,
        has_red_ten_teams: bool = False,
        supports_ai: bool = False,
        display_rank_order: list[str] | None = None,
        adaptation_status: str,
        priority: str,
        source_origin: str = "legacy_marker_preset",
        notes: str,
    ) -> dict[str, Any]:
        rank_caps = make_rank_caps(
            decks=decks,
            big_joker=big_joker,
            small_joker=small_joker,
            excluded_ranks=excluded_ranks,
            overrides=overrides,
        )
        computed = sum(rank_caps.values()) + extra_wildcard_count
        if computed != total_cards:
            raise ValueError(f"Game {gid} failed card conservation: computed={computed} != totalCards={total_cards}")
        if hand_size_per_player is not None:
            dealt_check = player_count * hand_size_per_player + kitty_count + undealt_reserve_count
            if dealt_check != total_cards:
                raise ValueError(
                    f"Game {gid} failed deal check: {player_count}*{hand_size_per_player}+{kitty_count}+{undealt_reserve_count}={dealt_check} != {total_cards}"
                )
        return {
            "id": gid,
            "name": name,
            "category": category,
            "legacyTypeIds": legacy_type_ids,
            "builtInVariantId": built_in_variant_id,
            "decks": decks,
            "totalCards": total_cards,
            "playerCount": player_count,
            "handSizePerPlayer": hand_size_per_player,
            "kittyCount": kitty_count,
            "undealtReserveCount": undealt_reserve_count,
            "jokerCounts": {"bigJoker": big_joker, "smallJoker": small_joker},
            "excludedRanks": excluded_ranks or [],
            "customRankCaps": rank_caps,
            "extraWildcardCount": extra_wildcard_count,
            "specialRules": {
                "hasWildcard": has_wildcard,
                "wildcardCount": wildcard_count,
                "wildcardMode": wildcard_mode,
                "wildcardDescription": wildcard_description,
                "hasFengRenPei": has_feng_ren_pei,
                "hasLevelCard": has_level_card,
                "hasTrumpSuit": has_trump_suit,
                "hasScoreCards510K": has_score_cards_510k,
                "hasRedTenTeams": has_red_ten_teams,
                "supportsAI": supports_ai,
            },
            "displayRankOrder": display_rank_order or STANDARD_DISPLAY_RANKS,
            "adaptationStatus": adaptation_status,
            "priority": priority,
            "sourceOrigin": source_origin,
            "notes": notes,
        }

    return [
        # P0: 已上线核心三模（100% 兼容）
        game_entry(
            gid="doudizhu_classic_3p",
            name="经典三人斗地主",
            category="doudizhu",
            legacy_type_ids=[0],
            built_in_variant_id="doudizhu",
            decks=1,
            total_cards=54,
            player_count=3,
            hand_size_per_player=17,
            kitty_count=3,
            big_joker=1,
            small_joker=1,
            supports_ai=True,
            adaptation_status="shipped",
            priority="P0",
            notes="当前工程主战模式（GameVariant.doudizhu），1副54张，每人17张+3张底牌，含DouZero AI与语音播报。",
        ),
        game_entry(
            gid="wakeng_shaanxi_3p",
            name="陕西挖坑",
            category="wakeng",
            legacy_type_ids=[],
            built_in_variant_id="wakeng",
            decks=1,
            total_cards=52,
            player_count=3,
            hand_size_per_player=16,
            kitty_count=4,
            big_joker=0,
            small_joker=0,
            display_rank_order=SHAANXI_DISPLAY_RANKS,
            adaptation_status="shipped",
            priority="P0",
            notes="当前工程已上线模式（GameVariant.wakeng），对应历史 WakengSetView（3人16张+4底牌，无大小王，3最大列序）。",
        ),
        game_entry(
            gid="sandai_shaanxi_3p",
            name="陕西三代",
            category="sandai",
            legacy_type_ids=[],
            built_in_variant_id="sandai",
            decks=1,
            total_cards=51,
            player_count=3,
            hand_size_per_player=17,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            overrides={"3": 3},
            display_rank_order=SHAANXI_DISPLAY_RANKS,
            adaptation_status="shipped",
            priority="P0",
            source_origin="current_app_builtin",
            notes="当前工程已上线模式（GameVariant.sandai），历史包无专属三代模块，本工程补齐51张（去王+点数3限3张，每人17张0底牌）。",
        ),
        # P1: 高频 3人纯改规则 / 2人 / 4人核心玩法
        game_entry(
            gid="paodekuai_3p_16",
            name="跑得快·16张（3人）",
            category="paodekuai",
            legacy_type_ids=[3],
            built_in_variant_id=None,
            decks=1,
            total_cards=48,
            player_count=3,
            hand_size_per_player=16,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            overrides={"2": 1, "A": 3},
            adaptation_status="ready_rule_only",
            priority="P1",
            notes="历史原文：三人游戏 一副扑克牌，去掉大小王和3张2及一张A，共48张牌，每人16张。3人布局可复用现成微乐ROI。",
        ),
        game_entry(
            gid="paodekuai_3p_15",
            name="跑得快·15张（3人）",
            category="paodekuai",
            legacy_type_ids=[2],
            built_in_variant_id=None,
            decks=1,
            total_cards=45,
            player_count=3,
            hand_size_per_player=15,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            overrides={"2": 1, "A": 1, "K": 3},
            adaptation_status="ready_rule_only",
            priority="P1",
            notes="历史原文：三人游戏 一副扑克牌，去掉大小王、3张2、3张A和一张K，共45张牌，每人15张。",
        ),
        game_entry(
            gid="doudizhu_3p_no345",
            name="斗地主·移除345",
            category="doudizhu",
            legacy_type_ids=[0],
            built_in_variant_id=None,
            decks=1,
            total_cards=42,
            player_count=3,
            hand_size_per_player=13,
            kitty_count=3,
            big_joker=1,
            small_joker=1,
            excluded_ranks=["3", "4", "5"],
            adaptation_status="ready_rule_only",
            priority="P1",
            notes="历史原文：三人游戏 一副扑克牌，去除345，每人13张，3张底牌（共42张）。可直接复用3人ROI。",
        ),
        game_entry(
            gid="doudizhu_3p_linfen",
            name="斗地主·临汾玩法",
            category="doudizhu",
            legacy_type_ids=[0],
            built_in_variant_id=None,
            decks=1,
            total_cards=52,
            player_count=3,
            hand_size_per_player=16,
            kitty_count=4,
            big_joker=1,
            small_joker=1,
            overrides={"2": 2},
            adaptation_status="ready_rule_only",
            priority="P1",
            notes="历史原文：临汾玩法 一副扑克牌，去掉两张2，每人16张，4张底牌（含大小王，共52张）。",
        ),
        game_entry(
            gid="pk510k_3p_1deck",
            name="五十K（3人一副牌）",
            category="pk_510k",
            legacy_type_ids=[12],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=3,
            hand_size_per_player=18,
            kitty_count=0,
            big_joker=1,
            small_joker=1,
            has_score_cards_510k=True,
            adaptation_status="ready_rule_only",
            priority="P1",
            notes="历史枚举 p510k_3_1：三人游戏 一副扑克牌，每人18张，5/10/K为分牌。",
        ),
        game_entry(
            gid="doudizhu_2p_classic",
            name="二人斗地主",
            category="doudizhu",
            legacy_type_ids=[14],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=2,
            hand_size_per_player=17,
            kitty_count=3,
            undealt_reserve_count=17,
            big_joker=1,
            small_joker=1,
            adaptation_status="planned_roi_needed",
            priority="P1",
            notes="历史原文：二人游戏 一副扑克牌，共54张，每人17张，3张底牌，另余17张未发废牌/留底不进池。",
        ),
        game_entry(
            gid="paodekuai_2p_16",
            name="二人跑得快·16张",
            category="paodekuai",
            legacy_type_ids=[15],
            built_in_variant_id=None,
            decks=1,
            total_cards=48,
            player_count=2,
            hand_size_per_player=16,
            kitty_count=0,
            undealt_reserve_count=16,
            big_joker=0,
            small_joker=0,
            overrides={"2": 1, "A": 3},
            adaptation_status="planned_roi_needed",
            priority="P1",
            notes="二人16张跑得快（共48张，2家各16张，余16张未发不参与回合记牌，需2人顶部对家ROI通道）。",
        ),
        game_entry(
            gid="guandan_4p_2deck",
            name="掼蛋（2副牌）",
            category="guandan",
            legacy_type_ids=[17],
            built_in_variant_id=None,
            decks=2,
            total_cards=108,
            player_count=4,
            hand_size_per_player=27,
            kitty_count=0,
            big_joker=2,
            small_joker=2,
            has_wildcard=True,
            wildcard_count=2,
            wildcard_mode="feng_ren_pei",
            wildcard_description="两张红桃当前级牌为「逢人配」百搭（包含在108张牌库内），需适配级牌升降与4人UI。",
            has_feng_ren_pei=True,
            has_level_card=True,
            adaptation_status="planned_ui_4player",
            priority="P1",
            notes="历史 GuandanSetView / tid=17：四人两副108张，每人27张，含级牌与红桃级牌逢人配，另需注意进贡牌区防误记。",
        ),
        game_entry(
            gid="doudizhu_4p_2deck",
            name="四人斗地主（两副牌）",
            category="doudizhu",
            legacy_type_ids=[1],
            built_in_variant_id=None,
            decks=2,
            total_cards=108,
            player_count=4,
            hand_size_per_player=25,
            kitty_count=8,
            big_joker=2,
            small_joker=2,
            adaptation_status="planned_ui_4player",
            priority="P1",
            notes="历史原文：四人游戏 两副扑克牌，共108张，每人25张，8张底牌（地主共33张）。对应 tid=1 共14条平台配置。",
        ),
        # P2: 常见三人变体、二人15张、主流四人两副/一副及标准升级
        game_entry(
            gid="doudizhu_3p_no34",
            name="斗地主·移除34",
            category="doudizhu",
            legacy_type_ids=[0],
            built_in_variant_id=None,
            decks=1,
            total_cards=46,
            player_count=3,
            hand_size_per_player=None,
            kitty_count=3,
            big_joker=1,
            small_joker=1,
            excluded_ranks=["3", "4"],
            adaptation_status="ready_rule_only",
            priority="P2",
            notes="历史原包曾出现「去除34，每人17张，3张底牌」文本；按54张去8张实余46张（无法同时满足3×17+3=54，地方局通常另有添牌或少发），此处按实余46张精确建档。",
        ),
        game_entry(
            gid="doudizhu_3p_six_jokers",
            name="斗地主·六王玩法",
            category="doudizhu",
            legacy_type_ids=[0],
            built_in_variant_id=None,
            decks=1,
            total_cards=60,
            player_count=3,
            hand_size_per_player=19,
            kitty_count=3,
            big_joker=4,
            small_joker=4,
            adaptation_status="ready_rule_only",
            priority="P2",
            notes="历史原文：三人游戏 一副扑克牌，加3张大王和3张小王，每人19张，3张底牌（即1+3=4张大王、4张小王，共60张）。",
        ),
        game_entry(
            gid="paodekuai_2p_15",
            name="二人跑得快·15张",
            category="paodekuai",
            legacy_type_ids=[21],
            built_in_variant_id=None,
            decks=1,
            total_cards=45,
            player_count=2,
            hand_size_per_player=15,
            kitty_count=0,
            undealt_reserve_count=15,
            big_joker=0,
            small_joker=0,
            overrides={"2": 1, "A": 1, "K": 3},
            adaptation_status="planned_roi_needed",
            priority="P2",
            notes="二人15张跑得快（共45张，2家各15张，余15张未发），对应 tid=21 共5条平台配置。",
        ),
        game_entry(
            gid="shuangkou_4p_2deck",
            name="双扣（2副牌）",
            category="shuangkou",
            legacy_type_ids=[18],
            built_in_variant_id=None,
            decks=2,
            total_cards=108,
            player_count=4,
            hand_size_per_player=27,
            kitty_count=0,
            big_joker=2,
            small_joker=2,
            has_wildcard=True,
            wildcard_count=4,
            wildcard_mode="joker_optional",
            wildcard_description="经典双扣无赖子，千变/百变/火拼双扣中大小王可作财神百搭（计4张，属108张牌库内）。",
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史 ShuangKouSetView / tid=18：四人两副108张，每人27张，支持微乐/边锋/哈灵/浙江游戏大厅等。",
        ),
        game_entry(
            gid="pk510k_4p_2deck",
            name="五十K（4人两副牌）",
            category="pk_510k",
            legacy_type_ids=[12],
            built_in_variant_id=None,
            decks=2,
            total_cards=108,
            player_count=4,
            hand_size_per_player=27,
            kitty_count=0,
            big_joker=2,
            small_joker=2,
            has_score_cards_510k=True,
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史枚举 p510k_4_2 / tid=12：四人游戏 两副扑克牌，共108张，每人27张，5/10/K分牌。",
        ),
        game_entry(
            gid="pk510k_4p_1deck",
            name="五十K（4人一副牌）",
            category="pk_510k",
            legacy_type_ids=[12],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=4,
            hand_size_per_player=None,
            kitty_count=0,
            big_joker=1,
            small_joker=1,
            has_score_cards_510k=True,
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史枚举 p510k_4_1：四人游戏 一副扑克牌共54张，每人13/14张（两位14张、两位13张或留2张底）。",
        ),
        game_entry(
            gid="paodekuai_4p_13",
            name="四人跑得快（52张）",
            category="paodekuai",
            legacy_type_ids=[4],
            built_in_variant_id=None,
            decks=1,
            total_cards=52,
            player_count=4,
            hand_size_per_player=13,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史原文：四人游戏 一副扑克牌 去掉大小王 每人13张（共52张），对应 tid=4 天天·泸州跑得快。",
        ),
        game_entry(
            gid="chudadi_4p",
            name="锄大地",
            category="chudadi",
            legacy_type_ids=[],
            built_in_variant_id=None,
            decks=1,
            total_cards=52,
            player_count=4,
            hand_size_per_player=13,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史 ChuDaDiSetView / chudadi：四人游戏 一副扑克牌去掉大小王，共52张，每人13张（2最大）。",
        ),
        game_entry(
            gid="dagong_4p_2deck",
            name="湖北打拱（2副牌）",
            category="dagong",
            legacy_type_ids=[24],
            built_in_variant_id=None,
            decks=2,
            total_cards=108,
            player_count=4,
            hand_size_per_player=27,
            kitty_count=0,
            big_joker=2,
            small_joker=2,
            has_score_cards_510k=True,
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史 DagongSetView / tid=24：四人游戏 两副扑克牌，共108张，每人27张（含通山打拱510K计分）。",
        ),
        game_entry(
            gid="hongshi_4p_classic",
            name="红十（经典一副牌）",
            category="hongshi",
            legacy_type_ids=[22],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=4,
            hand_size_per_player=None,
            kitty_count=0,
            big_joker=1,
            small_joker=1,
            has_red_ten_teams=True,
            adaptation_status="planned_ui_4player",
            priority="P2",
            notes="历史 HongshiSetView / tid=22：四人一副54张，每人13/14张（含丹东红十/宝宝红十，红桃10与方块10定队）。",
        ),
        game_entry(
            gid="gandengyan_1deck",
            name="干瞪眼（王作赖子）",
            category="gandengyan",
            legacy_type_ids=[],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=3,
            hand_size_per_player=5,
            kitty_count=0,
            undealt_reserve_count=39,
            big_joker=1,
            small_joker=1,
            has_wildcard=True,
            wildcard_count=2,
            wildcard_mode="jokers_wild",
            wildcard_description="大小王（2张）作万能百搭牌（属54张牌库内），开局每人5张（庄6张）并逐轮摸牌，支持2~5人。",
            adaptation_status="planned_custom_engine",
            priority="P2",
            notes="历史 GDYSetView / GanDengyan_GDYType：一副54张，大小王为赖子，含摸牌堆消耗机制，按3人15张起步+39摸牌堆建档。",
        ),
        game_entry(
            gid="shengji_4p_2deck",
            name="升级 / 拖拉机（80分两副牌）",
            category="shengji",
            legacy_type_ids=[],
            built_in_variant_id=None,
            decks=2,
            total_cards=108,
            player_count=4,
            hand_size_per_player=25,
            kitty_count=8,
            big_joker=2,
            small_joker=2,
            has_level_card=True,
            has_trump_suit=True,
            has_score_cards_510k=True,
            adaptation_status="planned_ui_4player",
            priority="P2",
            source_origin="standard_extension",
            notes="【按标准规则补齐】历史包未建独立 ShengjiSetView，仅以自定义模式承载；标准双副升级4人25张+8张底牌（共108张），需主花色+级牌+抠底跟踪。",
        ),
        # P3: 地方特殊张数/多王/多赖变体与自由自定义底座
        game_entry(
            gid="paodekuai_4p_10_no345",
            name="四人跑得快·去345（40张）",
            category="paodekuai",
            legacy_type_ids=[4],
            built_in_variant_id=None,
            decks=1,
            total_cards=40,
            player_count=4,
            hand_size_per_player=10,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            excluded_ranks=["3", "4", "5"],
            adaptation_status="planned_ui_4player",
            priority="P3",
            notes="历史原文：四人游戏 一副扑克牌 去掉大小王以及345 每人10张（共40张）。",
        ),
        game_entry(
            gid="pk510k_4p_2deck_8jokers",
            name="五十K/两副八王（112张）",
            category="pk_510k",
            legacy_type_ids=[12],
            built_in_variant_id=None,
            decks=2,
            total_cards=112,
            player_count=4,
            hand_size_per_player=28,
            kitty_count=0,
            big_joker=4,
            small_joker=4,
            has_score_cards_510k=True,
            adaptation_status="planned_ui_4player",
            priority="P3",
            notes="历史原文：四人游戏 两副扑克牌 8张王（按含4大王4小王共112张、每人28张建档；若指额外加8王则见具体房规通过自定义调整）。",
        ),
        game_entry(
            gid="pk510k_4p_2deck_no34_8jokers",
            name="两副去34加八王（100张）",
            category="pk_510k",
            legacy_type_ids=[12, 8],
            built_in_variant_id=None,
            decks=2,
            total_cards=100,
            player_count=4,
            hand_size_per_player=25,
            kitty_count=0,
            big_joker=6,
            small_joker=6,
            excluded_ranks=["3", "4"],
            has_score_cards_510k=True,
            adaptation_status="planned_ui_4player",
            priority="P3",
            notes="历史原文：四人游戏 两副扑克牌，去掉3和4，并增加8张王，共100张，每人25张（原4王+新增8王=6大王6小王，11×8+12=100）。",
        ),
        game_entry(
            gid="hongshi_4p_53_wildcard",
            name="红十/地方五赖（53张）",
            category="hongshi",
            legacy_type_ids=[22, 8],
            built_in_variant_id=None,
            decks=1,
            total_cards=53,
            player_count=4,
            hand_size_per_player=None,
            kitty_count=0,
            big_joker=1,
            small_joker=1,
            overrides={"3": 3},
            has_wildcard=True,
            wildcard_count=5,
            wildcard_mode="rank3_and_jokers",
            wildcard_description="保留的3张3与2张大小王共计5张牌均作赖子（均属53张牌库内）。",
            has_red_ten_teams=True,
            adaptation_status="planned_ui_4player",
            priority="P3",
            notes="历史原文：四人游戏 一副扑克牌，去掉一张3，将剩下的3张3和2张王牌当着赖子牌，共53张牌，其中5张赖子牌。",
        ),
        game_entry(
            gid="wildcard_3p_58",
            name="三人无王六赖（58张）",
            category="doudizhu",
            legacy_type_ids=[0, 8],
            built_in_variant_id=None,
            decks=1,
            total_cards=58,
            player_count=3,
            hand_size_per_player=None,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            extra_wildcard_count=6,
            has_wildcard=True,
            wildcard_count=6,
            wildcard_mode="dedicated_extra",
            wildcard_description="去掉大小王（52张）并额外添加6张独立赖子牌，共58张。",
            adaptation_status="planned_custom_engine",
            priority="P3",
            notes="历史原文：三人游戏 一副扑克牌，去掉大小王，添加六张赖子牌，共58张牌。",
        ),
        game_entry(
            gid="wildcard_4p_no34_10laizi",
            name="四人去34无王十赖（54张）",
            category="custom",
            legacy_type_ids=[8],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=4,
            hand_size_per_player=None,
            kitty_count=0,
            big_joker=0,
            small_joker=0,
            excluded_ranks=["3", "4"],
            extra_wildcard_count=10,
            has_wildcard=True,
            wildcard_count=10,
            wildcard_mode="dedicated_extra",
            wildcard_description="去掉3、4及大小王（余44张）后添加10张独立赖子牌，共54张。",
            adaptation_status="planned_custom_engine",
            priority="P3",
            notes="历史原文：四人游戏 一副扑克牌，去掉34大小王，添加10张赖子牌，共54张牌。",
        ),
        game_entry(
            gid="free_custom",
            name="自由自定义扑克（含地方特色规则）",
            category="custom",
            legacy_type_ids=[8],
            built_in_variant_id=None,
            decks=1,
            total_cards=54,
            player_count=3,
            hand_size_per_player=None,
            kitty_count=0,
            big_joker=1,
            small_joker=1,
            adaptation_status="planned_custom_engine",
            priority="P3",
            notes="历史 FreeSetView / tid=8：支持自定义副数、去牌、玩家人数与出牌ROI，覆盖打码子、刨幺、拖三、牛鬼、乐平包王、通城打滚、安化炸弹、黑桃A3、汕头四人叫2等23种地方扑克。",
        ),
    ]


# 品牌归并表：原始 name -> (canonical_id, display_name, tier, builtInPlatformPresets)
PLATFORM_ALIAS_MAP: dict[str, tuple[str, str, str, list[str]]] = {
    "微乐": ("weile", "微乐（App / 微信小程序）", "tier1_major", ["weile_legacy_app", "weile_mini_program"]),
    "JJ斗地主": ("jj", "JJ斗地主", "tier1_major", []),
    "欢乐": ("tencent_huanle", "腾讯欢乐 / QQ棋牌", "tier1_major", []),
    "多乐": ("duole", "多乐", "tier1_major", []),
    "边锋": ("bianfeng", "边锋", "tier1_major", []),
    "哈灵": ("haling", "哈灵（上海斗地主 / 双扣）", "tier1_major", []),
    "哈灵·上海斗地主·经典版": ("haling", "哈灵（上海斗地主 / 双扣）", "tier1_major", []),
    "哈灵 普通4人斗地主": ("haling", "哈灵（上海斗地主 / 双扣）", "tier1_major", []),
    "闲逸": ("xianyi", "闲逸（斗地主 / 跑得快 / 打码子）", "tier1_major", []),
    "闲逸斗地主": ("xianyi", "闲逸（斗地主 / 跑得快 / 打码子）", "tier1_major", []),
    "闲逸斗地主·打码子": ("xianyi", "闲逸（斗地主 / 跑得快 / 打码子）", "tier1_major", []),
    "途游": ("tuyou", "途游", "tier1_major", []),
    "禅游": ("chanyou", "禅游", "tier1_major", []),
    "同城": ("tongcheng", "同城游（同城牛鬼）", "tier1_major", []),
    "同城牛鬼": ("tongcheng", "同城游（同城牛鬼）", "tier1_major", []),
    "闲来": ("xianlai", "闲来", "tier1_major", []),
    "沧海": ("canghai", "沧海", "tier2_regional", []),
    "伯乐棋牌": ("bole", "伯乐棋牌", "tier3_niche", []),
    "咪嘟": ("midu", "咪嘟", "tier3_niche", []),
    "指尖疯狂": ("zhijian_fengkuang", "指尖疯狂", "tier3_niche", []),
    "锦游": ("jinyou", "锦游", "tier3_niche", []),
    "开心门": ("kaixinmen", "开心门", "tier3_niche", []),
    "全民真人": ("quanmin_zhenren", "全民真人", "tier3_niche", []),
    "开个好局": ("kaigehaoju", "开个好局", "tier3_niche", []),
    "欢喜斗地主": ("huanxi_doudizhu", "欢喜斗地主", "tier3_niche", []),
    "芒果": ("mangguo", "芒果", "tier2_regional", []),
    "神马": ("shenma", "神马", "tier3_niche", []),
    "畅游": ("changyou", "畅游", "tier2_regional", []),
    "决战血流": ("juezhan_xueliu", "决战血流", "tier2_regional", []),
    "大头": ("datou", "大头", "tier3_niche", []),
    "天亿": ("tianyi", "天亿", "tier3_niche", []),
    "乐平": ("leping", "乐平（包王 / 讨赏）", "tier2_regional", []),
    "乐平麻将 乐平讨赏": ("leping", "乐平（包王 / 讨赏）", "tier2_regional", []),
    "山水长乐": ("shanshui_changle", "山水长乐", "tier3_niche", []),
    "电娱互动": ("dianyu_hudong", "电娱互动", "tier2_regional", []),
    "监利麻将": ("jianli_majiang", "监利麻将", "tier3_niche", []),
    "越乡游": ("yuexiangyou", "越乡游", "tier2_regional", []),
    "丹东红十": ("dandong_hongshi", "丹东红十", "tier2_regional", []),
    "宁德麻将": ("ningde_majiang", "宁德麻将", "tier3_niche", []),
    "宁波游戏大厅": ("ningbo_hall", "宁波游戏大厅 / 奉化双扣", "tier2_regional", []),
    "宁波游戏中心": ("ningbo_hall", "宁波游戏大厅 / 奉化双扣", "tier2_regional", []),
    "奉化双扣": ("ningbo_hall", "宁波游戏大厅 / 奉化双扣", "tier2_regional", []),
    "渝都亲友圈黑A红A": ("yudu_qinyouquan", "渝都亲友圈（黑A红A）", "tier3_niche", []),
    "小南娱乐板子绝": ("xiaonan_banzijue", "小南娱乐（板子绝）", "tier3_niche", []),
    "围棋初级版九九": ("jiujiu", "围棋初级版九九", "tier3_niche", []),
    "中至乐平包王": ("zhongzhi_leping", "中至乐平包王", "tier2_regional", []),
    "中至抚州麻将": ("zhongzhi_fuzhou", "中至抚州麻将", "tier2_regional", []),
    "浙江游戏大厅": ("zhejiang_hall", "浙江游戏大厅", "tier2_regional", []),
    "浙江游戏大厅 两帮": ("zhejiang_hall", "浙江游戏大厅", "tier2_regional", []),
    "平潭岛竞技": ("pingtandao", "平潭岛竞技", "tier2_regional", []),
    "一道搓百搭": ("yidao_cuobaida", "一道搓百搭", "tier3_niche", []),
    "潘潘讲故事": ("panpan", "潘潘讲故事", "tier2_regional", []),
    "皮皮斗地主": ("pipi", "皮皮（斗地主 / 跑得快）", "tier2_regional", []),
    "皮皮跑得快": ("pipi", "皮皮（斗地主 / 跑得快）", "tier2_regional", []),
    "来几局": ("laijiju", "来几局", "tier2_regional", []),
    "宝宝浙江游戏": ("baobao_zhejiang", "宝宝浙江游戏", "tier2_regional", []),
    "宝宝浙江游戏(红十)": ("baobao_zhejiang", "宝宝浙江游戏", "tier2_regional", []),
    "宝宝吃吃吃": ("baobao_chichichi", "宝宝吃吃吃", "tier2_regional", []),
    "宝宝吃吃吃(红十)": ("baobao_chichichi", "宝宝吃吃吃", "tier2_regional", []),
    "沐沐福建麻将": ("mumu_fujian", "沐沐福建麻将", "tier3_niche", []),
    "爱修网络": ("aixiu", "爱修网络", "tier3_niche", []),
    "朋朋棋牌": ("pengpeng", "朋朋棋牌", "tier3_niche", []),
    "17麻将": ("majiang_17", "17麻将", "tier3_niche", []),
    "情怀": ("qinghuai", "情怀（斗地主 / 红十）", "tier2_regional", []),
    "情怀红十": ("qinghuai", "情怀（斗地主 / 红十）", "tier2_regional", []),
    "大众互娱": ("dazhong_huyu", "大众互娱（通山打拱）", "tier2_regional", []),
    "丽水": ("lishui", "丽水（掼蛋 / 跑得快·拖三）", "tier2_regional", []),
    "丽水跑得快·拖三": ("lishui", "丽水（掼蛋 / 跑得快·拖三）", "tier2_regional", []),
    "山西决胜麻将·奕福": ("shanxi_juesheng_yifu", "山西决胜麻将·奕福", "tier2_regional", []),
    "癞子双扣·小程序": ("laizi_shuangkou", "癞子双扣·小程序", "tier2_regional", []),
    "闽乐": ("minle", "闽乐", "tier3_niche", []),
    "天天黄石麻将·510K": ("tiantian_huangshi", "天天黄石麻将·510K", "tier2_regional", []),
    "天天仙桃麻将·510K": ("tiantian_xiantao", "天天仙桃麻将（510K）", "tier2_regional", []),
    "天天仙桃麻将": ("tiantian_xiantao", "天天仙桃麻将（510K）", "tier2_regional", []),
    "天天保定麻将": ("tiantian_baoding", "天天保定麻将", "tier3_niche", []),
    "天天·泸州跑得快": ("tiantian_luzhou", "天天·泸州跑得快", "tier2_regional", []),
    "牌乐门·灵山上车": ("pailemen_lingshan", "牌乐门·灵山上车", "tier3_niche", []),
    "荔枝竞技跑得快 4人桌/3人游戏，人数选4人": ("lizhi_paodekuai", "荔枝竞技跑得快", "tier3_niche", []),
    "乐驿茶坊": ("leyi_chafang", "乐驿茶坊（2人 / 3人跑得快）", "tier2_regional", []),
    "乐驿茶坊2人": ("leyi_chafang", "乐驿茶坊（2人 / 3人跑得快）", "tier2_regional", []),
    "安徽乐乐麻将·拖三": ("anhui_lele", "安徽乐乐麻将·拖三", "tier3_niche", []),
    "大治麻将·A包": ("dazhi_abao", "大治麻将·A包", "tier3_niche", []),
    "潮汕馆·汕头四人叫2": ("chaoshan_jiao2", "潮汕馆·汕头四人叫2", "tier3_niche", []),
    "兴悦刨幺": ("xingyue_paoyao", "兴悦刨幺", "tier3_niche", []),
    "兴动互娱·刨幺": ("xingdong_paoyao", "兴动互娱·刨幺", "tier3_niche", []),
    "菜鸟黑桃A3": ("cainiao_heitaoa3", "菜鸟黑桃A3", "tier3_niche", []),
    "友间字牌·安化炸弹·4人": ("youjian_zipai", "友间字牌·安化炸弹", "tier2_regional", []),
    "友间字牌·安化炸弹·3人": ("youjian_zipai", "友间字牌·安化炸弹", "tier2_regional", []),
    "小玩跑得快": ("xiaowan_paodekuai", "小玩跑得快", "tier2_regional", []),
    "牵手跑得快": ("qianshou_paodekuai", "牵手跑得快", "tier2_regional", []),
    "和和": ("hehe", "和和", "tier2_regional", []),
    "决战通城打滚带花牌": ("juezhan_tongcheng", "决战通城打滚", "tier3_niche", []),
    "开元棋牌": ("kaiyuan", "开元棋牌", "tier2_regional", []),
    "陕麻圈": ("shanmaquan", "陕麻圈", "tier2_regional", []),
    "捉老麻子": ("zhuolaomazi", "捉老麻子", "tier2_regional", []),
    "闲宝": ("xianbao", "闲宝", "tier2_regional", []),
}


def clamp01(val: float) -> float:
    return round(max(0.0, min(1.0, val)), 4)


def parse_normalized_rect(raw: str) -> dict[str, float] | None:
    match = RECT_RE.match(raw.strip())
    if not match:
        raise ValueError(f"无法解析 CGRect: {raw}")
    rx, ry, rw, rh = map(float, match.groups())
    if rw <= 0.0 and rh <= 0.0:
        return None
    x0 = clamp01(rx / 100.0)
    y0 = clamp01(ry / 100.0)
    x1 = clamp01((rx + rw) / 100.0)
    y1 = clamp01((ry + rh) / 100.0)
    w = round(max(0.0, x1 - x0), 4)
    h = round(max(0.0, y1 - y0), 4)
    if w <= 0.0 or h <= 0.0:
        return None
    return {"x": x0, "y": y0, "width": w, "height": h}


def parse_i677_records(i677_path: Path) -> list[dict[str, Any]]:
    encoded = i677_path.read_text(encoding="utf-8").strip()
    decoded = base64.b64decode(encoded).decode("utf-8", errors="strict")
    return [r for r in decoded.split("[+]") if r.strip()]


def build_catalog(i677_path: Path) -> dict[str, Any]:
    raw_records = parse_i677_records(i677_path)
    type_mappings = build_legacy_type_mappings()
    type_map_by_id = {m["legacyTypeId"]: m for m in type_mappings}
    games = build_games()

    platforms_agg: OrderedDict[str, dict[str, Any]] = OrderedDict()
    roi_presets: list[dict[str, Any]] = []

    for idx, rec in enumerate(raw_records):
        fields = rec.split("**")
        if len(fields) != 19:
            raise ValueError(f"Record #{idx} has {len(fields)} fields (expected 19)")

        raw_name = fields[0].strip()
        if raw_name not in PLATFORM_ALIAS_MAP:
            raise KeyError(f"未在 PLATFORM_ALIAS_MAP 中登记的平台名: {raw_name!r} (record #{idx})")
        platform_id, platform_display, tier, built_in_presets = PLATFORM_ALIAS_MAP[raw_name]

        legacy_type_id = int(fields[1])
        if legacy_type_id not in type_map_by_id:
            raise KeyError(f"未在 legacyTypeMappings 中登记的 typeId: {legacy_type_id} (record #{idx})")
        type_meta = type_map_by_id[legacy_type_id]
        mapped_game_id = type_meta["defaultGameId"]

        parsed_rects = [parse_normalized_rect(fields[k]) for k in range(2, 8)]
        has_custom_roi = any(r is not None for r in parsed_rects)

        try:
            scale_factor = float(fields[9]) if fields[9].strip() else 1.0
        except ValueError:
            scale_factor = 1.0

        layout_code = fields[10].strip()
        keywords = fields[11].strip()
        aspect_field = fields[14].strip() if len(fields) > 14 else ""
        has_ar = "-" in aspect_field

        # 微乐本地斗地主 / 跑得快同时覆盖本地已有陕西玩法线索
        supported_games_for_record = [mapped_game_id]
        if platform_id == "weile" and legacy_type_id == 0:
            supported_games_for_record.extend(["wakeng_shaanxi_3p", "sandai_shaanxi_3p"])

        if platform_id not in platforms_agg:
            platforms_agg[platform_id] = {
                "id": platform_id,
                "displayName": platform_display,
                "tier": tier,
                "rawNames": [],
                "keywords": [],
                "legacyTypeIds": [],
                "supportedGameIds": [],
                "builtInPlatformPresets": built_in_presets,
                "roiPresetCount": 0,
                "nonZeroROICount": 0,
            }
        p_agg = platforms_agg[platform_id]
        if raw_name not in p_agg["rawNames"]:
            p_agg["rawNames"].append(raw_name)
        if keywords and keywords not in p_agg["keywords"]:
            p_agg["keywords"].append(keywords)
        if legacy_type_id not in p_agg["legacyTypeIds"]:
            p_agg["legacyTypeIds"].append(legacy_type_id)
        for gid in supported_games_for_record:
            if gid not in p_agg["supportedGameIds"]:
                p_agg["supportedGameIds"].append(gid)
        p_agg["roiPresetCount"] += 1
        if has_custom_roi:
            p_agg["nonZeroROICount"] += 1

        roi_presets.append(
            {
                "id": f"{platform_id}_t{legacy_type_id}_{idx:03d}",
                "legacyIndex": idx,
                "platformId": platform_id,
                "platformName": raw_name,
                "legacyTypeId": legacy_type_id,
                "mappedGameId": mapped_game_id,
                "seatLayoutCount": type_meta["seatCount"],
                "hasCustomROI": has_custom_roi,
                "topOpponentPlayArea": parsed_rects[0],
                "leftOpponentPlayArea": parsed_rects[1],
                "rightOpponentPlayArea": parsed_rects[2],
                "selfPlayArea": parsed_rects[3],
                "topAuxArea": parsed_rects[4],
                "selfHandArea": parsed_rects[5],
                "scaleFactor": scale_factor,
                "layoutCode": layout_code,
                "keywords": keywords,
                "hasAspectRatioProfile": has_ar,
            }
        )

    platforms = sorted(
        platforms_agg.values(),
        key=lambda item: (
            {"tier1_major": 0, "tier2_regional": 1, "tier3_niche": 2}[item["tier"]],
            -item["roiPresetCount"],
            item["id"],
        ),
    )

    return {
        "schemaVersion": "game-catalog-v1",
        "generatedFrom": "D:\\记牌精灵 (extracted/Payload/Marker.app/i_677.txt + teardown_report.md) + DoudizhuCounter v2.1.6",
        "legacyTypeMappings": type_mappings,
        "games": games,
        "platforms": platforms,
        "roiPresets": roi_presets,
    }


def verify_catalog(catalog: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    if catalog.get("schemaVersion") != "game-catalog-v1":
        errors.append(f"Invalid schemaVersion: {catalog.get('schemaVersion')}")

    games = catalog.get("games", [])
    platforms = catalog.get("platforms", [])
    mappings = catalog.get("legacyTypeMappings", [])
    rois = catalog.get("roiPresets", [])

    game_ids = [g["id"] for g in games]
    if len(game_ids) != len(set(game_ids)):
        errors.append("Duplicate game IDs detected")
    game_id_set = set(game_ids)

    platform_ids = [p["id"] for p in platforms]
    if len(platform_ids) != len(set(platform_ids)):
        errors.append("Duplicate platform IDs detected")
    platform_id_set = set(platform_ids)

    roi_ids = [r["id"] for r in rois]
    if len(roi_ids) != len(set(roi_ids)):
        errors.append("Duplicate ROI preset IDs detected")

    for req_variant in ("doudizhu", "wakeng", "sandai"):
        matched = [g for g in games if g.get("builtInVariantId") == req_variant]
        if len(matched) != 1:
            errors.append(f"Built-in variant {req_variant} must map to exactly 1 game, found {len(matched)}")

    for m in mappings:
        if m["defaultGameId"] not in game_id_set:
            errors.append(f"Mapping typeId={m['legacyTypeId']} points to missing game {m['defaultGameId']}")

    for g in games:
        caps = g["customRankCaps"]
        if set(caps.keys()) != set(ALL_RANKS):
            errors.append(f"Game {g['id']} missing rank caps: {set(ALL_RANKS) - set(caps.keys())}")
        total = sum(caps.values()) + g["extraWildcardCount"]
        if total != g["totalCards"]:
            errors.append(f"Game {g['id']} totalCards mismatch: {total} != {g['totalCards']}")
        h = g.get("handSizePerPlayer")
        if h is not None:
            dealt = g["playerCount"] * h + g["kittyCount"] + g["undealtReserveCount"]
            if dealt != g["totalCards"]:
                errors.append(f"Game {g['id']} deal sum mismatch: {dealt} != {g['totalCards']}")

    for p in platforms:
        for gid in p["supportedGameIds"]:
            if gid not in game_id_set:
                errors.append(f"Platform {p['id']} references unknown game {gid}")

    roi_keys = (
        "topOpponentPlayArea",
        "leftOpponentPlayArea",
        "rightOpponentPlayArea",
        "selfPlayArea",
        "topAuxArea",
        "selfHandArea",
    )
    nz_count = 0
    zero_count = 0
    for r in rois:
        if r["platformId"] not in platform_id_set:
            errors.append(f"ROI {r['id']} references unknown platform {r['platformId']}")
        if r["mappedGameId"] not in game_id_set:
            errors.append(f"ROI {r['id']} references unknown game {r['mappedGameId']}")
        has_nz = False
        for key in roi_keys:
            rect = r.get(key)
            if rect is not None:
                has_nz = True
                for coord_k in ("x", "y", "width", "height"):
                    val = rect[coord_k]
                    if not (0.0 <= val <= 1.0):
                        errors.append(f"ROI {r['id']}.{key}.{coord_k}={val} out of [0,1]")
                if rect["width"] <= 0.0 or rect["height"] <= 0.0:
                    errors.append(f"ROI {r['id']}.{key} non-positive size: {rect}")
                if rect["x"] + rect["width"] > 1.0001 or rect["y"] + rect["height"] > 1.0001:
                    errors.append(f"ROI {r['id']}.{key} overflows 1.0: {rect}")
        if has_nz != r["hasCustomROI"]:
            errors.append(f"ROI {r['id']} hasCustomROI mismatch")
        if has_nz:
            nz_count += 1
        else:
            zero_count += 1

    if len(rois) != 148 or nz_count != 127 or zero_count != 21:
        errors.append(f"Expected 148 ROIs (127 non-zero, 21 zero), got {len(rois)} ({nz_count} non-zero, {zero_count} zero)")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="迁移 D:\\记牌精灵 明文配置至 GameCatalog.json")
    parser.add_argument("--i677", type=Path, default=DEFAULT_I677_PATH, help="历史 i_677.txt 路径")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT_PATH, help="输出 GameCatalog.json 路径")
    parser.add_argument("--verify", action="store_true", help="生成后执行全量结构与守恒校验")
    args = parser.parse_args()

    if not args.i677.is_file():
        print(f"ERROR: 找不到输入文件: {args.i677}", file=sys.stderr)
        return 1

    catalog = build_catalog(args.i677)
    errors = verify_catalog(catalog)
    if errors:
        print("VALIDATION FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 2

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    if args.verify:
        reloaded = json.loads(args.output.read_text(encoding="utf-8"))
        reload_errors = verify_catalog(reloaded)
        if reload_errors:
            print("RELOAD VALIDATION FAILED:", file=sys.stderr)
            for err in reload_errors:
                print(f"  - {err}", file=sys.stderr)
            return 3

    print(
        f"OK: 生成 {args.output} | games={len(catalog['games'])} | "
        f"platforms={len(catalog['platforms'])} | roiPresets={len(catalog['roiPresets'])} | "
        f"legacyTypeMappings={len(catalog['legacyTypeMappings'])}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
