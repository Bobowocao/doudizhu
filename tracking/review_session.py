"""手动复核会话的原子保存和校验恢复。"""
from __future__ import annotations

import json
import re
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from tempfile import NamedTemporaryFile

from capture.importer import ImportRecord
from game_profiles.doudizhu import initial_counts, normalize_rank
from state.counter import CardCounter
from tracking.play_replay import PlayIdentity, PlayReplay


VERSION = "table-review-v1"
HASH = re.compile(r"[0-9a-f]{64}")


@dataclass
class ReviewSession:
    counter: CardCounter
    replay: PlayReplay
    archives: list[ImportRecord]
    drafts: dict[str, dict] = field(default_factory=dict)

    def save(self, path: Path) -> None:
        data = {
            "format": VERSION, "counter": self.counter.to_dict(), "identity": self.replay.identity_state(),
            "archives": [{"name": rec.src.name, "sha256": rec.sha256} for rec in self.archives],
            "drafts": self.drafts,
        }
        temporary = None
        try:
            with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as output:
                temporary = Path(output.name)
                json.dump(data, output, ensure_ascii=False, allow_nan=False, indent=2)
                output.write("\n")
            temporary.replace(path)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)

    @classmethod
    def load(cls, path: Path, imported_dir: Path) -> "ReviewSession":
        data = json.loads(path.read_text(encoding="utf-8-sig"))
        if data.get("format") != VERSION:
            raise ValueError("不支持的桌面复核存档版本")
        counter_data = data["counter"]
        initial = initial_counts()
        remaining = counter_data["remaining"]
        if (set(remaining) != set(initial)
                or any(type(value) is not int or not 0 <= value <= initial[rank] for rank, value in remaining.items())
                or any(counter_data.get(key) for key in ("pending", "seen_hashes", "seen_pixel_hashes"))
                or not isinstance(counter_data["history"], list)
                or any(not isinstance(row, dict) for row in counter_data["history"])):
            raise ValueError("牌局计数存档无效")
        state = data["identity"]
        replay = PlayReplay.from_identity_state(state)
        expected = {
            PlayIdentity(replay.round_id, row["turn"], row["player"]).event_id: row
            for row in replay.identity_state()["turns"] if row["action"] == "play"
        }
        events = [row for row in counter_data["history"] if row.get("manual") == "table_event"]
        if len(events) != len(expected) or {item["event_id"] for item in events} != expected.keys():
            raise ValueError("事件身份和扣牌记录不一致")
        archives = []
        for item in data["archives"]:
            name, stamp = item["name"], item["sha256"]
            if not name or name in (".", "..") or any(c in name for c in "/\\:") or not HASH.fullmatch(stamp):
                raise ValueError("归档截图引用无效")
            archives.append(ImportRecord(Path(name), imported_dir / f"{stamp[:12]}_{name}", stamp))
        sources = {(rec.src.name, rec.sha256) for rec in archives}
        for event in events:
            row = expected[event["event_id"]]
            proof = event["evidence"]
            source = (proof["filename"], proof["sha256"])
            if (source not in sources or proof["pixel_sha256"] not in row["frames"]
                    or (proof["round_id"], proof["turn"], proof["player"]) != (replay.round_id, row["turn"], row["player"])
                    or Counter(event["deducted"]) != Counter(normalize_rank(card) for card in row["cards"])):
                raise ValueError("事件来源和扣牌记录不一致")
            comparison = proof.get("comparison")
            if comparison is not None and (
                not isinstance(comparison, dict)
                or (comparison.get("previous_filename"), comparison.get("previous_sha256")) not in sources
                or not isinstance(comparison.get("previous_pixel_sha256"), str)
                or not HASH.fullmatch(comparison["previous_pixel_sha256"])
                or comparison.get("order") != "import_order"
            ):
                raise ValueError("相邻帧证据引用无效")
            # Resolve saved evidence against the current archive folder, not a path from JSON.
            proof["archive"] = str(imported_dir / f"{source[1][:12]}_{source[0]}")
        drafts = data.get("drafts", {})
        stamps = {rec.sha256 for rec in archives}
        for frame, draft in drafts.items():
            roi = draft["roi"]
            if (not HASH.fullmatch(frame) or draft["sha256"] not in stamps
                    or draft["player"] not in (None, "self", "left", "right")
                    or type(draft["turn"]) is not int or not 0 <= draft["turn"] <= 999
                    or not isinstance(draft["cards"], str) or len(draft["cards"]) > 100
                    or (roi is not None and (not isinstance(roi, list) or len(roi) != 4
                                              or any(type(value) is not int or value < 0 for value in roi)))):
                raise ValueError("待复核草稿无效")
        return cls(CardCounter.from_dict(counter_data), replay, archives, drafts)
