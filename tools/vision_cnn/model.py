"""Lightweight 3x3 Residual Micro CNN (~255K params) for 40x40 RGB anti-VFX card rank classification."""

from __future__ import annotations

import torch
import torch.nn as nn
import torch.nn.functional as F

from tools.vision_cnn.config import NUM_CLASSES


class ResidualBlock(nn.Module):
    """Standard 3x3 residual block using non-inplace ReLU and groups=1 for fast CPU & ANE execution."""

    def __init__(self, in_ch: int, out_ch: int, stride: int = 1) -> None:
        super().__init__()
        self.conv1 = nn.Conv2d(in_ch, out_ch, kernel_size=3, stride=stride, padding=1, bias=False)
        self.bn1 = nn.BatchNorm2d(out_ch)
        self.conv2 = nn.Conv2d(out_ch, out_ch, kernel_size=3, stride=1, padding=1, bias=False)
        self.bn2 = nn.BatchNorm2d(out_ch)
        self.skip = (
            nn.Sequential(
                nn.Conv2d(in_ch, out_ch, kernel_size=1, stride=stride, bias=False),
                nn.BatchNorm2d(out_ch),
            )
            if (stride != 1 or in_ch != out_ch)
            else None
        )

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        out = F.relu(self.bn1(self.conv1(x)))
        out = self.bn2(self.conv2(out))
        identity = x if self.skip is None else self.skip(x)
        return F.relu(out + identity)


class CardRankMicroCNN(nn.Module):
    """~255K-parameter RGB 40x40 -> 16-class card corner classifier."""

    def __init__(self, num_classes: int = NUM_CLASSES, dropout: float = 0.12) -> None:
        super().__init__()
        self.stem_conv1 = nn.Conv2d(3, 24, kernel_size=3, stride=2, padding=1, bias=False)
        self.stem_bn1 = nn.BatchNorm2d(24)
        self.stem_conv2 = nn.Conv2d(24, 32, kernel_size=3, stride=1, padding=1, bias=False)
        self.stem_bn2 = nn.BatchNorm2d(32)

        self.b1 = ResidualBlock(32, 48, stride=2)   # 10x10
        self.b2 = ResidualBlock(48, 72, stride=2)   # 5x5
        self.b3 = ResidualBlock(72, 96, stride=1)   # 5x5
        self.pool = nn.AvgPool2d(kernel_size=5)
        self.dropout = nn.Dropout(p=dropout)
        self.classifier = nn.Linear(96, num_classes)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        out = F.relu(self.stem_bn1(self.stem_conv1(x)))
        out = F.relu(self.stem_bn2(self.stem_conv2(out)))
        out = self.b1(out)
        out = self.b2(out)
        out = self.b3(out)
        out = self.pool(out)
        out = torch.flatten(out, 1)
        out = self.dropout(out)
        return self.classifier(out)


class CardRankCNNExportWrapper(nn.Module):
    """CoreML inference wrapper outputting calibrated softmax probabilities."""

    def __init__(self, core: CardRankMicroCNN) -> None:
        super().__init__()
        self.core = core

    def forward(self, images: torch.Tensor) -> torch.Tensor:
        logits = self.core(images)
        return F.softmax(logits, dim=-1)


def count_parameters(model: nn.Module) -> int:
    return sum(p.numel() for p in model.parameters())
