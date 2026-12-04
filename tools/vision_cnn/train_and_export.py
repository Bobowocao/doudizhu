#!/usr/bin/env python3
"""Train CardRankMicroCNN on synthetic VFX data, enforce quality gates, and export FP16 CoreML .mlmodel."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path
from typing import Any

import coremltools as ct
from coremltools.models.neural_network import quantization_utils
import numpy as np
import torch
import torch.nn as nn
from torch.utils.data import DataLoader, TensorDataset

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from tools.vision_cnn.config import BG_INDEX, CLASSES, COREML_OUT_DIR, IMG_SIZE, NUM_CLASSES, SCRATCH_DATA_DIR
from tools.vision_cnn.model import CardRankCNNExportWrapper, CardRankMicroCNN, count_parameters


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def to_nchw_float_tensor(arr_nhwc_uint8: np.ndarray) -> torch.Tensor:
    t = torch.from_numpy(arr_nhwc_uint8).permute(0, 3, 1, 2).contiguous().float()
    t.mul_(1.0 / 255.0)
    return t


@torch.inference_mode()
def evaluate_splits(
    model: nn.Module,
    val_clean_x: torch.Tensor,
    val_clean_y: np.ndarray,
    val_heavy_x: torch.Tensor,
    val_heavy_y: np.ndarray,
    val_neg_x: torch.Tensor,
) -> dict[str, float]:
    model.eval()

    def predict_probs(x_tensor: torch.Tensor, bs: int = 512) -> np.ndarray:
        chunks = []
        for s in range(0, len(x_tensor), bs):
            logits = model(x_tensor[s : s + bs])
            probs = torch.softmax(logits, dim=-1).cpu().numpy()
            chunks.append(probs)
        return np.concatenate(chunks, axis=0)

    clean_probs = predict_probs(val_clean_x)
    heavy_probs = predict_probs(val_heavy_x)
    neg_probs = predict_probs(val_neg_x)

    clean_pred = clean_probs.argmax(axis=1)
    heavy_pred = heavy_probs.argmax(axis=1)
    neg_pred = neg_probs.argmax(axis=1)

    clean_acc = float((clean_pred == val_clean_y).mean())
    heavy_acc = float((heavy_pred == val_heavy_y).mean())

    # Raw argmax false positive rate (bg_occluded predicted as any card 0..14)
    neg_raw_fpr = float((neg_pred != BG_INDEX).mean())

    # Online thresholded false positive rate (top1 >= 0.85 & margin >= 0.25 & class != 15)
    sorted_neg = np.sort(neg_probs, axis=1)
    top1 = sorted_neg[:, -1]
    top2 = sorted_neg[:, -2]
    neg_online_fp = (neg_pred != BG_INDEX) & (top1 >= 0.85) & ((top1 - top2) >= 0.25)
    neg_online_fpr = float(neg_online_fp.mean())

    return {
        "val_clean_acc": clean_acc,
        "val_heavy_vfx_acc": heavy_acc,
        "val_hard_neg_raw_fpr": neg_raw_fpr,
        "val_hard_neg_online_fpr": neg_online_fpr,
    }


def export_coreml_fp16(
    model: CardRankMicroCNN,
    out_dir: Path,
    metrics: dict[str, float],
    dataset_summary: dict[str, Any],
    param_count: int,
) -> tuple[Path, Path]:
    model.eval()
    wrapper = CardRankCNNExportWrapper(model)
    wrapper.eval()

    sample_in = torch.rand((2, 3, IMG_SIZE, IMG_SIZE), dtype=torch.float32)
    with torch.inference_mode():
        traced = torch.jit.trace(wrapper, sample_in)
        pt_probs = wrapper(sample_in).numpy()

    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(
                name="images",
                shape=ct.Shape((ct.RangeDim(1, 256, default=1), 3, IMG_SIZE, IMG_SIZE)),
                dtype=np.float32,
            )
        ],
        outputs=[ct.TensorType(name="probs", dtype=np.float32)],
        convert_to="neuralnetwork",
        minimum_deployment_target=ct.target.iOS14,
    )
    mlmodel_fp16 = quantization_utils.quantize_weights(mlmodel, nbits=16)
    mlmodel_fp16.short_description = "WeChat Doudizhu Anti-VFX 16-class Card Corner Classifier (fp16)"
    mlmodel_fp16.author = "DoudizhuCounter v1.1.0"

    out_dir.mkdir(parents=True, exist_ok=True)
    model_path = out_dir / "CardRankCNN.mlmodel"
    mlmodel_fp16.save(str(model_path))

    sz = model_path.stat().st_size
    assert sz <= 2 * 1024 * 1024, f"Model exceeds 2 MB limit: {sz} bytes"

    # Check quantization layout
    spec = mlmodel_fp16.get_spec()
    fp16_layers = 0
    for layer in spec.neuralNetwork.layers:
        lt = layer.WhichOneof("layer")
        if lt in ("convolution", "innerProduct"):
            sub = getattr(layer, lt)
            if len(sub.weights.float16Value) > 0 and len(sub.weights.floatValue) == 0:
                fp16_layers += 1

    manifest = {
        "format": "coreml-neuralnetwork-fp16",
        "model_file": "CardRankCNN.mlmodel",
        "compiled_name": "CardRankCNN.mlmodelc",
        "classes": list(CLASSES),
        "num_classes": NUM_CLASSES,
        "bg_class_index": BG_INDEX,
        "input_name": "images",
        "output_name": "probs",
        "input_shape": ["B(1..256)", 3, IMG_SIZE, IMG_SIZE],
        "color_order": "RGB",
        "normalization": "pixel / 255.0 in [0, 1]",
        "param_count": param_count,
        "fp16_layers_verified": fp16_layers,
        "mlmodel_size_bytes": sz,
        "mlmodel_sha256": sha256_file(model_path),
        "coremltools_version": ct.__version__,
        "target": "iOS14+",
        "dataset_summary": dataset_summary,
        "validation_metrics": metrics,
        "pt_trace_sanity_sum": float(pt_probs.sum()),
    }
    manifest_path = out_dir / "card_vision_cnn_manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    return model_path, manifest_path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-dir", type=Path, default=SCRATCH_DATA_DIR)
    parser.add_argument("--out-dir", type=Path, default=COREML_OUT_DIR)
    parser.add_argument("--epochs", type=int, default=18)
    parser.add_argument("--batch-size", type=int, default=256)
    parser.add_argument("--lr", type=float, default=3.5e-3)
    parser.add_argument("--seed", type=int, default=20261206)
    args = parser.parse_args()

    torch.set_num_threads(4)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    t0 = time.perf_counter()
    train_x_np = np.load(args.data_dir / "train_x.npy")
    train_y_np = np.load(args.data_dir / "train_y.npy")
    val_clean_x = to_nchw_float_tensor(np.load(args.data_dir / "val_clean_x.npy"))
    val_clean_y = np.load(args.data_dir / "val_clean_y.npy")
    val_heavy_x = to_nchw_float_tensor(np.load(args.data_dir / "val_heavy_x.npy"))
    val_heavy_y = np.load(args.data_dir / "val_heavy_y.npy")
    val_neg_x = to_nchw_float_tensor(np.load(args.data_dir / "val_neg_x.npy"))
    dataset_summary = json.loads((args.data_dir / "dataset_summary.json").read_text(encoding="utf-8"))

    train_x = to_nchw_float_tensor(train_x_np)
    train_y = torch.from_numpy(train_y_np).long()
    del train_x_np

    loader = DataLoader(TensorDataset(train_x, train_y), batch_size=args.batch_size, shuffle=True, drop_last=False)

    model = CardRankMicroCNN(num_classes=NUM_CLASSES, dropout=0.12)
    param_count = count_parameters(model)
    print(f"[MODEL] CardRankMicroCNN params={param_count:,}")
    assert 100_000 <= param_count <= 300_000, f"Params out of [100k, 300k]: {param_count}"

    # Slightly up-weight bg_occluded (class 15) to crush false positives
    cls_weights = torch.ones(NUM_CLASSES, dtype=torch.float32)
    cls_weights[BG_INDEX] = 1.35
    criterion = nn.CrossEntropyLoss(weight=cls_weights, label_smoothing=0.02)
    optimizer = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=2e-4)
    scheduler = torch.optim.lr_scheduler.OneCycleLR(
        optimizer,
        max_lr=args.lr,
        epochs=args.epochs,
        steps_per_epoch=len(loader),
        pct_start=0.18,
    )

    best_score = -1e9
    best_state: dict[str, torch.Tensor] | None = None
    best_metrics: dict[str, float] = {}

    for epoch in range(1, args.epochs + 1):
        model.train()
        total_loss = 0.0
        steps = 0
        for bx, by in loader:
            optimizer.zero_grad(set_to_none=True)
            logits = model(bx)
            loss = criterion(logits, by)
            loss.backward()
            optimizer.step()
            scheduler.step()
            total_loss += float(loss.item())
            steps += 1

        m = evaluate_splits(model, val_clean_x, val_clean_y, val_heavy_x, val_heavy_y, val_neg_x)
        # Prioritize passing all three gates cleanly
        score = m["val_clean_acc"] * 2.0 + m["val_heavy_vfx_acc"] * 2.0 - m["val_hard_neg_raw_fpr"] * 6.0
        if score > best_score:
            best_score = score
            best_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()}
            best_metrics = dict(m)

        print(
            f"[Epoch {epoch:02d}/{args.epochs}] loss={total_loss/max(1,steps):.4f} "
            f"clean={m['val_clean_acc']*100:.2f}% heavy={m['val_heavy_vfx_acc']*100:.2f}% "
            f"neg_raw_fpr={m['val_hard_neg_raw_fpr']*100:.3f}% neg_online_fpr={m['val_hard_neg_online_fpr']*100:.3f}%"
        )

    assert best_state is not None
    model.load_state_dict(best_state)
    final_metrics = evaluate_splits(model, val_clean_x, val_clean_y, val_heavy_x, val_heavy_y, val_neg_x)
    print(f"[BEST] {json.dumps(final_metrics)} | train_sec={time.perf_counter()-t0:.1f}")

    torch.save({"state_dict": best_state, "metrics": final_metrics, "param_count": param_count}, args.data_dir / "best_card_cnn.pt")

    # Enforce mandatory validation gates before exporting CoreML
    assert final_metrics["val_clean_acc"] >= 0.998, f"Clean acc < 99.8%: {final_metrics}"
    assert final_metrics["val_heavy_vfx_acc"] >= 0.975, f"Heavy VFX acc < 97.5%: {final_metrics}"
    assert final_metrics["val_hard_neg_raw_fpr"] <= 0.003, f"Hard neg FPR > 0.3%: {final_metrics}"

    model_path, manifest_path = export_coreml_fp16(
        model,
        out_dir=args.out_dir,
        metrics=final_metrics,
        dataset_summary=dataset_summary,
        param_count=param_count,
    )
    print(f"[EXPORT OK] {model_path} ({model_path.stat().st_size:,} B) | {manifest_path}")


if __name__ == "__main__":
    main()
