"""Generate complete synthetic two- or three-player deals and scripted single-card games."""
from __future__ import annotations

import argparse
from collections import Counter
from copy import deepcopy
import hashlib
import json
from pathlib import Path
from random import Random

import cv2
import numpy as np

from dataset.synthetic import make_sheet
from game_profiles.doudizhu import RANKS
from vision.image_io import read_image, write_image

PROFILE = {
    "id": "synthetic-54-two-v1", "deck_size": 54, "base_hand": 17,
    "bottom": 3, "waste": 17, "players": ["self", "right"],
    "moves": "singles-and-pass", "counter_meaning": "unplayed-including-hands-and-waste",
}
THREE_PLAYER_PROFILE = {
    "id": "synthetic-54-three-v1", "deck_size": 54, "base_hand": 17,
    "bottom": 3, "waste": 0, "players": ["self", "left", "right"],
    "moves": "singles-and-pass", "counter_meaning": "unplayed-including-hands-and-waste",
}
POWER = {rank: index for index, rank in enumerate(reversed(RANKS))}


def rank(card_id: str) -> str:
    return card_id.split(":")[0]


def ordered(cards):
    return sorted(cards, key=lambda card: (-POWER[rank(card)], card))


def snapshot(step, action, hands, waste, played, table, next_player, winner, landlord=None):
    held = [card for cards in hands.values() for card in cards]
    unplayed = Counter(rank(card) for card in held + waste)
    result = {
        "step": step, "action": deepcopy(action),
        "hands": {seat: ordered(cards) for seat, cards in hands.items()},
        "waste": list(waste), "played": list(played), "table": deepcopy(table),
        "next_player": next_player, "winner": winner,
        "unplayed_by_rank": {value: unplayed[value] for value in RANKS},
    }
    if len(hands) == 3:
        result["winning_side"] = None if winner is None else ("landlord" if winner == landlord else "farmers")
    return result


def build_game(seed: int, landlord: str, player_count: int = 2) -> dict:
    profile = {2: PROFILE, 3: THREE_PLAYER_PROFILE}.get(player_count)
    if profile is None or type(seed) is not int or seed < 0 or landlord not in profile["players"]:
        raise ValueError("Player count, seed or landlord is invalid")
    players = profile["players"]
    dealt = 17 * len(players)
    deck = sorted([f"{value}:{suit}" for value in RANKS[2:] for suit in "CDHS"] + ["SJ", "BJ"])
    Random(seed).shuffle(deck)
    bottom, waste = deck[dealt:dealt+3], deck[dealt+3:]
    hands = {seat: deck[index:dealt:len(players)] for index, seat in enumerate(players)}
    hands[landlord] = hands[landlord] + bottom
    initial = deepcopy(hands)
    played = []
    table = {"card_ids": [], "player": None, "turn": None}
    action = {"kind": "deal", "player": None, "card_ids": [], "turn": 0}
    frames = [snapshot(0, action, hands, waste, played, table, landlord, None, landlord)]
    player, active, winner = landlord, None, None
    step, passes = 0, 0
    while winner is None:
        step += 1
        if step > (100 if player_count == 2 else 162):
            raise ValueError("Script did not terminate")
        candidates = sorted(hands[player], key=lambda card: (POWER[rank(card)], card))
        if active is not None:
            candidates = [card for card in candidates if POWER[rank(card)] > POWER[rank(active)]]
        if candidates:
            card = candidates[0]
            hands[player].remove(card)
            played.append(card)
            active = card
            passes = 0
            table = {"card_ids": [card], "player": player, "turn": step}
            action = {"kind": "play", "player": player, "card_ids": [card], "turn": step}
            if not hands[player]:
                winner = player
        else:
            if active is None:
                raise ValueError("A leading player cannot pass")
            passes += 1
            if passes == len(players) - 1:
                active, passes = None, 0
            action = {"kind": "pass", "player": player, "card_ids": [], "turn": step}
        player = players[(players.index(player) + 1) % len(players)]
        frames.append(snapshot(step, action, hands, waste, played, table, None if winner else player, winner, landlord))
    return {
        "format": "synthetic-replay-v1", "profile": deepcopy(profile), "seed": seed,
        "landlord": landlord, "round_id": f"synthetic-54-{seed}-{landlord}" if player_count == 2 else f"synthetic-54-three-{seed}-{landlord}",
        "deck": deck, "bottom": bottom, "initial_hands": initial,
        "waste": waste, "frames": frames,
        "data_origin": "synthetic", "original_game_rules_status": "unverified",
    }


def file_record(path: Path) -> dict:
    return {"file": path.name, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}


def write_game(output: Path, seed: int, landlord: str, player_count: int = 2) -> Path:
    output.mkdir(parents=True, exist_ok=False)
    game = build_game(seed, landlord, player_count)
    profile = game["profile"]
    for frame in game["frames"]:
        step = frame["step"]
        hand = make_sheet([rank(card) for card in frame["hands"]["self"]], output / f"hand_{step:04d}.png")
        table = make_sheet([rank(card) for card in frame["table"]["card_ids"]], output / f"table_{step:04d}.png")
        board = np.full((1179, 2556, 3), (70, 112, 32), dtype=np.uint8)
        cv2.putText(board, f"SYNTHETIC {profile['id']} seed={seed} step={step}",
                    (80, 70), cv2.FONT_HERSHEY_SIMPLEX, 1.1, (240, 240, 240), 2)
        opponent_text = f"Opponent {len(frame['hands']['right'])}   Waste {len(frame['waste'])}"
        if player_count == 3:
            opponent_text = f"Left {len(frame['hands']['left'])}   Right {len(frame['hands']['right'])}   Waste 0"
        cv2.putText(board, opponent_text,
                    (80, 140), cv2.FONT_HERSHEY_SIMPLEX, 1, (240, 240, 240), 2)
        cv2.putText(board, f"Action {frame['action']['kind']}  Player {frame['action']['player']}  Winner {frame['winner']}",
                    (80, 200), cv2.FONT_HERSHEY_SIMPLEX, 1, (240, 240, 240), 2)
        for path, x, y in ((hand, 80, 740), (table, 1000, 260)):
            fragment = read_image(path)
            height, width = fragment.shape[:2]
            board[y:y+height, x:x+width] = fragment
        image = write_image(output / f"frame_{step:04d}.png", board)
        frame["images"] = {"hand": file_record(hand), "table": file_record(table), "board": file_record(image)}
    manifest = output / "episode.json"
    manifest.write_text(json.dumps(game, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seed", type=int, required=True)
    parser.add_argument("--players", type=int, choices=(2, 3), default=2)
    parser.add_argument("--landlord", choices=("self", "left", "right"), required=True)
    args = parser.parse_args()
    if args.players == 2 and args.landlord == "left":
        parser.error("Two-player profile has seats self and right")
    print(write_game(args.output, args.seed, args.landlord, args.players))


if __name__ == "__main__":
    main()
