//
// PiPManager.swift
// DoudizhuCounter (Alpha v0.9.1 - Deterministic PiP lifecycle disarm + 8:1 split DouZero big-font panel)
//
#if canImport(AVKit) && canImport(AVFoundation) && canImport(UIKit)
import AVFoundation
import AVKit
import Combine
import UIKit

@MainActor
final class PiPManager: NSObject, ObservableObject, PiPLifecycleBridge {
    @Published private(set) var isSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isActive: Bool = false
    @Published private(set) var isUserArmed: Bool = false
    @Published private(set) var isHiddenByUser: Bool = true
    @Published private(set) var isDisguiseMode: Bool = false
    @Published private(set) var isProcessingPaused: Bool = true
    @Published private(set) var lastError: String?
    @Published private(set) var lastRenderSizeDescription: String = "未启动"
    @Published private(set) var renderedFrameCount: Int = 0
    @Published private(set) var layerStatusDescription: String = "未推帧"
    @Published private(set) var boundSessionId: String = ""
    @Published var aspectPreset: PiPAspectPreset = .slim7to1
    @Published private(set) var lastEnqueuedPTSSeconds: Double = 0

    var onNativePlaybackPauseChanged: ((Bool) -> Void)?
    var onBackgroundHeartbeat: (() -> Void)?
    var onSessionDidStop: (() -> Void)?

    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var pipController: AVPictureInPictureController?
    private let lifecycleController = PiPLifecycleController()
    private var ptsGenerator = PiPMonotonicPTSGenerator()
    private var lastCounts: [CardRank: Int] = CardRank.initialCountMap()
    private var lastRoundSequence: Int = 1
    private var lastViewMode: CountingViewMode = .unknownOutsideHand
    private var lastLandlordSeat: LandlordSeat = .unknown
    private var lastHasSelfHand: Bool = false
    private var lastRemainingKitty: [CardRank] = []
    private var lastTimerBanner: AutoCaptureTimerBanner = .idle
    private var lastRecommendation: DouZeroRecommendation? = nil
    private var lastLiveSelfHand: [CardRank: Int] = CardRank.emptyCountMap()
    private var lastIsDouZeroEnabled: Bool = DouZeroPreferencesStore.loadEnabled()
    private var lastDouZeroStyle: DouZeroPlayStyle = DouZeroPreferencesStore.loadUserSelectableStyle()
    private var lastIsHardFuse: Bool = false
    private var lastAlertBanner: String? = nil
    private var lastRightPlayConfirmationText: String? = nil
    private var lastGameVariant: GameVariant = AppPreferencesStore.loadVariant()
    private var lastGameContext: PiPGameContext? = nil
    private var observers: [NSObjectProtocol] = []
    private var keepaliveTimer: Timer?
    private let pauseLock = NSLock()
    private nonisolated(unsafe) var mirroredPausedState: Bool = true
    private var isManualProcessingPaused: Bool = false

    override init() {
        super.init()
        let charcoal = UIColor(red: 0.11, green: 0.115, blue: 0.135, alpha: 1.0)
        displayLayer.isOpaque = true
        displayLayer.backgroundColor = charcoal.cgColor
        configureTimebase()
        setupController()
        lifecycleController.bridge = self
        lifecycleController.onSessionDidStop = { [weak self] in
            guard let self else { return }
            self.syncPublishedLifecycleFlags()
            self.onSessionDidStop?()
        }
        lifecycleController.onPausedStateChanged = { [weak self] paused in
            guard let self else { return }
            self.setMirroredPauseFlag(paused)
            self.isProcessingPaused = paused
        }
        registerLifecycleObservers()
    }

    private func setMirroredPauseFlag(_ paused: Bool) {
        pauseLock.lock()
        mirroredPausedState = paused
        pauseLock.unlock()
    }

    private func syncPublishedLifecycleFlags() {
        isUserArmed = lifecycleController.isUserArmed
        isActive = lifecycleController.isActive
        isHiddenByUser = lifecycleController.isHiddenByUser
        isProcessingPaused = lifecycleController.isPlaybackPaused
    }

    private func configureTimebase() {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )
        if status == noErr, let timebase {
            CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(timebase, rate: 1.0)
            displayLayer.controlTimebase = timebase
        }
    }

    private func configureAudioSession(active: Bool) {
        do {
            let session = AVAudioSession.sharedInstance()
            if active {
                try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
                try session.setActive(true)
            } else {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        } catch {
            if active {
                lastError = "音频会话初始化失败: \(error.localizedDescription)"
            }
        }
    }

    private func setupController() {
        guard isSupported else { return }
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        // Never pre-arm auto inline PiP before explicit user launch.
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        self.pipController = controller
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self,
                      let info = notification.userInfo,
                      let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
                if type == .ended {
                    Task { @MainActor in
                        self.lifecycleController.handleAudioInterruptionEnded()
                    }
                }
            }
        )
        observers.append(
            center.addObserver(
                forName: .AVSampleBufferDisplayLayerFailedToDecode,
                object: displayLayer,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.configureTimebase()
                    self.lifecycleController.handleDisplayLayerFailedToDecode()
                }
            }
        )
    }

    private func nextMonotonicPTS() -> CMTime {
        let pts = ptsGenerator.nextPTS()
        lastEnqueuedPTSSeconds = ptsGenerator.lastPTSSeconds
        return pts
    }

    private func updateLayerStatusLabel() {
        switch displayLayer.status {
        case .unknown:
            layerStatusDescription = "queued"
        case .rendering:
            layerStatusDescription = "rendering"
        case .failed:
            let errMsg = displayLayer.error?.localizedDescription ?? "unknown"
            layerStatusDescription = "failed: \(errMsg)"
        @unknown default:
            layerStatusDescription = "other"
        }
    }

    @discardableResult
    func updateBoard(
        counts: [CardRank: Int],
        roundSequence: Int? = nil,
        viewMode: CountingViewMode? = nil,
        landlordSeat: LandlordSeat? = nil,
        hasSelfHand: Bool? = nil,
        remainingKitty: [CardRank]? = nil,
        timerBanner: AutoCaptureTimerBanner? = nil,
        recommendation: DouZeroRecommendation? = nil,
        shouldUpdateRecommendation: Bool = false,
        isDouZeroEnabled: Bool? = nil,
        playStyle: DouZeroPlayStyle? = nil,
        isHardFuse: Bool? = nil,
        subtitle: String? = nil,
        alertBanner: String? = nil,
        rightPlayConfirmationText: String? = nil,
        shouldUpdateRightConfirmation: Bool = false,
        gameVariant: GameVariant? = nil,
        gameContext: PiPGameContext? = nil,
        flushBeforeEnqueue: Bool = false
    ) -> (Bool, Double) {
        let t0 = CFAbsoluteTimeGetCurrent()
        lastCounts = counts
        if let roundSequence { lastRoundSequence = roundSequence }
        if let viewMode { lastViewMode = viewMode }
        if let landlordSeat { lastLandlordSeat = landlordSeat }
        if let hasSelfHand { lastHasSelfHand = hasSelfHand }
        if let remainingKitty { lastRemainingKitty = remainingKitty }
        if let timerBanner { lastTimerBanner = timerBanner }
        if shouldUpdateRecommendation { lastRecommendation = recommendation }
        if shouldUpdateRightConfirmation { lastRightPlayConfirmationText = rightPlayConfirmationText }
        if let isDouZeroEnabled { lastIsDouZeroEnabled = isDouZeroEnabled }
        if let playStyle { lastDouZeroStyle = playStyle }
        if let isHardFuse { lastIsHardFuse = isHardFuse }
        if let gameVariant { lastGameVariant = gameVariant }
        if let gameContext { lastGameContext = gameContext }

        // Hard zero-stale defense right before rendering onto PiP displayLayer.
        let allowsAIForCurrent = lastGameContext?.allowsAI ?? (lastGameVariant == .doudizhu)
        let safeRecommendation: DouZeroRecommendation? = {
            guard allowsAIForCurrent, let rec = lastRecommendation else { return nil }
            let liveTotal = lastLiveSelfHand.values.reduce(0, +)
            if liveTotal > 0 && !DouZeroDecisionEngine.isRecommendationStillValid(rec, forHand: lastLiveSelfHand) {
                lastRecommendation = nil
                return nil
            }
            return rec
        }()

        if displayLayer.status == .failed {
            displayLayer.flushAndRemoveImage()
            configureTimebase()
        }
        let pts = nextMonotonicPTS()
        var enqueued = false
        if let sample = PiPCardBoardRenderer.renderSampleBuffer(
            counts: counts,
            preset: aspectPreset,
            isPaused: isManualProcessingPaused,
            roundSequence: lastRoundSequence,
            viewMode: lastViewMode,
            landlordSeat: lastLandlordSeat,
            hasSelfHand: lastHasSelfHand,
            remainingKitty: lastRemainingKitty,
            timerBanner: lastTimerBanner,
            recommendation: safeRecommendation,
            isDouZeroEnabled: lastIsDouZeroEnabled,
            playStyle: lastDouZeroStyle,
            isHardFuse: lastIsHardFuse,
            isDisguiseMode: isDisguiseMode,
            rightPlayConfirmationText: shouldUpdateRightConfirmation ? rightPlayConfirmationText : lastRightPlayConfirmationText,
            subtitle: subtitle,
            alertBanner: alertBanner ?? lastAlertBanner,
            gameVariant: lastGameVariant,
            gameContext: lastGameContext,
            timestamp: pts
        ) {
            if flushBeforeEnqueue {
                displayLayer.flush()
            }
            displayLayer.enqueue(sample)
            renderedFrameCount += 1
            enqueued = true
        }
        updateLayerStatusLabel()
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return (enqueued && displayLayer.status != .failed, elapsedMs)
    }

    func updateAutoCaptureTimerBanner(_ banner: AutoCaptureTimerBanner) {
        guard banner != lastTimerBanner else { return }
        lastTimerBanner = banner
        guard lifecycleController.isUserArmed || UIApplication.shared.applicationState == .active else { return }
        _ = updateBoard(
            counts: lastCounts,
            roundSequence: lastRoundSequence,
            viewMode: lastViewMode,
            timerBanner: banner
        )
    }

    func updateRecommendation(
        _ recommendation: DouZeroRecommendation?,
        liveSelfHand: [CardRank: Int]? = nil,
        isHardFuse: Bool? = nil,
        rightPlayConfirmationText: String? = nil,
        forceRefresh: Bool = false
    ) {
        if let liveSelfHand { lastLiveSelfHand = liveSelfHand }
        let filtered: DouZeroRecommendation? = {
            guard let rec = recommendation else { return nil }
            let liveTotal = lastLiveSelfHand.values.reduce(0, +)
            if liveTotal > 0 && !DouZeroDecisionEngine.isRecommendationStillValid(rec, forHand: lastLiveSelfHand) {
                return nil
            }
            return rec
        }()
        let hardChanged = (isHardFuse != nil && isHardFuse != lastIsHardFuse)
        let confirmChanged = (rightPlayConfirmationText != lastRightPlayConfirmationText)
        guard forceRefresh || filtered != lastRecommendation || hardChanged || confirmChanged else { return }
        lastRecommendation = filtered
        lastRightPlayConfirmationText = rightPlayConfirmationText
        if let isHardFuse { lastIsHardFuse = isHardFuse }
        guard lifecycleController.isUserArmed || UIApplication.shared.applicationState == .active else { return }
        _ = updateBoard(
            counts: lastCounts,
            roundSequence: lastRoundSequence,
            viewMode: lastViewMode,
            recommendation: filtered,
            shouldUpdateRecommendation: true,
            isHardFuse: lastIsHardFuse,
            rightPlayConfirmationText: rightPlayConfirmationText,
            shouldUpdateRightConfirmation: true
        )
    }

    func updateDouZeroAppearance(enabled: Bool, style: DouZeroPlayStyle, isHardFuse: Bool) {
        let changed = (enabled != lastIsDouZeroEnabled) || (style != lastDouZeroStyle) || (isHardFuse != lastIsHardFuse)
        lastIsDouZeroEnabled = enabled
        lastDouZeroStyle = style
        lastIsHardFuse = isHardFuse
        if !enabled {
            lastRecommendation = nil
        }
        guard changed else { return }
        guard lifecycleController.isUserArmed || UIApplication.shared.applicationState == .active else { return }
        _ = updateBoard(
            counts: lastCounts,
            roundSequence: lastRoundSequence,
            viewMode: lastViewMode,
            recommendation: lastRecommendation,
            shouldUpdateRecommendation: true,
            isDouZeroEnabled: enabled,
            playStyle: style,
            isHardFuse: isHardFuse
        )
    }

    func applyAspectPreset(counts: [CardRank: Int], roundSequence: Int? = nil, viewMode: CountingViewMode? = nil, hasSelfHand: Bool? = nil) {
        displayLayer.flushAndRemoveImage()
        configureTimebase()
        _ = updateBoard(counts: counts, roundSequence: roundSequence, viewMode: viewMode, hasSelfHand: hasSelfHand)
        pipController?.invalidatePlaybackState()
    }

    func startPiP(
        initialCounts: [CardRank: Int],
        roundSequence: Int? = nil,
        viewMode: CountingViewMode? = nil,
        hasSelfHand: Bool? = nil,
        timerBanner: AutoCaptureTimerBanner? = nil,
        recommendation: DouZeroRecommendation? = nil,
        isDouZeroEnabled: Bool? = nil,
        playStyle: DouZeroPlayStyle? = nil,
        isHardFuse: Bool? = nil,
        gameVariant: GameVariant? = nil,
        gameContext: PiPGameContext? = nil
    ) {
        lastCounts = initialCounts
        if let roundSequence { lastRoundSequence = roundSequence }
        if let viewMode { lastViewMode = viewMode }
        if let hasSelfHand { lastHasSelfHand = hasSelfHand }
        if let timerBanner { lastTimerBanner = timerBanner }
        if recommendation != nil { lastRecommendation = recommendation }
        if let isDouZeroEnabled { lastIsDouZeroEnabled = isDouZeroEnabled }
        if let playStyle { lastDouZeroStyle = playStyle }
        if let isHardFuse { lastIsHardFuse = isHardFuse }
        if let gameVariant { lastGameVariant = gameVariant }
        if let gameContext { lastGameContext = gameContext }
        isDisguiseMode = false

        lifecycleController.start()
        syncPublishedLifecycleFlags()
    }

    /// 原地静默切换伪装态（纯黑极简计算器 0），保持画中画存活与后台记牌不中断。
    func setDisguiseMode(_ enabled: Bool) {
        isDisguiseMode = enabled
        guard lifecycleController.isUserArmed || isActive || UIApplication.shared.applicationState == .active else {
            return
        }
        _ = updateBoard(
            counts: lastCounts,
            roundSequence: lastRoundSequence,
            viewMode: lastViewMode,
            alertBanner: lastAlertBanner,
            flushBeforeEnqueue: true
        )
        pipController?.invalidatePlaybackState()
    }

    /// Full stop & disarm without altering any deck/session state. Prevents background PiP auto-resurrection.
    func hidePiP() {
        lifecycleController.stop()
        syncPublishedLifecycleFlags()
    }

    /// Silent Shortcut hide: destroys active PiP window cleanly while keeping AVAudioSession & background counting alive.
    func hidePiPSilentlyPreservingSession() {
        lifecycleController.hideTemporarilyForShortcut(preserveAudioForVoice: true)
        syncPublishedLifecycleFlags()
        configureAudioSession(active: true)
    }

    /// One-click restore using latest preserved tracker counts and DouZero state.
    func restorePiP(
        counts: [CardRank: Int],
        roundSequence: Int? = nil,
        viewMode: CountingViewMode? = nil,
        landlordSeat: LandlordSeat? = nil,
        hasSelfHand: Bool? = nil,
        liveSelfHand: [CardRank: Int]? = nil,
        remainingKitty: [CardRank]? = nil,
        timerBanner: AutoCaptureTimerBanner? = nil,
        recommendation: DouZeroRecommendation? = nil,
        isDouZeroEnabled: Bool? = nil,
        playStyle: DouZeroPlayStyle? = nil,
        isHardFuse: Bool? = nil,
        alertBanner: String? = nil,
        rightPlayConfirmationText: String? = nil,
        gameVariant: GameVariant? = nil,
        gameContext: PiPGameContext? = nil
    ) {
        if let landlordSeat { lastLandlordSeat = landlordSeat }
        if let liveSelfHand { lastLiveSelfHand = liveSelfHand }
        if let remainingKitty { lastRemainingKitty = remainingKitty }
        if alertBanner != nil || remainingKitty != nil { lastAlertBanner = alertBanner }
        lastRightPlayConfirmationText = rightPlayConfirmationText
        startPiP(
            initialCounts: counts,
            roundSequence: roundSequence,
            viewMode: viewMode,
            hasSelfHand: hasSelfHand,
            timerBanner: timerBanner,
            recommendation: recommendation,
            isDouZeroEnabled: isDouZeroEnabled,
            playStyle: playStyle,
            isHardFuse: isHardFuse,
            gameVariant: gameVariant,
            gameContext: gameContext
        )
    }

    func setProcessingPaused(_ paused: Bool, counts: [CardRank: Int], roundSequence: Int? = nil, viewMode: CountingViewMode? = nil, hasSelfHand: Bool? = nil) {
        isManualProcessingPaused = paused
        lastCounts = counts
        if let roundSequence { lastRoundSequence = roundSequence }
        if let viewMode { lastViewMode = viewMode }
        if let hasSelfHand { lastHasSelfHand = hasSelfHand }
        lifecycleController.handleSetPlaying(!paused)
        syncPublishedLifecycleFlags()
    }

    func stopPiP() {
        hidePiP()
    }

    func handleAppDidEnterBackground(counts: [CardRank: Int], roundSequence: Int? = nil, viewMode: CountingViewMode? = nil, hasSelfHand: Bool? = nil) {
        lastCounts = counts
        if let roundSequence { lastRoundSequence = roundSequence }
        if let viewMode { lastViewMode = viewMode }
        if let hasSelfHand { lastHasSelfHand = hasSelfHand }
        lifecycleController.handleAppDidEnterBackground()
        syncPublishedLifecycleFlags()
    }

    func handleAppDidBecomeActive(counts: [CardRank: Int], roundSequence: Int? = nil, viewMode: CountingViewMode? = nil, hasSelfHand: Bool? = nil) {
        lastCounts = counts
        if let roundSequence { lastRoundSequence = roundSequence }
        if let viewMode { lastViewMode = viewMode }
        if let hasSelfHand { lastHasSelfHand = hasSelfHand }
        lifecycleController.handleAppDidBecomeActive()
        syncPublishedLifecycleFlags()
    }

    /// Binds PiP display tracking to an explicit game session ID and refreshes the slim bar immediately.
    @discardableResult
    func bindSession(
        roundId: String,
        roundSequence: Int,
        counts: [CardRank: Int],
        viewMode: CountingViewMode,
        landlordSeat: LandlordSeat? = nil,
        hasSelfHand: Bool? = nil,
        liveSelfHand: [CardRank: Int]? = nil,
        remainingKitty: [CardRank]? = nil,
        timerBanner: AutoCaptureTimerBanner? = nil,
        recommendation: DouZeroRecommendation? = nil,
        isDouZeroEnabled: Bool? = nil,
        playStyle: DouZeroPlayStyle? = nil,
        isHardFuse: Bool? = nil,
        alertBanner: String? = nil,
        rightPlayConfirmationText: String? = nil,
        gameVariant: GameVariant? = nil,
        gameContext: PiPGameContext? = nil
    ) -> (Bool, Double) {
        boundSessionId = roundId
        lastCounts = counts
        lastRoundSequence = roundSequence
        lastViewMode = viewMode
        lastAlertBanner = alertBanner
        lastRightPlayConfirmationText = rightPlayConfirmationText
        if let landlordSeat { lastLandlordSeat = landlordSeat }
        if let hasSelfHand { lastHasSelfHand = hasSelfHand }
        if let liveSelfHand { lastLiveSelfHand = liveSelfHand }
        if let remainingKitty { lastRemainingKitty = remainingKitty }
        if let timerBanner { lastTimerBanner = timerBanner }
        if let isDouZeroEnabled { lastIsDouZeroEnabled = isDouZeroEnabled }
        if let playStyle { lastDouZeroStyle = playStyle }
        if let isHardFuse { lastIsHardFuse = isHardFuse }
        if let gameVariant { lastGameVariant = gameVariant }
        if let gameContext { lastGameContext = gameContext }
        lastRecommendation = recommendation

        guard lifecycleController.isUserArmed || UIApplication.shared.applicationState == .active else {
            return (false, 0.0)
        }

        return updateBoard(
            counts: counts,
            roundSequence: roundSequence,
            viewMode: viewMode,
            landlordSeat: lastLandlordSeat,
            hasSelfHand: lastHasSelfHand,
            remainingKitty: lastRemainingKitty,
            timerBanner: lastTimerBanner,
            recommendation: recommendation,
            shouldUpdateRecommendation: true,
            isDouZeroEnabled: lastIsDouZeroEnabled,
            playStyle: lastDouZeroStyle,
            isHardFuse: lastIsHardFuse,
            alertBanner: alertBanner,
            rightPlayConfirmationText: rightPlayConfirmationText,
            shouldUpdateRightConfirmation: true,
            gameVariant: lastGameVariant,
            gameContext: lastGameContext
        )
    }

    private func startKeepaliveTimer() {
        stopKeepaliveTimer()
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleController.isUserArmed, self.isActive else { return }
                self.onBackgroundHeartbeat?()
                _ = self.updateBoard(
                    counts: self.lastCounts,
                    roundSequence: self.lastRoundSequence,
                    viewMode: self.lastViewMode,
                    alertBanner: self.lastAlertBanner
                )
            }
        }
    }

    private func stopKeepaliveTimer() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = nil
    }

    func teardown() {
        stopPiP()
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
    }

    // MARK: - PiPLifecycleBridge

    var bridgeIsPictureInPictureActive: Bool {
        pipController?.isPictureInPictureActive ?? false
    }

    var bridgeCanStartAutomaticallyFromInline: Bool {
        get { pipController?.canStartPictureInPictureAutomaticallyFromInline ?? false }
        set { pipController?.canStartPictureInPictureAutomaticallyFromInline = newValue }
    }

    func bridgeSetAudioSessionActive(_ active: Bool) {
        configureAudioSession(active: active)
    }

    func bridgeInvalidatePlaybackState() {
        pipController?.invalidatePlaybackState()
    }

    func bridgeStartPictureInPicture() {
        pipController?.startPictureInPicture()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.lifecycleController.isUserArmed,
                      !self.lifecycleController.isActive,
                      self.pipController?.isPictureInPictureActive != true,
                      UIApplication.shared.applicationState == .active else { return }
                self.bridgeEnqueueBoardFrame()
                self.bridgeInvalidatePlaybackState()
                self.pipController?.startPictureInPicture()
            }
        }
    }

    func bridgeStopPictureInPicture() {
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        pipController?.stopPictureInPicture()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      !self.lifecycleController.isUserArmed,
                      self.lifecycleController.isHiddenByUser else { return }
                if self.pipController?.isPictureInPictureActive == true {
                    self.pipController?.stopPictureInPicture()
                }
                self.pipController?.delegate = nil
                self.pipController = nil
                self.setupController()
                self.syncPublishedLifecycleFlags()
            }
        }
    }

    func bridgeFlushAndRemoveDisplayImage() {
        displayLayer.flushAndRemoveImage()
    }

    func bridgeEnqueueBoardFrame() {
        _ = updateBoard(
            counts: lastCounts,
            roundSequence: lastRoundSequence,
            viewMode: lastViewMode,
            alertBanner: lastAlertBanner
        )
    }

    func bridgeSetKeepaliveTimerActive(_ active: Bool) {
        if active {
            startKeepaliveTimer()
        } else {
            stopKeepaliveTimer()
        }
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            lifecycleController.handleSystemDidStartPictureInPicture()
            syncPublishedLifecycleFlags()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            lifecycleController.handleSystemDidStopPictureInPicture()
            syncPublishedLifecycleFlags()
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            lifecycleController.handleSystemFailedToStartPictureInPicture()
            syncPublishedLifecycleFlags()
            lastError = error.localizedDescription
        }
    }
}

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        let nextPaused = !playing
        pauseLock.lock()
        mirroredPausedState = nextPaused
        pauseLock.unlock()
        Task { @MainActor in
            lifecycleController.handleSetPlaying(playing)
            syncPublishedLifecycleFlags()
            // Do NOT forward native PiP playback pause to AutoFramePipeline.isPaused;
            // PiP stop/hide/background transitions must never pause screenshot counting.
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        pauseLock.lock()
        let paused = mirroredPausedState
        pauseLock.unlock()
        return paused
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        Task { @MainActor in
            lastRenderSizeDescription = "\(newRenderSize.width)×\(newRenderSize.height)"
            guard lifecycleController.isUserArmed else { return }
            _ = updateBoard(counts: lastCounts, roundSequence: lastRoundSequence, viewMode: lastViewMode)
            pipController?.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
#endif
