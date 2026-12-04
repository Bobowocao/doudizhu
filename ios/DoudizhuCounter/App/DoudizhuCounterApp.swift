//
// DoudizhuCounterApp.swift
// DoudizhuCounter (Alpha v0.9.1 - Deterministic PiP stop wiring & real DouZero sync)
//
#if canImport(SwiftUI)
import SwiftUI

@main
struct DoudizhuCounterApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var tracker = GameTrackerState()
    @StateObject private var pipeline = AutoFramePipeline(
        appIntentMinIntervalSeconds: AutoFramePipeline.defaultAppIntentThrottleIntervalSeconds
    )
    @StateObject private var pip = PiPManager()
    @StateObject private var inputManager = ScreenshotInputManager()
    @StateObject private var autoCaptureTimer = AutoCaptureTimerManager()
    @StateObject private var voiceAdvisor = VoiceAdvisorEngine.shared
    @StateObject private var calculator = CalculatorEngine()
    @State private var didRestoreSession = false

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView(
                    tracker: tracker,
                    pipeline: pipeline,
                    pip: pip,
                    inputManager: inputManager,
                    autoCaptureTimer: autoCaptureTimer,
                    voiceAdvisor: voiceAdvisor,
                    calculator: calculator
                )
                .allowsHitTesting(calculator.isUnlocked)
                .accessibilityHidden(!calculator.isUnlocked)

                if !calculator.isUnlocked {
                    CalculatorDisguiseView(calculator: calculator)
                        .transition(.opacity)
                        .zIndex(10)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: calculator.isUnlocked)
            .task {
                    if !didRestoreSession {
                        didRestoreSession = true
                        pipeline.clearLegacyPersistedPauseFlags()
                        pipeline.voiceAdvisor = voiceAdvisor
                        inputManager.bindDependencies(tracker: tracker, pipeline: pipeline, pip: pip)
                        AppRuntimeCoordinator.shared.bind(
                            tracker: tracker,
                            pipeline: pipeline,
                            pip: pip,
                            inputManager: inputManager,
                            autoCaptureTimer: autoCaptureTimer
                        )
                        autoCaptureTimer.onBannerChanged = { [weak pip] banner in
                            pip?.updateAutoCaptureTimerBanner(banner)
                        }
                        pipeline.onRecommendationUpdatedWithForce = { [weak pip, weak pipeline, weak tracker] recommendation, forceRefresh in
                            let liveHand = (pipeline?.liveSelfHand.values.reduce(0, +) ?? 0) > 0
                                ? pipeline?.liveSelfHand
                                : tracker?.knownHand
                            pip?.updateRecommendation(
                                recommendation,
                                liveSelfHand: liveHand,
                                isHardFuse: pipeline?.isHardLedgerFuseForAI ?? false,
                                rightPlayConfirmationText: pipeline?.pipRightPlayConfirmationText,
                                forceRefresh: forceRefresh
                            )
                        }
                        pipeline.onRecommendationUpdated = { [weak pip, weak pipeline, weak tracker] recommendation in
                            let liveHand = (pipeline?.liveSelfHand.values.reduce(0, +) ?? 0) > 0
                                ? pipeline?.liveSelfHand
                                : tracker?.knownHand
                            pip?.updateRecommendation(
                                recommendation,
                                liveSelfHand: liveHand,
                                isHardFuse: pipeline?.isHardLedgerFuseForAI ?? false,
                                rightPlayConfirmationText: pipeline?.pipRightPlayConfirmationText
                            )
                        }
                        // Never bind native PiP playback pause callbacks to AutoFramePipeline.setPaused:
                        // closing/hiding PiP or transitioning to background must NEVER pause screenshot counting.
                        pip.onBackgroundHeartbeat = {
                            inputManager.handleBackgroundHeartbeat()
                        }
                        pip.onSessionDidStop = { [weak inputManager, weak autoCaptureTimer] in
                            inputManager?.stopBackgroundScreenshotMonitor()
                            autoCaptureTimer?.stopToIdle()
                        }
                        if let snap = SessionPersistence.load() {
                            if tracker.restore(from: snap) {
                                pipeline.restorePipelineRuntimeState(from: snap.pipelineState, tracker: tracker)
                            }
                        } else {
                            tracker.reset()
                        }
                        pipeline.clearLegacyPersistedPauseFlags()
                        inputManager.consumePendingInbox(tracker: tracker, pipeline: pipeline, pip: pip)
                        _ = pip.bindSession(
                            roundId: tracker.roundId,
                            roundSequence: tracker.roundSequence,
                            counts: tracker.activeDisplayCounts,
                            viewMode: tracker.viewMode,
                            landlordSeat: pipeline.landlordSeat,
                            hasSelfHand: tracker.hasSelfHand,
                            liveSelfHand: pipeline.liveSelfHand,
                            remainingKitty: pipeline.landlordGuaranteedKitty,
                            recommendation: pipeline.currentRecommendation,
                            isDouZeroEnabled: pipeline.isDouZeroEnabled,
                            playStyle: pipeline.douZeroPlayStyle,
                            isHardFuse: pipeline.isHardLedgerFuseForAI,
                            alertBanner: pipeline.reconciliationSummary.pipAlertText,
                            rightPlayConfirmationText: pipeline.pipRightPlayConfirmationText
                        )
                        AppRuntimeCoordinator.shared.consumePendingRestorePiPIfNeeded()
                    }
                }
                .onOpenURL { url in
                    inputManager.handleIncomingURL(url, tracker: tracker, pipeline: pipeline, pip: pip)
                }
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                pipeline.clearLegacyPersistedPauseFlags()
                inputManager.consumePendingInbox(tracker: tracker, pipeline: pipeline, pip: pip)
                AppRuntimeCoordinator.shared.consumePendingRestorePiPIfNeeded()
                pip.handleAppDidBecomeActive(
                    counts: tracker.activeDisplayCounts,
                    roundSequence: tracker.roundSequence,
                    viewMode: tracker.viewMode,
                    hasSelfHand: tracker.hasSelfHand
                )
            case .background:
                calculator.handleAppDidEnterBackground()
                try? SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker))
                pip.handleAppDidEnterBackground(
                    counts: tracker.activeDisplayCounts,
                    roundSequence: tracker.roundSequence,
                    viewMode: tracker.viewMode,
                    hasSelfHand: tracker.hasSelfHand
                )
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }
}
#endif
