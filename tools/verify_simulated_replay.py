"""Independently reconstruct and verify a generated synthetic replay."""
from __future__ import annotations

import argparse
from collections import Counter
from copy import deepcopy
import hashlib
import json
from pathlib import Path
from random import Random

import numpy as np

from capture.importer import Importer
from game_profiles.doudizhu import RANKS
from state.counter import CardCounter, DEFAULT_CONFIDENCE_THRESHOLD
from tracking.dedup import pixel_sha256
from tracking.event_detector import CONFIRMED, DUPLICATE, INCONSISTENT, EventInference
from tracking.play_replay import FrameObservation, PlayIdentity, PlayReplay
from tracking.review_session import ReviewSession
from vision.image_io import read_image
from vision.recognizer import TemplateRecognizer

EXPECTED_PROFILE = {
    "id": "synthetic-54-two-v1", "deck_size": 54, "base_hand": 17,
    "bottom": 3, "waste": 17, "players": ["self", "right"],
    "moves": "singles-and-pass", "counter_meaning": "unplayed-including-hands-and-waste",
}
THREE_PLAYER_PROFILE = {
    "id": "synthetic-54-three-v1", "deck_size": 54, "base_hand": 17,
    "bottom": 3, "waste": 0, "players": ["self", "left", "right"],
    "moves": "singles-and-pass", "counter_meaning": "unplayed-including-hands-and-waste",
}
POWER = {value: index for index, value in enumerate("3 4 5 6 7 8 9 10 J Q K A 2 SJ BJ".split())}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def image_path(folder, record):
    path = (folder / record["file"]).resolve()
    require(path.is_relative_to(folder.resolve()), "Image path leaves episode directory")
    require(hashlib.sha256(path.read_bytes()).hexdigest() == record["sha256"], "Image SHA-256 mismatch")
    return path


def validate_manifest(game: dict, folder: Path) -> dict:
    require(game["format"] == "synthetic-replay-v1", "Unsupported replay format")
    profile_id = game["profile"].get("id")
    expected_profile = {EXPECTED_PROFILE["id"]: EXPECTED_PROFILE, THREE_PLAYER_PROFILE["id"]: THREE_PLAYER_PROFILE}.get(profile_id)
    require(expected_profile is not None and game["profile"] == expected_profile, "Synthetic rule profile mismatch")
    players = expected_profile["players"]
    player_count = len(players)
    require(game["data_origin"] == "synthetic" and game["original_game_rules_status"] == "unverified", "Data provenance missing")
    require(type(game["seed"]) is int and game["seed"] >= 0, "Invalid seed")
    require(game["landlord"] in players, "Invalid landlord")
    expected_round = f"synthetic-54-{game['seed']}-{game['landlord']}"
    if player_count == 3:
        expected_round = f"synthetic-54-three-{game['seed']}-{game['landlord']}"
    require(game["round_id"] == expected_round, "Round identity mismatch")
    all_cards = {f"{rank}:{suit}" for rank in "3 4 5 6 7 8 9 10 J Q K A 2".split() for suit in "CDHS"} | {"BJ", "SJ"}
    deck = game["deck"]
    require(len(deck) == 54 and set(deck) == all_cards, "Physical deck is incomplete or duplicated")
    expected_shuffle = sorted(all_cards)
    Random(game["seed"]).shuffle(expected_shuffle)
    require(deck == expected_shuffle, "Seed does not reproduce deck")
    dealt = 17 * player_count
    hands = {seat: list(deck[offset:dealt:player_count]) for offset, seat in enumerate(players)}
    hands[game["landlord"]].extend(deck[dealt:dealt+3])
    require(game["initial_hands"] == hands, "Initial ownership mismatch")
    require(game["bottom"] == deck[dealt:dealt+3] and game["waste"] == deck[dealt+3:], "Bottom or waste ownership mismatch")
    waste = list(game["waste"])
    table = {"card_ids": [], "player": None, "turn": None}
    played, next_player, active, winner = [], game["landlord"], None, None
    passes = 0
    reader = TemplateRecognizer()
    totals = Counter()
    require(2 <= len(game["frames"]) <= (101 if player_count == 2 else 163), "Invalid frame count")
    for step, frame in enumerate(game["frames"]):
        require(winner is None, "Frames continue after settlement")
        require(frame["step"] == step and frame["action"]["turn"] == step, "Action identity mismatch")
        action = frame["action"]
        if step == 0:
            require(action == {"kind": "deal", "player": None, "card_ids": [], "turn": 0}, "First frame is not a deal")
        else:
            require(action["player"] == next_player, "Player order mismatch")
            player = action["player"]
            if action["kind"] == "play":
                require(len(action["card_ids"]) == 1, "Profile accepts single-card plays")
                card = action["card_ids"][0]
                require(card in hands[player], "Played card is not owned by actor")
                value = card.split(":")[0]
                require(active is None or POWER[value] > POWER[active.split(":")[0]], "Single card does not beat previous card")
                if player_count == 3 and passes == 1:
                    totals["single_pass_followed_by_play"] += 1
                hands[player].remove(card)
                played.append(card)
                active = card
                passes = 0
                table = {"card_ids": [card], "player": player, "turn": step}
                if not hands[player]:
                    winner = player
                totals["play_events"] += 1
            else:
                require(action["kind"] == "pass" and not action["card_ids"] and active is not None, "Illegal pass")
                passes += 1
                if passes == player_count - 1:
                    active, passes = None, 0
                    if player_count == 3:
                        totals["two_pass_resets"] += 1
                totals["pass_events"] += 1
            next_player = None if winner else players[(players.index(player) + 1) % player_count]
        require(set(frame["hands"]) == set(players), "Player set mismatch")
        for seat in hands:
            require(sorted(frame["hands"][seat]) == sorted(hands[seat]), f"Hand mismatch at step {step}")
        require(frame["waste"] == waste and frame["played"] == played, "Waste or played cards mismatch")
        actual_partition = [card for seat in players for card in frame["hands"][seat]] + frame["waste"] + frame["played"]
        require(len(actual_partition) == 54 and set(actual_partition) == all_cards, "54-card conservation failed")
        require(frame["table"] == table, "Visible table mismatch")
        require(frame["next_player"] == next_player and frame["winner"] == winner, "Phase or winner mismatch")
        if player_count == 3:
            side = None if winner is None else ("landlord" if winner == game["landlord"] else "farmers")
            require(frame.get("winning_side") == side, "Winning team mismatch")
        live = Counter(card.split(":")[0] for card in all_cards - set(played))
        require(frame["unplayed_by_rank"] == {value: live[value] for value in RANKS}, "Unplayed pool truth mismatch")
        require(set(frame["images"]) == {"hand", "table", "board"}, "Missing rendered view")
        paths = {role: image_path(folder, record) for role, record in frame["images"].items()}
        board = read_image(paths["board"])
        require(board.shape == (1179, 2556, 3), "Board geometry mismatch")
        for role, cards, x, y in (("hand", frame["hands"]["self"], 80, 740), ("table", table["card_ids"], 1000, 260)):
            fragment = read_image(paths[role])
            height, width = fragment.shape[:2]
            require(np.array_equal(fragment, board[y:y+height, x:x+width]), "Board and exported region differ")
            detected = reader.recognize(str(paths[role]))
            expected = [card.split(":")[0] for card in cards]
            require([item.rank for item in detected] == expected, f"{role} ranks mismatch at step {step}")
            require(all(item.confidence >= DEFAULT_CONFIDENCE_THRESHOLD for item in detected), "Recognition confidence below existing threshold")
            totals["recognized_cards"] += len(detected)
        totals["frames"] += 1
    require(winner in players and game["frames"][-1]["winner"] == winner, "Game did not reach settlement")
    result = {**dict(totals), "winner": winner, "final_unplayed": sum(game["frames"][-1]["unplayed_by_rank"].values()), "waste": len(waste)}
    if player_count == 3:
        result.update(player_count=3, winning_side="landlord" if winner == game["landlord"] else "farmers")
    return result


def verify_counter(game: dict, folder: Path, runtime: Path) -> dict:
    runtime.mkdir(parents=True, exist_ok=False)
    importer = Importer(runtime / "archive")
    counter = CardCounter()
    replay = PlayReplay(game["round_id"])
    archives, observations = [], []
    duplicates = 0

    def submit(event_id, cards, proof):
        result = counter.apply_table_event(event_id, cards, proof)
        if result.duplicate:
            return EventInference(status=DUPLICATE, reason="Synthetic event already confirmed")
        if not result.deducted:
            return EventInference(status=INCONSISTENT, reason="Synthetic deduction failed")
        return EventInference(status=CONFIRMED, event_id=event_id, cards=result.deducted)

    for frame in game["frames"]:
        record = importer.import_single(image_path(folder, frame["images"]["board"]))
        archives.append(record)
        action = frame["action"]
        if action["kind"] == "deal":
            require(counter.total_remaining() == 54, "Deal changed existing counter")
            continue
        key = PlayIdentity(game["round_id"], action["turn"], action["player"])
        cards = tuple(card.split(":")[0] for card in action["card_ids"])
        stamp = record.decoded_pixel_hash()
        observation = FrameObservation(game["round_id"], stamp, "table", action["kind"], cards, key, True)
        proof = {
            "filename": record.src.name, "sha256": record.sha256, "archive": str(record.stored),
            "pixel_sha256": stamp, "roi": [1012, 272, 100, 140], "roi_version": "synthetic-replay-v1",
            "round_id": key.round_id, "turn": key.turn, "player": key.player,
            "data_origin": "synthetic", "physical_card_ids": list(action["card_ids"]),
        }
        if action["kind"] == "pass":
            before = deepcopy(counter.to_dict())
            require(replay.observe(observation).status == "PASSED", "Pass observation failed")
            require(counter.to_dict() == before, "Pass changed counter")
        else:
            require(replay.confirm_observation(observation, lambda event, values: submit(event, values, proof)).status == CONFIRMED, "Confirmed play failed")
            observations.append((observation, proof))
            before = deepcopy(counter.to_dict())
            require(replay.confirm_observation(observation, lambda event, values: submit(event, values, proof)).status == DUPLICATE, "Repeated event was not rejected")
            require(counter.to_dict() == before, "Repeated event changed counter")
            duplicates += 1
        require(counter.remaining == frame["unplayed_by_rank"], "Counter differs from complete synthetic truth")
    before_counter = deepcopy(counter.to_dict())
    before_identity = replay.identity_state()
    session_path = runtime / "session.json"
    ReviewSession(counter, replay, archives).save(session_path)
    restored = ReviewSession.load(session_path, importer.imported_dir)
    counter, replay = restored.counter, restored.replay
    require(counter.to_dict() == before_counter and replay.identity_state() == before_identity, "Save/reopen changed state")
    for observation, proof in observations:
        require(replay.confirm_observation(observation, lambda event, values: submit(event, values, proof)).status == DUPLICATE, "Reopened event was not rejected")
        require(counter.to_dict() == before_counter, "Reopened duplicate changed counter")
    return {
        "confirmed_events": len(observations), "duplicates_blocked": duplicates,
        "duplicates_blocked_after_reopen": len(observations), "save_reopen_equal": True,
        "final_unplayed_including_waste": counter.total_remaining(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--episode", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    game = json.loads(args.episode.read_text(encoding="utf-8-sig"))
    result = validate_manifest(game, args.episode.parent)
    with args.output.open("x", encoding="utf-8") as stream:
        json.dump(result, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
