//
// ContentView.swift
// DoudizhuCounter (Alpha v0.8.4 - Minimalist consumer UI, one-tap launch, lock-free card tap & auto-capture countdown)
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ForensicLogShareItem: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { _ in
            Data(DecisionTraceLogger.exportRecent10MinutesText().text.utf8)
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

struct ContentView: View {
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager
    @ObservedObject var autoCaptureTimer: AutoCaptureTimerManager
    @ObservedObject var voiceAdvisor: VoiceAdvisorEngine
    @ObservedObject var calculator: CalculatorEngine
    @ObservedObject private var monitor: BackgroundScreenshotMonitor

    @State private var pulseRunningDot: Bool = false
    @State private var versionTapCount: Int = 0
    @State private var showHiddenDiagnosticsSheet: Bool = false
    @State private var forensicCopyNotice: String? = nil
    @State private var showChangePasscodeAlert: Bool = false
    @State private var newPasscodeInput: String = ""
    @State private var passcodeUpdateNotice: String? = nil

    init(
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager,
        inputManager: ScreenshotInputManager,
        autoCaptureTimer: AutoCaptureTimerManager,
        voiceAdvisor: VoiceAdvisorEngine,
        calculator: CalculatorEngine
    ) {
        self.tracker = tracker
        self.pipeline = pipeline
        self.pip = pip
        self.inputManager = inputManager
        self.autoCaptureTimer = autoCaptureTimer
        self.voiceAdvisor = voiceAdvisor
        self.calculator = calculator
        self._monitor = ObservedObject(wrappedValue: inputManager.screenshotMonitor)
    }

    private var isOneTapRunning: Bool {
        pip.isUserArmed || pip.isActive || monitor.isMonitoring
    }

    var body: some View {
        ZStack {
            Color(red: 0.059, green: 0.067, blue: 0.086)
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    compactStatusHeader
                    douZeroInlineTipBanner
                    reconciliationWarningBar
                    pipPreviewHostCard
                    oneTapMasterButton
                    cardBoardPanel
                    douZeroControlCard
                    bottomCoreActionRow
                    forensicLogActionRow
                    hiddenVersionTrigger
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
        }
        .preferredColorScheme(.dark)
        .alert("修改解锁暗码", isPresented: $showChangePasscodeAlert) {
            TextField("输入4~8位纯数字", text: $newPasscodeInput)
                .keyboardType(.numberPad)
            Button("保存") {
                let trimmed = newPasscodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if calculator.updatePasscode(trimmed) {
                    passcodeUpdateNotice = "暗码已更新（输入后按 = 解锁）"
                } else {
                    passcodeUpdateNotice = "暗码需为 4~8 位纯数字"
                }
                newPasscodeInput = ""
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    passcodeUpdateNotice = nil
                }
            }
            Button("取消", role: .cancel) {
                newPasscodeInput = ""
            }
        } message: {
            Text("当前暗码长度 \(calculator.currentPasscode.count) 位，输入后按 = 进入记牌器。")
        }
        .sheet(isPresented: $showHiddenDiagnosticsSheet) {
            NavigationStack {
                SettingsView(tracker: tracker, pipeline: pipeline, pip: pip)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("关闭") { showHiddenDiagnosticsSheet = false }
                        }
                    }
            }
        }
        .onAppear {
            tracker.viewMode = .unknownOutsideHand
            inputManager.bindDependencies(tracker: tracker, pipeline: pipeline, pip: pip)
            refreshPiPState()
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                pulseRunningDot = true
            }
        }
        .onChange(of: pip.aspectPreset) { _ in
            pip.applyAspectPreset(
                counts: tracker.activeDisplayCounts,
                roundSequence: tracker.roundSequence,
                viewMode: .unknownOutsideHand,
                hasSelfHand: tracker.hasSelfHand
            )
        }
    }

    // 1. 顶部紧凑状态条：第X局 · 身份 · 余N张 · 自动截屏倒计时状态
    @ViewBuilder
    private var compactStatusHeader: some View {
        let timerBanner = autoCaptureTimer.currentBanner
        HStack(spacing: 10) {
            Text("第\(tracker.roundSequence)局")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            Text(landlordRoleBadgeText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(pipeline.landlordSeat == .unknown ? Color.white.opacity(0.60) : Color(red: 1.0, green: 0.78, blue: 0.28))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())

            Text("余\(tracker.unknownOutsideHandTotal)张")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color(red: 0.92, green: 0.94, blue: 0.98))

            Spacer()

            if timerBanner.phase != .idle {
                timerHeaderBadge(banner: timerBanner)
            }

            Button {
                let impact = UIImpactFeedbackGenerator(style: .light)
                impact.impactOccurred()
                calculator.lockImmediately()
            } label: {
                Image(systemName: "plus.forwardslash.minus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("锁回计算器外壳")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(red: 0.098, green: 0.110, blue: 0.137))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var landlordRoleBadgeText: String {
        switch pipeline.landlordSeat {
        case .selfPlayer: return "我地"
        case .leftOpponent: return "左地"
        case .rightOpponent: return "右地"
        case .unknown: return pipeline.isKittyPending ? "叫地主" : "身份待定"
        }
    }

    @ViewBuilder
    private func timerHeaderBadge(banner: AutoCaptureTimerBanner) -> some View {
        let bg: Color = {
            switch banner.phase {
            case .running: return Color(red: 0.16, green: 0.22, blue: 0.18)
            case .expiringSoon: return Color(red: 1.0, green: 0.84, blue: 0.04)
            case .stopped: return Color(red: 0.95, green: 0.24, blue: 0.20)
            case .idle: return .clear
            }
        }()
        let fg: Color = banner.phase == .expiringSoon
            ? Color(red: 0.10, green: 0.08, blue: 0.02)
            : .white
        HStack(spacing: 5) {
            if banner.phase == .running {
                Circle()
                    .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                    .frame(width: 7, height: 7)
            } else if banner.phase == .stopped {
                Circle()
                    .fill(.white)
                    .frame(width: 7, height: 7)
            }
            Text(banner.text)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(fg)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(bg)
        .clipShape(Capsule())
    }

    @ViewBuilder
    private var douZeroInlineTipBanner: some View {
        if pipeline.isDouZeroEnabled,
           !pipeline.isHardLedgerFuseForAI,
           let rec = pipeline.currentRecommendation,
           !rec.pipCompactText.isEmpty {
            let isMildWarning = rec.missingCardWarningCount > 0
            HStack(spacing: 8) {
                Image(systemName: isMildWarning ? "exclamationmark.circle.fill" : "sparkles")
                    .font(.caption)
                    .foregroundStyle(isMildWarning ? Color.orange : Color(red: 0.22, green: 0.74, blue: 0.97))
                Text(isMildWarning ? "参·漏\(rec.missingCardWarningCount)" : "斗零 · \(rec.kind.rawValue)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isMildWarning ? Color.orange : Color(red: 0.72, green: 0.88, blue: 0.98))
                Text(rec.isGuaranteedWin ? "必胜 · \(rec.primaryLabel)" : (rec.isEndgameSolved ? "算杀 · \(rec.primaryLabel)" : rec.primaryLabel))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle((rec.isGuaranteedWin || rec.isEndgameSolved) ? Color(red: 1.0, green: 0.86, blue: 0.24) : .white)
                if rec.kind != .pass && rec.primaryLabel != "不叫" {
                    Text("\(rec.winPercentInt)%")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(rec.isGuaranteedWin ? Color(red: 1.0, green: 0.86, blue: 0.24) : Color(red: 0.35, green: 0.86, blue: 0.62))
                }
                Spacer()
                Text(pipeline.douZeroPlayStyle.displayTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isMildWarning ? Color.orange.opacity(0.14) : Color(red: 0.10, green: 0.16, blue: 0.22))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke((isMildWarning ? Color.orange : Color(red: 0.22, green: 0.74, blue: 0.97)).opacity(0.35), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private var reconciliationWarningBar: some View {
        if pipeline.reconciliationSummary.alertLevel != .normal,
           let alertText = pipeline.reconciliationSummary.pipAlertText {
            let isOver = alertText.contains("多扣")
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(isOver ? Color(red: 1.0, green: 0.36, blue: 0.32) : Color(red: 1.0, green: 0.78, blue: 0.20))
                Text(alertText)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                if !pipeline.reconciliationSummary.highlightedCandidateRanks.isEmpty {
                    Text("· 候选 \(pipeline.reconciliationSummary.highlightedCandidateRanks.map(\.displayTitle).joined(separator: " "))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background((isOver ? Color.red : Color.orange).opacity(0.18))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke((isOver ? Color.red : Color.orange).opacity(0.45), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    // 2. 8:1 实时悬浮画中画宿主视图
    @ViewBuilder
    private var pipPreviewHostCard: some View {
        PiPPreviewHostView(displayLayer: pip.displayLayer) {
            refreshPiPState()
        }
        .frame(height: 48)
        .background(Color(red: 0.11, green: 0.115, blue: 0.135))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // 3. 唯一核心开关大按钮：一键启动 / 运行中 · 点击关闭
    @ViewBuilder
    private var oneTapMasterButton: some View {
        Button {
            let impact = UIImpactFeedbackGenerator(style: .medium)
            impact.impactOccurred()
            if isOneTapRunning {
                pip.stopPiP()
                inputManager.stopBackgroundScreenshotMonitor()
                autoCaptureTimer.stopToIdle()
            } else {
                pipeline.setPaused(false)
                inputManager.startBackgroundScreenshotMonitor()
                pip.startPiP(
                    initialCounts: tracker.activeDisplayCounts,
                    roundSequence: tracker.roundSequence,
                    viewMode: .unknownOutsideHand,
                    hasSelfHand: tracker.hasSelfHand,
                    timerBanner: autoCaptureTimer.currentBanner,
                    recommendation: pipeline.currentRecommendation,
                    isDouZeroEnabled: pipeline.isDouZeroEnabled,
                    playStyle: pipeline.douZeroPlayStyle,
                    isHardFuse: pipeline.isHardLedgerFuseForAI
                )
            }
        } label: {
            HStack(spacing: 10) {
                if isOneTapRunning {
                    Circle()
                        .fill(Color(red: 0.22, green: 0.88, blue: 0.44))
                        .frame(width: 10, height: 10)
                        .scaleEffect(pulseRunningDot ? 1.25 : 0.85)
                        .opacity(pulseRunningDot ? 1.0 : 0.55)
                    Text("运行中 · 点击关闭")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Text("一键启动")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(
                LinearGradient(
                    colors: isOneTapRunning
                        ? [Color(red: 0.13, green: 0.34, blue: 0.23), Color(red: 0.10, green: 0.25, blue: 0.17)]
                        : [Color(red: 0.15, green: 0.45, blue: 0.96), Color(red: 0.09, green: 0.34, blue: 0.82)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(
                        isOneTapRunning
                            ? Color(red: 0.22, green: 0.88, blue: 0.44).opacity(0.45)
                            : Color.white.opacity(0.18),
                        lineWidth: 1
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: (isOneTapRunning ? Color.green : Color.blue).opacity(0.24), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!pip.isSupported && !monitor.isMonitoring)
    }

    // 4. 免解锁 15 列外边余牌卡片板（3 × 5 高颜值大格子，轻点 -1 · 长按 +1）
    @ViewBuilder
    private var cardBoardPanel: some View {
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)
        VStack(spacing: 10) {
            LazyVGrid(columns: gridColumns, spacing: 8) {
                ForEach(CardRank.allCases) { rank in
                    interactiveRankCell(for: rank)
                }
            }
            Text("轻点牌面 -1 · 长按 +1")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.38))
        }
        .padding(12)
        .background(Color(red: 0.098, green: 0.110, blue: 0.137))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func interactiveRankCell(for rank: CardRank) -> some View {
        let counts = tracker.unknownOutsideHand
        let count = counts[rank] ?? 0
        let level = PiPThreatStyleResolver.threatLevel(
            for: rank,
            counts: counts,
            hasSelfHand: tracker.hasSelfHand
        )

        let cellBg = count == 0
            ? Color(red: 0.082, green: 0.090, blue: 0.110)
            : Color(red: 0.135, green: 0.145, blue: 0.175)

        VStack(spacing: 4) {
            strokeStyledText(
                rank.displayTitle,
                fontSize: 15,
                level: level
            )
            strokeStyledText(
                "\(count)",
                fontSize: 22,
                monospaced: true,
                level: level
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: 62)
        .background(cellBg)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(count > 0 ? 0.08 : 0.03), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture {
            let light = UIImpactFeedbackGenerator(style: .light)
            light.impactOccurred()
            pipeline.applyManualQuickDecrement(rank: rank, tracker: tracker) {
                persistAndRefreshPiP()
            }
        }
        .onLongPressGesture(minimumDuration: 0.35) {
            let medium = UIImpactFeedbackGenerator(style: .medium)
            medium.impactOccurred()
            pipeline.applyManualQuickIncrement(rank: rank, tracker: tracker) {
                persistAndRefreshPiP()
            }
        }
    }

    @ViewBuilder
    private func strokeStyledText(
        _ text: String,
        fontSize: CGFloat,
        monospaced: Bool = false,
        level: PiPCellThreatLevel
    ) -> some View {
        let font: Font = monospaced
            ? .system(size: fontSize, weight: .bold, design: .rounded).monospacedDigit()
            : .system(size: fontSize, weight: .bold, design: .rounded)

        switch level {
        case .fourBomb:
            let red = Color(red: 1.0, green: 0.231, blue: 0.188)
            ZStack {
                Text(text).font(font).foregroundStyle(red).offset(x: 1, y: 0)
                Text(text).font(font).foregroundStyle(red).offset(x: -1, y: 0)
                Text(text).font(font).foregroundStyle(red).offset(x: 0, y: 1)
                Text(text).font(font).foregroundStyle(red).offset(x: 0, y: -1)
                Text(text).font(font).foregroundStyle(.white)
            }
            .shadow(color: red.opacity(0.65), radius: 2.5)
        case .rocket:
            let purple = Color(red: 0.784, green: 0.314, blue: 1.0)
            ZStack {
                Text(text).font(font).foregroundStyle(purple).offset(x: 1, y: 0)
                Text(text).font(font).foregroundStyle(purple).offset(x: -1, y: 0)
                Text(text).font(font).foregroundStyle(purple).offset(x: 0, y: 1)
                Text(text).font(font).foregroundStyle(purple).offset(x: 0, y: -1)
                Text(text).font(font).foregroundStyle(.white)
            }
            .shadow(color: purple.opacity(0.65), radius: 2.5)
        case .normal:
            Text(text)
                .font(font)
                .foregroundStyle(Color(red: 0.94, green: 0.95, blue: 0.98))
        case .zero:
            Text(text)
                .font(font)
                .foregroundStyle(Color(red: 0.38, green: 0.39, blue: 0.44))
        }
    }

    // 4b. 极简克制「AI 出牌建议」紧凑开关卡片
    @ViewBuilder
    private var douZeroControlCard: some View {
        let enabledBinding = Binding<Bool>(
            get: { pipeline.isDouZeroEnabled },
            set: { nextVal in
                let light = UIImpactFeedbackGenerator(style: .light)
                light.impactOccurred()
                pipeline.setDouZeroEnabled(nextVal)
                pip.updateDouZeroAppearance(
                    enabled: nextVal,
                    style: pipeline.douZeroPlayStyle,
                    isHardFuse: pipeline.isHardLedgerFuseForAI
                )
            }
        )
        let styleBinding = Binding<DouZeroPlayStyle>(
            get: {
                DouZeroPlayStyle.userSelectableStyles.contains(pipeline.douZeroPlayStyle)
                    ? pipeline.douZeroPlayStyle
                    : .balanced
            },
            set: { nextStyle in
                let light = UIImpactFeedbackGenerator(style: .light)
                light.impactOccurred()
                pipeline.setDouZeroPlayStyle(nextStyle)
                pip.updateDouZeroAppearance(
                    enabled: pipeline.isDouZeroEnabled,
                    style: nextStyle,
                    isHardFuse: pipeline.isHardLedgerFuseForAI
                )
            }
        )
        let outputModeBinding = Binding<AdvisorOutputMode>(
            get: { pipeline.advisorOutputMode },
            set: { nextMode in
                let light = UIImpactFeedbackGenerator(style: .light)
                light.impactOccurred()
                pipeline.setPaused(false)
                pipeline.setAdvisorOutputMode(nextMode)
                if nextMode.prefersHiddenPiP && (pip.isActive || pip.isUserArmed) {
                    pip.hidePiPSilentlyPreservingSession()
                }
            }
        )
        let isRealWeights = pipeline.decisionEngine.isUsingRealWeights

        VStack(alignment: .leading, spacing: 10) {
            Picker("输出模式", selection: outputModeBinding) {
                ForEach(AdvisorOutputMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 6) {
                Image(systemName: voiceAdvisor.isEarpieceConnected ? "headphones" : "speaker.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(voiceAdvisor.isEarpieceConnected ? Color(red: 0.24, green: 0.86, blue: 0.48) : Color.white.opacity(0.45))
                Text(voiceAdvisor.isEarpieceConnected ? "耳机已连接·私密播报就绪" : "未连耳机·防外放已静音锁定")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(voiceAdvisor.isEarpieceConnected ? Color(red: 0.24, green: 0.86, blue: 0.48) : Color.white.opacity(0.48))
                Spacer()
                if pipeline.advisorOutputMode.allowsVoice {
                    Text(voiceAdvisor.lastVoiceStatusText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .lineLimit(1)
                }
            }

            Divider()
                .background(Color.white.opacity(0.08))

            Toggle(isOn: enabledBinding) {
                HStack(spacing: 8) {
                    Image(systemName: "cpu")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(pipeline.isDouZeroEnabled ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color.white.opacity(0.45))
                    Text("斗零 AI 建议")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(isRealWeights ? "真实权重" : "兜底基线")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(isRealWeights ? Color(red: 0.24, green: 0.86, blue: 0.48) : Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((isRealWeights ? Color(red: 0.16, green: 0.36, blue: 0.22) : Color.orange.opacity(0.22)))
                        .clipShape(Capsule())
                }
            }
            .tint(Color(red: 0.19, green: 0.62, blue: 0.95))

            if pipeline.isDouZeroEnabled {
                Picker("出牌模式", selection: styleBinding) {
                    ForEach(DouZeroPlayStyle.userSelectableStyles) { style in
                        Text(style.displayTitle).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Text(pipeline.douZeroPlayStyle.shortDescription)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(red: 0.098, green: 0.110, blue: 0.137))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .animation(.easeInOut(duration: 0.18), value: pipeline.isDouZeroEnabled)
    }

    // 5. 底部并排两个核心辅助按钮：「一键重开」与「撤销」
    @ViewBuilder
    private var bottomCoreActionRow: some View {
        let canUndo = tracker.canUndoManualChange || pipeline.canUndoAnyAction
        HStack(spacing: 12) {
            Button {
                let impact = UIImpactFeedbackGenerator(style: .rigid)
                impact.impactOccurred()
                resetAllToStandardDeck()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise")
                    Text("一键重开")
                }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(red: 0.96, green: 0.84, blue: 0.78))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color(red: 0.14, green: 0.13, blue: 0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            Button {
                let light = UIImpactFeedbackGenerator(style: .light)
                light.impactOccurred()
                _ = pipeline.undoLastAction(tracker: tracker) {
                    persistAndRefreshPiP()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward")
                    Text("撤销")
                }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(canUndo ? .white : Color.white.opacity(0.30))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color(red: 0.12, green: 0.13, blue: 0.17))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(canUndo ? 0.12 : 0.04), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(!canUndo)
        }
    }

    // 5b. 极简 10 分钟取证日志双入口：复制10分钟日志 / 导出日志（ShareLink）
    @ViewBuilder
    private var forensicLogActionRow: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button {
                    let light = UIImpactFeedbackGenerator(style: .light)
                    light.impactOccurred()
                    let exported = DecisionTraceLogger.exportRecent10MinutesText(
                        inMemoryFallback: pipeline.diagnosticRecords
                    )
                    UIPasteboard.general.string = exported.text
                    let msg = exported.count > 0
                        ? "已复制 \(exported.count) 条日志（近10分钟）"
                        : "近10分钟暂无日志"
                    forensicCopyNotice = msg
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if forensicCopyNotice == msg {
                            forensicCopyNotice = nil
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                        Text("复制10分钟日志")
                    }
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)

                ShareLink(
                    item: ForensicLogShareItem(),
                    preview: SharePreview("斗地主10分钟诊断日志.txt")
                ) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up")
                        Text("导出日志")
                    }
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }

            if let forensicCopyNotice {
                Text(forensicCopyNotice)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color(red: 0.35, green: 0.86, blue: 0.62))
                    .transition(.opacity)
            }

            HStack(spacing: 12) {
                Button {
                    let light = UIImpactFeedbackGenerator(style: .light)
                    light.impactOccurred()
                    let exported = CompactGameArchiveStore.shared.exportJSONLText()
                    UIPasteboard.general.string = exported.text
                    let msg = exported.count > 0
                        ? "已复制 \(exported.count) 局历史牌谱（JSONL）"
                        : "暂无历史牌谱归档"
                    forensicCopyNotice = msg
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if forensicCopyNotice == msg {
                            forensicCopyNotice = nil
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "tray.full")
                        Text("复制历史牌谱")
                    }
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)

                ShareLink(
                    item: CompactGameArchiveShareItem(),
                    preview: SharePreview("斗地主紧凑历史牌谱.jsonl")
                ) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up.on.square")
                        Text("导出牌谱")
                    }
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { calculator.autoLockOnBackground },
                    set: { calculator.setAutoLockOnBackground($0) }
                )) {
                    Text("切后台自动锁回计算器")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
                .tint(Color(red: 0.19, green: 0.62, blue: 0.95))

                Button {
                    newPasscodeInput = ""
                    showChangePasscodeAlert = true
                } label: {
                    Text("修改暗码")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)

            if let passcodeUpdateNotice {
                Text(passcodeUpdateNotice)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.28))
            }
        }
        .animation(.easeInOut(duration: 0.15), value: forensicCopyNotice)
    }

    // 隐蔽排错后门：页面最底部版本号连续轻点 5 次弹出 SettingsView
    @ViewBuilder
    private var hiddenVersionTrigger: some View {
        Text("v2.0.0")
            .font(.system(size: 11, weight: .regular, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.18))
            .padding(.top, 6)
            .onTapGesture {
                versionTapCount += 1
                if versionTapCount >= 5 {
                    versionTapCount = 0
                    showHiddenDiagnosticsSheet = true
                }
            }
    }

    private func resetAllToStandardDeck() {
        tracker.startNewRound(archiveReason: "用户一键重开")
        tracker.viewMode = .unknownOutsideHand
        pipeline.resetPipelineHistory()
        SessionPersistence.clear()
        _ = pip.bindSession(
            roundId: tracker.roundId,
            roundSequence: tracker.roundSequence,
            counts: tracker.unknownOutsideHand,
            viewMode: .unknownOutsideHand,
            landlordSeat: pipeline.landlordSeat,
            hasSelfHand: false,
            liveSelfHand: [:],
            remainingKitty: [],
            timerBanner: autoCaptureTimer.currentBanner,
            recommendation: nil,
            isDouZeroEnabled: pipeline.isDouZeroEnabled,
            playStyle: pipeline.douZeroPlayStyle,
            isHardFuse: false,
            alertBanner: nil
        )
    }

    @discardableResult
    private func persistAndRefreshPiP() -> (Bool, Double) {
        try? SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker))
        return refreshPiPState()
    }

    @discardableResult
    private func refreshPiPState() -> (Bool, Double) {
        pip.bindSession(
            roundId: tracker.roundId,
            roundSequence: tracker.roundSequence,
            counts: tracker.unknownOutsideHand,
            viewMode: .unknownOutsideHand,
            landlordSeat: pipeline.landlordSeat,
            hasSelfHand: tracker.hasSelfHand,
            liveSelfHand: (pipeline.liveSelfHand.values.reduce(0, +) > 0 ? pipeline.liveSelfHand : tracker.knownHand),
            remainingKitty: pipeline.landlordGuaranteedKitty,
            timerBanner: autoCaptureTimer.currentBanner,
            recommendation: pipeline.currentRecommendation,
            isDouZeroEnabled: pipeline.isDouZeroEnabled,
            playStyle: pipeline.douZeroPlayStyle,
            isHardFuse: pipeline.isHardLedgerFuseForAI,
            alertBanner: pipeline.reconciliationSummary.pipAlertText,
            rightPlayConfirmationText: pipeline.pipRightPlayConfirmationText
        )
    }
}
#endif
