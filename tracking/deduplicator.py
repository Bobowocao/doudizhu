"""Task 6 去重器（说明书 §9.2、§9.5）。

只做精确去重，不做感知哈希：
- 图片去重：靠文件 SHA-256；同一文件再导一次算重复。
  同一局面的不同截图（重截、压缩、裁剪后）哈希不同，
  不算重复——这是已知局限，不冒充智能去重，见旧 dedup.py。
- 事件去重：靠事件号；同一事件号再提交算重复。
去重器本身不扣牌、不改计数器，只回答“见过没有”。
"""
from __future__ import annotations


class Deduplicator:
    def __init__(self) -> None:
        self._seen_hashes: set[str] = set()
        self._seen_event_ids: set[str] = set()

    def is_duplicate_image(self, image_hash: str) -> bool:
        return image_hash in self._seen_hashes

    def mark_image(self, image_hash: str) -> bool:
        """首次见返回 True，已见过返回 False；两种情况都不抛异常。"""
        if image_hash in self._seen_hashes:
            return False
        self._seen_hashes.add(image_hash)
        return True

    def is_duplicate_event(self, event_id: str) -> bool:
        return event_id in self._seen_event_ids

    def mark_event(self, event_id: str) -> bool:
        if event_id in self._seen_event_ids:
            return False
        self._seen_event_ids.add(event_id)
        return True

    def reset(self) -> None:
        self._seen_hashes.clear()
        self._seen_event_ids.clear()
