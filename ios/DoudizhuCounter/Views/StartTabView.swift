//
// StartTabView.swift
// DoudizhuCounter (v2.2.0 - Tab 1「开始」：79 平台切换、31 玩法直达、P0 快捷卡、级牌快捷切换与启停按钮)
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
#if canImport(ReplayKit)
import ReplayKit
#endif

#if canImport(ReplayKit)
private struct BroadcastPickerOverlayView: UIViewRepresentable {
    let preferredExtensionBundleId: String
    var onTapIntercepted: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapIntercepted: onTapIntercepted)
    }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 150, height: 150))
        picker.preferredExtension = preferredExtensionBundleId
        picker.showsMicrophoneButton = false
        for subview in picker.subviews {
            if let button = subview as? UIButton {
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.backgroundColor = .clear
                button.tintColor = .clear
                button.addTarget(
                    context.coordinator,
                    action: #selector(Coordinator.handleButtonTap),
                    for: .touchDown
                )
            }
        }
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        uiView.preferredExtension = preferredExtensionBundleId
        uiView.showsMicrophoneButton = false
        context.coordinator.onTapIntercepted = onTapIntercepted
    }

    final class Coordinator: NSObject {
        var onTapIntercepted: () -> Void

        init(onTapIntercepted: @escaping () -> Void) {
            self.onTapIntercepted = onTapIntercepted
        }

        @objc func handleButtonTap() {
            onTapIntercepted()
        }
    }
}
#endif

struct StartTabView: View {
    static var resolvedBroadcastExtensionBundleId: String {
        if let pluginsURL = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(at: pluginsURL, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "appex" {
                if let bundle = Bundle(url: item),
                   let extDict = bundle.infoDictionary?["NSExtension"] as? [String: Any],
                   let pointId = extDict["NSExtensionPointIdentifier"] as? String,
                   pointId == "com.apple.broadcast-services-upload",
                   let resolvedId = bundle.bundleIdentifier {
                    return resolvedId
                }
            }
        }
        return (Bundle.main.bundleIdentifier ?? "com.doudizhucounter.alpha") + ".BroadcastUpload"
    }

    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pureCounter: PureCardCounterEngine
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager
    @ObservedObject var autoCaptureTimer: AutoCaptureTimerManager
    @ObservedObject var voiceAdvisor: VoiceAdvisorEngine
    @ObservedObject var monitor: BackgroundScreenshotMonitor

    @State private var glowPulse: Bool = false
    @State private var showGamePickerSheet: Bool = false
    @State private var showPlatformPickerSheet: Bool = false

    private let levelRanksOrder: [CardRank] = [
        .two, .three, .four, .five, .six, .seven, .eight, .nine, .ten, .jack, .queen, .king, .ace,
    ]

    private var isPiPRunning: Bool {
        pip.isUserArmed || pip.isActive || monitor.isMonitoring
    }

    private var isCaptureRunning: Bool {
        if pipeline.captureChannel == .replayKit {
            return inputManager.isBroadcastExtensionActive || pip.isUserArmed || pip.isActive
        }
        return isPiPRunning
    }

    private var currentRemainingTotal: Int {
        pipeline.isPureCounterActive
            ? pureCounter.unknownOutsideHandTotal
            : tracker.unknownOutsideHand.values.reduce(0, +)
    }

    private var currentRoundSeq: Int {
        pipeline.activeDisplayRoundSequence(tracker: tracker)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    topHeaderBar
                    modeSelectionGrid
                    allCatalogBannerCard
                    if pipeline.activeCatalogEntry.specialRules.hasLevelCard {
                        levelRankQuickSelectorCard
                    }
                    rulePillsRow
                    liveSummaryStrip
                    if pipeline.isDouZeroEligible {
                        douZeroControlCard
                    }
                    masterActionSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("全能多游戏 · 记牌助手")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                }
            }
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
        .onAppear {
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                glowPulse = true
            }
            inputManager.refreshBroadcastExtensionStatus()
        }
    }

    @ViewBuilder
    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(PlatformPreset.allCases) { preset in
                    Button {
                        pipeline.setPlatformPreset(preset)
                        _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                    } label: {
                        HStack {
                            Text(preset.displayName)
                            if pipeline.selectedPlatformId == "weile" && pipeline.platformPreset == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button {
                    showPlatformPickerSheet = true
                } label: {
                    Label("选择全部 \(pipeline.activeCatalog.platforms.count) 个平台...", systemImage: "square.grid.2x2")
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(pipeline.selectedPlatformShortName)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(Capsule())
                .shadow(color: Color.black.opacity(0.05), radius: 4, x: 0, y: 2)
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(isCaptureRunning ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
                Text(pipeline.captureChannel.shortBadge)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.primary)
                if pip.isActive || pip.isUserArmed {
                    Text("· PiP就绪")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.green)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private var modeSelectionGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
            ],
            spacing: 10
        ) {
            ForEach(GameVariant.allCases) { variant in
                let isSelected = (pipeline.activeCatalogEntry.builtInVariant == variant)
                Button {
                    let impact = UIImpactFeedbackGenerator(style: .light)
                    impact.impactOccurred()
                    pipeline.setGameVariant(variant, tracker: tracker)
                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: variant.systemIconName)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                                .frame(width: 34, height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(isSelected ? Color.accentColor : Color.accentColor.opacity(0.12))
                                )
                            Spacer(minLength: 0)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(variant.displayName)
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                            Text(variant.shortSubtitle)
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                lineWidth: isSelected ? 2 : 1
                            )
                    )
                    .shadow(
                        color: isSelected ? Color.accentColor.opacity(0.16) : Color.black.opacity(0.04),
                        radius: isSelected ? 8 : 4,
                        x: 0,
                        y: 3
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var allCatalogBannerCard: some View {
        let isExtendedMode = (pipeline.activeCatalogEntry.builtInVariant == nil)
        Button {
            showGamePickerSheet = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isExtendedMode ? "sparkles.rectangle.stack.fill" : "square.grid.3x3.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isExtendedMode ? Color.white : Color.accentColor)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isExtendedMode ? Color.accentColor : Color.accentColor.opacity(0.12))
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(isExtendedMode ? "当前扩展玩法：\(pipeline.activeCatalogEntry.name)" : "全量 \(pipeline.activeCatalog.games.count) 种扑克玩法库")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(
                        isExtendedMode
                            ? "\(pipeline.activeCatalogEntry.playerCount)人 · \(pipeline.activeCatalogEntry.decks)副\(pipeline.activeCatalogEntry.totalCards)张 · 点击切换"
                            : "支持跑得快、掼蛋、双扣、五十K、升级、打拱、红十、自由自定义"
                    )
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                }
                Spacer()
                Text("切换")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isExtendedMode ? Color.accentColor : Color.primary.opacity(0.06), lineWidth: isExtendedMode ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var levelRankQuickSelectorCard: some View {
        let levelRemaining = pureCounter.unknownOutsideHand[pipeline.currentLevelRank] ?? 0
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("级牌与逢人配（打 \(pipeline.currentLevelRank.displayTitle)）", systemImage: "star.circle.fill")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.orange)
                Spacer()
                Text("级牌余 \(levelRemaining) 张")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.primary)
                if pipeline.activeCatalogEntry.specialRules.hasFengRenPei {
                    Text("· 逢人配 \(pureCounter.fengRenPeiRemaining)/2")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.orange)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(levelRanksOrder, id: \.self) { rank in
                        let selected = (pipeline.currentLevelRank == rank)
                        Button {
                            let impact = UIImpactFeedbackGenerator(style: .light)
                            impact.impactOccurred()
                            pipeline.setCurrentLevelRank(rank, tracker: tracker)
                            _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                        } label: {
                            Text(rank.displayTitle)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .frame(minWidth: 30)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 6)
                                .background(selected ? Color.orange : Color(.tertiarySystemGroupedBackground))
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var rulePillsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pipeline.activeRuleProfile.rulePills, id: \.self) { pill in
                    Text(pill)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                        )
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var liveSummaryStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(pipeline.activeCatalogEntry.shortDisplayTitle) · 第 \(currentRoundSeq) 局")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)
                Spacer()
                Text("外牌余 \(currentRemainingTotal) 张")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
            }

            if pipeline.isPureCounterActive {
                HStack(spacing: 8) {
                    Text(pureCounter.phase.rawValue)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                    Text(pureCounter.lastStatusSummary)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }
            } else if let rec = pipeline.currentRecommendation, pipeline.isDouZeroEnabled {
                HStack(spacing: 8) {
                    Text("AI建议")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                    Text(rec.primaryLabel)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Text("胜率 \(rec.winPercentInt)%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.green)
                }
            } else {
                Text(pipeline.lastDecisionText)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var douZeroControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("DouZero AI 策略与语音", systemImage: "cpu.fill")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)
                Spacer()
                Toggle(
                    "",
                    isOn: Binding(
                        get: { pipeline.isDouZeroEnabled },
                        set: { newVal in
                            pipeline.setDouZeroEnabled(newVal)
                            _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                        }
                    )
                )
                .labelsHidden()
            }

            if pipeline.isDouZeroEnabled {
                Picker(
                    "打法策略",
                    selection: Binding(
                        get: { pipeline.douZeroPlayStyle },
                        set: { newStyle in
                            pipeline.setDouZeroPlayStyle(newStyle)
                            _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                        }
                    )
                ) {
                    ForEach(DouZeroPlayStyle.userSelectableStyles) { style in
                        Text(style.displayTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            }

            Picker(
                "输出模式",
                selection: Binding(
                    get: { pipeline.advisorOutputMode },
                    set: { newMode in
                        pipeline.setAdvisorOutputMode(newMode)
                    }
                )
            ) {
                ForEach(AdvisorOutputMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 6) {
                Image(systemName: voiceAdvisor.isEarpieceConnected ? "airpodspro" : "speaker.slash.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(voiceAdvisor.isEarpieceConnected ? Color.green : Color.orange)
                Text("音频路由：\(voiceAdvisor.activeRouteSummary)")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.secondary)
                Spacer()
                if pipeline.isSpeakerMuteLockEnabled && !voiceAdvisor.isEarpieceConnected {
                    Text("防外放锁护航中")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.orange)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var masterActionSection: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                (isCaptureRunning ? Color.green : Color.accentColor).opacity(glowPulse ? 0.34 : 0.16),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 36,
                            endRadius: 108
                        )
                    )
                    .frame(width: 210, height: 210)

                Group {
                    if pipeline.captureChannel == .replayKit {
                        replayKitPrimaryCircleButton
                    } else {
                        shortcutsPrimaryCircleButton
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    if pip.isUserArmed || pip.isActive {
                        pip.stopPiP()
                    } else {
                        startPiPOnly()
                    }
                } label: {
                    Label(
                        (pip.isUserArmed || pip.isActive) ? "关闭悬浮条" : "仅开启 PiP 悬浮条",
                        systemImage: (pip.isUserArmed || pip.isActive) ? "pip.exit" : "pip.enter"
                    )
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    pipeline.resetUnifiedRound(tracker: tracker, reason: "主页重开")
                    _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                } label: {
                    Label("重开本局", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(
                pipeline.captureChannel == .replayKit
                    ? "点击圆形按钮呼起系统录屏，扩展轻量 2 FPS 传图 + 主 App 满血识图"
                    : "快捷指令模式：点亮悬浮窗后，配合“轻点背面/小白点”静默传帧记牌"
            )
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Color.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var shortcutsPrimaryCircleButton: some View {
        Button {
            let impact = UIImpactFeedbackGenerator(style: .medium)
            impact.impactOccurred()
            if isCaptureRunning {
                pip.stopPiP()
                inputManager.stopBackgroundScreenshotMonitor()
                autoCaptureTimer.stopToIdle()
            } else {
                pipeline.setPaused(false)
                inputManager.startBackgroundScreenshotMonitor()
                startPiPOnly()
            }
        } label: {
            circularButtonLabel(
                icon: isCaptureRunning ? "stop.fill" : "play.fill",
                title: isCaptureRunning ? "停止记牌" : "开始记牌",
                subtitle: "快捷指令通道",
                active: isCaptureRunning
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var replayKitPrimaryCircleButton: some View {
        ZStack {
            circularButtonLabel(
                icon: inputManager.isBroadcastExtensionActive ? "record.circle.fill" : "dot.radiowaves.left.and.right",
                title: inputManager.isBroadcastExtensionActive ? "录屏记牌中" : "开启录屏记牌",
                subtitle: "ReplayKit 双通道",
                active: inputManager.isBroadcastExtensionActive
            )

            #if canImport(ReplayKit)
            BroadcastPickerOverlayView(preferredExtensionBundleId: Self.resolvedBroadcastExtensionBundleId) {
                let impact = UIImpactFeedbackGenerator(style: .medium)
                impact.impactOccurred()
                pipeline.setPaused(false)
                inputManager.resetBroadcastSessionCursor()
                inputManager.startLoopbackReceiverIfNeeded()
                pipeline.syncBroadcastConfig(isActive: true)
                startPiPOnly()
            }
            .frame(width: 148, height: 148)
            .clipShape(Circle())
            #endif
        }
    }

    @ViewBuilder
    private func circularButtonLabel(
        icon: String,
        title: String,
        subtitle: String,
        active: Bool
    ) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Color.white)
            Text(title)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
            Text(subtitle)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.85))
        }
        .frame(width: 148, height: 148)
        .background(
            Circle()
                .fill(
                    LinearGradient(
                        colors: active
                            ? [Color(red: 0.16, green: 0.78, blue: 0.44), Color(red: 0.08, green: 0.56, blue: 0.34)]
                            : [Color.accentColor, Color(red: 0.14, green: 0.42, blue: 0.94)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .shadow(
            color: (active ? Color.green : Color.accentColor).opacity(0.35),
            radius: 14,
            x: 0,
            y: 6
        )
    }

    private func startPiPOnly() {
        let isPure = pipeline.isPureCounterActive
        let pipCtx = pipeline.activePiPGameContext(tracker: tracker)
        pip.startPiP(
            initialCounts: pipeline.activeDisplayCounts(tracker: tracker),
            roundSequence: pipeline.activeDisplayRoundSequence(tracker: tracker),
            viewMode: .unknownOutsideHand,
            hasSelfHand: pipeline.activeDisplayHasSelfHand(tracker: tracker),
            timerBanner: autoCaptureTimer.currentBanner,
            recommendation: isPure ? nil : pipeline.currentRecommendation,
            isDouZeroEnabled: isPure ? false : pipeline.isDouZeroEnabled,
            playStyle: pipeline.douZeroPlayStyle,
            isHardFuse: isPure ? false : pipeline.isHardLedgerFuseForAI,
            gameVariant: pipeline.gameVariant,
            gameContext: pipCtx
        )
    }
}
#endif
