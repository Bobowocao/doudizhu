//
// PiPVisibilityIntents.swift
// DoudizhuCounter (Alpha v0.9.3 - One-tap AssistiveTouch PiP show/hide Shortcuts AppIntents without resetting deck)
//
#if canImport(AppIntents) && canImport(UIKit)
import AppIntents
import Foundation

@available(iOS 16.0, *)
struct GetPiPVisibilityIntent: AppIntent {
    static var title: LocalizedStringResource = "获取画中画当前是否显示"
    static var description = IntentDescription(
        "查询记牌器画中画悬浮条当前是否处于显示状态（用于快捷指令判断隐显分支），后台静默执行。"
    )
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: AppRuntimeCoordinator.shared.isPiPCurrentlyVisible)
    }
}

@available(iOS 16.0, *)
struct HidePiPIntent: AppIntent {
    static var title: LocalizedStringResource = "隐藏画中画"
    static var description = IntentDescription(
        "后台静默隐藏记牌器画中画（绝不切出游戏、绝不清空或重置牌局账本），隐藏期间后台截屏识牌照常记账。"
    )
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRuntimeCoordinator.shared.hidePiPSilentlyPreservingSession()
        return .result()
    }
}

@available(iOS 16.0, *)
struct ShowPiPIntent: AppIntent {
    static var title: LocalizedStringResource = "启动画中画"
    static var description = IntentDescription(
        "拉起记牌器恢复显示画中画，并立刻呈现隐藏期间已更新的最新余牌数与斗零建议（建议快捷指令紧接切回微乐斗地主）。"
    )
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRuntimeCoordinator.shared.showOrRestorePiP()
        return .result()
    }
}
#endif
