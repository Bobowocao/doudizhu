# 开源依赖来源清单

## 直接依赖（requirements.txt，全部通过 pip 安装，未改源码）

| 依赖 | 用途 | 许可证（以各自官方声明为准） | 修改情况 |
|---|---|---|---|
| opencv-python-headless | 图像预处理、轮廓定位、模板匹配 | Apache-2.0 | 未改 |
| numpy | 图像数组 | BSD | 未改 |
| PySide6 | Windows 界面 | LGPLv3（另有商业许可选项） | 未改 |
| Pillow | 图像辅助（测试/工具链） | HPND（MIT 风格） | 未改 |
| pytest | 自动化测试 | MIT | 未改 |

## 评估过的开源路线（未直接抄代码，结论写进设计）

- **OpenCV 模板匹配（牌角点数模板）**：这是扑克牌识别最常见的
  传统路线，公开教程与项目多用“定位牌面 → 取左上角 → 与点数模板
  匹配”的做法。本项目按这个思路自己实现了一套（`vision/`），
  原因是：零训练、Windows 依赖最简单、与“先跑起来再迭代”的
  原则最贴合。未直接复制某个仓库的代码，因为常见实现面向
  摄像头实物牌或英文牌面，与斗地主截图（含中文大小王、重叠牌面）
  的口径不同，直接搬过来同样要重写定位与模板。
- **YOLO 扑克牌检测**：公开项目多用 Ultralytics YOLO + 摄像头
  实物牌。评估结论：V1 不采用——需要牌面检测数据集与权重、
  斗地主中文牌面无现成权重、依赖更重；但接口已预留
  （`models/base.py`），以后有真实截图数据集时可替换，不用动记牌代码。
- **OCR 路线**：点数识别也可用 OCR，但牌面小字 + 花色干扰下
  误认率高，且引入额外模型；V1 先用模板匹配基线，OCR 列为备选。

## 本项目自有代码

`app/`、`capture/`、`vision/`、`tracking/`、`models/`、`dataset/`、
`game_profiles/`、`state/`、`display/`、`api/`、`tests/`、`tools/` 下
的 Python 文件均为本阶段新写，未复制第三方仓库代码。

## 离线对拍审计用官方源码（不打包进 iOS App）

| 来源 | 位置 | 用途 | 许可证 | 修改情况 |
|---|---|---|---|---|
| kwai/DouZero @ `718a5c920bf3361e34178a38f3b80458e176b351` | `tools/third_party/douzero_official/` | `tests/audit_v096_wp_three_scenes.py`、`tests/audit_v100_resnet_parity.py` 用官方 `GameEnv` 回放与状态编码生成 iOS 逐元素对拍 golden | Apache-2.0（原文见该目录 `LICENSE`） | 未改源码，仅补空 `__init__.py` |

## iOS 端内置神经网络权重来源（Apache-2.0 合规）

| 来源 | 目标资源 | 用途 | 许可证 | 说明 |
|---|---|---|---|---|
| `Vincentzyx/DouZero_For_HLDDZ_FullAuto` @ `6d20491da216c989d23cf2883498758fb78e9f8d`（基于 `Vincentzyx/Douzero_Resnet` @ `7f8c1c0cb6187b9698c9d23ba33ac50dc31b949e`） | `ios/DoudizhuCounter/Resources/DouZeroResNet/DouZeroResNet_{landlord,landlord_up,landlord_down}.mlmodel` | `v1.0.0` DouZero ResNet 三角色（地主/上家农民/下家农民）CoreML fp16 推理权重 | Apache-2.0 | 经 `tools/export_douzero_resnet_coreml.py` 非原地等价包装导出为苹果原生 CoreML `neuralnetwork`（fp16）；已排除 `EdwardPooh/douzero-resnet-2.0` 与 `RuBP17/AlphaDou` 等 GPL-3.0 衍生仓库 |
