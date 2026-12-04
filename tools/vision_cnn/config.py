"""Configuration and class definitions for CoreML anti-VFX card rank CNN."""

from __future__ import annotations

from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent

CLASSES: tuple[str, ...] = (
    "3",
    "4",
    "5",
    "6",
    "7",
    "8",
    "9",
    "10",
    "J",
    "Q",
    "K",
    "A",
    "2",
    "SJ",
    "BJ",
    "bg_occluded",
)
RANK_CLASSES: tuple[str, ...] = CLASSES[:15]
BG_CLASS = "bg_occluded"
BG_INDEX = 15
NUM_CLASSES = len(CLASSES)
CLASS_TO_IDX: dict[str, int] = {name: i for i, name in enumerate(CLASSES)}

# Standardized 4:5 aspect-preserving corner windows resized to 40x40 RGB
CALIBRATED_W = 2556
CALIBRATED_H = 1179
IMG_SIZE = 40

HAND_WIN_W = 96
HAND_WIN_H = 120
HAND_Y_OFFSET = -10
HAND_CTX_PAD = 24  # Extracted context size: 144 x 168

TBL_WIN_W = 72
TBL_WIN_H = 90
TBL_Y_OFFSET = -8
TBL_CTX_PAD = 18   # Extracted context size: 108 x 126

IMAGE_ROOTS: tuple[Path, ...] = (
    PROJECT_ROOT / "dataset" / "raw",
    PROJECT_ROOT / "dataset" / "real_game_v073_20261130",
    PROJECT_ROOT / "dataset" / "real_holdout_20261130",
    PROJECT_ROOT / "dataset" / "real_regression_v070_20261130",
    PROJECT_ROOT / "dataset" / "real_regression_v071_20261130",
    PROJECT_ROOT / "real_regression_v092_turn_states",
)

SCRATCH_DATA_DIR = Path(
    r"C:\Users\Administrator\.gemini\antigravity\brain\815079fd-1ce7-4f5d-a83d-547570d29f60\scratch\vision_cnn_data"
)
DEFAULT_VFX_VAL_DIR = Path(r"C:\Users\Administrator\Desktop\vfx_samples")
COREML_OUT_DIR = PROJECT_ROOT / "ios" / "DoudizhuCounter" / "Resources" / "CardVisionCNN"
