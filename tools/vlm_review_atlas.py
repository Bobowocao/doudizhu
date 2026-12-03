"""Task 5.1 第二步A审核准备：候选标注人工审核图集生成工具。

本工具只生成审核图集、审核清单、文件清单和哈希校验报告。
不修改原始候选 JSON，不自动将 candidate 升级为真值，
不生成模板库，不做模板匹配，不改定位器，
不接点数识别管线，不接自动扣牌，不进 Task 7。

规则：
- 原始坐标和模型输出只读：本工具读 raw / validated JSON，
  绝不写回这两个目录；任何人工修正必须另存到
  review_corrections 目录，修正文件里同时记录
  original_bbox、corrected_bbox 和 correction_reason。
- 审核结果初始值一律为 None（未审核），可选值只有
  CORRECT、BOX_NEEDS_FIX、LABEL_WRONG、REVIEW；
  程序不得把任何样本自动填成 CORRECT。
- 放大裁剪保留上下文：框向外扩 40 像素，且裁剪区
  至少 120x120（以框中心为中心扩），不得只截字母内部；
  窄牌边（宽 5）因此也能看到左右牌面。
- 大小王覆盖判断：竖排条框高度 >= 50 判为“可能完整”，
  小于 50 判为“不完整（只含顶部字母）”；这是程序
  按 Step 2A 已定规则的机械判断，不是人工确认，
  人工审核时仍需以图为准。
"""
from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

REVIEW_RESULTS = ("CORRECT", "BOX_NEEDS_FIX", "LABEL_WRONG", "REVIEW")
CJK_FONT = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FALLBACK_FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"

SUIT_CN = {"spade": "黑桃", "heart": "红桃", "diamond": "方块", "club": "梅花", "none": "无花色", "unknown": "未知"}


def load_font(size: int):
    from PIL import ImageFont

    for path in (CJK_FONT, FALLBACK_FONT):
        try:
            if path.endswith(".ttc"):
                return ImageFont.truetype(path, size, index=0)
            return ImageFont.truetype(path, size)
        except Exception:
            continue
    return ImageFont.load_default()


def crop_with_context(img, bbox, margin: int = 40, min_size: int = 120):
    """返回 (裁剪图, 裁剪原点 x, 裁剪原点 y, 框在裁剪图中的坐标)。

    裁剪区 = 框向外扩 margin，且至少 min_size，超出图片边界时截断；
    框本身完整保留在裁剪区内（裁剪区包含框，不切框）。
    """
    x, y, w, h = [int(v) for v in bbox]
    cx, cy = x + w // 2, y + h // 2
    x0 = min(x - margin, cx - min_size // 2)
    y0 = min(y - margin, cy - min_size // 2)
    x1 = max(x + w + margin, cx + min_size // 2)
    y1 = max(y + h + margin, cy + min_size // 2)
    x0 = max(0, x0)
    y0 = max(0, y0)
    x1 = min(img.width, x1)
    y1 = min(img.height, y1)
    crop = img.crop((x0, y0, x1, y1))
    box_in_crop = (x - x0, y - y0, w, h)
    return crop, x0, y0, box_in_crop


def joker_coverage_full(rank: str, bbox) -> bool | None:
    """大小王覆盖判断：非大小王返回 None；大小王按框高 >= 50 判断。"""
    if rank not in ("大王", "小王"):
        return None
    if len(bbox) != 4:
        return False
    return int(bbox[3]) >= 50


def sha256_file(path: str | Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def make_sample_card(img, bbox, lines: list[str], box_color: tuple[int, int, int], scale: int = 3):
    """生成单个样本的审核卡：上部为信息文字，下部为放大裁剪图，框已画出。"""
    from PIL import Image, ImageDraw

    crop, _, _, (bx, by, bw, bh) = crop_with_context(img, bbox)
    enlarged = crop.resize((crop.width * scale, crop.height * scale), Image.LANCZOS)
    draw = ImageDraw.Draw(enlarged)
    ex, ey, ew, eh = bx * scale, by * scale, bw * scale, bh * scale
    for t in (3, 2, 1):
        draw.rectangle([ex - t, ey - t, ex + ew + t, ey + eh + t], outline=box_color)
    font = load_font(18)
    # 卡片宽度必须容纳最长的一行文字，否则长标注 ID 会被截断；
    # 宽度不足时扩宽卡片（放大图仍左对齐贴在下方），不截断文字。
    text_w = max((int(ImageDraw.Draw(Image.new("RGB", (10, 10))).textlength(line, font=font)) for line in lines), default=0)
    card_w = max(enlarged.width, text_w + 16)
    header_h = 20 + 22 * len(lines)
    card = Image.new("RGB", (card_w, header_h + enlarged.height), "white")
    card.paste(enlarged, (0, header_h))
    d = ImageDraw.Draw(card)
    for i, line in enumerate(lines):
        d.text((8, 6 + i * 22), line, fill=(0, 0, 0), font=font)
    return card


def make_overview(img, boxes_with_numbers, colors):
    """生成按截图的总览图：原图上按序号画框，序号与放大裁剪、清单对应。"""
    from PIL import ImageDraw

    out = img.copy()
    d = ImageDraw.Draw(out)
    font = load_font(22)
    for (bbox, number), color in zip(boxes_with_numbers, colors):
        x, y, w, h = [int(v) for v in bbox]
        for t in (2, 1):
            d.rectangle([x - t, y - t, x + w + t, y + h + t], outline=color)
        label = f"#{number}"
        tw = d.textlength(label, font=font)
        d.rectangle([x, max(0, y - 26), x + int(tw) + 8, y], fill=(255, 255, 255))
        d.text((x + 4, max(0, y - 24)), label, fill=(200, 0, 0), font=font)
    return out


def make_sheet(cards, cols: int = 4, cell_w: int = 360, cell_h: int = 360):
    """把多张放大裁剪卡拼成一张总览表（只拼裁剪图，不拼信息文字）。"""
    from PIL import Image

    if not cards:
        return Image.new("RGB", (cell_w, cell_h), "white")
    rows = (len(cards) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * cell_w, rows * cell_h), "white")
    for i, card in enumerate(cards):
        thumb = card.copy()
        thumb.thumbnail((cell_w - 8, cell_h - 8), Image.LANCZOS)
        x = (i % cols) * cell_w + 4
        y = (i // cols) * cell_h + 4
        sheet.paste(thumb, (x, y))
    return sheet


def build_checklist_entry(image_id, review_index, inst, validation_errors, is_negative=False, category=""):
    entry = {
        "image_id": image_id,
        "review_index": review_index,
        "entity_id": inst.get("entity_id", "") if not is_negative else "",
        "hand_id": inst.get("hand_id", "") if not is_negative else "",
        "zone": inst.get("zone", "") if not is_negative else "negative",
        "rank": inst.get("rank") if not is_negative else None,
        "suit": inst.get("suit") if not is_negative else None,
        "negative_category": category if is_negative else None,
        "visibility": inst.get("visibility") if not is_negative else None,
        "original_bbox": list(inst.get("glyph_bbox", inst.get("bbox", []))),
        "current_status": inst.get("review_status", "") if not is_negative else "negative_sample",
        "validation_errors": list(validation_errors),
        "joker_coverage_full": joker_coverage_full(inst.get("rank", ""), inst.get("glyph_bbox", [])) if not is_negative else None,
        "review_result": None,
        "reviewer": "",
        "review_date": "",
        "corrected_bbox": None,
        "correction_reason": "",
        "notes": "",
    }
    return entry


def build_correction_entry(original_bbox, corrected_bbox, correction_reason, reviewer="", review_date=""):
    """人工修正条目：原始框原样保留，修正框和原因另记，不覆盖原始。"""
    return {
        "original_bbox": list(original_bbox),
        "corrected_bbox": list(corrected_bbox) if corrected_bbox is not None else None,
        "correction_reason": correction_reason,
        "reviewer": reviewer,
        "review_date": review_date,
    }


def generate_all(project_root: str | Path, out_root: str | Path) -> dict:
    """生成整套审核图集、清单、文件清单和哈希报告，返回汇总。"""
    from PIL import Image

    root = Path(project_root)
    out = Path(out_root)
    raw_dir = root / "dataset/vlm_annotations/raw"
    val_dir = root / "dataset/vlm_annotations/validated"
    img_dir = root / "dataset/raw"

    # 生成前哈希：原始截图、原始 JSON、校验后 JSON
    watched: list[Path] = []
    for d in (img_dir, raw_dir, val_dir):
        for p in sorted(d.glob("*")):
            if p.suffix in (".jpg", ".json") and p.name.startswith(("photo",)):
                watched.append(p)
    before = {str(p.relative_to(root)): sha256_file(p) for p in watched}

    positives_dir = out / "positives"
    jokers_dir = out / "jokers"
    negatives_dir = out / "negatives"
    for d in (positives_dir, jokers_dir, negatives_dir):
        d.mkdir(parents=True, exist_ok=True)

    checklist_positives: list[dict] = []
    checklist_negatives: list[dict] = []
    atlas_index: dict[str, dict] = {}
    atlas_files: list[dict] = []
    joker_cards = []
    joker_entries = []

    for val_path in sorted(val_dir.glob("*_validated.json")):
        image_id = val_path.name.replace("_validated.json", "")
        val = json.loads(val_path.read_text(encoding="utf-8"))
        raw_path = raw_dir / f"{image_id}_raw.json"
        raw = json.loads(raw_path.read_text(encoding="utf-8")) if raw_path.exists() else val
        raw_map = {i.get("entity_id"): i for i in raw.get("instances", [])}
        img = Image.open(img_dir / val["filename"]).convert("RGB")

        instances = val["instances"]
        val_map = {i["entity_id"]: i.get("validation_errors", []) for i in instances}
        boxes_with_numbers = []
        colors = []
        sheet_cards = []
        for idx, inst in enumerate(instances, start=1):
            orig = raw_map.get(inst["entity_id"], inst)
            # 原始框以 raw 为准；validated 不应改框，若不一致则在清单备注里写明
            bbox = list(orig.get("glyph_bbox", inst.get("glyph_bbox", [])))
            status = inst.get("review_status", "")
            color = (220, 180, 0) if status == "REVIEW" else (0, 160, 0)
            boxes_with_numbers.append((bbox, idx))
            colors.append(color)
            lines = [
                f"截图: {image_id}  序号: #{idx}",
                f"标注ID: {inst.get('entity_id', '')}",
                f"预测点数: {inst.get('rank', '')}  花色: {SUIT_CN.get(inst.get('suit', ''), inst.get('suit', ''))} ({inst.get('suit', '')})",
                f"原图坐标: {bbox}",
                f"当前状态: {status}  可见性: {inst.get('visibility', '')}",
            ]
            if inst.get("rank") in ("大王", "小王"):
                full = joker_coverage_full(inst["rank"], bbox)
                lines.append(f"完整牌点覆盖: {'是' if full else '否（只含顶部字母，需扩框）'}  框高: {bbox[3] if len(bbox) == 4 else '?'}")
            card = make_sample_card(img, bbox, lines, color)
            card_path = positives_dir / image_id / f"{idx:02d}_{inst.get('entity_id', '')}.png"
            card_path.parent.mkdir(parents=True, exist_ok=True)
            card.save(str(card_path))
            atlas_files.append({"path": str(card_path.relative_to(out)), "kind": "positive_card"})
            sheet_cards.append(card)
            entry = build_checklist_entry(image_id, idx, inst, val_map.get(inst["entity_id"], []))
            entry["original_bbox"] = bbox
            if list(inst.get("glyph_bbox", [])) != bbox:
                entry["notes"] = "注意：validated 框与 raw 框不一致，以 raw 框为准，见 original_bbox"
            checklist_positives.append(entry)
            atlas_index.setdefault(image_id, {"positives": [], "negatives": []})["positives"].append({"review_index": idx, "entity_id": inst.get("entity_id", ""), "rank": inst.get("rank", "")})
            if inst.get("rank") in ("大王", "小王"):
                joker_cards.append((image_id, idx, inst, card))
                joker_entries.append(entry)

        overview = make_overview(img, boxes_with_numbers, colors)
        overview_path = positives_dir / f"{image_id}_overview.png"
        overview.save(str(overview_path))
        atlas_files.append({"path": str(overview_path.relative_to(out)), "kind": "overview"})
        sheet = make_sheet(sheet_cards, cols=4)
        sheet_path = positives_dir / f"{image_id}_sheet.png"
        sheet.save(str(sheet_path))
        atlas_files.append({"path": str(sheet_path.relative_to(out)), "kind": "positive_sheet"})

        # 负样本
        neg_sheet_cards = []
        for nidx, neg in enumerate(val.get("negatives", []), start=1):
            bbox = list(neg.get("bbox", []))
            lines = [
                f"截图: {image_id}  负样本序号: #{nidx}",
                f"类别: {neg.get('category', '')}",
                f"原图坐标: {bbox}",
                f"精度: {neg.get('precision', '')}",
                f"备注: {neg.get('note', '')}",
            ]
            card = make_sample_card(img, bbox, lines, (200, 0, 0))
            card_path = negatives_dir / image_id / f"{nidx:02d}_{neg.get('category', '')}.png"
            card_path.parent.mkdir(parents=True, exist_ok=True)
            card.save(str(card_path))
            atlas_files.append({"path": str(card_path.relative_to(out)), "kind": "negative_card"})
            neg_sheet_cards.append(card)
            checklist_negatives.append(build_checklist_entry(image_id, nidx, {"bbox": bbox}, [], is_negative=True, category=neg.get("category", "")))
            atlas_index.setdefault(image_id, {"positives": [], "negatives": []})["negatives"].append({"review_index": nidx, "category": neg.get("category", "")})
        if neg_sheet_cards:
            neg_sheet = make_sheet(neg_sheet_cards, cols=4)
            neg_sheet_path = negatives_dir / f"{image_id}_sheet.png"
            neg_sheet.save(str(neg_sheet_path))
            atlas_files.append({"path": str(neg_sheet_path.relative_to(out)), "kind": "negative_sheet"})

    # 大小王单独整理
    joker_sheet_cards = []
    for image_id, idx, inst, card in joker_cards:
        full = joker_coverage_full(inst["rank"], inst["glyph_bbox"])
        joker_path = jokers_dir / f"{image_id}_{idx:02d}_{inst['entity_id']}.png"
        card.save(str(joker_path))
        atlas_files.append({"path": str(joker_path.relative_to(out)), "kind": "joker_card"})
        joker_sheet_cards.append(card)
    if joker_sheet_cards:
        joker_sheet = make_sheet(joker_sheet_cards, cols=2)
        joker_sheet_path = jokers_dir / "joker_atlas.png"
        joker_sheet.save(str(joker_sheet_path))
        atlas_files.append({"path": str(joker_sheet_path.relative_to(out)), "kind": "joker_atlas"})

    # 审核清单
    checklist = {
        "version": "vlm-review-checklist-v0.1.0",
        "allowed_review_results": list(REVIEW_RESULTS),
        "rule": "review_result 初始值一律为 null（未审核）；程序不得自动填 CORRECT；人工审核后按每样本填写 CORRECT / BOX_NEEDS_FIX / LABEL_WRONG / REVIEW；框需修正时在 corrected_bbox 和 correction_reason 里记录，原始框不得改。",
        "positives": checklist_positives,
        "negatives": checklist_negatives,
    }
    checklist_path = out / "review_checklist.json"
    checklist_path.write_text(json.dumps(checklist, ensure_ascii=False, indent=2), encoding="utf-8")
    # 人读版清单（结果列留空待填）
    md_lines = ["# 人工审核清单（Step 2A 候选标注）", "", "结果可选值：CORRECT / BOX_NEEDS_FIX / LABEL_WRONG / REVIEW；初始均未审核，程序未自动填任何结果。", "", "| 截图 | 序号 | 标注ID / 类别 | 预测点数 | 花色 | 原图坐标 | 当前状态 | 审核结果（人工填） |", "|---|---|---|---|---|---|---|---|"]
    for e in checklist_positives:
        md_lines.append(f"| {e['image_id']} | #{e['review_index']} | {e['entity_id']} | {e['rank']} | {e['suit']} | {e['original_bbox']} | {e['current_status']} |  |")
    md_lines += ["", "## 负样本", "", "| 截图 | 序号 | 类别 | 原图坐标 | 审核结果（人工填） |", "|---|---|---|---|---|"]
    for e in checklist_negatives:
        md_lines.append(f"| {e['image_id']} | #{e['review_index']} | {e['negative_category']} | {e['original_bbox']} |  |")
    (out / "review_checklist.md").write_text("\n".join(md_lines) + "\n", encoding="utf-8")

    # 修正另存版本说明与空模板（本阶段未做任何人工修正）
    corrections = {
        "rule": "任何人工修正不得改 raw / validated JSON；修正另存到 dataset/vlm_annotations/review_corrections/<截图ID>_corrections.json，每个修正条目必须同时记录 original_bbox、corrected_bbox、correction_reason、reviewer、review_date。",
        "corrections": [],
        "note": "本图集生成阶段未做任何人工修正，corrections 为空；人工审核后按此格式另存。",
    }
    (out / "review_corrections_template.json").write_text(json.dumps(corrections, ensure_ascii=False, indent=2), encoding="utf-8")
    atlas_index_path = out / "atlas_index.json"
    atlas_index_path.write_text(json.dumps(atlas_index, ensure_ascii=False, indent=2), encoding="utf-8")

    # 生成后哈希校验
    after = {str(p.relative_to(root)): sha256_file(p) for p in watched}
    unchanged = {k: before[k] == after.get(k) for k in before}
    atlas_hashes = []
    for f in atlas_files:
        p = out / f["path"]
        atlas_hashes.append({"path": f["path"], "kind": f["kind"], "sha256": sha256_file(p), "size_bytes": p.stat().st_size})
    for extra in ("review_checklist.json", "review_checklist.md", "review_corrections_template.json", "atlas_index.json"):
        p = out / extra
        atlas_hashes.append({"path": extra, "kind": "checklist_or_index", "sha256": sha256_file(p), "size_bytes": p.stat().st_size})
    hash_report = {
        "watched_before": before,
        "watched_after": after,
        "watched_unchanged": unchanged,
        "all_watched_unchanged": all(unchanged.values()),
        "atlas_files": atlas_hashes,
        "counts": {
            "positives": len(checklist_positives),
            "negatives": len(checklist_negatives),
            "jokers": len(joker_entries),
            "atlas_files": len(atlas_hashes),
        },
    }
    (out / "hash_report.json").write_text(json.dumps(hash_report, ensure_ascii=False, indent=2), encoding="utf-8")
    return hash_report
