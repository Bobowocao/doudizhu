//
// ImportScreenshotIntent.swift
// DoudizhuCounter (Alpha v0.6.0 - Silent background AppIntent for AssistiveTouch / Back Tap without switching apps)
//
#if canImport(AppIntents) && canImport(UIKit)
import AppIntents
import Foundation

extension Notification.Name {
    static let doudizhuInboxUpdated = Notification.Name("com.doudizhucounter.alpha.inboxUpdated")
}

private func writeInboxCommand(filename: String, data: Data) throws {
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
        return
    }
    let inbox = docs.appendingPathComponent("ScreenshotInbox", isDirectory: true)
    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    let target = inbox.appendingPathComponent(filename)
    try data.write(to: target, options: .atomic)
    NotificationCenter.default.post(name: .doudizhuInboxUpdated, object: nil)
}

@available(iOS 16.0, *)
struct ImportScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "识别斗地主截图"
    static var description = IntentDescription(
        "配合快捷指令「截屏」+ 小白点（辅助触控）/轻点背面直接无痕传入截图，在后台自动完成开局重置判定、识牌扣牌与 7:1 画中画刷新，绝不切出当前游戏。"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "截图图片",
        description: "接收系统截屏或图片文件，不写入相册废图",
        supportedTypeIdentifiers: ["public.image"]
    )
    var screenshot: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        let label = "小白点无痕:\(Int(Date().timeIntervalSince1970) % 100000)"
        let imageData: Data = autoreleasepool {
            screenshot.data
        }
        // v0.9.6：经串行防撞锁入队（并发到达只保留最新一帧），绝不并发写花账本与历史队列。
        await AppRuntimeCoordinator.shared.enqueueAppIntentScreenshot(imageData, sourceLabel: label)
        return .result()
    }
}

@available(iOS 16.0, *)
struct TogglePauseProcessingIntent: AppIntent {
    static var title: LocalizedStringResource = "暂停或恢复自动记牌处理"
    static var description = IntentDescription("切换记牌器暂停/恢复处理状态，保持当前已记牌库不变。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        try writeInboxCommand(filename: "cmd_toggle_pause.txt", data: Data("toggle_pause".utf8))
        return .result()
    }
}

@available(iOS 16.0, *)
struct ResetCounterIntent: AppIntent {
    static var title: LocalizedStringResource = "一键重置记牌器为54张"
    static var description = IntentDescription("清空当前局计数并恢复标准 54 张扑克牌库。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        try writeInboxCommand(filename: "cmd_reset_deck.txt", data: Data("reset_deck".utf8))
        return .result()
    }
}

@available(iOS 16.0, *)
struct DoudizhuAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TogglePauseProcessingIntent(),
            phrases: [
                "用\(.applicationName)暂停或恢复记牌",
                "切换\(.applicationName)暂停状态",
            ],
            shortTitle: "暂停/恢复记牌",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResetCounterIntent(),
            phrases: [
                "用\(.applicationName)重置记牌器",
                "重置\(.applicationName)为54张",
            ],
            shortTitle: "重置记牌器",
            systemImageName: "arrow.counterclockwise"
        )
        AppShortcut(
            intent: ToggleCounterPiPDisplayIntent(),
            phrases: [
                "用\(.applicationName)切换记牌器显示",
                "隐藏或唤醒\(.applicationName)画中画",
            ],
            shortTitle: "切换记牌器显示",
            systemImageName: "pip.swap"
        )
        AppShortcut(
            intent: ToggleCounterPiPDisguiseIntent(),
            phrases: [
                "用\(.applicationName)切换记牌器伪装模式",
                "切换\(.applicationName)伪装显示",
            ],
            shortTitle: "切换伪装模式",
            systemImageName: "eye.slash"
        )
    }
}
#endif
