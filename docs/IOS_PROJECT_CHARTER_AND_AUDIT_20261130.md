# 《iOS 斗地主智能记牌器》接管纠偏与 14 模块全量审计报告（2026-11-30）

> 本文档依据用户下达的《iOS 斗地主智能记牌器》项目完整规划、接管纠偏及持续开发任务书，结合对本地项目管理器（`http://127.0.0.1:8771/`）、活动工程目录 `D:\doudizhu-counter-ascii-baseline-20261105\project` 及磁盘历史交接归档的实查结果编写。

---

## 一、产品定位与技术路线纠偏声明

1. **最终产品定位**：**Apple iPhone**（首要适配 **iPhone 15**，逐步兼容其他 iPhone）上的 **微信小程序经典三人斗地主智能记牌应用**。
2. **玩法范围锁定**：仅开发**经典三人 54 张标准斗地主**（大王 1、小王 1、2~3 各 4 张，三名玩家，标准发牌与 3 张底牌）。明确不开发不洗牌、挖坑、三代、四人斗地主等非标准玩法。
3. **Windows 端真实定位**：本工程现有 `app/`、`display/`（PySide6）、`capture/`、`tools/` 等 Windows 端实现，**仅承担开发、图像样本导入、OpenCV/OCR 验证、可视化调试、规则验证与自动化回归测试职责**，绝不取代最终 iOS 产品。
4. **游戏画面输入路线边界**：
   - 已知事实：iPhone 上微信斗地主运行期间，系统录屏与 FaceTime 屏幕共享会触发游戏公平保护并限制继续游戏；普通用户主动截图可以正常使用。
   - 工程铁律：当前**不存在**可持续自动采集微信游戏画面的实时合规方案；只允许用户主动截图（系统截图、背部轻点、相册导入、系统分享、快捷指令），严禁伪造自动采集能力或绕过公平保护。
5. **iOS PiP 画中画悬浮显示路线**：
   - 核心方案：利用 iOS 系统原生的 Picture in Picture（`AVPictureInPictureController`）悬浮展示记牌信息。
   - 原始设计目标：横向细长条（宽高比约 `7:1`）、两行十五列（`大 小 2 A K Q J 10 9 8 7 6 5 4 3`）、深灰半透明背景、0 张弱化区分、支持刷新/重置/折叠恢复。实际真机限制须在 macOS/Xcode 编译后经 iPhone 15 真机实测确认。
6. **必须严格区分的五个层面**：
   - 层面 A：**Windows 开发测试工具**（Python/PySide6/OpenCV，当前可在本机运行测试）
   - 层面 B：**iOS 最终产品**（Swift/SwiftUI + 视觉识牌 + 规则与五口径记牌 + PiP）
   - 层面 C：**第三方 PiP 可行性验证**（历史真机已验证第三方 PiP 可悬浮微信斗地主并更新文字）
   - 层面 D：**项目自身 iOS / PiP 源码实现**（受当前 Windows 环境限制，本机无 Xcode 无法编译）
   - 层面 E：**完整产品真机集成验收**（需 iPhone 15 真机实测闭环）

---

## 二、磁盘历史成果审计（实查事实）

- **活动工程根**：`D:\doudizhu-counter-ascii-baseline-20261105\project`（无 `.git` 仓库；历史交接记录显示主工程自始无 `.git`，仅外部参考仓 `external/playing-card-detector` 有 Git bundle）。
- **历史归档核查**：
  - `D:\微乐辅助记牌器\Doudizhu_Project_Handover.zip`（446 个条目，含早期 Task 1~6、Task 5.1/5.2 报告与 Python 源码）
  - `D:\斗地主辅助记牌器\HANDOVER_TO_CODEX.md`（交接包说明，确认 M0–M10 阶段架构）
  - `docs\TECHNICAL_ADVISOR_HANDOFF_20261106.md`（记录 M7 iPhone/PiP 长期路线与 2026-11-06 交接基线）
- **历史 iOS / PiP 代码查找结果**：
  - 已扫描 `D:\` 相关工程目录（`doudizhu-counter`、`doudizhu-counter-ascii-baseline-20261105`、`doudizhu-counter-wp01`、`微乐辅助记牌器`、`斗地主辅助记牌器`、`Codex-Desktop`、`WorkBuddy_Projects`）及用户桌面/文档，**未发现历史 `.swift`、`.xcodeproj` 或 `.xcworkspace` 文件**。
  - 按任务书第十二节要求：未找到的历史 iOS/PiP 源码**标记为「待恢复 / 待核实」**，不伪造历史存在。同时在阶段 4 新建模块化 Swift 源码骨架作为当前恢复起点（明示尚未经 macOS/Xcode 编译）。

---

## 三、14 个核心模块与历史工作项状态审计矩阵

> 状态标签严格使用：`尚未开发` / `已设计` / `已实现` / `已通过单元测试` / `已通过集成测试` / `已通过真机测试` / `已完成产品验收` / `存在阻碍` / `待恢复/待核实`。

| # | 模块 / 工作项 | 当前真实状态 | 对应文件 / 证据位置 | 说明与当前阻碍 |
|---|---|---|---|---|
| 1 | iOS 应用主程序 | `已设计`（源码骨架新增，**存在阻碍**） | `ios/DoudizhuCounter/Views/ContentView.swift` | 历史工程未找到（`待恢复/待核实`）；本轮新建 SwiftUI 主界面骨架，因本机为 Windows 10 无 macOS/Xcode，尚未编译与真机运行。 |
| 2 | 用户主动截图输入模块 | Windows 端`已通过集成测试`；iOS 端`已设计`（**存在阻碍**） | Windows: `capture/importer.py`, `display/main_window.py`；iOS: `ios/DoudizhuCounter/Input/ScreenshotInputManager.swift` | Windows 端支持单张/批量/文件夹/手动粘贴/拖拽并走 SHA-256 归档；iOS 端仅编写 `PhotosPicker`/分享交接骨架，待 Xcode 编译真机核验权限与快捷指令联动。 |
| 3 | 图像预处理模块 | Windows 端`已通过单元测试`；iOS 端`尚未开发` | `vision/preprocess.py`, `vision/preprocessor.py`, `vision/image_io.py` | 已解决 Windows 中文路径与解码空图保护；尚未移植至 iOS CoreImage/vImage/OpenCV iOS framework。 |
| 4 | 扑克牌视觉识别引擎 | Windows 基线`存在阻碍`（真实样本正式评分未完成）；iOS 端`尚未开发` | `vision/recognizer.py`（只读基线）、`vision/known_layout.py`、`vision/recognition_pipeline.py`、`tools/joker_evidence.py` | 合成图基线可运行；真实 10 张 `1179×544` 截图已有同比例适配预览，但缺少人工逐图真值核对与独立留出集（`formal_scoring_status=not_implemented`），`photo_2/photo_3` 遮挡红大王逻辑待整合。 |
| 5 | 游戏画面及区域识别模块 | Windows 端`已通过单元测试`；iOS 端`尚未开发` | `vision/region.py`, `vision/hand_locator.py`, `vision/known_layout.py`, `tools/experiment_hand_glyphs.py` | 已区分手牌区、桌面出牌区、空桌、特效遮挡、结算画面与同比例坐标系回映；跨机型分辨率与 iOS 端移植待开发。 |
| 6 | 出牌事件识别模块 | Windows 端`已通过单元测试` | `tracking/frame_comparison.py`, `tracking/event_detector.py`, `tracking/play_replay.py` | 已有相邻帧比较（`self_candidate` / `repeated_candidate` / `gap` / `round_boundary` / `hand_growth`）与人工复核确认链；全自动无需人工的真实牌局事件推断未启用。 |
| 7 | 斗地主规则引擎 | `已通过单元测试`（本轮新增，Python 侧）；iOS Swift 对应版`已设计` | `rules/doudizhu_rules.py`、`tests/test_doudizhu_rules.py`、`ios/DoudizhuCounter/Models/DoudizhuRules.swift` | 完整实现经典三人斗地主 11 类牌型（单/对/三/三带一/三带二/顺子/连对/飞机及带牌/四带二/炸弹/王炸）与压牌/过牌校验。Swift 版待 Xcode 编译单测。 |
| 8 | 智能记牌及状态管理引擎 | `已通过集成测试`（五口径引擎 + 离线多牌型模拟通过）；iOS Swift 版`已设计` | `state/game_tracker.py`、`tests/test_game_tracker.py`、`state/counter.py`、`state/card_counter.py`、`ios/DoudizhuCounter/Models/GameTrackerState.swift` | 严格区分：①已知手牌 ②公开底牌 ③已出牌 ④全库未出 ⑤排除己方手牌后的未知牌；防止底牌重复计入与负牌/超限。 |
| 9 | 重复事件检测模块 | `已通过集成测试` | `tracking/dedup.py`, `tracking/play_replay.py`, `state/game_tracker.py` | 文件 SHA-256 + 解码像素哈希去重 + `event_id` 幂等与冲突拦截已通过单测与 Qt 集成测试。 |
| 10 | 低置信度识别处理模块 | `已通过集成测试` | `vision/confidence.py`, `state/counter.py`, `state/game_tracker.py`, `vision/recognition_pipeline.py` | 保持 `0.60` / `0.90` / `0.70` 安全门槛，`NaN`/`Inf`/低置信度绝对阻断自动扣牌并记录异常。 |
| 11 | iOS 画中画悬浮显示模块 | 第三方 PoC：`已通过真机测试`（历史验证）；项目自身实现：`已设计`（**存在阻碍**） | `ios/DoudizhuCounter/PiP/PiPCardBoardRenderer.swift`, `PiPManager.swift` | 第三方 PiP 应用悬浮微信斗地主与刷新能力历史已证实；本轮新建 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController`（7:1 细长条渲染）骨架，待 macOS/Xcode 编译与 iPhone 15 真机测试。 |
| 12 | 设置与游戏会话管理模块 | Windows 端`已通过集成测试`；iOS 端`已设计` | `app/settings.py`, `tracking/review_session.py`, `state/game_tracker.py` | 支持会话原子保存、哈希校验恢复、新局重置；历史讨论的 9/18/24 局场次配置优先级低于核心识牌与记牌，待后续补充。 |
| 13 | 数据记录与异常诊断模块 | `已通过单元测试` | `tools/diagnose_hand_detection.py`, `tools/evaluate_real_baseline.py`, `state/game_tracker.py` (`anomalies`) | 已有只读诊断 CLI、异常日志记录与开发证据留存；正式准确率评分脚本因无人工真值尚未启用。 |
| 14 | Windows 开发测试工具及自动化测试系统 | `已通过集成测试`（590+ 项通过） | `display/`, `tools/`, `tests/`, `run.bat` | 已具备合成图生成、布局预览、桌面复核、真实图诊断与自动化回归，仅作为开发测试台。 |

---

## 四、后续推进阶段路线

1. **阶段 1（已完成本轮纠偏登记）**：项目管理器决定登记、14 模块状态审计基准确立。
2. **阶段 2（持续推进，待外部人工真值）**：完善真实样本人工真值核对表、整合遮挡红大王判据、建立独立留出集并完成正式评分。
3. **阶段 3（本轮已完成核心代码与模拟验证）**：经典三人 11 类规则引擎 + 五口径不可混淆记牌状态引擎 + 离线三方多牌型完整牌局验证。
4. **阶段 4（本轮已建立 Swift 源码骨架，受阻于 macOS/Xcode）**：待接入 macOS/Xcode 编译运行 Swift 单测、打通 iOS 端视觉识牌移植（CoreML/Vision 或 OpenCV.xcframework）。
5. **阶段 5（受阻于 iPhone 15 真机签名环境）**：真机验证 iOS PiP 7:1 比例显示限制、刷新延迟、微信斗地主并存合规性与长稳运行。

---

## 五、2026-11-30 第二轮自主开发追加事实与功能权重进展

> 声明：项目完成度严格按**实际功能验收权重**评估，不以测试数量或文件行数替代完成度。

1. **规则与五口径状态正常入口集成（`feature-54-1`）**：
   - `display/table_review.py` 接入 `rules.doudizhu_rules.classify_hand`，实时提示经典三人牌型；`display/main_window.py` 挂载同步 `GameTracker` 实例。
   - 冻结正常入口端到端验证（`tools/verify_feature54_normal_entry.py`）覆盖 `photo_7.jpg` UI 复核扣牌（54→52）、14 细分牌型与 40 步 54 张三方对局守恒。
2. **视觉识别量化基准与遮挡大王优化**：
   - 建立 `tools/benchmark_hand_recognition.py`，首次对照 10 张经 `"孟"` 校验的人工手牌多重集真值（`dev_repro_set`，2 局共 99 张牌）。
   - 优化前：`KnownLayoutRecognizer.recognize_compatible` `TP=97, FP=0, FN=2`（`photo_2/photo_3` 遮挡红大王漏检），整图一致 `8/10`。
   - 优化 `tools/joker_evidence.py`（仅在缺失段存在明确金橙遮挡且非干净白底时恢复判定，普通红 `J` 白底不误判）：同口径开发复现集提升至 `TP=99, FP=0, FN=0`，整图一致 `10/10`（仍缺未参与开发的独立留出集，见 `docs/REAL_SAMPLE_ANNOTATION_CHECKLIST.md`）。
3. **Python ↔ Swift 跨语言一致性契约体系**：
   - 建立 `contracts/cross_language_v1/`（`rules_vectors.json`、`tracker_vectors.json`、`manifest.json`）。
   - Python 侧 `tests/test_cross_language_contract.py` 已实跑通过；Swift 侧 `ios/DoudizhuCounter/Tests/CrossLanguageContractTests.swift` 已就绪，**待 macOS/Xcode 执行 `swift test` 验证**。
4. **可移交 macOS/Xcode 的完整 iOS 工程包与专项研究**：
   - 完善 `ios/DoudizhuCounter/`：`project.yml`（XcodeGen）、`Package.swift`、`Resources/Info.plist` & `.entitlements`、`App/DoudizhuCounterApp.swift`、`Vision/CardRecognizerProtocol.swift`、`PiP/PiPCardBoardRenderer.swift` & `PiPManager.swift`（多宽高比诊断+中断/失败恢复+生命周期释放）、`AppIntents/ImportScreenshotIntent.swift`、`ShareExtension/ShareViewController.swift`、`Views/SettingsView.swift`、`BUILD_AND_TEST_ON_MAC.md`，以及专项研究报告 `docs/IOS_INPUT_AND_PIP_RESEARCH_20261130.md`。
   - **未编译状态声明**：上述全部 Swift 代码与 Xcode 配置均未经过 macOS/Xcode 编译与 iPhone 15 真机测试。

