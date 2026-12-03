//
// SettingsView.swift
// DoudizhuCounter (Alpha v0.4.0 - Five-view audit, round history archive & per-frame diagnostics)
//
#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum SessionQuotaOption: Int, CaseIterable, Identifiable {
    case unlimited = 0
    case rounds9 = 9
    case rounds18 = 18
    case rounds24 = 24

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .unlimited: return "自由局数"
        case .rounds9: return "9 局场次（历史配置保留）"
        case .rounds18: return "18 局场次（历史配置保留）"
        case .rounds24: return "24 局场次（历史配置保留）"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @AppStorage("session_quota") private var sessionQuota: Int = 0
    @State private var copiedTraceNotice: String?

    var body: some View {
        Form {
            Section("五口径状态审计（当前第 \(tracker.roundSequence) 局）") {
                LabeledContent("当前画中画显示口径", value: tracker.viewMode.shortBadge)
                Picker("切换显示口径", selection: $tracker.viewMode) {
                    ForEach(CountingViewMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                LabeledContent("1. 已知己方手牌", value: "\(tracker.knownHandTotal) 张")
                LabeledContent("2. 已公开底牌", value: tracker.publicKitty.isEmpty ? "0 张" : tracker.publicKitty.map(\.displayTitle).joined(separator: " "))
                LabeledContent("3. 已经打出的牌", value: "\(tracker.playedCardsTotal) 张")
                LabeledContent("4. 全桌尚未打出的牌", value: "\(tracker.unplayedTotalCount) 张")
                LabeledContent("5. 排除手牌后的未知牌", value: "\(tracker.unknownOutsideHandTotal) 张")
                LabeledContent("54 张守恒校验", value: tracker.verifyFiveViewConservation() ? "通过（守恒）" : "异常")
            }

            Section("全自动采集边界与本地管线") {
                Toggle("高置信无遮挡帧自动登记", isOn: $pipeline.isAutoRegistrationEnabled)
                LabeledContent("最近单图识牌耗时", value: pipeline.lastProcessingTimeMs > 0 ? String(format: "%.1f ms", pipeline.lastProcessingTimeMs) : "未测")
                LabeledContent("已处理帧 / 自动登记", value: "\(pipeline.processedFrameCount) 帧 · \(pipeline.autoRegisteredEventCount) 手")
                Text(AutoFramePipeline.platformLimitationNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("图片处理全链路决策追踪日志（最近 \(pipeline.diagnosticRecords.count) 条）") {
                if pipeline.diagnosticRecords.isEmpty {
                    Text("暂无图片处理记录")
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 12) {
                        Button("复制追踪日志") {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = DecisionTraceLogger.formatPlainText(records: pipeline.diagnosticRecords)
                            copiedTraceNotice = "已复制 \(pipeline.diagnosticRecords.count) 条追踪日志到剪贴板"
                            #endif
                        }
                        ShareLink(
                            "导出/分享日志",
                            item: DecisionTraceLogger.formatPlainText(records: pipeline.diagnosticRecords),
                            preview: SharePreview("斗地主决策追踪日志")
                        )
                        Spacer()
                        Button("清空记录", role: .destructive) {
                            pipeline.clearDiagnostics()
                            copiedTraceNotice = nil
                        }
                    }
                    .font(.caption.bold())
                    if let copiedTraceNotice {
                        Text(copiedTraceNotice)
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                    ForEach(pipeline.diagnosticRecords) { rec in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("第\(rec.roundSequence)局(\(String(rec.roundId.prefix(6)))) · \(rec.sourceLabel) [\(rec.decision.rawValue)]")
                                .font(.caption.bold())
                            Text("来源=\(rec.sourceCode) · 接收 \(rec.receivedAt.formatted(date: .omitted, time: .standard)) · 尺寸 \(rec.imageSize)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("识牌：手牌 \(rec.recognizedHandSummary) | 桌面 \(rec.recognizedTableSummary)")
                                .font(.caption2)
                            Text("去重拦截：\(rec.dedupBlocked ? "是" : "否")(\(rec.dedupStatus)) · 自动重置：\(rec.autoResetTriggered ? "是(\(rec.autoResetRule ?? "-"))" : "否") · 登记后余牌 \(rec.remainingTotalAfter) 张")
                                .font(.caption2)
                                .foregroundStyle(rec.autoResetTriggered ? .orange : .secondary)
                            if rec.opponentCountsSummary != nil || rec.reconciliationDelta != nil {
                                Text("对账：\(rec.opponentCountsSummary ?? "无角标") · 差额 \(rec.reconciliationDelta.map(String.init) ?? "-") · 悬案 \(rec.activeMysteriesCount)")
                                    .font(.caption2)
                                    .foregroundStyle((rec.reconciliationDelta ?? 0) != 0 ? .orange : .secondary)
                            }
                            if let deduced = rec.autoDeducedPlay {
                                Text("唯一解补扣：\(deduced) · 规则 \(rec.exclusionRuleHits.joined(separator: "、"))")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            } else if !rec.exclusionRuleHits.isEmpty {
                                Text("排除规则：\(rec.exclusionRuleHits.joined(separator: "、"))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if let conflict = rec.conflictReason {
                                Text("矛盾熔断：\(conflict)")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                            Text("耗时：解码 \(String(format: "%.1f", rec.decodeMs)) / 识牌 \(String(format: "%.1f", rec.recognizeMs)) / 状态 \(String(format: "%.1f", rec.stateUpdateMs)) / PiP \(String(format: "%.1f", rec.pipRefreshMs)) ms · PiP刷新 \(rec.pipRefreshed ? "成功(\(rec.pipModeLabel))" : "未刷新")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let pipErr = rec.pipError {
                                Text("PiP 错误：\(pipErr)")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                            if let reason = rec.failureOrRejectionReason {
                                Text("原因：\(reason)")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("历史牌局归档（共 \(tracker.roundHistory.count) 局）") {
                if tracker.roundHistory.isEmpty {
                    Text("暂无已完成归档的旧局")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tracker.roundHistory.reversed()) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("第 \(item.roundSequence) 局 (\(String(item.roundId.prefix(8)))) · \(item.endReason)")
                                .font(.caption.bold())
                            Text("已出 \(item.playedTotal) 张 · 手牌 \(item.knownHandTotal) · 未知 \(item.unknownOutsideHandTotal) · 事件 \(item.confirmedEventCount) 笔")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("画中画悬浮设置（8:1 清爽单行）") {
                Picker("目标宽高比", selection: $pip.aspectPreset) {
                    ForEach(PiPAspectPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                LabeledContent("系统实测渲染尺寸", value: pip.lastRenderSizeDescription)
                LabeledContent("已推送帧数 / 渲染层", value: "\(pip.renderedFrameCount) · \(pip.layerStatusDescription)")
                if let err = pip.lastError {
                    Text("PiP 状态异常：\(err)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("场次与规则范围") {
                Picker("对局场次预设", selection: $sessionQuota) {
                    ForEach(SessionQuotaOption.allCases) { opt in
                        Text(opt.label).tag(opt.rawValue)
                    }
                }
                Text("当前版本锁定经典三人 54 张斗地主，不支持不洗牌、挖坑、三代或四人玩法。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("五口径审计与全链路诊断")
    }
}
#endif
