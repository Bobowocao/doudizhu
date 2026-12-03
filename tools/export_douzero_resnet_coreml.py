#!/usr/bin/env python3
"""Export Vincentzyx DouZero ResNet (3 roles) checkpoints to Apple CoreML .mlmodel (fp16) + manifest."""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import inspect
import json
from pathlib import Path
from typing import Any

import coremltools as ct
from coremltools.models.neural_network import quantization_utils
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

PROJECT_ROOT = Path(__file__).resolve().parent.parent
STAGE1_ROOT = Path(r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\resnet_stage1")
FULLAUTO_ROOT = STAGE1_ROOT / "vincentzyx_fullauto"
DEFAULT_CKPT_DIR = FULLAUTO_ROOT / "baselines" / "resnet"
DEFAULT_CAL_PATH = STAGE1_ROOT / "resnet_calibration.json"
DEFAULT_OUT_DIR = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "DouZeroResNet"

ROLES = ("landlord", "landlord_up", "landlord_down")


def _load_models_mod(path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("fullauto_models_export", str(path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class ResNetExportWrapper(nn.Module):
    """Non-inplace wrapper mathematically identical to Vincentzyx ResnetModel.forward(..., return_value=True)."""

    def __init__(self, core: nn.Module) -> None:
        super().__init__()
        self.core = core

    def forward(self, z: torch.Tensor, x: torch.Tensor) -> torch.Tensor:
        out = F.relu(self.core.bn1(self.core.conv1(z)))
        out = self.core.layer1(out)
        out = self.core.layer2(out)
        out = self.core.layer3(out)
        out = torch.flatten(out, 1)
        out = torch.cat([x, x, x, x, out], dim=-1)
        out = F.leaky_relu(self.core.linear1(out), negative_slope=0.01)
        out = F.leaky_relu(self.core.linear2(out), negative_slope=0.01)
        out = F.leaky_relu(self.core.linear3(out), negative_slope=0.01)
        out = F.leaky_relu(self.core.linear4(out), negative_slope=0.01)
        return out


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def quantize_conv_and_linear_fp16(mlmodel: ct.models.MLModel) -> ct.models.MLModel:
    """Quantize convolution & innerProduct weights+bias uniformly to float16 via coremltools."""
    return quantization_utils.quantize_weights(mlmodel, nbits=16)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ckpt-dir", type=Path, default=DEFAULT_CKPT_DIR)
    parser.add_argument("--calibration", type=Path, default=DEFAULT_CAL_PATH)
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    args = parser.parse_args()

    models_mod = _load_models_mod(FULLAUTO_ROOT / "douzero" / "dmc" / "models.py")
    ResnetModel = models_mod.ResnetModel

    calibration: dict[str, Any] = {}
    if args.calibration.is_file():
        calibration = json.loads(args.calibration.read_text(encoding="utf-8"))

    args.out_dir.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20261204)
    sample_z = torch.from_numpy((rng.integers(-1, 2, size=(5, 40, 54))).astype(np.float32))
    sample_x = torch.from_numpy(rng.normal(size=(5, 15)).astype(np.float32))

    trace_z = torch.zeros((2, 40, 54), dtype=torch.float32)
    trace_x = torch.zeros((2, 15), dtype=torch.float32)

    manifest_models: list[dict[str, Any]] = []

    for role in ROLES:
        ckpt_path = args.ckpt_dir / f"resnet_{role}.ckpt"
        core = ResnetModel()
        sd = torch.load(ckpt_path, map_location="cpu")
        core.load_state_dict(sd)
        core.eval()

        wrapper = ResNetExportWrapper(core)
        wrapper.eval()

        with torch.inference_mode():
            ref_y = core.forward(sample_z.clone(), sample_x.clone(), return_value=True)["values"]
            wrap_y = wrapper(sample_z, sample_x)
            diff = float(torch.max(torch.abs(ref_y - wrap_y)).item())
            assert diff == 0.0, f"{role} wrapper mismatch: {diff}"
            traced = torch.jit.trace(wrapper, (trace_z, trace_x))

        mlmodel = ct.convert(
            traced,
            inputs=[
                ct.TensorType(name="z", shape=ct.Shape((ct.RangeDim(1, 4096, default=1), 40, 54)), dtype=np.float32),
                ct.TensorType(name="x", shape=ct.Shape((ct.RangeDim(1, 4096, default=1), 15)), dtype=np.float32),
            ],
            outputs=[ct.TensorType(name="values", dtype=np.float32)],
            convert_to="neuralnetwork",
            minimum_deployment_target=ct.target.iOS14,
        )
        mlmodel_fp16 = quantize_conv_and_linear_fp16(mlmodel)
        mlmodel_fp16.short_description = f"DouZero ResNet (Vincentzyx v5.7) - {role} (fp16)"

        model_name = f"DouZeroResNet_{role}.mlmodel"
        out_path = args.out_dir / model_name
        mlmodel_fp16.save(str(out_path))

        # Verify conv/linear weights & bias are uniformly fp16 and non-conv/linear constants remain untouched
        check_spec = mlmodel_fp16.get_spec()
        conv_lin_fp16 = 0
        bias_fp16 = 0
        other_fp16 = 0
        for layer in check_spec.neuralNetwork.layers:
            lt = layer.WhichOneof("layer")
            if lt in ("convolution", "innerProduct"):
                sub = getattr(layer, lt)
                assert len(sub.weights.floatValue) == 0 and len(sub.weights.float16Value) > 0, (
                    f"{layer.name} weights not uniformly fp16"
                )
                conv_lin_fp16 += 1
                if sub.hasBias:
                    assert len(sub.bias.floatValue) == 0 and len(sub.bias.float16Value) > 0, (
                        f"{layer.name} bias not uniformly fp16"
                    )
                    bias_fp16 += 1
            elif lt == "loadConstantND" and len(layer.loadConstantND.data.float16Value) > 0:
                other_fp16 += 1
        assert conv_lin_fp16 == 20 and bias_fp16 == 20 and other_fp16 == 0, (
            f"Unexpected quantization layout: conv_lin_fp16={conv_lin_fp16}, bias_fp16={bias_fp16}, other_fp16={other_fp16}"
        )

        sz = out_path.stat().st_size
        digest = sha256_file(out_path)
        print(f"[EXPORT OK] {model_name}: size={sz:,} B | conv/linear_fp16={conv_lin_fp16} | bias_fp16={bias_fp16} | sha256={digest}")
        manifest_models.append({
            "role": role,
            "model_file": model_name,
            "compiled_name": f"DouZeroResNet_{role}.mlmodelc",
            "source_ckpt": ckpt_path.name,
            "source_ckpt_size": ckpt_path.stat().st_size,
            "source_ckpt_sha256": sha256_file(ckpt_path),
            "mlmodel_size_bytes": sz,
            "mlmodel_sha256": digest,
        })

    manifest = {
        "format": "coreml-neuralnetwork-fp16",
        "source_repo": "Vincentzyx/DouZero_For_HLDDZ_FullAuto",
        "source_commit": "6d20491da216c989d23cf2883498758fb78e9f8d",
        "license": "Apache-2.0",
        "coremltools_version": ct.__version__,
        "target": "iOS14+",
        "input_spec": {
            "z": ["B(1..4096)", 40, 54],
            "x": ["B(1..4096)", 15],
            "x_default": [1, 0.5, 1, 1, 1, 1, 1, 1, -4, 1, 1, 1, 1, 1, 1],
        },
        "calibration": {
            "deals": calibration.get("deals"),
            "seed": calibration.get("seed"),
            "metrics": calibration.get("metrics"),
            "landlord_opening_knots": calibration.get("landlord_opening_knots"),
            "landlord_play_knots": calibration.get("landlord_play_knots"),
            "farmer_play_knots": calibration.get("farmer_play_knots"),
        },
        "models": manifest_models,
    }
    manifest_path = args.out_dir / "douzero_resnet_manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"Manifest written: {manifest_path}")


if __name__ == "__main__":
    main()
