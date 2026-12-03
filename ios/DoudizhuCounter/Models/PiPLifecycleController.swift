//
// PiPLifecycleController.swift
// DoudizhuCounterCore (Alpha v0.9.1 - Deterministic PiP start/stop lifecycle guard preventing background auto-resurrection)
//
import Foundation

@MainActor
protocol PiPLifecycleBridge: AnyObject {
    var bridgeIsPictureInPictureActive: Bool { get }
    var bridgeCanStartAutomaticallyFromInline: Bool { get set }
    func bridgeSetAudioSessionActive(_ active: Bool)
    func bridgeInvalidatePlaybackState()
    func bridgeStartPictureInPicture()
    func bridgeStopPictureInPicture()
    func bridgeFlushAndRemoveDisplayImage()
    func bridgeEnqueueBoardFrame()
    func bridgeSetKeepaliveTimerActive(_ active: Bool)
}

@MainActor
final class PiPLifecycleController {
    private(set) var isUserArmed: Bool = false
    private(set) var isActive: Bool = false
    private(set) var isHiddenByUser: Bool = false
    private(set) var isPlaybackPaused: Bool = true
    private(set) var isAudioSessionActive: Bool = false
    private(set) var isKeepaliveTimerRunning: Bool = false

    private(set) var startCallCount: Int = 0
    private(set) var stopCallCount: Int = 0
    private(set) var backgroundFramePushCount: Int = 0
    private(set) var foregroundFramePushCount: Int = 0
    private(set) var audioDeactivateCount: Int = 0
    private(set) var displayLayerFlushCount: Int = 0
    private(set) var preserveAudioSessionDuringHiddenMode: Bool = false
    private var suppressNextSystemDidStopSessionTeardown: Bool = false

    weak var bridge: (any PiPLifecycleBridge)?
    var onSessionDidStop: (() -> Void)?
    var onPausedStateChanged: ((Bool) -> Void)?

    init(bridge: (any PiPLifecycleBridge)? = nil) {
        self.bridge = bridge
        bridge?.bridgeCanStartAutomaticallyFromInline = false
    }

    /// Arms audio session, playback state, auto-inline flag and launches PiP only on explicit user action.
    func start() {
        startCallCount += 1
        suppressNextSystemDidStopSessionTeardown = false
        preserveAudioSessionDuringHiddenMode = false
        isUserArmed = true
        isHiddenByUser = false
        isPlaybackPaused = false
        onPausedStateChanged?(false)

        bridge?.bridgeSetAudioSessionActive(true)
        isAudioSessionActive = true

        bridge?.bridgeCanStartAutomaticallyFromInline = true
        bridge?.bridgeEnqueueBoardFrame()
        bridge?.bridgeInvalidatePlaybackState()
        bridge?.bridgeStartPictureInPicture()
    }

    /// Full disarm sequence invoked when user taps "运行中 · 点击关闭" inside the app.
    func stop() {
        stopCallCount += 1
        suppressNextSystemDidStopSessionTeardown = false
        preserveAudioSessionDuringHiddenMode = false
        performFullDisarm(stopPiPIfNeeded: true, notifySessionStop: true)
    }

    /// Silent background hide invoked via Shortcuts ("隐藏画中画"): unconditionally calls stopPictureInPicture()
    /// without flushing the display layer into an empty black frame and without tearing down audio/voice or auto-capture.
    func hideTemporarilyForShortcut(preserveAudioForVoice: Bool = true) {
        stopCallCount += 1
        suppressNextSystemDidStopSessionTeardown = true
        preserveAudioSessionDuringHiddenMode = preserveAudioForVoice
        isUserArmed = false
        isActive = false
        isHiddenByUser = true
        isPlaybackPaused = true
        onPausedStateChanged?(true)

        bridge?.bridgeCanStartAutomaticallyFromInline = false
        bridge?.bridgeSetKeepaliveTimerActive(false)
        isKeepaliveTimerRunning = false
        bridge?.bridgeInvalidatePlaybackState()
        bridge?.bridgeStopPictureInPicture()

        if !preserveAudioForVoice && isAudioSessionActive {
            bridge?.bridgeSetAudioSessionActive(false)
            isAudioSessionActive = false
            audioDeactivateCount += 1
        }
    }

    /// Invoked by AVPictureInPictureControllerDelegate when user closes PiP manually via its "×" button or system stops it.
    func handleSystemDidStopPictureInPicture() {
        if suppressNextSystemDidStopSessionTeardown {
            suppressNextSystemDidStopSessionTeardown = false
            isUserArmed = false
            isActive = false
            isHiddenByUser = true
            isPlaybackPaused = true
            onPausedStateChanged?(true)
            bridge?.bridgeCanStartAutomaticallyFromInline = false
            bridge?.bridgeSetKeepaliveTimerActive(false)
            isKeepaliveTimerRunning = false
            bridge?.bridgeInvalidatePlaybackState()
            if !preserveAudioSessionDuringHiddenMode && isAudioSessionActive {
                bridge?.bridgeSetAudioSessionActive(false)
                isAudioSessionActive = false
                audioDeactivateCount += 1
            }
            return
        }
        performFullDisarm(stopPiPIfNeeded: false, notifySessionStop: true)
    }

    func handleSystemDidStartPictureInPicture() {
        guard isUserArmed else {
            // Defensive guard: if system somehow auto-started PiP while user already disarmed, stop immediately.
            performFullDisarm(stopPiPIfNeeded: true, notifySessionStop: true)
            return
        }
        isActive = true
        isHiddenByUser = false
        isPlaybackPaused = false
        onPausedStateChanged?(false)
        bridge?.bridgeSetKeepaliveTimerActive(true)
        isKeepaliveTimerRunning = true
        bridge?.bridgeEnqueueBoardFrame()
        bridge?.bridgeInvalidatePlaybackState()
    }

    func handleSystemFailedToStartPictureInPicture() {
        isActive = false
        bridge?.bridgeSetKeepaliveTimerActive(false)
        isKeepaliveTimerRunning = false
        if !isUserArmed {
            bridge?.bridgeCanStartAutomaticallyFromInline = false
            isPlaybackPaused = true
            onPausedStateChanged?(true)
        }
    }

    func handleSetPlaying(_ playing: Bool) {
        guard isUserArmed else {
            isPlaybackPaused = true
            onPausedStateChanged?(true)
            bridge?.bridgeCanStartAutomaticallyFromInline = false
            bridge?.bridgeInvalidatePlaybackState()
            return
        }
        isPlaybackPaused = !playing
        onPausedStateChanged?(isPlaybackPaused)
        bridge?.bridgeEnqueueBoardFrame()
        bridge?.bridgeInvalidatePlaybackState()
    }

    func handleAppDidEnterBackground() {
        guard isUserArmed else {
            // Never push frames, re-arm inline PiP, or re-activate audio when disarmed.
            bridge?.bridgeCanStartAutomaticallyFromInline = false
            isPlaybackPaused = true
            onPausedStateChanged?(true)
            bridge?.bridgeSetKeepaliveTimerActive(false)
            isKeepaliveTimerRunning = false
            bridge?.bridgeInvalidatePlaybackState()
            return
        }
        backgroundFramePushCount += 1
        bridge?.bridgeEnqueueBoardFrame()
    }

    func handleAppDidBecomeActive() {
        guard isUserArmed else {
            bridge?.bridgeCanStartAutomaticallyFromInline = false
            return
        }
        foregroundFramePushCount += 1
        bridge?.bridgeEnqueueBoardFrame()
    }

    func handleAudioInterruptionEnded() {
        guard isUserArmed else { return }
        bridge?.bridgeSetAudioSessionActive(true)
        isAudioSessionActive = true
        bridge?.bridgeEnqueueBoardFrame()
    }

    func handleDisplayLayerFailedToDecode() {
        displayLayerFlushCount += 1
        bridge?.bridgeFlushAndRemoveDisplayImage()
        guard isUserArmed else { return }
        bridge?.bridgeEnqueueBoardFrame()
    }

    private func performFullDisarm(stopPiPIfNeeded: Bool, notifySessionStop: Bool) {
        isUserArmed = false
        isActive = false
        isHiddenByUser = true
        isPlaybackPaused = true
        onPausedStateChanged?(true)

        bridge?.bridgeCanStartAutomaticallyFromInline = false
        bridge?.bridgeSetKeepaliveTimerActive(false)
        isKeepaliveTimerRunning = false
        bridge?.bridgeInvalidatePlaybackState()

        if stopPiPIfNeeded, bridge?.bridgeIsPictureInPictureActive == true {
            bridge?.bridgeStopPictureInPicture()
        }

        bridge?.bridgeFlushAndRemoveDisplayImage()
        displayLayerFlushCount += 1

        if isAudioSessionActive {
            bridge?.bridgeSetAudioSessionActive(false)
            isAudioSessionActive = false
            audioDeactivateCount += 1
        }

        if notifySessionStop {
            onSessionDidStop?()
        }
    }
}

/// Coordinates v1.0.1 two-intent PiP visibility ("切换记牌器显示") & zero-app-switch disguise ("切换记牌器伪装模式").
@MainActor
final class PiPVisibilityCoordinatorState {
    static let pendingAutoStartKey = "pip.pendingAutoStartPiP.v1"

    private let defaults: UserDefaults
    private(set) var isDisguiseMode: Bool = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var pendingAutoStartPiP: Bool {
        get { defaults.bool(forKey: Self.pendingAutoStartKey) }
        set {
            defaults.set(newValue, forKey: Self.pendingAutoStartKey)
            defaults.synchronize()
        }
    }

    func toggleDisplay(isCurrentlyVisible: Bool, onHide: () -> Void) -> String {
        if isCurrentlyVisible {
            pendingAutoStartPiP = false
            onHide()
            return "已隐藏"
        }
        pendingAutoStartPiP = true
        return "需唤醒"
    }

    @discardableResult
    func consumePendingAutoStartIfNeeded(onStart: () -> Void) -> Bool {
        guard pendingAutoStartPiP else { return false }
        pendingAutoStartPiP = false
        isDisguiseMode = false
        onStart()
        return true
    }

    func toggleDisguiseMode(onRenderChanged: (Bool) -> Void) -> String {
        isDisguiseMode.toggle()
        onRenderChanged(isDisguiseMode)
        return isDisguiseMode ? "已伪装" : "已恢复"
    }

    func setDisguiseMode(_ enabled: Bool) {
        isDisguiseMode = enabled
    }
}
