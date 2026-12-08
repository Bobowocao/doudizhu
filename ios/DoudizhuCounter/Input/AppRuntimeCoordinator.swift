//
// AppRuntimeCoordinator.swift
// DoudizhuCounter (Alpha v0.6.0 - Low-memory background coordinator for silent AppIntent execution)
//
#if canImport(SwiftUI) && canImport(UIKit)
import Foundation
import UIKit

@MainActor
final class AppRuntimeCoordinator {
    static let shared = AppRuntimeCoordinator()

    private weak var boundTracker: GameTrackerState?
    private weak var boundPipeline: AutoFramePipeline?
    private weak var boundPiP: PiPManager?
    private weak var boundInputManager: ScreenshotInputManager?
    private weak var boundAutoCaptureTimer: AutoCaptureTimerManager?
    private var headlessTracker: GameTrackerState?
    private var headlessPipeline: AutoFramePipeline?
    let visibilityState = PiPVisibilityCoordinatorState()
    var pendingAutoRestorePiPOnForeground: Bool {
        visibilityState.pendingAutoStartPiP
    }
    private lazy var fallbackRecognizer: KnownLayoutCardRecognizer? = try? KnownLayoutCardRecognizer(bundle: .main)

    private init() {}

    func bind(
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager,
        inputManager: ScreenshotInputManager,
        autoCaptureTimer: AutoCaptureTimerManager? = nil
    ) {
        // Merge any newer headless updates recorded while App UI was dormant before binding.
        if headlessTracker != nil, let snap = SessionPersistence.load(), tracker.restore(from: snap) {
            pipeline.restorePipelineRuntimeState(from: snap.pipelineState, tracker: tracker)
            headlessTracker = nil
            headlessPipeline = nil
        }
        boundTracker = tracker
        boundPipeline = pipeline
        boundPiP = pip
        boundInputManager = inputManager
        if let autoCaptureTimer {
            boundAutoCaptureTimer = autoCaptureTimer
        }
        pipeline.pipErrorProvider = { [weak pip] in pip?.lastError }
        pipeline.pipStatusTextProvider = { [weak pip, weak pipeline] in
            guard let pip, let pipeline else { return nil }
            guard !pip.isUserArmed && !pip.isActive else { return nil }
            if pip.isHiddenByUser || pipeline.advisorOutputMode.prefersHiddenPiP {
                return "已彻底关闭(后台纯听模式运行中)"
            }
            return nil
        }
        pipeline.clearLegacyPersistedPauseFlags()
    }

    /// Starts or resumes the auto-capture countdown WITHOUT ever calling reset() or clearing active ledger/round state.
    func startAutoCaptureTimer(durationSeconds: Int = AutoCaptureTimerManager.defaultDurationSeconds) {
        if let tracker = boundTracker, let pipeline = boundPipeline {
            try? SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker))
        } else if let ht = headlessTracker, let hp = headlessPipeline {
            try? SessionPersistence.save(hp.makeCombinedSnapshot(tracker: ht))
        } else if let snap = SessionPersistence.load() {
            let restoredTracker = GameTrackerState()
            let restoredPipeline = AutoFramePipeline(
                appIntentMinIntervalSeconds: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
            )
            if restoredTracker.restore(from: snap) {
                restoredPipeline.restorePipelineRuntimeState(from: snap.pipelineState, tracker: restoredTracker)
            }
            headlessTracker = restoredTracker
            headlessPipeline = restoredPipeline
        }
        boundAutoCaptureTimer?.startSession(durationSeconds: durationSeconds)
    }

    var isPiPCurrentlyVisible: Bool {
        guard let pip = boundPiP else { return false }
        return pip.isUserArmed || pip.isActive
    }

    /// Silently hides PiP in background without resetting deck state, pausing counting, or stopping background voice.
    func hidePiPSilentlyPreservingSession() {
        let wasVisible = isPiPCurrentlyVisible
        visibilityState.pendingAutoStartPiP = false
        visibilityState.setDisguiseMode(false)
        if let tracker = boundTracker, let pipeline = boundPipeline {
            pipeline.setPaused(false)
            try? SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker))
            boundPiP?.hidePiPSilentlyPreservingSession()
            if !wasVisible {
                pipeline.recordPiPHiddenBackgroundNotice(tracker: tracker)
            }
        } else if let ht = headlessTracker, let hp = headlessPipeline {
            hp.setPaused(false)
            try? SessionPersistence.save(hp.makeCombinedSnapshot(tracker: ht))
            boundPiP?.hidePiPSilentlyPreservingSession()
            if !wasVisible {
                hp.recordPiPHiddenBackgroundNotice(tracker: ht)
            }
        } else {
            boundPiP?.hidePiPSilentlyPreservingSession()
        }
    }

    /// v1.0.1 Intent 1：真隐藏 + 闪切复活；显示态隐藏并返回 "已隐藏"，关闭态写入持久化 pendingAutoStartPiP=true 并返回 "需唤醒"。
    func toggleCounterPiPDisplay() -> String {
        visibilityState.toggleDisplay(isCurrentlyVisible: isPiPCurrentlyVisible) {
            self.hidePiPSilentlyPreservingSession()
        }
    }

    /// v1.0.1 Intent 2：原地伪装切换（零跳出微信）；保持画中画存活，在纯黑极简计算器 0 与正常记牌器间来回切换。
    func toggleCounterPiPDisguiseMode() -> String {
        boundPipeline?.setPaused(false)
        headlessPipeline?.setPaused(false)
        return visibilityState.toggleDisguiseMode { disguised in
            self.boundPiP?.setDisguiseMode(disguised)
        }
    }

    /// Arms PiP restore from latest persisted/live ledger counts when opened via "启动画中画" Shortcut.
    func showOrRestorePiP() {
        boundPipeline?.setPaused(false)
        syncBoundStateFromDiskIfNewer()
        if let pip = boundPiP,
           let tracker = boundTracker,
           let pipeline = boundPipeline,
           UIApplication.shared.applicationState == .active {
            visibilityState.pendingAutoStartPiP = false
            visibilityState.setDisguiseMode(false)
            restorePiPNow(pip: pip, tracker: tracker, pipeline: pipeline)
        } else {
            visibilityState.pendingAutoStartPiP = true
        }
    }

    func consumePendingRestorePiPIfNeeded() {
        syncBoundStateFromDiskIfNewer()
        guard let pip = boundPiP,
              let tracker = boundTracker,
              let pipeline = boundPipeline else {
            return
        }
        visibilityState.consumePendingAutoStartIfNeeded {
            pipeline.setPaused(false)
            self.restorePiPNow(pip: pip, tracker: tracker, pipeline: pipeline)
        }
    }

    private func syncBoundStateFromDiskIfNewer() {
        guard let tracker = boundTracker,
              let pipeline = boundPipeline,
              let diskSnap = SessionPersistence.load() else {
            return
        }
        let diskIsNewer = diskSnap.savedAt > tracker.roundStartedAt && (
            diskSnap.roundSequence != tracker.roundSequence
            || diskSnap.roundId != tracker.roundId
            || diskSnap.confirmedEventIds.count != tracker.confirmedEventCount
            || (diskSnap.playedCards.values.reduce(0, +) != tracker.playedCardsTotal)
        )
        if diskIsNewer, tracker.restore(from: diskSnap) {
            pipeline.restorePipelineRuntimeState(from: diskSnap.pipelineState, tracker: tracker)
        }
    }

    private func restorePiPNow(pip: PiPManager, tracker: GameTrackerState, pipeline: AutoFramePipeline) {
        boundInputManager?.startBackgroundScreenshotMonitor()
        let pipCtx = pipeline.activePiPGameContext(tracker: tracker)
        if pipeline.isPureCounterActive {
            let pure = pipeline.pureCounter
            pip.restorePiP(
                counts: pure.unknownOutsideHand,
                roundSequence: pure.roundSequence,
                viewMode: .unknownOutsideHand,
                landlordSeat: .unknown,
                hasSelfHand: pure.hasSelfHand,
                liveSelfHand: pure.liveSelfHand,
                remainingKitty: [],
                timerBanner: boundAutoCaptureTimer?.currentBanner ?? .idle,
                recommendation: nil,
                isDouZeroEnabled: false,
                playStyle: pipeline.douZeroPlayStyle,
                isHardFuse: false,
                alertBanner: pure.alertBanner,
                rightPlayConfirmationText: nil,
                gameVariant: pipeline.gameVariant,
                gameContext: pipCtx
            )
            return
        }
        let liveHand = pipeline.liveSelfHand.values.reduce(0, +) > 0 ? pipeline.liveSelfHand : tracker.knownHand
        pip.restorePiP(
            counts: tracker.unknownOutsideHand,
            roundSequence: tracker.roundSequence,
            viewMode: .unknownOutsideHand,
            landlordSeat: pipeline.landlordSeat,
            hasSelfHand: tracker.hasSelfHand,
            liveSelfHand: liveHand,
            remainingKitty: pipeline.landlordGuaranteedKitty,
            timerBanner: boundAutoCaptureTimer?.currentBanner ?? .idle,
            recommendation: pipeline.currentRecommendation,
            isDouZeroEnabled: pipeline.isDouZeroEnabled,
            playStyle: pipeline.douZeroPlayStyle,
            isHardFuse: pipeline.isHardLedgerFuseForAI,
            alertBanner: pipeline.reconciliationSummary.pipAlertText,
            rightPlayConfirmationText: pipeline.pipRightPlayConfirmationText,
            gameVariant: .doudizhu,
            gameContext: pipCtx
        )
    }

    /// v0.9.6 识图入口串行防撞锁：后台解码期间到达的截图只保留最新一帧，账本 / 历史队列严格单帧串行写入。
    private let ingestGate = SerialLatestFrameGate<(data: Data, label: String)>()

    var ingestDroppedStaleCount: Int { ingestGate.droppedStaleCount }

    func enqueueAppIntentScreenshot(_ data: Data, sourceLabel: String) async {
        let now = Date()
        if let tracker = boundTracker ?? headlessTracker,
           let pipeline = boundPipeline ?? headlessPipeline,
           pipeline.shouldThrottleConcurrentAppIntent(
               at: now,
               minIntervalOverride: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
           ) {
            _ = pipeline.recordThrottledConcurrentFrame(
                receivedAt: now,
                sourceLabel: sourceLabel,
                sourceKind: .appIntent,
                tracker: tracker
            )
            return
        }
        await ingestGate.submit((data: data, label: sourceLabel)) { frame in
            let rawData = frame.data
            let submitTime = Date()
            if let tracker = self.boundTracker ?? self.headlessTracker,
               let pipeline = self.boundPipeline ?? self.headlessPipeline,
               pipeline.shouldThrottleConcurrentAppIntent(
                   at: submitTime,
                   minIntervalOverride: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
               ) {
                _ = pipeline.recordThrottledConcurrentFrame(
                    receivedAt: submitTime,
                    sourceLabel: frame.label,
                    sourceKind: .appIntent,
                    tracker: tracker
                )
                return
            }
            let decoded = await Task.detached(priority: .userInitiated) { () -> (buffer: BGRImageBuffer?, decodeMs: Double) in
                autoreleasepool { () -> (buffer: BGRImageBuffer?, decodeMs: Double) in
                    let t0 = CFAbsoluteTimeGetCurrent()
                    let buf = BGRImageBuffer.load(data: rawData)
                    return (buffer: buf, decodeMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
                }
            }.value
            _ = self.processAppIntentScreenshotData(frame.data, sourceLabel: frame.label, preDecoded: decoded)
        }
    }

    @discardableResult
    func processAppIntentScreenshotData(
        _ data: Data,
        sourceLabel: String,
        preDecoded: (buffer: BGRImageBuffer?, decodeMs: Double)? = nil
    ) -> AutoFrameOutcome? {
        let receivedAt = Date()
        boundAutoCaptureTimer?.recordScreenshotHeartbeat(now: receivedAt)
        let activeTracker: GameTrackerState
        let activePipeline: AutoFramePipeline
        let activePiP = boundPiP
        let activeRecognizer = boundInputManager?.sharedRecognizer ?? fallbackRecognizer
        let isColdStart: Bool

        if let t = boundTracker, let p = boundPipeline {
            activeTracker = t
            activePipeline = p
            isColdStart = false
        } else if let ht = headlessTracker, let hp = headlessPipeline {
            activeTracker = ht
            activePipeline = hp
            isColdStart = true
        } else {
            let coldTracker = GameTrackerState()
            let coldPipeline = AutoFramePipeline(
                appIntentMinIntervalSeconds: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
            )
            if let snap = SessionPersistence.load(), coldTracker.restore(from: snap) {
                coldPipeline.restorePipelineRuntimeState(from: snap.pipelineState, tracker: coldTracker)
            } else {
                coldTracker.reset()
            }
            headlessTracker = coldTracker
            headlessPipeline = coldPipeline
            activeTracker = coldTracker
            activePipeline = coldPipeline
            isColdStart = true
        }

        if activePipeline.shouldThrottleConcurrentAppIntent(
            at: receivedAt,
            minIntervalOverride: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
        ) {
            return activePipeline.recordThrottledConcurrentFrame(
                receivedAt: receivedAt,
                sourceLabel: sourceLabel,
                sourceKind: .appIntent,
                tracker: activeTracker,
                decodeMs: preDecoded?.decodeMs ?? 0
            )
        }

        guard let recognizer = activeRecognizer else {
            activePipeline.recordExternalFailure(
                receivedAt: receivedAt,
                sourceLabel: sourceLabel,
                sourceKind: .appIntent,
                imageSize: "未知",
                reason: "未能加载 known_layout_v1 视觉模板资源",
                tracker: activeTracker
            )
            return nil
        }

        // Decode inside an explicit autoreleasepool and release raw pixel buffer immediately to prevent iOS Jetsam termination.
        let decodedResult: (buffer: BGRImageBuffer?, decodeMs: Double)
        if let pre = preDecoded {
            decodedResult = pre
        } else {
            decodedResult = autoreleasepool { () -> (buffer: BGRImageBuffer?, decodeMs: Double) in
                let t0 = CFAbsoluteTimeGetCurrent()
                let buf = BGRImageBuffer.load(data: data)
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                return (buffer: buf, decodeMs: ms)
            }
        }

        guard let buffer = decodedResult.buffer else {
            activePipeline.recordExternalFailure(
                receivedAt: receivedAt,
                sourceLabel: sourceLabel,
                sourceKind: .appIntent,
                imageSize: "未知",
                reason: "AppIntent 传入图片无法解码（非有效 PNG/JPEG 数据）",
                decodeMs: decodedResult.decodeMs,
                tracker: activeTracker
            )
            return nil
        }

        let sizeStr = "\(buffer.width)×\(buffer.height)"
        do {
            let resolvedROI = activePipeline.activeResolvedROI
            let prevBadges = activePipeline.activeOpponentBadges
            let prevTopBadge = activePipeline.activeTopOpponentBadge
            let pipCtx = activePipeline.activePiPGameContext(tracker: activeTracker)
            if activePipeline.isPureCounterActive {
                let report = try autoreleasepool {
                    try recognizer.buildReport(
                        from: buffer,
                        sourceLabel: sourceLabel,
                        ruleProfile: activePipeline.activeRuleProfile,
                        roiProfile: resolvedROI.profile,
                        skipActionButtonsScan: true,
                        previousOpponentBadges: prevBadges,
                        previousTopBadge: prevTopBadge,
                        roiResolutionSummary: resolvedROI.diagnosticSummary
                    )
                }
                _ = activePipeline.pureCounter.processReport(report, receivedAt: receivedAt)
                if let pip = activePiP {
                    let pure = activePipeline.pureCounter
                    let updatedCtx = activePipeline.activePiPGameContext(tracker: activeTracker)
                    _ = pip.bindSession(
                        roundId: pure.roundId,
                        roundSequence: pure.roundSequence,
                        counts: pure.unknownOutsideHand,
                        viewMode: .unknownOutsideHand,
                        landlordSeat: .unknown,
                        hasSelfHand: pure.hasSelfHand,
                        liveSelfHand: pure.liveSelfHand,
                        remainingKitty: [],
                        recommendation: nil,
                        isDouZeroEnabled: false,
                        playStyle: activePipeline.douZeroPlayStyle,
                        isHardFuse: false,
                        alertBanner: pure.alertBanner,
                        rightPlayConfirmationText: nil,
                        gameVariant: activePipeline.gameVariant,
                        gameContext: updatedCtx
                    )
                }
                return nil
            }

            let outcome = try autoreleasepool {
                try activePipeline.processRawBuffer(
                    buffer,
                    sourceLabel: sourceLabel,
                    recognizer: recognizer,
                    tracker: activeTracker,
                    sourceKind: .appIntent,
                    actorHint: nil,
                    receivedAt: receivedAt,
                    decodeMs: decodedResult.decodeMs
                ) {
                    try? SessionPersistence.save(activePipeline.makeCombinedSnapshot(tracker: activeTracker))
                    guard let pip = activePiP else {
                        return (false, 0.0)
                    }
                    return pip.bindSession(
                        roundId: activeTracker.roundId,
                        roundSequence: activeTracker.roundSequence,
                        counts: activeTracker.activeDisplayCounts,
                        viewMode: activeTracker.viewMode,
                        landlordSeat: activePipeline.landlordSeat,
                        hasSelfHand: activeTracker.hasSelfHand,
                        liveSelfHand: activePipeline.liveSelfHand,
                        remainingKitty: activePipeline.landlordGuaranteedKitty,
                        recommendation: activePipeline.currentRecommendation,
                        isDouZeroEnabled: activePipeline.isDouZeroEnabled,
                        playStyle: activePipeline.douZeroPlayStyle,
                        isHardFuse: activePipeline.isHardLedgerFuseForAI,
                        alertBanner: activePipeline.reconciliationSummary.pipAlertText,
                        rightPlayConfirmationText: activePipeline.pipRightPlayConfirmationText,
                        gameVariant: .doudizhu,
                        gameContext: pipCtx
                    )
                }
            }
            try? SessionPersistence.save(activePipeline.makeCombinedSnapshot(tracker: activeTracker))
            if !isColdStart {
                boundInputManager?.recordAppIntentOutcome(outcome)
            }
            return outcome
        } catch {
            activePipeline.recordExternalFailure(
                receivedAt: receivedAt,
                sourceLabel: sourceLabel,
                sourceKind: .appIntent,
                imageSize: sizeStr,
                reason: error.localizedDescription,
                decodeMs: decodedResult.decodeMs,
                tracker: activeTracker
            )
            return nil
        }
    }
}
#endif
