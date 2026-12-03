//
// DiagnosticLogExportIntent.swift
// DoudizhuCounter (Alpha v0.9.4 - Silent 10-minute forensic diagnostic log export AppIntent)
//
#if canImport(AppIntents) && canImport(UIKit)
import AppIntents
import Foundation
import UIKit

@available(iOS 16.0, *)
struct ExportRecent10MinLogIntent: AppIntent {
    static var title: LocalizedStringResource = "获取最近10分钟诊断日志"
    static var description = IntentDescription(
        "后台静默清理超过 10 分钟的过期记录，并返回最近 10 分钟完整的视频对照级诊断日志文本（同时写入剪贴板），绝不重置或影响当前牌局。"
    )
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = DecisionTraceLogger.exportRecent10MinutesText()
        if result.count > 0 {
            UIPasteboard.general.string = result.text
        }
        return .result(value: result.text)
    }
}
#endif
