//
// ConfigTabView.swift
// DoudizhuCounter (v2.2.0 - Tab 2「配置」：全量 31 玩法目录、79 平台动态 ROI、自由自定义规则、主题与诊断)
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

struct ConfigTabView: View {
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager
    @ObservedObject var voiceAdvisor: VoiceAdvisorEngine
    @Binding var showDiagnosticsSheet: Bool

    @State private var showGamePickerSheet: Bool = false
    @State private var showPlatformPickerSheet: Bool = false

    private let customExcludableRanks: [CardRank] = [
        .two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three,
    ]

    private var currentResolvedROI: ResolvedPlatformROI {
        pipeline.activeResolvedROI
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showGamePickerSheet = true
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("当前游戏玩法")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.secondary)
                                Text(pipeline.activeCatalogEntry.name)
                                    .font(.system(size: 16, weight: .bold, design: .rounded))
                                    .foregroundStyle(Color.primary)
                                Text(pipeline.activeCatalogEntry.rulePills.joined(separator: " · "))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Text("切换 (\(pipeline.activeCatalog.games.count)种)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    Button {
                        showPlatformPickerSheet = true
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("游戏平台与 ROI 适配")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.secondary)
                                Text(currentResolvedROI.platformDisplayName)
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Color.primary)
                                Text(currentResolvedROI.diagnosticSummary)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(currentResolvedROI.didFallbackToGeneric ? Color.orange : Color.green)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text("全部 (\(pipeline.activeCatalog.platforms.count))")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    if pipeline.selectedPlatformId == "weile" {
                        Picker(
                            "微乐端形态",
                            selection: Binding(
                                get: { pipeline.platformPreset },
                                set: { preset in
                                    pipeline.setPlatformPreset(preset)
                                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                                }
                            )
                        ) {
                            ForEach(PlatformPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                    }
                } header: {
                    Text("全量玩法与平台配置")
                } footer: {
                    Text("切换玩法后自动重置当前牌局账本；仅经典三人斗地主启用 DouZero AI，其余 30 种玩法统一走纯记牌管线。")
                }

                if pipeline.activeCatalogEntry.id == "free_custom" {
                    Section {
                        Picker(
                            "牌库副数",
                            selection: Binding(
                                get: { pipeline.customGameDraft.decks },
                                set: { nextDecks in
                                    var draft = pipeline.customGameDraft
                                    draft.decks = nextDecks
                                    pipeline.updateCustomGameDraft(draft, tracker: tracker)
                                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                                }
                            )
                        ) {
                            Text("1 副牌").tag(1)
                            Text("2 副牌").tag(2)
                        }
                        .pickerStyle(.segmented)

                        Picker(
                            "玩家人数",
                            selection: Binding(
                                get: { pipeline.customGameDraft.playerCount },
                                set: { nextCount in
                                    var draft = pipeline.customGameDraft
                                    draft.playerCount = nextCount
                                    pipeline.updateCustomGameDraft(draft, tracker: tracker)
                                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                                }
                            )
                        ) {
                            Text("2 人对决").tag(2)
                            Text("3 人标准").tag(3)
                            Text("4 人团战").tag(4)
                        }
                        .pickerStyle(.segmented)

                        Toggle(
                            "包含大小王",
                            isOn: Binding(
                                get: { pipeline.customGameDraft.includeJokers },
                                set: { include in
                                    var draft = pipeline.customGameDraft
                                    draft.includeJokers = include
                                    pipeline.updateCustomGameDraft(draft, tracker: tracker)
                                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                                }
                            )
                        )

                        Stepper(
                            "额外独立赖子: \(pipeline.customGameDraft.extraWildcardCount) 张",
                            value: Binding(
                                get: { pipeline.customGameDraft.extraWildcardCount },
                                set: { nextExtra in
                                    var draft = pipeline.customGameDraft
                                    draft.extraWildcardCount = nextExtra
                                    pipeline.updateCustomGameDraft(draft, tracker: tracker)
                                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                                }
                            ),
                            in: 0...10
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            Text("勾选从牌库移除的点数（总牌数实时生效：\(pipeline.customGameDraft.totalCards) 张）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.secondary)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                                ForEach(customExcludableRanks, id: \.self) { rank in
                                    let isRemoved = pipeline.customGameDraft.excludedRanks.contains(rank)
                                    Button {
                                        var draft = pipeline.customGameDraft
                                        if isRemoved {
                                            draft.excludedRanks.removeAll { $0 == rank }
                                        } else {
                                            draft.excludedRanks.append(rank)
                                        }
                                        pipeline.updateCustomGameDraft(draft, tracker: tracker)
                                        _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                                    } label: {
                                        Text(rank.displayTitle)
                                            .font(.system(size: 12, weight: .bold, design: .rounded))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(isRemoved ? Color.red.opacity(0.18) : Color(.tertiarySystemGroupedBackground))
                                            .foregroundStyle(isRemoved ? Color.red : Color.primary)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .stroke(isRemoved ? Color.red.opacity(0.6) : Color.clear, lineWidth: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("自由自定义参数面板")
                    } footer: {
                        Text("去牌后的点数将在 PiP 与手动网格中自动隐藏，实时按新总牌数记牌。")
                    }
                }

                Section {
                    Picker(
                        "画面采集通道",
                        selection: Binding(
                            get: { pipeline.captureChannel },
                            set: { mode in
                                pipeline.setCaptureChannel(mode)
                            }
                        )
                    ) {
                        ForEach(CaptureChannelMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Toggle(
                        "新局切换震动提示",
                        isOn: Binding(
                            get: { pipeline.isNewRoundHapticEnabled },
                            set: { enabled in
                                pipeline.setNewRoundHapticEnabled(enabled)
                            }
                        )
                    )
                } header: {
                    Text("采集与识别")
                } footer: {
                    Text("ReplayKit 扩展保持零识图轻量 2 FPS 传图；主 App 端全量执行动态 ROI 与满血 CoreML 识图。")
                }

                Section {
                    Picker(
                        "界面外观主题",
                        selection: Binding(
                            get: { pipeline.appThemeMode },
                            set: { theme in
                                pipeline.setAppThemeMode(theme)
                            }
                        )
                    ) {
                        ForEach(AppThemeMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Picker(
                        "悬浮条画幅比例",
                        selection: $pip.aspectPreset
                    ) {
                        ForEach(PiPAspectPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .onChange(of: pip.aspectPreset) { _ in
                        pip.applyAspectPreset(
                            counts: pipeline.activeDisplayCounts(tracker: tracker),
                            roundSequence: pipeline.activeDisplayRoundSequence(tracker: tracker),
                            viewMode: .unknownOutsideHand,
                            hasSelfHand: pipeline.activeDisplayHasSelfHand(tracker: tracker)
                        )
                        _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                    }
                } header: {
                    Text("外观与悬浮窗")
                } footer: {
                    Text("两副牌玩法自动适配 0~8 张显示、4 人余牌（左/顶/右）与级牌/逢人配金色高亮。")
                }

                Section {
                    Toggle(
                        "外放静音锁（仅耳机播报）",
                        isOn: Binding(
                            get: { pipeline.isSpeakerMuteLockEnabled },
                            set: { enabled in
                                pipeline.setSpeakerMuteLockEnabled(enabled)
                            }
                        )
                    )

                    LabeledContent("当前音频路由", value: voiceAdvisor.activeRouteSummary)
                    LabeledContent("防外放状态", value: voiceAdvisor.lastVoiceStatusText)
                } header: {
                    Text("语音防外放（仅经典三人斗地主生效）")
                } footer: {
                    Text("默认强制开启静音锁：未检测到蓝牙耳机/AirPods/有线耳机时彻底静默；其余 30 种玩法均不触发语音播报。")
                }

                Section("扩展通信与系统诊断") {
                    LabeledContent("版本信息", value: "v2.2.0 (Build 49)")
                    LabeledContent("当前玩法 ID", value: "\(pipeline.activeCatalogEntry.id) (\(pipeline.activeCatalogEntry.playerCount)人/\(pipeline.activeCatalogEntry.totalCards)张)")
                    LabeledContent("当前 ROI 来源", value: currentResolvedROI.diagnosticSummary)
                    LabeledContent("本地回环监听", value: inputManager.loopbackServerStatus)
                    LabeledContent("App Group 状态", value: inputManager.appGroupDiagnosticText)
                    LabeledContent("当前通信通道", value: inputManager.lastBroadcastTransportLabel)
                    LabeledContent(
                        "ReplayKit 扩展状态",
                        value: inputManager.isBroadcastExtensionActive ? "推帧运行中" : "待命"
                    )
                    LabeledContent("收到扩展帧数", value: "\(inputManager.receivedBroadcastFrames)")
                    LabeledContent(
                        "最近帧分辨率",
                        value: "\(inputManager.lastBroadcastFrameResolution) (rot=\(inputManager.lastBroadcastOrientationRaw), \(inputManager.lastBroadcastPixelFormat))"
                    )
                    if let skipReason = inputManager.lastBroadcastSkipReason {
                        LabeledContent("跳帧/拦截原因", value: skipReason)
                    }
                    LabeledContent("最近识别结果", value: inputManager.lastBroadcastRecognitionSummary)
                    if let hb = inputManager.lastBroadcastHeartbeatAt {
                        LabeledContent("扩展最近心跳", value: hb.formatted(date: .omitted, time: .standard))
                    }
                    Button {
                        showDiagnosticsSheet = true
                    } label: {
                        Label("打开五口径与逐帧审计诊断", systemImage: "stethoscope")
                    }
                }
            }
            .navigationTitle("配置")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showGamePickerSheet) {
                GameCatalogPickerSheet(
                    tracker: tracker,
                    pipeline: pipeline,
                    pip: pip,
                    inputManager: inputManager
                )
            }
            .sheet(isPresented: $showPlatformPickerSheet) {
                PlatformCatalogPickerSheet(
                    tracker: tracker,
                    pipeline: pipeline,
                    pip: pip,
                    inputManager: inputManager
                )
            }
        }
    }
}

struct GameCatalogPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager

    @State private var searchText: String = ""
    @State private var selectedGroup: GameCatalogUIGroup? = nil

    private var filteredGames: [GameCatalogEntry] {
        let base: [GameCatalogEntry] = {
            if let group = selectedGroup {
                return pipeline.activeCatalog.games(inGroup: group)
            }
            return pipeline.activeCatalog.games
        }()
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.id.localizedCaseInsensitiveContains(trimmed)
                || $0.notes.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        groupFilterChip(title: "全部(\(pipeline.activeCatalog.games.count))", group: nil)
                        ForEach(GameCatalogUIGroup.allCases) { group in
                            let count = pipeline.activeCatalog.games(inGroup: group).count
                            groupFilterChip(title: "\(group.rawValue)(\(count))", group: group)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .background(Color(.secondarySystemGroupedBackground))

                List(filteredGames) { entry in
                    let isSelected = (entry.id == pipeline.activeCatalogEntry.id)
                    Button {
                        pipeline.setActiveGame(id: entry.id, tracker: tracker)
                        _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                        dismiss()
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(entry.name)
                                        .font(.system(size: 15, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color.primary)
                                    Text(entry.priority.rawValue)
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14))
                                        .foregroundStyle(Color.accentColor)
                                        .clipShape(Capsule())
                                }
                                Text(entry.rulePills.joined(separator: " · "))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.plain)
            }
            .searchable(text: $searchText, prompt: "搜索 31 种扑克玩法...")
            .navigationTitle("选择游戏玩法")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func groupFilterChip(title: String, group: GameCatalogUIGroup?) -> some View {
        let active = (selectedGroup == group)
        Button {
            selectedGroup = group
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color(.tertiarySystemGroupedBackground))
                .foregroundStyle(active ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct PlatformCatalogPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager

    @State private var searchText: String = ""

    private var splitPlatforms: (recommended: [PlatformCatalogEntry], others: [PlatformCatalogEntry]) {
        let base = pipeline.activeCatalog.recommendedPlatforms(for: pipeline.activeCatalogEntry.id)
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        func matches(_ entry: PlatformCatalogEntry) -> Bool {
            entry.id.localizedCaseInsensitiveContains(trimmed)
                || entry.displayName.localizedCaseInsensitiveContains(trimmed)
                || entry.rawNames.contains { $0.localizedCaseInsensitiveContains(trimmed) }
                || entry.keywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }
        return (base.recommended.filter(matches), base.others.filter(matches))
    }

    var body: some View {
        NavigationStack {
            List {
                if !splitPlatforms.recommended.isEmpty {
                    Section("推荐适配「\(pipeline.activeCatalogEntry.shortDisplayTitle)」(\(splitPlatforms.recommended.count))") {
                        ForEach(splitPlatforms.recommended) { platform in
                            platformRow(platform)
                        }
                    }
                }
                if !splitPlatforms.others.isEmpty {
                    Section("全部其他平台（支持安全通用 ROI 回退）(\(splitPlatforms.others.count))") {
                        ForEach(splitPlatforms.others) { platform in
                            platformRow(platform)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "搜索 79 个平台/麻将游戏名...")
            .navigationTitle("选择游戏平台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func platformRow(_ platform: PlatformCatalogEntry) -> some View {
        let resolved = pipeline.activeCatalog.resolveROI(
            gameId: pipeline.activeCatalogEntry.id,
            platformId: platform.id,
            legacyWeilePreset: pipeline.platformPreset
        )
        let isSelected = (pipeline.selectedPlatformId == platform.id)
        Button {
            pipeline.setSelectedPlatform(id: platform.id)
            _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(platform.displayName)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.primary)
                        if platform.nonZeroROICount == 0 {
                            Text("通用回退")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16))
                                .foregroundStyle(Color.orange)
                                .clipShape(Capsule())
                        }
                    }
                    Text("历史 ROI: \(platform.roiPresetCount) 套（实测坐标 \(platform.nonZeroROICount) 套）· \(resolved.diagnosticSummary)")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 2)
        }
    }
}
#endif
