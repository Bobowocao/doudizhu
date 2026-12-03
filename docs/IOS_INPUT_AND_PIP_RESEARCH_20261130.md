# iOS 画中画专项检查与合法截图输入研究报告（2026-11-30）

> 声明：本报告区分**历史已验证真机事实**、**本轮源码工程实现（待 macOS/Xcode 编译）**与**必须待 iPhone 15 真机实测的未知项**，不将理论设计当成真机实测结果。

---

## 一、iOS 画中画（PiP）专项检查清单

| 检查项 | 历史/当前证据状态 | 本轮工程实现位置 | 待 iPhone 15 真机确认的问题 |
|---|---|---|---|
| 1. 正常开启和关闭能力 | 第三方 PiP 已验证可行；自身工程源码已设计（待编译） | `PiPManager.startPiP()` / `stopPiP()` | 真机点击后是否秒开无闪退 |
| 2. 进入后台/微信界面持续展示 | 第三方 PiP 已在微信斗地主验证；自身工程已配置 `UIBackgroundModes: [audio]` | `Info.plist` + `AVAudioSession(.playback, options: [.mixWithOthers])` | 与微信小游戏音频并存时是否被系统挂起 |
| 3. 内容动态刷新能力 | 第三方 PiP 已验证文字可刷新；自身实现待真机验证 | `PiPManager.updateBoard()` -> `displayLayer.flush(); enqueue(sample)` | 连续出牌更新时画面刷新延迟（目标 < 300ms） |
| 4. 窗口尺寸与 `7:1` 宽高比 | **`7:1` 仅为设计目标，系统是否允许未知** | `PiPAspectPreset`（提供 `7:1`、`4:1`、`16:9` 三档预设） | iOS PiP 对极扁比例通常存在最小宽高比约束，需实测 `didTransitionToRenderSize` 真实尺寸 |
| 5. 清晰可读的两行十五列画布 | 源码按 `1400×200` Retina 渲染 15 列分色文字 | `PiPCardBoardRenderer.renderSampleBuffer()` | 在 iPhone 15 6.1 寸横屏小窗下的最小可读字号 |
| 6. 前后台切换处理 | 已编写生命周期同步钩子 | `DoudizhuCounterApp.onChange(of: scenePhase)` | 切回主应用再切出是否保持同一 `AVPictureInPictureController` |
| 7. 中断与解码异常恢复 | 已编写监听与自动重建重绘逻辑 | `AVAudioSession.interruptionNotification` & `.AVSampleBufferDisplayLayerFailedToDecode` | 接听电话/微信语音结束后自动恢复效果 |
| 8. 资源释放机制 | 已编写显式释放接口 | `PiPManager.teardown()` | 退出牌局后音频会话与像素缓冲无内存泄漏 |

---

## 二、iOS 合法截图输入路线对比评估（严禁绕过公平保护）

| 输入方式 | 系统合规性与公平保护 | 操作步骤数 | 实现状态 |
|---|---|---|---|
| 1. `PhotosPicker` 相册选择 | 合规（系统用户主动授权选图） | 4~5 步（截图->切App->点导入->选图） | 已编写骨架（`ScreenshotInputManager.load`），**待编译真机测** |
| 2. 系统截图缩略图 -> 分享面板 (`ShareExtension`) | 合规（用户主动点击分享） | 2~3 步（截图->点左下角缩略图分享给记牌器，不切出微信） | 已编写 `ShareViewController` 写入 App Group 收件箱，**待编译真机测** |
| 3. 轻点背面两下 + 苹果「快捷指令」(`AppIntents`) | 合规（系统截图后经 `ImportScreenshotIntent` 传入，**不触发 ReplayKit/FaceTime 录屏公平保护**） | 1 步物理动作（轻点手机背面两下） | 已编写 `ImportScreenshotIntent`，**待编译后在 iPhone 15 实测后台写 App Group 唤醒与刷新衔接** |
| ❌ 系统录屏 / ReplayKit / FaceTime 共享 | **已实测触发微信斗地主公平保护限制** | — | **永久禁止采用** |

---

## 三、待突破的真机交互关键点（下一阶段在 macOS/iPhone 15 重点验证）

1. **快捷指令触发后主 App 后台读取 App Group 与实时更新 PiP**：iOS 应用在后台时，`ImportScreenshotIntent` 属于独立扩展进程/短时唤醒，如何在不抢占前台焦点（不把用户切离微信斗地主）的前提下由后台音频保活进程感知新截图并更新 `AVSampleBufferDisplayLayer`，须在真机通过 Darwin Notification + `ProcessInfo` / 音频保活心跳实测确认。
2. **视觉识牌引擎的 iOS 端移植**：将 Python `vision/known_layout.py` + `tools/experiment_hand_glyphs.py` + `tools/joker_evidence.py` 的核心连通域定位与模板向量比对逻辑移植为 Swift Accelerate/CoreGraphics 或打包 `OpenCV.xcframework`。
