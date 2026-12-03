#!/usr/bin/env python3
"""Download and export official kwai/DouZero WP & ADP weights into compact DZWT0001 fp16 binary containers."""

from __future__ import annotations

import argparse
import collections
import hashlib
import io
import json
import pickle
import struct
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT_DIR = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "DouZeroWeights"
DEFAULT_CACHE_DIR = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\douzero_ckpts"
)

MAGIC = b"DZWT0001"
FORMAT_VERSION = 1

ROLES = [
    ("landlord", 0, 373),
    ("landlord_up", 1, 484),
    ("landlord_down", 2, 484),
]

FAMILIES = [
    ("douzero_WP", 0, "wp"),
    ("douzero_ADP", 1, "adp"),
]

MIRROR_BASE = "https://huggingface.co/palemoky/douzero-baselines/resolve/main/checkpoints"

CANONICAL_TENSOR_SPECS: list[tuple[str, str]] = [
    ("lstm.weight_ih_l0", "f16"),
    ("lstm.weight_hh_l0", "f16"),
    ("lstm.bias_ih_l0", "f32"),
    ("lstm.bias_hh_l0", "f32"),
    ("dense1.weight", "f16"),
    ("dense1.bias", "f32"),
    ("dense2.weight", "f16"),
    ("dense2.bias", "f32"),
    ("dense3.weight", "f16"),
    ("dense3.bias", "f32"),
    ("dense4.weight", "f16"),
    ("dense4.bias", "f32"),
    ("dense5.weight", "f16"),
    ("dense5.bias", "f32"),
    ("dense6.weight", "f16"),
    ("dense6.bias", "f32"),
]


@dataclass
class _StorageRef:
    storage_type: str
    key: str
    location: str
    size: int


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def ensure_checkpoint(cache_dir: Path, family: str, role: str, force_download: bool = False) -> tuple[Path, str]:
    url = f"{MIRROR_BASE}/{family}/{role}.ckpt"
    local_path = cache_dir / family / f"{role}.ckpt"
    local_path.parent.mkdir(parents=True, exist_ok=True)
    if force_download or not local_path.is_file() or local_path.stat().st_size < 1_000_000:
        tmp_path = local_path.with_suffix(".ckpt.tmp")
        req = urllib.request.Request(url, headers={"User-Agent": "DoudizhuCounter-DouZeroExporter/1.0"})
        with urllib.request.urlopen(req, timeout=120) as resp, tmp_path.open("wb") as out:
            while True:
                buf = resp.read(256 * 1024)
                if not buf:
                    break
                out.write(buf)
        tmp_path.replace(local_path)
    return local_path, url


def load_ckpt_state_dict(ckpt_path: Path, require_torch: bool = False) -> dict[str, np.ndarray]:
    """Load PyTorch state_dict as contiguous numpy float32 arrays.

    Uses torch.load when available (or required via --require-torch); otherwise parses the
    PyTorch zip archive + pickle directly so Windows environments without torch remain exact.
    """
    try:
        import torch  # type: ignore

        raw = torch.load(str(ckpt_path), map_location="cpu")
        if hasattr(raw, "state_dict"):
            raw = raw.state_dict()
        return {k: v.detach().cpu().numpy().astype(np.float32, copy=False) for k, v in raw.items()}
    except ImportError:
        if require_torch:
            raise RuntimeError("PyTorch is required (--require-torch) but not installed.")

    with zipfile.ZipFile(ckpt_path, "r") as zf:
        pkl_candidates = [n for n in zf.namelist() if n.endswith("data.pkl")]
        if not pkl_candidates:
            raise ValueError(f"Unsupported checkpoint archive (missing data.pkl): {ckpt_path}")
        pkl_name = pkl_candidates[0]
        prefix = pkl_name[: -len("data.pkl")]

        class _CompatUnpickler(pickle.Unpickler):
            def find_class(self, module: str, name: str) -> Any:
                if module == "collections" and name == "OrderedDict":
                    return collections.OrderedDict
                if module == "torch._utils" and name == "_rebuild_tensor_v2":
                    def _rebuild(storage, storage_offset, size, stride, requires_grad, backward_hooks):
                        return (storage, int(storage_offset), tuple(size), tuple(stride))

                    return _rebuild
                if module == "torch" and name in ("FloatStorage", "HalfStorage"):
                    return name
                raise RuntimeError(f"Unexpected pickle global in {ckpt_path}: {module}.{name}")

            def persistent_load(self, saved_id: tuple[Any, ...]) -> _StorageRef:
                if not isinstance(saved_id, tuple) or len(saved_id) < 5 or saved_id[0] != "storage":
                    raise RuntimeError(f"Unexpected persistent_id in {ckpt_path}: {saved_id}")
                return _StorageRef(
                    storage_type=str(saved_id[1]),
                    key=str(saved_id[2]),
                    location=str(saved_id[3]),
                    size=int(saved_id[4]),
                )

        parsed = _CompatUnpickler(io.BytesIO(zf.read(pkl_name))).load()
        storage_cache: dict[str, np.ndarray] = {}
        out: dict[str, np.ndarray] = {}

        for key, descriptor in parsed.items():
            st, offset, size, stride = descriptor
            if st.key not in storage_cache:
                raw_bytes = zf.read(f"{prefix}data/{st.key}")
                dtype = np.float16 if st.storage_type == "HalfStorage" else np.float32
                storage_cache[st.key] = np.frombuffer(raw_bytes, dtype=dtype)
            flat = storage_cache[st.key]
            numel = int(np.prod(size)) if size else 1
            sub = flat[offset : offset + numel]
            expected_c_stride = []
            acc = 1
            for dim in reversed(size):
                expected_c_stride.insert(0, acc)
                acc *= dim
            if tuple(stride) != tuple(expected_c_stride):
                raise ValueError(f"Non-contiguous stride for {key}: {stride} != {expected_c_stride}")
            out[key] = np.array(sub.reshape(size), dtype=np.float32, copy=True)

        return out


def expected_shapes(x_dim: int) -> dict[str, tuple[int, ...]]:
    return {
        "lstm.weight_ih_l0": (512, 162),
        "lstm.weight_hh_l0": (512, 128),
        "lstm.bias_ih_l0": (512,),
        "lstm.bias_hh_l0": (512,),
        "dense1.weight": (512, 128 + x_dim),
        "dense1.bias": (512,),
        "dense2.weight": (512, 512),
        "dense2.bias": (512,),
        "dense3.weight": (512, 512),
        "dense3.bias": (512,),
        "dense4.weight": (512, 512),
        "dense4.bias": (512,),
        "dense5.weight": (512, 512),
        "dense5.bias": (512,),
        "dense6.weight": (1, 512),
        "dense6.bias": (1,),
    }


def export_single_model(
    state_dict: dict[str, np.ndarray],
    out_path: Path,
    role_id: int,
    family_id: int,
    x_dim: int,
    use_fp16_weights: bool,
) -> None:
    shapes = expected_shapes(x_dim)
    for tensor_name, exp_shape in shapes.items():
        if tensor_name not in state_dict:
            raise KeyError(f"Missing required tensor {tensor_name}")
        got_shape = tuple(state_dict[tensor_name].shape)
        if got_shape != exp_shape:
            raise ValueError(f"Tensor {tensor_name} shape mismatch: {got_shape} != {exp_shape}")

    payload_parts: list[bytes] = []
    directory = bytearray()
    current_offset = 0

    for tensor_name, kind in CANONICAL_TENSOR_SPECS:
        arr = np.ascontiguousarray(state_dict[tensor_name], dtype=np.float32)
        if arr.ndim == 2:
            rows, cols = int(arr.shape[0]), int(arr.shape[1])
        else:
            rows, cols = int(arr.shape[0]), 1

        if kind == "f16" and use_fp16_weights:
            dtype_code = 1
            raw = np.ascontiguousarray(arr.astype("<f2")).tobytes()
        else:
            dtype_code = 0
            raw = np.ascontiguousarray(arr.astype("<f4")).tobytes()

        if len(raw) % 4 != 0:
            raise ValueError(f"Unaligned payload size for {tensor_name}: {len(raw)}")

        directory.extend(struct.pack("<IIII", rows, cols, dtype_code, current_offset))
        payload_parts.append(raw)
        current_offset += len(raw)

    header = bytearray(64)
    header[0:8] = MAGIC
    struct.pack_into("<IIIII", header, 8, FORMAT_VERSION, role_id, family_id, x_dim, len(CANONICAL_TENSOR_SPECS))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("wb") as f:
        f.write(header)
        f.write(directory)
        for part in payload_parts:
            f.write(part)


def read_exported_model(bin_path: Path) -> tuple[dict[str, np.ndarray], dict[str, int]]:
    data = bin_path.read_bytes()
    if len(data) < 320 or data[:8] != MAGIC:
        raise ValueError(f"Invalid DZWT0001 header in {bin_path}")
    version, role_id, family_id, x_dim, tensor_count = struct.unpack_from("<IIIII", data, 8)
    if version != FORMAT_VERSION or tensor_count != len(CANONICAL_TENSOR_SPECS):
        raise ValueError(f"Unsupported DZWT version/count in {bin_path}: v={version}, count={tensor_count}")

    payload_base = 64 + tensor_count * 16
    tensors: dict[str, np.ndarray] = {}
    for idx, (tensor_name, _) in enumerate(CANONICAL_TENSOR_SPECS):
        rows, cols, dtype_code, byte_offset = struct.unpack_from("<IIII", data, 64 + idx * 16)
        count = rows * cols
        start = payload_base + byte_offset
        if dtype_code == 1:
            end = start + count * 2
            arr = np.frombuffer(data[start:end], dtype="<f2").astype(np.float32)
        elif dtype_code == 0:
            end = start + count * 4
            arr = np.frombuffer(data[start:end], dtype="<f4").astype(np.float32)
        else:
            raise ValueError(f"Unknown dtype code {dtype_code} for {tensor_name}")
        tensors[tensor_name] = arr.reshape((rows, cols)) if "weight" in tensor_name else arr.reshape((rows,))

    meta = {"role_id": role_id, "family_id": family_id, "x_dim": x_dim}
    return tensors, meta


def main() -> int:
    parser = argparse.ArgumentParser(description="导出官方 kwai/DouZero 6 组权重到 DZWT0001 fp16 .bin")
    parser.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR)
    parser.add_argument("--out-dir", type=Path, default=DEFAULT_OUT_DIR)
    parser.add_argument("--force-download", action="store_true")
    parser.add_argument("--require-torch", action="store_true")
    args = parser.parse_args()

    args.out_dir.mkdir(parents=True, exist_ok=True)
    manifest_models: list[dict[str, Any]] = []

    for family_name, family_id, short_family in FAMILIES:
        for role_name, role_id, x_dim in ROLES:
            ckpt_path, url = ensure_checkpoint(
                args.cache_dir, family_name, role_name, force_download=args.force_download
            )
            ckpt_sha = sha256_file(ckpt_path)
            state_dict = load_ckpt_state_dict(ckpt_path, require_torch=args.require_torch)

            bin_name = f"douzero_{short_family}_{role_name}.bin"
            bin_path = args.out_dir / bin_name
            use_fp16 = (short_family == "wp")
            export_single_model(
                state_dict,
                bin_path,
                role_id=role_id,
                family_id=family_id,
                x_dim=x_dim,
                use_fp16_weights=use_fp16,
            )
            bin_sha = sha256_file(bin_path)
            bin_size = bin_path.stat().st_size
            fmt_label = "DZWT0001-fp16" if use_fp16 else "DZWT0001-fp32"

            print(
                f"[EXPORT] {bin_name} ({fmt_label}): {bin_size} bytes, x_dim={x_dim}, "
                f"ckpt_sha256={ckpt_sha[:12]}..., bin_sha256={bin_sha[:12]}..."
            )
            manifest_models.append(
                {
                    "filename": bin_name,
                    "family": family_name,
                    "short_family": short_family,
                    "role": role_name,
                    "x_dim": x_dim,
                    "format": fmt_label,
                    "size_bytes": bin_size,
                    "sha256": bin_sha,
                    "source_url": url,
                    "source_ckpt_sha256": ckpt_sha,
                }
            )

    manifest = {
        "schema_version": 1,
        "source_repo": "https://github.com/kwai/DouZero",
        "weights_mirror": "https://huggingface.co/palemoky/douzero-baselines",
        "models": manifest_models,
    }
    manifest_path = args.out_dir / "douzero_weights_manifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"[DONE] 6 models exported to {args.out_dir} (total {sum(m['size_bytes'] for m in manifest_models)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
