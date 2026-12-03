# DoudizhuCounter iOS 原生工程源码骨架说明

> **重要状态声明**：本目录为 **2026-11-30 接管纠偏后新建的 iOS 原生工程源码骨架**（状态：`已设计 / 源码骨架已编写`，**尚未在 macOS / Xcode 中编译，尚未通过 iPhone 15 真机测试**）。
> 当前开发环境为 Windows 10，缺少 macOS / Xcode 与苹果真机签名环境，属于明确的外部环境阻碍；严禁把本目录源码未编译状态冒充“已完成真机集成”。

## 目录结构与模块对应

- `Models/CardRank.swift`：标准 54 张牌固定顺序（`大 小 2 A K Q J 10 9 8 7 6 5 4 3`）、初始牌数与牌力映射。
- `Models/DoudizhuRules.swift`：与 Python 侧 `rules/doudizhu_rules.py` 1:1 对应的经典三人斗地主 11 类牌型与压牌比较引擎。
- `Models/GameTrackerState.swift`：与 Python 侧 `state/game_tracker.py` 1:1 对应的五口径记牌状态管理、事件幂等与低置信度拦截。
- `PiP/PiPCardBoardRenderer.swift`：CoreGraphics 离屏渲染 `1400×200`（`7:1` 目标比例）两行十五列深灰半透明记牌看板，输出 `CMSampleBuffer`。
- `PiP/PiPManager.swift`：基于 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController` 实现画中画开启、关闭与牌数变化即时刷新帧。
- `Input/ScreenshotInputManager.swift`：基于 `PhotosUI` 的用户主动导入截图入口（明确禁止 ReplayKit 自动录屏或绕过微信公平保护）。
- `Views/ContentView.swift`：简洁 iOS 主应用界面（画中画开关、五口径视角切换、2×15 看板、主动导入截图、重置与异常日志）。

## 在 macOS / Xcode 接续编译与 iPhone 15 真机核验步骤

1. 在 macOS 上使用 Xcode 15+ 新建 `App` 工程（Product Name: `DoudizhuCounter`，Interface: `SwiftUI`，Minimum Deployments: `iOS 16.0`），将上述 Swift 源码拖入工程。
2. 在 Target -> **Signing & Capabilities** 添加 `Background Modes`，勾选 **Audio, AirPlay, and Picture in Picture**。
3. 在真机（**iPhone 15** 优先）编译安装，逐项实测并留存结果（不预设通过）：
   - 开启画中画后切入微信斗地主小程序，验证系统 PiP 实际允许的最小/最大宽高比与 `7:1` 横向细长条裁剪/缩放表现；
   - 验证点击记牌扣减后 `AVSampleBufferDisplayLayer` 刷新 PiP 画面的延迟与文字清晰度；
   - 验证从相册 / 快捷指令主动导入截图的流畅度；
   - 确认整个过程不触发微信小程序公平保护限制。
