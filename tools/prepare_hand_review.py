"""手牌人工复核包与结果校验工具。

只处理 hand 区域的 rank_multiset：
- prepare: 生成可整体移动的离线 HTML 复核包。
- validate: 校验人工导出的复核 JSON、路径、哈希、身份与点数。

本工具不执行识别、不生成正式评分，也不验证复核人的现实身份。
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import os
import sys
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path, PurePosixPath
from typing import Optional, Sequence

from vision.image_io import read_image, write_image

SCHEMA_VERSION = "hand-review-v1"
VALIDATION_SCHEMA_VERSION = "hand-review-validation-v1"
REVIEW_STATUSES = ("unreviewed", "uncertain", "confirmed")
STATUS_LABELS = {
    "unreviewed": "未复核",
    "uncertain": "仍不确定",
    "confirmed": "已确认手牌点数",
}
SCOPE_REGION = "hand"
SCOPE_CONTENT = "rank_multiset"
MAX_HAND_CARDS = 20
IMAGE_SUFFIXES = (".jpg", ".jpeg", ".png")
OUTPUT_EXISTS_CODE = 2
INVALID_INPUT_CODE = 1
LIMITED_TO = "本工具只确认 hand rank_multiset（hand 区域牌点多重集）；不确认逐牌定位框、桌面出牌或整图真值。"

RANK_ORDER = ["大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
_RANK_ALIASES = {
    "大王": "大王", "大": "大王", "BJ": "大王", "bj": "大王",
    "小王": "小王", "小": "小王", "SJ": "小王", "sj": "小王",
}
for _rank in RANK_ORDER:
    _RANK_ALIASES.setdefault(_rank, _rank)
for _rank in ("A", "K", "Q", "J"):
    _RANK_ALIASES.setdefault(_rank.lower(), _rank)
MAX_RANK_COUNTS = {rank: (1 if rank in ("大王", "小王") else 4) for rank in RANK_ORDER}

_AUTO_IDENTITY_TOKENS = (
    "model", "machine", "vlm", "muse", "automatic", "automation", "auto-review", "auto_",
    "algorithm", "gpt", "llm", "system", "bot", "robot", "service", "script",
    "cron", "daemon", "scheduled", "rpa", "api",
    "模型", "机器", "自动", "算法", "系统", "机器人", "服务", "脚本",
)
_HUMAN_IDENTITY_VALUES = {
    "human", "manual", "user", "operator", "person",
    "human_reviewer", "human_review", "human_confirmation", "human_confirmed",
    "human_verified", "human_reviewed", "human_ui", "human_source",
    "human_labeler", "human_annotator",
    "manual_reviewer", "manual_review", "manual_confirmation", "manual_confirmed",
    "manual_verified", "manual_reviewed", "manual_labeler", "manual_annotator",
    "reviewer_human",
    "人工", "用户", "人工复核", "人工确认", "人工审核",
}


def _contains_auto_identity(value) -> bool:
    text = str(value or "").strip().lower()
    return bool(text) and any(token in text for token in _AUTO_IDENTITY_TOKENS)


def _normalize_identity_value(value) -> str:
    text = str(value or "").strip().lower().replace("-", "_").replace(" ", "_")
    while "__" in text:
        text = text.replace("__", "_")
    return text.strip("_")


def _is_explicit_human_identity(value) -> bool:
    text = _normalize_identity_value(value)
    return bool(text) and not _contains_auto_identity(text) and text in _HUMAN_IDENTITY_VALUES


def validate_human_identity(identity_type, reviewer_id) -> tuple[bool, Optional[str]]:
    """与评估工具已验收规则保持同等级的严格人工身份判定。"""
    if not isinstance(identity_type, str) or not identity_type.strip():
        return False, "缺少明确的人工身份类型"
    type_text = identity_type.strip()
    if _contains_auto_identity(type_text):
        return False, f"身份类型明确为自动来源：{type_text}"
    if not _is_explicit_human_identity(type_text):
        return False, f"身份类型未明确为人工：{type_text}"
    if not isinstance(reviewer_id, str) or not reviewer_id.strip():
        return False, "缺少复核人"
    reviewer_text = reviewer_id.strip()
    if _contains_auto_identity(reviewer_text):
        return False, f"复核人指向自动来源：{reviewer_text}"
    return True, None


def normalize_rank_token(token) -> str:
    text = str(token or "").strip()
    if text in _RANK_ALIASES:
        return _RANK_ALIASES[text]
    raise ValueError(f"无法识别点数：{text!r}")


def parse_rank_input(text: str) -> list[str]:
    if not isinstance(text, str):
        raise ValueError("点数输入必须是字符串")
    normalized = text
    for sep in ("，", "；", ";", "/", "|", "\n", "\r", "\t", ","):
        normalized = normalized.replace(sep, " ")
    tokens = [token for token in normalized.split(" ") if token]
    if not tokens:
        return []
    return [normalize_rank_token(token) for token in tokens]


def validate_rank_multiset(ranks, allow_empty: bool = True) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    if not isinstance(ranks, list):
        return [], ["人工答案必须是点数数组"]
    canonical: list[str] = []
    for index, value in enumerate(ranks):
        if not isinstance(value, str):
            errors.append(f"第 {index + 1} 个点数类型非法：{value!r}")
            continue
        try:
            canonical.append(normalize_rank_token(value))
        except ValueError:
            errors.append(f"第 {index + 1} 个点数无效：{value!r}")
    if not canonical and not allow_empty:
        errors.append("已确认状态的人工答案不能为空；本轮不支持确认空手牌")
    if len(canonical) > MAX_HAND_CARDS:
        errors.append(f"手牌总张数 {len(canonical)} 超过上限 {MAX_HAND_CARDS}")
    counts = Counter(canonical)
    for rank, count in counts.items():
        limit = MAX_RANK_COUNTS[rank]
        if count > limit:
            errors.append(f"点数 {rank} 的张数 {count} 超过上限 {limit}")
    return canonical, errors


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _now_iso() -> str:
    return datetime.now().astimezone().isoformat()


def _json_write(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def _safe_relative_path(value, project_root: Path, expected_dir: Path) -> tuple[Path, str]:
    if not isinstance(value, str) or not value.strip():
        raise ValueError("路径必须是非空相对路径")
    raw = value.strip().replace("\\", "/")
    pure = PurePosixPath(raw)
    if pure.is_absolute() or pure.drive:
        raise ValueError(f"路径必须是相对路径：{value!r}")
    if any(part in ("", ".", "..") for part in pure.parts):
        raise ValueError(f"路径包含非法片段：{value!r}")
    resolved = (project_root / Path(*pure.parts)).resolve()
    expected = expected_dir.resolve()
    if not resolved.is_relative_to(expected):
        raise ValueError(f"路径越出预期目录：{value!r}")
    return resolved, pure.as_posix()


def _validate_roi(region, width: int, height: int) -> tuple[Optional[list[int]], Optional[str]]:
    if not isinstance(region, (list, tuple)) or len(region) != 4:
        return None, "hand ROI 缺失或不是四元列表"
    try:
        x, y, w, h = (int(v) for v in region)
    except (TypeError, ValueError):
        return None, "hand ROI 含非法坐标"
    if w <= 0 or h <= 0:
        return None, "hand ROI 宽高必须为正数"
    if x < 0 or y < 0 or x + w > width or y + h > height:
        return None, f"hand ROI 越界：{ [x, y, w, h] }，图片 {width}x{height}"
    return [x, y, w, h], None


def _empty_human_review() -> dict:
    return {
        "review_status": "unreviewed",
        "ranks": [],
        "uncertainty": "",
        "notes": "",
        "reviewer_id": None,
        "identity_type": None,
        "scope": SCOPE_REGION,
        "content": SCOPE_CONTENT,
        "confirmed_at": None,
    }


def _discover_images(project_root: Path) -> list[Path]:
    raw_dir = project_root / "dataset" / "raw"
    images = [p for p in raw_dir.iterdir() if p.is_file() and p.suffix.lower() in IMAGE_SUFFIXES]
    return sorted(images, key=lambda p: p.name.casefold())


def _load_annotation(path: Path) -> tuple[Optional[dict], Optional[str], Optional[str]]:
    if not path.is_file():
        return None, None, None
    try:
        sha = _sha256(path)
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return None, sha, "标注根节点不是 JSON 对象"
        return data, sha, None
    except Exception as exc:
        return None, None, f"标注读取/解析失败：{type(exc).__name__}: {exc}"


def _machine_ranks(annotation: dict) -> list:
    glyphs = annotation.get("glyphs") if isinstance(annotation, dict) else None
    if not isinstance(glyphs, list):
        return []
    return [g.get("rank") if isinstance(g, dict) else g for g in glyphs]


def prepare_pack(output_dir, project_root: Optional[Path] = None) -> dict:
    root = Path(project_root).resolve() if project_root else Path(__file__).resolve().parents[1]
    out = Path(output_dir).resolve()
    if out.exists():
        raise FileExistsError(f"输出目录已存在，拒绝覆盖：{out}")

    images = _discover_images(root)
    out.mkdir(parents=True, exist_ok=False)
    (out / "assets" / "images").mkdir(parents=True)
    (out / "assets" / "roi").mkdir(parents=True)

    items = []
    manifest_items = []
    for index, image_path in enumerate(images, start=1):
        errors: list[str] = []
        try:
            source_bytes = image_path.read_bytes()
            image_sha = hashlib.sha256(source_bytes).hexdigest()
        except Exception as exc:
            source_bytes = None
            image_sha = None
            errors.append(f"读取原图失败：{type(exc).__name__}: {exc}")
        img = None
        width = height = None
        try:
            img = read_image(image_path)
            height, width = int(img.shape[0]), int(img.shape[1])
        except Exception as exc:
            errors.append(f"图片无法解码：{type(exc).__name__}: {exc}")

        stem = image_path.stem
        annotation_path = root / "dataset" / "annotations" / f"{stem}.json"
        annotation, annotation_sha, annotation_error = _load_annotation(annotation_path)
        if annotation_error:
            errors.append(annotation_error)
        annotation_present = annotation_path.is_file()
        annotation_rel = annotation_path.relative_to(root).as_posix() if annotation_present else None
        annotation_data = annotation or {}

        asset_name = f"img_{index:04d}{image_path.suffix.lower()}"
        asset_rel = f"assets/images/{asset_name}"
        asset_path = out / asset_rel
        if source_bytes is not None:
            asset_path.write_bytes(source_bytes)
        else:
            asset_path.write_bytes(b"")

        roi_box = None
        roi_reason = None
        roi_asset_rel = None
        regions = annotation_data.get("regions") if isinstance(annotation_data, dict) else None
        region = regions.get("hand") if isinstance(regions, dict) else None
        if not annotation_present:
            roi_reason = "原标注不存在，无法取得 hand ROI"
        elif annotation is None:
            roi_reason = annotation_error or "原标注不可用"
        elif img is None or width is None or height is None:
            roi_reason = "原图不可解码，无法生成 hand ROI"
        else:
            roi_box, roi_reason = _validate_roi(region, width, height)
            if roi_box is not None:
                x, y, w, h = roi_box
                roi_asset_rel = f"assets/roi/img_{index:04d}_hand.png"
                try:
                    write_image(out / roi_asset_rel, img[y:y + h, x:x + w])
                except Exception as exc:
                    roi_asset_rel = None
                    roi_reason = f"hand ROI 写出失败：{type(exc).__name__}: {exc}"

        candidates = _machine_ranks(annotation_data)
        review_id = f"hand-{index:04d}-{(image_sha or 'unknown')[:12]}"
        item = {
            "review_id": review_id,
            "image": {
                "filename": image_path.name,
                "source_relative_path": image_path.relative_to(root).as_posix(),
                "asset_relative_path": asset_rel,
                "sha256": image_sha,
                "width": width,
                "height": height,
            },
            "annotation": {
                "source_relative_path": annotation_rel,
                "sha256": annotation_sha,
                "present": annotation_present,
            },
            "game_id": annotation_data.get("game_id"),
            "holding_id": annotation_data.get("holding_id"),
            "roi": {
                "status": "ok" if roi_asset_rel else "unavailable",
                "box": roi_box,
                "asset_relative_path": roi_asset_rel,
                "reason": roi_reason,
            },
            "machine_candidate": {
                "ranks": candidates,
                "status": "candidate_not_human_confirmed",
                "source": "dataset/annotations glyphs[].rank",
                "annotation_sha256": annotation_sha,
            },
            "human_review": _empty_human_review(),
            "input_errors": errors,
        }
        items.append(item)
        manifest_items.append({
            "review_id": review_id,
            "image": dict(item["image"]),
            "annotation": dict(item["annotation"]),
            "game_id": item["game_id"],
            "holding_id": item["holding_id"],
            "roi": dict(item["roi"]),
            "machine_candidate": dict(item["machine_candidate"]),
            "input_errors": list(errors),
        })

    review = {
        "schema_version": SCHEMA_VERSION,
        "generated_at": _now_iso(),
        "scope": {"region": SCOPE_REGION, "content": SCOPE_CONTENT},
        "limited_to": LIMITED_TO,
        "identity_note": "本格式只记录用户声明与证据，不验证复核人的现实身份。",
        "accepted_rank_tokens": list(RANK_ORDER),
        "input_help": "用逗号、空格、分号分隔；保留重复点数；大王、小王分别输入。示例：大王 小王 A A K 10",
        "items": items,
    }
    review_path = out / "review_template.json"
    _json_write(review_path, review)
    (out / "index.html").write_text(_render_index_html(review), encoding="utf-8")
    (out / "README.md").write_text(_render_package_readme(len(items)), encoding="utf-8")

    package_files = {}
    for name in ("review_template.json", "index.html", "README.md"):
        package_files[name] = _sha256(out / name)
    manifest = {
        "schema_version": SCHEMA_VERSION,
        "generated_at": review["generated_at"],
        "tool": "tools.prepare_hand_review",
        "project_root": str(root),
        "source_image_count": len(images),
        "items": manifest_items,
        "package_files": package_files,
        "evidence_note": "machine_candidate 是原标注候选，不是人工确认；human_review 初始为空。",
    }
    _json_write(out / "manifest.json", manifest)
    return {
        "status": "prepared",
        "output_dir": str(out),
        "total_items": len(images),
        "review_template": str(review_path),
        "manifest": str(out / "manifest.json"),
        "package_files": package_files,
    }

def _render_package_readme(total_items: int) -> str:
    return f"""# 手牌人工复核包

本包包含 {total_items} 张真实截图。它只处理 hand 区域的牌点多重集，不是逐牌定位框、桌面出牌或整图真值。

## 使用步骤

1. 双击 `index.html`，用本地浏览器打开；无需服务器或网络。
2. 逐张查看原图和 hand ROI。左侧是机器候选，右侧是你的人工填写区。
3. 用空格、逗号或分号分隔点数，重复牌点要重复写。例如：`大王 小王 A A K 10`。
4. 状态选择：
   - `未复核`：还没有查看或还没有填写。
   - `仍不确定`：截图看不清，无法可靠确认。
   - `已确认手牌点数`：你已经人工核对，并填写复核人。
5. 点击“保存该条人工结论”。只有这一步会为“已确认”写入确认时间。
6. 点击“复制候选”只会把候选复制到输入框，不会改变状态，也不会自动确认。
7. 所有条目处理完后，点击“导出复核 JSON”，确认浏览器下载 `review_result.json`。
8. 用命令行校验：

```powershell
& "D:\\doudizhu-counter\\.venv\\Scripts\\python.exe" -B -m tools.prepare_hand_review validate "review_result.json" "新的校验输出目录"
```

## 重要边界

- 机器候选明确标注为“候选，尚未人工确认”，不能当作人工答案。
- 页面只记录你的声明和证据，不验证复核人的现实身份。
- 本工具不输出正式准确率、Precision、Recall 或 F1。
- 本工具不确认逐牌定位框、桌面出牌或整图真值。
"""


def _render_index_html(review: dict) -> str:
    embedded = json.dumps(review, ensure_ascii=False).replace("</", "<\\/")
    html = r"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>手牌人工复核</title>
<style>
:root { color-scheme: light; font-family: "Microsoft YaHei", "Segoe UI", sans-serif; }
body { margin: 0; background: #f3f5f7; color: #1d2733; }
header { position: sticky; top: 0; z-index: 2; background: #14212e; color: white; padding: 16px 22px; box-shadow: 0 2px 10px rgba(0,0,0,.18); }
header h1 { font-size: 21px; margin: 0 0 6px; }
header p { margin: 4px 0; color: #c6d2df; font-size: 13px; }
header button { margin-top: 8px; border: 0; border-radius: 8px; padding: 9px 16px; background: #f0b35b; color: #1d2733; font-weight: 700; cursor: pointer; }
main { max-width: 1180px; margin: 20px auto; padding: 0 16px 40px; }
.item { background: white; border-radius: 12px; padding: 16px; margin-bottom: 18px; box-shadow: 0 2px 8px rgba(15,30,50,.08); }
.item-head { display: flex; flex-wrap: wrap; gap: 8px 18px; align-items: center; justify-content: space-between; }
.item-head h2 { font-size: 17px; margin: 0; word-break: break-all; }
.badge { display: inline-block; padding: 4px 9px; border-radius: 99px; background: #e9eef4; font-size: 12px; }
.badge.confirmed { background: #d8f1dd; color: #17652b; }
.badge.uncertain { background: #fff0cf; color: #815b00; }
.meta { color: #526475; font-size: 13px; line-height: 1.7; margin: 10px 0; word-break: break-all; }
.views { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; align-items: start; }
.views figure { margin: 0; background: #f7f9fb; border: 1px solid #e1e7ee; border-radius: 8px; padding: 8px; }
.views img { display: block; width: 100%; height: auto; border-radius: 5px; }
figcaption { color: #526475; font-size: 12px; margin-top: 6px; }
.candidate { background: #eef4ff; border-left: 4px solid #5b83c8; padding: 10px 12px; border-radius: 6px; margin: 12px 0; }
.candidate strong { color: #274f9b; }
.chips span { display: inline-block; background: white; border: 1px solid #c8d8ef; border-radius: 99px; padding: 2px 8px; margin: 3px 4px 0 0; }
.editor { border-top: 1px solid #e1e7ee; margin-top: 12px; padding-top: 12px; }
.editor label { display: block; font-size: 13px; color: #405366; margin: 10px 0 4px; }
.editor input[type=text], .editor select, .editor textarea { width: 100%; box-sizing: border-box; border: 1px solid #bfcbd8; border-radius: 7px; padding: 9px; font: inherit; background: white; }
.editor textarea { min-height: 58px; resize: vertical; }
.row { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; }
.actions { margin-top: 12px; display: flex; gap: 8px; flex-wrap: wrap; }
.actions button { border: 0; border-radius: 7px; padding: 8px 13px; cursor: pointer; }
.copy-candidate { background: #e5edff; color: #244d96; }
.save-item { background: #1e6f3d; color: white; font-weight: 700; }
.warning { background: #fff4d8; border-left: 4px solid #c58a17; padding: 10px; border-radius: 6px; color: #5d460e; }
.status-line { margin-top: 10px; font-size: 13px; color: #405366; }
.help { color: #526475; font-size: 13px; line-height: 1.8; }
.note { background: #fff; border-radius: 10px; padding: 14px 18px; margin-bottom: 18px; }
@media (max-width: 760px) { .views, .row { grid-template-columns: 1fr; } }
</style>
</head>
<body>
<header>
  <h1>手牌人工复核</h1>
  <p>确认范围：hand 区域 · 内容：rank_multiset（只确认真实手牌点数及重复次数）</p>
  <p>机器候选不是人工答案。只有填写复核人并点击“保存该条人工结论”才会记录确认。</p>
  <button id="export-review" type="button">导出复核 JSON</button>
  <span id="confirmed-count" class="badge">有效确认：0 / __TOTAL__</span>
</header>
<main>
  <section class="note">
    <div class="help">
      <strong>填写规则：</strong>点数用空格、逗号或分号分隔；重复点数要重复写；大王、小王分别写。
      示例：<code>大王 小王 A A K 10</code>。看不清时请选择“仍不确定”，不要猜测确认。
      本记录只代表你的声明和证据，不验证复核人的现实身份；也不确认逐牌定位框或整图真值。
    </div>
  </section>
  <div id="review-list"></div>
</main>
<script id="review-data" type="application/json">__REVIEW_JSON__</script>
<script>
const initialReview = JSON.parse(document.getElementById('review-data').textContent);
const state = JSON.parse(JSON.stringify(initialReview));
const dirty = new Set();
const rankOrder = ["大王","小王","2","A","K","Q","J","10","9","8","7","6","5","4","3"];
const maxCounts = Object.fromEntries(rankOrder.map(r => [r, (r === "大王" || r === "小王") ? 1 : 4]));
const aliases = {"大":"大王","大王":"大王","小":"小王","小王":"小王","BJ":"大王","bj":"大王","SJ":"小王","sj":"小王"};
rankOrder.forEach(r => aliases[r] = r);
["a","k","q","j"].forEach(r => aliases[r] = r.toUpperCase());
function esc(value) {
  return String(value == null ? "" : value).replace(/[&<>"']/g, ch => ({"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;","'":"&#39;"}[ch]));
}
function parseRanks(text) {
  const parts = String(text || "").replace(/[，；;\/|,\n\r\t]/g, " ").split(/\s+/).filter(Boolean);
  const ranks = parts.map(token => {
    if (!(token in aliases)) throw new Error("无法识别点数：" + token);
    return aliases[token];
  });
  const counts = {};
  ranks.forEach(r => counts[r] = (counts[r] || 0) + 1);
  Object.entries(counts).forEach(([r, n]) => {
    if (n > maxCounts[r]) throw new Error("点数 " + r + " 超过上限 " + maxCounts[r]);
  });
  if (ranks.length > 20) throw new Error("手牌总张数不能超过 20");
  return ranks;
}
function statusLabel(status) {
  return {"unreviewed":"未复核","uncertain":"仍不确定","confirmed":"已确认手牌点数"}[status] || status;
}
function cardHtml(item, index) {
  const h = item.human_review;
  const game = item.game_id == null || item.game_id === "" ? "未知" : item.game_id;
  const holding = item.holding_id == null || item.holding_id === "" ? "未知" : item.holding_id;
  const roi = item.roi && item.roi.status === "ok"
    ? `<figure><img src="${esc(item.roi.asset_relative_path)}" alt="hand ROI"><figcaption>hand ROI 裁剪</figcaption></figure>`
    : `<figure><div class="warning">ROI 不可用：${esc((item.roi && item.roi.reason) || "无原因记录")}</div><figcaption>保留原图供查看</figcaption></figure>`;
  const candidates = (item.machine_candidate.ranks || []).map(r => `<span>${esc(r)}</span>`).join("");
  return `<article class="item" data-index="${index}">
    <div class="item-head"><h2>${esc(item.image.filename)}</h2><span class="badge ${esc(h.review_status)}" data-status-badge>${esc(statusLabel(h.review_status))}</span></div>
    <div class="meta">图片：${esc(item.image.source_relative_path)}<br>SHA-256：${esc(item.image.sha256)}<br>尺寸：${esc(item.image.width)} × ${esc(item.image.height)} · game_id：${esc(game)} · holding_id：${esc(holding)}<br>scope：hand · content：rank_multiset</div>
    <div class="views"><figure><img src="${esc(item.image.asset_relative_path)}" alt="原图"><figcaption>原始截图</figcaption></figure>${roi}</div>
    <div class="candidate"><strong>机器候选点数：候选，尚未人工确认</strong><div class="chips">${candidates || "（无候选）"}</div></div>
    <div class="editor">
      <label>人工填写手牌点数（可重复）</label>
      <textarea class="rank-input" placeholder="示例：大王 小王 A A K 10">${esc((h.ranks || []).join(" "))}</textarea>
      <div class="actions"><button class="copy-candidate" type="button">复制候选到编辑区</button></div>
      <div class="row">
        <div><label>复核状态</label><select class="status-select">${Object.entries({unreviewed:"未复核",uncertain:"仍不确定",confirmed:"已确认手牌点数"}).map(([v,label]) => `<option value="${v}" ${h.review_status === v ? "selected" : ""}>${label}</option>`).join("")}</select></div>
        <div><label>复核人标识</label><input type="text" class="reviewer-input" value="${esc(h.reviewer_id || "")}" placeholder="请输入你的标识"></div>
      </div>
      <div class="row">
        <div><label>人工身份类型</label><select class="identity-select"><option value="">请选择</option>${[["human","human"],["manual","manual"],["human_reviewer","human_reviewer"],["人工复核","人工复核"]].map(([v,label]) => `<option value="${v}" ${h.identity_type === v ? "selected" : ""}>${label}</option>`).join("")}</select></div>
        <div><label>仍不确定的说明</label><input type="text" class="uncertainty-input" value="${esc(h.uncertainty || "")}" placeholder="看不清时填写"></div>
      </div>
      <label>备注</label><textarea class="notes-input">${esc(h.notes || "")}</textarea>
      <div class="actions"><button class="save-item" type="button">保存该条人工结论</button></div>
      <div class="status-line" data-saved-line>${h.confirmed_at ? "确认时间：" + esc(h.confirmed_at) : "尚未确认。未确认条目不会计入有效确认。"}</div>
    </div>
  </article>`;
}
function render() {
  document.getElementById("review-list").innerHTML = state.items.map(cardHtml).join("");
}
function updateStats() {
  const n = state.items.filter(item => item.human_review.review_status === "confirmed" && item.human_review.confirmed_at).length;
  document.getElementById("confirmed-count").textContent = `有效确认：${n} / ${state.items.length}`;
}
function markDirty(card) {
  dirty.add(Number(card.dataset.index));
  card.dataset.dirty = "1";
}
document.addEventListener("input", event => {
  const card = event.target.closest(".item");
  if (card) markDirty(card);
});
document.addEventListener("change", event => {
  const card = event.target.closest(".item");
  if (card) markDirty(card);
});
document.addEventListener("click", event => {
  const card = event.target.closest(".item");
  if (!card) return;
  const index = Number(card.dataset.index);
  const item = state.items[index];
  if (event.target.classList.contains("copy-candidate")) {
    card.querySelector(".rank-input").value = (item.machine_candidate.ranks || []).join(" ");
    markDirty(card);
    return;
  }
  if (!event.target.classList.contains("save-item")) return;
  const status = card.querySelector(".status-select").value;
  let ranks;
  try {
    ranks = parseRanks(card.querySelector(".rank-input").value);
  } catch (err) {
    alert(err.message);
    return;
  }
  const reviewer = card.querySelector(".reviewer-input").value.trim();
  const identity = card.querySelector(".identity-select").value;
  const uncertainty = card.querySelector(".uncertainty-input").value.trim();
  const notes = card.querySelector(".notes-input").value.trim();
  if (status === "confirmed") {
    if (!ranks.length) { alert("已确认手牌点数不能为空；本轮不支持确认空手牌。"); return; }
    if (!reviewer) { alert("已确认时必须填写复核人标识。"); return; }
    if (!identity) { alert("已确认时必须选择人工身份类型。"); return; }
    if (uncertainty) { alert("已确认时请将“仍不确定的说明”留空；无法确认请选择“仍不确定”。"); return; }
  }
  const h = item.human_review;
  h.review_status = status;
  h.ranks = ranks;
  h.uncertainty = uncertainty;
  h.notes = notes;
  h.scope = "hand";
  h.content = "rank_multiset";
  if (status === "confirmed") {
    h.reviewer_id = reviewer;
    h.identity_type = identity;
    h.confirmed_at = new Date().toISOString();
  } else {
    h.reviewer_id = null;
    h.identity_type = null;
    h.confirmed_at = null;
  }
  dirty.delete(index);
  delete card.dataset.dirty;
  const badge = card.querySelector("[data-status-badge]");
  badge.textContent = statusLabel(status);
  badge.className = "badge " + status;
  card.querySelector("[data-saved-line]").textContent = h.confirmed_at ? "确认时间：" + h.confirmed_at : "尚未确认。未确认条目不会计入有效确认。";
  updateStats();
});
document.getElementById("export-review").addEventListener("click", () => {
  if (dirty.size) {
    alert("有未保存的条目。请先点击每张卡的“保存该条人工结论”，再导出。导出不会自动确认。");
    return;
  }
  const blob = new Blob([JSON.stringify(state, null, 2)], {type: "application/json;charset=utf-8"});
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = "review_result.json";
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
});
render();
updateStats();
</script>
</body>
</html>"""
    return html.replace("__REVIEW_JSON__", embedded).replace("__TOTAL__", str(len(review.get("items", []))))

def _validate_confirmed_at(value, now: Optional[datetime] = None) -> tuple[bool, Optional[str]]:
    if value in (None, ""):
        return False, "确认时间缺失"
    if not isinstance(value, str):
        return False, "确认时间必须是 ISO 8601 字符串"
    try:
        parsed = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError:
        return False, f"确认时间无法解析：{value!r}"
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        return False, "确认时间必须包含时区"
    current = now or datetime.now().astimezone()
    if parsed > current + timedelta(minutes=5):
        return False, "确认时间不能是未来时间"
    if parsed.year < 2020:
        return False, "确认时间不合理"
    return True, None


def _item_validation(item, project_root: Path, now: datetime) -> dict:
    errors: list[str] = []
    result = {
        "review_id": None,
        "filename": None,
        "review_status": None,
        "record_status": "invalid",
        "confirmation_valid": False,
        "confirmed_ranks": None,
        "reviewer_id": None,
        "errors": errors,
    }
    if not isinstance(item, dict):
        errors.append("条目必须是 JSON 对象")
        return result

    review_id = item.get("review_id")
    if not isinstance(review_id, str) or not review_id.strip():
        errors.append("review_id 必须是非空字符串")
    result["review_id"] = review_id

    image = item.get("image")
    annotation = item.get("annotation")
    human = item.get("human_review")
    candidate = item.get("machine_candidate")
    if not isinstance(image, dict):
        errors.append("image 必须是对象")
        image = {}
    if not isinstance(annotation, dict):
        errors.append("annotation 必须是对象")
        annotation = {}
    if not isinstance(human, dict):
        errors.append("human_review 必须是对象")
        human = {}
    if not isinstance(candidate, dict):
        errors.append("machine_candidate 必须是对象")
        candidate = {}

    filename = image.get("filename")
    result["filename"] = filename
    if not isinstance(filename, str) or not filename.strip():
        errors.append("image.filename 必须是非空字符串")
    record_sha = image.get("sha256")
    record_sha_valid = (
        isinstance(record_sha, str)
        and len(record_sha) == 64
        and all(c in "0123456789abcdef" for c in record_sha.lower())
    )
    if not record_sha_valid:
        errors.append("image.sha256（图片 SHA-256）必须是 64 位十六进制字符串")
    width = image.get("width")
    height = image.get("height")
    if not isinstance(width, int) or isinstance(width, bool) or width <= 0:
        errors.append("image.width（图片宽度）必须是正整数")
    if not isinstance(height, int) or isinstance(height, bool) or height <= 0:
        errors.append("image.height（图片高度）必须是正整数")

    image_file = None
    image_rel = None
    try:
        image_file, image_rel = _safe_relative_path(
            image.get("source_relative_path"),
            project_root,
            project_root / "dataset" / "raw",
        )
    except ValueError as exc:
        errors.append(f"图片路径非法：{exc}")
    source_filename = PurePosixPath(image_rel).name if image_rel else None
    if source_filename and isinstance(filename, str) and filename != source_filename:
        errors.append(
            f"image.filename 与源图片路径文件名不一致：{filename!r} != {source_filename!r}"
        )
    if image_file is not None:
        if not image_file.is_file():
            errors.append("图片文件不存在")
        else:
            actual_sha = _sha256(image_file)
            if record_sha_valid and record_sha.lower() != actual_sha.lower():
                errors.append("图片哈希与记录不一致")
            try:
                img = read_image(image_file)
                actual_h, actual_w = int(img.shape[0]), int(img.shape[1])
                if width != actual_w:
                    errors.append(f"图片尺寸不一致：记录宽度 {width}，实际 {actual_w}")
                if height != actual_h:
                    errors.append(f"图片尺寸不一致：记录高度 {height}，实际 {actual_h}")
            except Exception as exc:
                errors.append(f"图片无法解码：{type(exc).__name__}: {exc}")

    source_stem = PurePosixPath(source_filename).stem if source_filename else ""
    expected_annotation = project_root / "dataset" / "annotations" / f"{source_stem}.json"
    annotation_present = annotation.get("present")
    annotation_rel = annotation.get("source_relative_path")
    annotation_sha = annotation.get("sha256")
    if expected_annotation.is_file():
        if annotation_present is not True:
            errors.append("原标注存在，但记录标记为不存在")
        expected_rel = expected_annotation.relative_to(project_root).as_posix()
        if annotation_rel != expected_rel:
            errors.append("标注路径与图片绑定不一致")
        else:
            try:
                ann_file, _ = _safe_relative_path(
                    annotation_rel, project_root, project_root / "dataset" / "annotations"
                )
                if not ann_file.is_file():
                    errors.append("标注文件不存在")
                elif not isinstance(annotation_sha, str) or annotation_sha.lower() != _sha256(ann_file).lower():
                    errors.append("标注哈希与记录不一致")
            except ValueError as exc:
                errors.append(f"标注路径非法：{exc}")
    else:
        if annotation_present is not False:
            errors.append("原标注不存在，但记录标记为存在")
        if annotation_rel is not None or annotation_sha is not None:
            errors.append("原标注不存在时，路径和哈希必须为空")

    status = human.get("review_status")
    result["review_status"] = status
    if status not in REVIEW_STATUSES:
        errors.append(f"review_status 非法：{status!r}")
    if human.get("scope") != SCOPE_REGION:
        errors.append("scope 必须为 hand")
    if human.get("content") != SCOPE_CONTENT:
        errors.append("content 必须为 rank_multiset")
    for field in ("uncertainty", "notes"):
        if not isinstance(human.get(field), str):
            errors.append(f"human_review.{field} 必须是字符串")
    for field in ("reviewer_id", "identity_type"):
        value = human.get(field)
        if value is not None and not isinstance(value, str):
            errors.append(f"human_review.{field} 必须是字符串或 null")
    for field in ("game_id", "holding_id"):
        value = item.get(field)
        if value is not None and not isinstance(value, str):
            errors.append(f"{field} 必须是字符串或 null")

    reviewer_ok = False
    if status == "confirmed":
        uncertainty = human.get("uncertainty")
        if isinstance(uncertainty, str) and uncertainty.strip():
            errors.append("confirmed 状态不能包含未解决的不确定说明（human_review.uncertainty）")
        ranks, rank_errors = validate_rank_multiset(human.get("ranks"), allow_empty=False)
        errors.extend(rank_errors)
        result["confirmed_ranks"] = ranks
        identity_ok, identity_error = validate_human_identity(
            human.get("identity_type"), human.get("reviewer_id")
        )
        if not identity_ok:
            errors.append(identity_error or "人工身份无效")
        reviewer_ok = identity_ok
        time_ok, time_error = _validate_confirmed_at(human.get("confirmed_at"), now=now)
        if not time_ok:
            errors.append(time_error or "确认时间无效")
        result["reviewer_id"] = human.get("reviewer_id")
    else:
        ranks, rank_errors = validate_rank_multiset(human.get("ranks"), allow_empty=True)
        errors.extend(rank_errors)
        if human.get("confirmed_at") is not None:
            errors.append("未复核或仍不确定的条目不应有确认时间")
        result["confirmed_ranks"] = ranks

    if not isinstance(candidate.get("ranks"), list):
        errors.append("machine_candidate.ranks 必须是数组")
    if candidate.get("status") != "candidate_not_human_confirmed":
        errors.append("machine_candidate.status 非法")
    if status == "confirmed" and not human.get("ranks"):
        errors.append("已确认状态的人工答案不能为空；禁止回退使用 machine_candidate")

    result["confirmation_valid"] = bool(status == "confirmed" and not errors and reviewer_ok)
    if errors:
        result["record_status"] = "invalid"
    elif status == "confirmed":
        result["record_status"] = "valid_confirmed"
    elif status == "uncertain":
        result["record_status"] = "valid_uncertain"
    else:
        result["record_status"] = "valid_unreviewed"
    result["_image_rel"] = image_rel
    result["_image_sha"] = record_sha.lower() if record_sha_valid else None
    return result


def _write_validation_outputs(output_dir: Path, review_path: Path, review_sha: Optional[str], report: dict) -> None:
    output_dir.mkdir(parents=True, exist_ok=False)
    _json_write(output_dir / "validation_report.json", report)
    summary = report["summary"]
    lines = [
        "# 手牌人工复核校验汇总",
        "",
        f"- 复核 JSON：{review_path}",
        f"- 复核 JSON SHA-256：{review_sha or '无法读取'}",
        f"- 总条目数：{summary['total_items']}",
        f"- 有效人工确认：{summary['effective_confirmations']}",
        f"- 未复核：{summary['unreviewed']}",
        f"- 仍不确定：{summary['uncertain']}",
        f"- 非法条目：{summary['invalid_items']}",
        f"- 校验状态：{summary['validation_status']}",
        f"- 完成状态：{summary['completion_status']}",
        "",
        report["limited_to"],
        "",
        "## 条目",
    ]
    for item in report["items"]:
        reason = "；".join(item["errors"]) if item["errors"] else "无"
        lines.append(
            f"- {item.get('filename') or item.get('review_id')}: {item['record_status']}；{reason}"
        )
    if report.get("global_errors"):
        lines.append("")
        lines.append("## 全局错误")
        for error in report["global_errors"]:
            lines.append(f"- {error}")
    (output_dir / "validation_summary.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


def validate_review(review_json, output_dir, project_root: Optional[Path] = None) -> dict:
    root = Path(project_root).resolve() if project_root else Path(__file__).resolve().parents[1]
    review_path = Path(review_json).resolve()
    out = Path(output_dir).resolve()
    if out.exists():
        raise FileExistsError(f"校验输出目录已存在，拒绝覆盖：{out}")

    now = datetime.now().astimezone()
    data = None
    review_sha = None
    global_errors: list[str] = []
    if not review_path.is_file():
        global_errors.append("复核 JSON 文件不存在")
    else:
        try:
            review_sha = _sha256(review_path)
            data = json.loads(review_path.read_text(encoding="utf-8"))
        except Exception as exc:
            global_errors.append(f"复核 JSON 读取/解析失败：{type(exc).__name__}: {exc}")

    items = []
    if isinstance(data, dict):
        if data.get("schema_version") != SCHEMA_VERSION:
            global_errors.append(f"schema_version 必须为 {SCHEMA_VERSION}")
        if data.get("scope") != {"region": SCOPE_REGION, "content": SCOPE_CONTENT}:
            global_errors.append("顶层 scope 必须为 hand / rank_multiset")
        raw_items = data.get("items")
        if not isinstance(raw_items, list):
            global_errors.append("items 必须是数组")
            raw_items = []
    else:
        if data is not None:
            global_errors.append("复核 JSON 根节点必须是对象")
        raw_items = []

    seen_ids: dict[str, int] = {}
    seen_images: dict[str, int] = {}
    seen_shas: dict[str, int] = {}

    def mark_invalid(result: dict, message: str) -> None:
        if message not in result["errors"]:
            result["errors"].append(message)
        result["record_status"] = "invalid"
        result["confirmation_valid"] = False

    for raw_item in raw_items:
        item_result = _item_validation(raw_item, root, now)
        current_index = len(items)
        review_id = item_result.get("review_id")
        if isinstance(review_id, str) and review_id in seen_ids:
            message = f"review_id 重复：{review_id}"
            mark_invalid(item_result, message)
            mark_invalid(items[seen_ids[review_id]], message)
        elif isinstance(review_id, str) and review_id.strip():
            seen_ids[review_id] = current_index
        image_rel = item_result.pop("_image_rel", None)
        image_sha = item_result.pop("_image_sha", None)
        if image_rel in seen_images:
            message = f"图片绑定重复：{image_rel}"
            mark_invalid(item_result, message)
            mark_invalid(items[seen_images[image_rel]], message)
        elif image_rel:
            seen_images[image_rel] = current_index
        if image_sha in seen_shas:
            message = f"图片 SHA-256 绑定重复：{image_sha}"
            mark_invalid(item_result, message)
            mark_invalid(items[seen_shas[image_sha]], message)
        elif image_sha:
            seen_shas[image_sha] = current_index
        if item_result["errors"]:
            mark_invalid(item_result, item_result["errors"][0])
        items.append(item_result)

    invalid_items = sum(1 for item in items if item["record_status"] == "invalid")
    effective = sum(1 for item in items if item["confirmation_valid"])
    unreviewed = sum(1 for item in items if item["record_status"] == "valid_unreviewed")
    uncertain = sum(1 for item in items if item["record_status"] == "valid_uncertain")
    validation_status = "valid" if not global_errors and invalid_items == 0 else "invalid"
    total = len(items)
    if validation_status == "invalid":
        completion_status = "invalid"
    elif total and effective == total:
        completion_status = "complete"
    elif effective:
        completion_status = "partial"
    else:
        completion_status = "incomplete"

    report = {
        "schema_version": VALIDATION_SCHEMA_VERSION,
        "validated_at": _now_iso(),
        "review_json": str(review_path),
        "review_json_sha256": review_sha,
        "project_root": str(root),
        "scope": {"region": SCOPE_REGION, "content": SCOPE_CONTENT},
        "limited_to": LIMITED_TO + " 不输出正式准确率、Precision、Recall 或 F1。",
        "summary": {
            "total_items": total,
            "effective_confirmations": effective,
            "unreviewed": unreviewed,
            "uncertain": uncertain,
            "invalid_items": invalid_items,
            "structurally_valid_items": total - invalid_items,
            "validation_status": validation_status,
            "completion_status": completion_status,
        },
        "items": items,
        "global_errors": global_errors,
    }
    _write_validation_outputs(out, review_path, review_sha, report)
    return report


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="手牌人工复核包生成与结果校验")
    sub = parser.add_subparsers(dest="command", required=True)
    prepare_parser = sub.add_parser("prepare", help="生成离线复核包")
    prepare_parser.add_argument("output_dir", help="全新的复核包输出目录")
    prepare_parser.add_argument("--project-root", default=None, help="工程根目录")
    validate_parser = sub.add_parser("validate", help="校验导出的复核 JSON")
    validate_parser.add_argument("review_json", help="页面导出的 review_result.json")
    validate_parser.add_argument("output_dir", help="全新的校验输出目录")
    validate_parser.add_argument("--project-root", default=None, help="工程根目录")
    args = parser.parse_args(list(argv) if argv is not None else None)

    try:
        if args.command == "prepare":
            result = prepare_pack(args.output_dir, project_root=args.project_root)
            print(f"status=prepared total_items={result['total_items']} output_dir={result['output_dir']}")
            return 0
        report = validate_review(args.review_json, args.output_dir, project_root=args.project_root)
        summary = report["summary"]
        status = summary["validation_status"]
        print(
            f"validation_status={status} completion_status={summary['completion_status']} "
            f"effective_confirmations={summary['effective_confirmations']} "
            f"invalid_items={summary['invalid_items']} output_dir={Path(args.output_dir).resolve()}"
        )
        return 0 if status == "valid" else INVALID_INPUT_CODE
    except FileExistsError as exc:
        print(f"ERROR: output directory already exists: {exc}", file=sys.stderr)
        return OUTPUT_EXISTS_CODE
    except Exception as exc:
        print(f"ERROR: {type(exc).__name__}: {exc}", file=sys.stderr)
        return INVALID_INPUT_CODE


if __name__ == "__main__":
    raise SystemExit(main())
