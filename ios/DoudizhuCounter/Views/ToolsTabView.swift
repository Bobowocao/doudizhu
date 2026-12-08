//
// ToolsTabView.swift
// DoudizhuCounter (v2.1.0 - Tab 3「工具」：手点微调网格、计算器伪装配置与取证/复盘导出)
//
#if canImport(SwiftUI) && canImport(UIKit)
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ForensicLogShareItem: Transferable {
    let diagnosticHeader: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { item in
            let body = DecisionTraceLogger.exportRecent10MinutesText().text
            return Data((item.diagnosticHeader + "\n\n" + body).utf8)
        }
    }
}

private struct CompactGameArchiveShareItem: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { _ in
            Data(CompactGameArchiveStore.shared.exportJSONLText().text.utf8)
        }
    }
}

struct ToolsTabView: View {
    private enum ManualTapOperation: String, CaseIterable, Identifiable {
        case decrement = "-1 补记"
        case increment = "+1 补回"

        var id: String { rawValue }
    }

    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pureCounter: PureCardCounterEngine
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager
    @ObservedObject var calculator: CalculatorEngine

    @State private var manualOperation: ManualTapOperation = .decrement
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var copyNotice: String? = nil
    @State private var showChangePasscodeAlert: Bool = false
    @State private var newPasscodeInput: String = ""
    @State private var passcodeUpdateNotice: String? = nil

    private var activeRanks: [CardRank] {
        pipeline.activeDisplayRanks
    }

    private var activeCounts: [CardRank: Int] {
        pipeline.activeDisplayCounts(tracker: tracker)
    }

    private var canUndo: Bool {
        pipeline.isPureCounterActive ? pureCounter.canUndo : pipeline.canUndoAnyAction
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    manualCalibrationCard
                    calculatorPrivacyCard
                    forensicsAndImportCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("工具")
            .navigationBarTitleDisplayMode(.inline)
        }
        .alert("修改计算器解锁暗码", isPresented: $showChangePasscodeAlert) {
            TextField("输入 4~8 位数字密码", text: $newPasscodeInput)
                .keyboardType(.numberPad)
            Button("保存暗码") {
                let trimmed = newPasscodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if calculator.updatePasscode(trimmed) {
                    passcodeUpdateNotice = "已更新暗码为 \(trimmed)"
                } else {
                    passcodeUpdateNotice = "格式无效：仅支持 4~8 位纯数字"
                }
                newPasscodeInput = ""
            }
            Button("取消", role: .cancel) {
                newPasscodeInput = ""
            }
        } message: {
            Text("锁屏后在系统计算器界面输入该数字并按「=」即可静默返回记牌主界面（默认 1234）。")
        }
        .onChange(of: selectedPhotoItems) { newItems in
            guard !newItems.isEmpty else { return }
            let batch = newItems
            selectedPhotoItems = []
            Task { @MainActor in
                await inputManager.loadMultiple(
                    items: batch,
                    tracker: tracker,
                    pipeline: pipeline,
                    pip: pip
                )
            }
        }
    }

    @ViewBuilder
    private var manualCalibrationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("手动计数校准（\(pipeline.activeCatalogEntry.shortDisplayTitle) · \(activeRanks.count) 列）")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Text("点击网格快速微调外牌计数并实时同步悬浮窗")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                Text("余 \(activeRanks.reduce(0) { $0 + (activeCounts[$1] ?? 0) })")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
            }

            Picker("点击动作", selection: $manualOperation) {
                ForEach(ManualTapOperation.allCases) { op in
                    Text(op.rawValue).tag(op)
                }
            }
            .pickerStyle(.segmented)

            let columns = Array(
                repeating: GridItem(.flexible(), spacing: 8),
                count: pipeline.gameVariant.isPureCounterOnly ? 5 : 5
            )

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(activeRanks, id: \.self) { rank in
                    let count = activeCounts[rank] ?? 0
                    let isThreat = isThreatRank(rank: rank, count: count)
                    Button {
                        applyManualTap(rank: rank)
                    } label: {
                        VStack(spacing: 4) {
                            Text(rank.displayTitle)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(count == 0 ? Color.secondary.opacity(0.6) : (isThreat ? Color.red : Color.primary))
                            Text("\(count)")
                                .font(.system(size: 15, weight: .heavy, design: .monospaced))
                                .foregroundStyle(count == 0 ? Color.secondary.opacity(0.5) : (isThreat ? Color.red : Color.accentColor))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isThreat ? Color.red.opacity(0.12) : Color(.tertiarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isThreat ? Color.red.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                Button {
                    let undone = pipeline.undoUnifiedLastAction(tracker: tracker) {
                        inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                    }
                    if undone {
                        _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                    }
                } label: {
                    Label("撤销上步", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .disabled(!canUndo)
                .buttonStyle(.plain)

                Button {
                    pipeline.resetUnifiedRound(tracker: tracker, reason: "工具页重置")
                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                } label: {
                    Label("重置牌库", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var calculatorPrivacyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("隐私计算器伪装", systemImage: "lock.shield.fill")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Spacer()
                Text("暗码 \(calculator.currentPasscode)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }

            Toggle(
                "切到后台自动伪装锁定",
                isOn: Binding(
                    get: { calculator.autoLockOnBackground },
                    set: { enabled in
                        calculator.setAutoLockOnBackground(enabled)
                    }
                )
            )
            .font(.system(size: 14, weight: .medium, design: .rounded))

            HStack(spacing: 10) {
                Button {
                    newPasscodeInput = ""
                    showChangePasscodeAlert = true
                } label: {
                    Label("修改暗码", systemImage: "key.fill")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Button {
                    calculator.lockImmediately()
                } label: {
                    Label("立即伪装锁屏", systemImage: "lock.fill")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            if let passcodeUpdateNotice {
                Text(passcodeUpdateNotice)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.orange)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var forensicsAndImportCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("相册复盘与取证导出", systemImage: "doc.text.magnifyingglass")
                .font(.system(size: 15, weight: .bold, design: .rounded))

            PhotosPicker(
                selection: $selectedPhotoItems,
                maxSelectionCount: 20,
                matching: .images
            ) {
                Label("从相册导入截图 / 多图离线复盘", systemImage: "photo.on.rectangle.angled")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                Button {
                    let result = DecisionTraceLogger.exportRecent10MinutesText()
                    let header = inputManager.buildReplayKitDiagnosticSummaryText()
                    UIPasteboard.general.string = header + "\n\n" + result.text
                    copyNotice = "已复制诊断摘要 + 最近10分钟取证日志（\(result.count) 条，含127.0.0.1状态）"
                } label: {
                    Label("复制10分钟日志", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                ShareLink(
                    item: ForensicLogShareItem(diagnosticHeader: inputManager.buildReplayKitDiagnosticSummaryText()),
                    preview: SharePreview("取证日志（最近10分钟）.txt", image: Image(systemName: "doc.text"))
                ) {
                    Label("导出日志", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("黑匣子实时日志（TCP 127.0.0.1:18999）")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = inputManager.buildReplayKitDiagnosticSummaryText()
                        copyNotice = "已复制黑匣子日志（\(inputManager.blackBoxLogs.count) 条）"
                    } label: {
                        Label("复制黑匣子", systemImage: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        inputManager.clearBlackBoxLogs()
                    } label: {
                        Text("清空")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.secondarySystemGroupedBackground))
                            .foregroundStyle(Color.secondary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Text("TCP：\(inputManager.loopbackServerStatus) · 收帧 \(inputManager.receivedBroadcastFrames)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(inputManager.isLoopbackServerListening ? Color.green : Color.orange)
                Text("帧规格：\(inputManager.lastBroadcastFrameResolution) · 识别：\(inputManager.lastBroadcastRecognitionSummary)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.secondary)
                if let skip = inputManager.lastBroadcastSkipReason {
                    Text("最近跳过：\(skip)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.orange)
                }
                Text(inputManager.appGroupDiagnosticText)
                    .font(.system(size: 10, weight: .regular, design: .rounded))
                    .foregroundStyle(Color.secondary)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(inputManager.blackBoxLogs.enumerated()), id: \.offset) { idx, line in
                                Text(line)
                                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                                    .foregroundStyle(Color.primary.opacity(0.88))
                                    .textSelection(.enabled)
                                    .id(idx)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 150)
                    .padding(8)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onChange(of: inputManager.blackBoxLogs.count) { count in
                        if count > 0 {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(count - 1, anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                Button {
                    let res = CompactGameArchiveStore.shared.exportJSONLText()
                    UIPasteboard.general.string = res.text
                    copyNotice = "已复制紧凑战绩（\(res.count) 局）"
                } label: {
                    Label("复制紧凑战绩", systemImage: "archivebox")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                ShareLink(
                    item: CompactGameArchiveShareItem(),
                    preview: SharePreview("紧凑战绩归档.jsonl", image: Image(systemName: "doc.plaintext"))
                ) {
                    Label("分享战绩", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            if let copyNotice {
                Text(copyNotice)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.green)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func applyManualTap(rank: CardRank) {
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        switch manualOperation {
        case .decrement:
            pipeline.applyUnifiedManualDecrement(rank: rank, tracker: tracker) {
                inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            }
        case .increment:
            pipeline.applyUnifiedManualIncrement(rank: rank, tracker: tracker) {
                inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            }
        }
        _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
    }

    private func isThreatRank(rank: CardRank, count: Int) -> Bool {
        if pipeline.activeCatalogEntry.specialRules.hasLevelCard && rank == pipeline.currentLevelRank && count > 0 {
            return true
        }
        if !pipeline.activeCatalogEntry.jokerCounts.hasJokers {
            if pipeline.activeCatalogEntry.id == "sandai_shaanxi_3p" && rank == .three {
                return count == 3
            }
            return count >= 4
        }
        if rank == .bigJoker || rank == .smallJoker {
            if pipeline.activeCatalogEntry.decks >= 2 {
                return (activeCounts[.bigJoker] ?? 0) >= 2 && (activeCounts[.smallJoker] ?? 0) >= 2
            }
            return (activeCounts[.bigJoker] ?? 0) == 1 && (activeCounts[.smallJoker] ?? 0) == 1
        }
        return count >= 4
    }
}
#endif
