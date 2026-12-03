//
// StartAutoCaptureTimerIntent.swift
// DoudizhuCounter (Alpha v0.8.4 - Shortcuts AppIntent starting 135s auto-capture countdown & heartbeat watchdog)
//
#if canImport(AppIntents) && canImport(UIKit)
import AppIntents
import Foundation

@available(iOS 16.0, *)
struct StartAutoCaptureTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "开始自动截屏计时"
    static var description = IntentDescription(
        "配合快捷指令 3 秒循环自动截屏，启动画中画右上角倒计时与 8 秒心跳看门狗（默认 135 秒），到期或断线自动提醒点续。"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "倒计时秒数",
        description: "自动截屏总时长（秒），默认 135 秒（2 分 15 秒，支持 120～180 秒）",
        default: 135
    )
    var durationSeconds: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRuntimeCoordinator.shared.startAutoCaptureTimer(durationSeconds: durationSeconds)
        return .result()
    }
}
#endif
