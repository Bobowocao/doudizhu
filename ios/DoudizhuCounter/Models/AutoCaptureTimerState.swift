//
// AutoCaptureTimerState.swift
// DoudizhuCounterCore (Alpha v0.8.4 - Auto screenshot countdown, heartbeat watchdog & one-tap session state)
//
import Combine
import Foundation

enum AutoCaptureTimerPhase: String, Codable, Sendable, Equatable {
    case idle
    case running
    case expiringSoon
    case stopped
}

struct AutoCaptureTimerBanner: Equatable, Sendable {
    let phase: AutoCaptureTimerPhase
    let text: String
    let remainingSeconds: Int
    let isHeartbeatTimeout: Bool

    static let idle = AutoCaptureTimerBanner(
        phase: .idle,
        text: "",
        remainingSeconds: 0,
        isHeartbeatTimeout: false
    )

    static func formatCountdown(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let m = clamped / 60
        let s = clamped % 60
        return String(format: "%d:%02d", m, s)
    }

    static func make(
        phase: AutoCaptureTimerPhase,
        remainingSeconds: Int,
        isHeartbeatTimeout: Bool
    ) -> AutoCaptureTimerBanner {
        switch phase {
        case .idle:
            return .idle
        case .running:
            return AutoCaptureTimerBanner(
                phase: .running,
                text: formatCountdown(remainingSeconds),
                remainingSeconds: max(0, remainingSeconds),
                isHeartbeatTimeout: false
            )
        case .expiringSoon:
            return AutoCaptureTimerBanner(
                phase: .expiringSoon,
                text: "⏱ \(max(1, remainingSeconds))s",
                remainingSeconds: max(1, remainingSeconds),
                isHeartbeatTimeout: false
            )
        case .stopped:
            return AutoCaptureTimerBanner(
                phase: .stopped,
                text: "已停·点续",
                remainingSeconds: 0,
                isHeartbeatTimeout: isHeartbeatTimeout
            )
        }
    }
}

/// Synchronized state model for the single top-level "一键启动 / 运行中·点击关闭" button.
struct OneTapSessionState: Equatable, Sendable {
    var isMonitoring: Bool = false
    var isPiPActive: Bool = false

    var isRunning: Bool {
        isMonitoring || isPiPActive
    }

    mutating func activateOneTap() {
        isMonitoring = true
        isPiPActive = true
    }

    mutating func deactivateOneTap() {
        isMonitoring = false
        isPiPActive = false
    }
}

@MainActor
final class AutoCaptureTimerManager: ObservableObject {
    nonisolated static let defaultDurationSeconds: Int = 135
    nonisolated static let expiringSoonThresholdSeconds: Int = 15
    nonisolated static let heartbeatTimeoutSeconds: TimeInterval = 8.0

    @Published private(set) var phase: AutoCaptureTimerPhase = .idle
    @Published private(set) var remainingSeconds: Int = 0
    @Published private(set) var sessionEndTime: Date? = nil
    @Published private(set) var lastHeartbeatAt: Date? = nil
    @Published private(set) var isHeartbeatTimeout: Bool = false

    var onBannerChanged: ((AutoCaptureTimerBanner) -> Void)?

    private var schedulerTimer: Timer?
    private var lastPublishedBanner: AutoCaptureTimerBanner = .idle

    var currentBanner: AutoCaptureTimerBanner {
        AutoCaptureTimerBanner.make(
            phase: phase,
            remainingSeconds: remainingSeconds,
            isHeartbeatTimeout: isHeartbeatTimeout
        )
    }

    deinit {
        schedulerTimer?.invalidate()
    }

    func startSession(
        durationSeconds: Int = defaultDurationSeconds,
        now: Date = Date(),
        enableTimer: Bool = true
    ) {
        let clampedDuration = min(600, max(1, durationSeconds))
        sessionEndTime = now.addingTimeInterval(TimeInterval(clampedDuration))
        lastHeartbeatAt = now
        isHeartbeatTimeout = false
        remainingSeconds = clampedDuration
        phase = clampedDuration <= Self.expiringSoonThresholdSeconds ? .expiringSoon : .running

        if enableTimer {
            ensureTimerRunning()
        } else {
            stopSchedulerTimer()
        }
        publishBannerIfChanged(force: false)
    }

    func recordScreenshotHeartbeat(now: Date = Date()) {
        guard phase == .running || phase == .expiringSoon else {
            return
        }
        lastHeartbeatAt = now
        isHeartbeatTimeout = false
        _ = evaluate(now: now)
    }

    @discardableResult
    func evaluate(now: Date = Date()) -> AutoCaptureTimerPhase {
        guard phase == .running || phase == .expiringSoon else {
            return phase
        }

        if let lastBeat = lastHeartbeatAt,
           now.timeIntervalSince(lastBeat) > Self.heartbeatTimeoutSeconds {
            isHeartbeatTimeout = true
            remainingSeconds = 0
            phase = .stopped
            stopSchedulerTimer()
            publishBannerIfChanged(force: false)
            return phase
        }

        guard let endTime = sessionEndTime else {
            remainingSeconds = 0
            phase = .stopped
            stopSchedulerTimer()
            publishBannerIfChanged(force: false)
            return phase
        }

        let rem = Int(ceil(endTime.timeIntervalSince(now)))
        if rem <= 0 {
            remainingSeconds = 0
            phase = .stopped
            stopSchedulerTimer()
        } else if rem <= Self.expiringSoonThresholdSeconds {
            remainingSeconds = rem
            phase = .expiringSoon
        } else {
            remainingSeconds = rem
            phase = .running
        }
        publishBannerIfChanged(force: false)
        return phase
    }

    func stopToIdle() {
        stopSchedulerTimer()
        sessionEndTime = nil
        lastHeartbeatAt = nil
        isHeartbeatTimeout = false
        remainingSeconds = 0
        phase = .idle
        publishBannerIfChanged(force: false)
    }

    private func ensureTimerRunning() {
        stopSchedulerTimer()
        schedulerTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = self?.evaluate(now: Date())
            }
        }
    }

    private func stopSchedulerTimer() {
        schedulerTimer?.invalidate()
        schedulerTimer = nil
    }

    private func publishBannerIfChanged(force: Bool) {
        let banner = currentBanner
        guard force || banner != lastPublishedBanner else { return }
        lastPublishedBanner = banner
        onBannerChanged?(banner)
    }
}
