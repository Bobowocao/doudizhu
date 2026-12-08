//
// ScreenshotInputManager.swift
// DoudizhuCounter (Alpha v0.4.0 - Strict FIFO serial queue with zero silent drops & full failure diagnostics)
//
#if canImport(SwiftUI) && canImport(PhotosUI)
import PhotosUI
import SwiftUI
import UIKit

@MainActor
final class ScreenshotInputManager: ObservableObject {
    static let inboxFolderName = "ScreenshotInbox"

    private struct QueuedImageTask {
        let image: UIImage
        let sourceLabel: String
        let sourceKind: CaptureSourceKind
        let receivedAt: Date
        let decodeMs: Double
        let openReviewSheetOnAmbiguous: Bool
    }

    @Published private(set) var lastImportedImage: UIImage?
    @Published private(set) var previousReport: ScreenshotRecognitionReport?
    @Published private(set) var lastReport: ScreenshotRecognitionReport?
    @Published private(set) var lastComparison: FrameComparisonResult = FrameComparisonEngine.compare(previous: nil, current: nil)
    @Published private(set) var lastOutcome: AutoFrameOutcome?
    @Published private(set) var statusMessage: String = "第 1 局标准 54 张就绪 · 串行队列零丢帧"
    @Published private(set) var pendingQueueCount: Int = 0
    @Published var presentReviewSheet: Bool = false
    @Published private(set) var lastBroadcastSeq: Int = 0
    @Published private(set) var lastBroadcastSessionId: String = ""
    @Published private(set) var lastBroadcastHeartbeatAt: Date? = nil
    @Published private(set) var isBroadcastExtensionActive: Bool = false
    @Published private(set) var loopbackServerStatus: String = "未启动"
    @Published private(set) var isLoopbackServerListening: Bool = false
    @Published private(set) var appGroupDiagnosticText: String = SharedBroadcastBridge.checkAppGroupAvailability().detail
    @Published private(set) var receivedBroadcastFrames: Int = 0
    @Published private(set) var lastBroadcastFrameResolution: String = "-"
    @Published private(set) var lastBroadcastPixelFormat: String = "-"
    @Published private(set) var lastBroadcastOrientationRaw: UInt32 = 1
    @Published private(set) var lastBroadcastSkipReason: String? = nil
    @Published private(set) var lastBroadcastRecognitionSummary: String = "暂无扩展识图记录"
    @Published private(set) var lastBroadcastTransportLabel: String = "未连接"
    @Published private(set) var blackBoxLogs: [String] = []

    private static let maxBlackBoxEntries = 200
    private static let blackBoxFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    let screenshotMonitor = BackgroundScreenshotMonitor()

    private let broadcastBridge = SharedBroadcastBridge()
    private let loopbackConfigLock = NSLock()
    private nonisolated(unsafe) var latestLoopbackConfig = BroadcastSessionConfig()
    private let replayKitVisionQueue = DispatchQueue(label: "com.doudizhucounter.replaykit.vision", qos: .userInitiated)
    private var pendingTCPVideoFrame: (frame: BroadcastIncomingFrame, transport: String)?
    private var isProcessingTCPVideoFrame: Bool = false
    #if canImport(Darwin)
    private var loopbackServer: LocalBroadcastLoopbackServer?
    #endif
    private let recognizer: KnownLayoutCardRecognizer?
    var sharedRecognizer: KnownLayoutCardRecognizer? { recognizer }
    private var imageQueue: [QueuedImageTask] = []
    private var isDrainingQueue: Bool = false
    private var isDrainingInbox: Bool = false
    private nonisolated(unsafe) var inboxObserver: NSObjectProtocol?
    private weak var boundTracker: GameTrackerState?
    private weak var boundPipeline: AutoFramePipeline?
    private weak var boundPiP: PiPManager?

    init() {
        self.recognizer = try? KnownLayoutCardRecognizer(bundle: .main)
        self.appGroupDiagnosticText = broadcastBridge.appGroupDiagnosticDetail
        appendBlackBoxLog("初始化完成；\(broadcastBridge.appGroupDiagnosticDetail)")
    }

    deinit {
        if let observer = inboxObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #if canImport(Darwin)
        loopbackServer?.stop()
        #endif
        #if os(iOS)
        broadcastBridge.unregisterAllDarwinObservers()
        #endif
    }

    static var inboxDirectoryURL: URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let inbox = docs.appendingPathComponent(inboxFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        return inbox
    }

    func bindDependencies(
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager
    ) {
        boundTracker = tracker
        boundPipeline = pipeline
        boundPiP = pip
        pipeline.pipErrorProvider = { [weak pip] in pip?.lastError }
        updateLoopbackConfig(pipeline.currentBroadcastSessionConfig(isActive: isBroadcastExtensionActive))
        pipeline.onBroadcastConfigChanged = { [weak self] cfg in
            self?.updateLoopbackConfig(cfg)
        }
        startLoopbackReceiverIfNeeded()

        screenshotMonitor.onNewScreenshot = { [weak self] image, label in
            guard let self else { return }
            self.enqueueImage(
                image,
                sourceLabel: label,
                sourceKind: .backgroundPhotoObserver,
                receivedAt: Date(),
                decodeMs: 0,
                openReviewSheetOnAmbiguous: false
            )
        }

        if inboxObserver == nil {
            let center = NotificationCenter.default
            inboxObserver = center.addObserver(
                forName: .doudizhuInboxUpdated,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleBackgroundHeartbeat()
                }
            }
        }

        #if os(iOS)
        broadcastBridge.registerDarwinProbes(
            onExtStarted: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isBroadcastExtensionActive = true
                    self.lastBroadcastHeartbeatAt = Date()
                    self.appendBlackBoxLog("[Darwin探针] 收到扩展启动通知 com.doudizhucounter.ext.started（扩展已进入 SampleHandler）")
                }
            },
            onExtFirstFrame: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isBroadcastExtensionActive = true
                    self.lastBroadcastHeartbeatAt = Date()
                    self.appendBlackBoxLog("[Darwin探针] 收到扩展首帧通知 com.doudizhucounter.ext.frame（扩展已收到 ReplayKit 视频帧）")
                }
            },
            onAppGroupFrameReady: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.consumeLatestBroadcastPayloadIfAvailable()
                }
            }
        )
        #endif
    }

    func updateLoopbackConfig(_ config: BroadcastSessionConfig) {
        loopbackConfigLock.lock()
        latestLoopbackConfig = config
        loopbackConfigLock.unlock()
    }

    func startLoopbackReceiverIfNeeded() {
        #if canImport(Darwin)
        if let server = loopbackServer {
            server.ensureRunning()
            isLoopbackServerListening = server.isListening
            loopbackServerStatus = server.statusDescription
            return
        }
        let server = LocalBroadcastLoopbackServer(
            port: SharedBroadcastBridge.defaultLoopbackPort,
            configProvider: { [weak self] in
                guard let self else { return BroadcastSessionConfig() }
                self.loopbackConfigLock.lock()
                let snapshot = self.latestLoopbackConfig
                self.loopbackConfigLock.unlock()
                return snapshot
            },
            onEnvelopeReceived: { _ in },
            onStateChanged: { [weak self] statusDesc, isReady in
                Task { @MainActor [weak self] in
                    self?.loopbackServerStatus = statusDesc
                    self?.isLoopbackServerListening = isReady
                    self?.appendBlackBoxLog("监听状态变更: \(statusDesc) (ready=\(isReady))")
                }
            },
            onFrameReceived: { [weak self] incoming in
                Task { @MainActor [weak self] in
                    self?.handleIncomingTCPFrame(
                        incoming,
                        transport: "POSIX TCP 127.0.0.1:\(SharedBroadcastBridge.defaultLoopbackPort)"
                    )
                }
            }
        )
        loopbackServer = server
        server.start()
        loopbackServerStatus = server.statusDescription
        isLoopbackServerListening = server.isListening
        #endif
    }

    func resetBroadcastSessionCursor() {
        lastBroadcastSeq = 0
        lastBroadcastSessionId = ""
        receivedBroadcastFrames = 0
        lastBroadcastSkipReason = nil
        broadcastBridge.resetSequence()
        lastBroadcastHeartbeatAt = nil
        isBroadcastExtensionActive = false
        startLoopbackReceiverIfNeeded()
    }

    func refreshBroadcastExtensionStatus() {
        appGroupDiagnosticText = broadcastBridge.appGroupDiagnosticDetail
        #if canImport(Darwin)
        if let server = loopbackServer {
            server.ensureRunning()
            loopbackServerStatus = server.statusDescription
            isLoopbackServerListening = server.isListening
        }
        #endif
        if let cfg = broadcastBridge.readConfig() {
            isBroadcastExtensionActive = cfg.isActive || isBroadcastExtensionActive
        }
        if let hb = broadcastBridge.lastExtensionHeartbeat {
            if let existing = lastBroadcastHeartbeatAt {
                lastBroadcastHeartbeatAt = max(existing, hb)
            } else {
                lastBroadcastHeartbeatAt = hb
            }
        }
    }

    func consumeLatestBroadcastPayloadIfAvailable() {
        refreshBroadcastExtensionStatus()
        if let hb = broadcastBridge.readHeartbeat() {
            let groupEpoch = Date(timeIntervalSince1970: hb.timestampEpoch)
            if lastBroadcastHeartbeatAt == nil || groupEpoch > lastBroadcastHeartbeatAt! {
                handleIncomingBroadcastEnvelope(BroadcastWireEnvelope(heartbeat: hb, payload: nil), transport: "AppGroup备用")
            }
        }
        guard let payload = broadcastBridge.consumeLatestPayloadIfNewer(lastConsumedSeq: lastBroadcastSeq) else {
            return
        }
        let fallbackHB = BroadcastHeartbeat(
            sessionId: payload.sessionId,
            frameHeartbeat: payload.seq,
            timestampEpoch: payload.timestampEpoch,
            rawWidth: payload.imageWidth,
            rawHeight: payload.imageHeight,
            uprightWidth: payload.imageWidth,
            uprightHeight: payload.imageHeight,
            orientationRaw: 1,
            pixelFormatFourCC: "group",
            skipReason: nil,
            isBroadcastActive: true
        )
        handleIncomingBroadcastEnvelope(BroadcastWireEnvelope(heartbeat: fallbackHB, payload: payload), transport: "AppGroup备用")
    }

    func handleIncomingTCPFrame(_ incoming: BroadcastIncomingFrame, transport: String) {
        guard let jpegData = incoming.jpegData, !jpegData.isEmpty else {
            handleIncomingBroadcastEnvelope(incoming.envelope, transport: transport)
            return
        }

        let hb = incoming.envelope.heartbeat
        lastBroadcastTransportLabel = transport
        receivedBroadcastFrames = max(receivedBroadcastFrames + 1, hb.frameHeartbeat)
        isBroadcastExtensionActive = hb.isBroadcastActive
        lastBroadcastHeartbeatAt = Date(timeIntervalSince1970: hb.timestampEpoch)
        if hb.rawWidth > 0 && hb.rawHeight > 0 {
            lastBroadcastFrameResolution = "\(hb.rawWidth)×\(hb.rawHeight) → 正立 \(hb.uprightWidth)×\(hb.uprightHeight)"
        }
        if hb.pixelFormatFourCC != "none" {
            lastBroadcastPixelFormat = hb.pixelFormatFourCC
        }
        lastBroadcastOrientationRaw = hb.orientationRaw
        lastBroadcastSkipReason = hb.skipReason

        let resTag = hb.rawWidth > 0
            ? "\(hb.rawWidth)x\(hb.rawHeight)->\(hb.uprightWidth)x\(hb.uprightHeight),rot=\(hb.orientationRaw),\(hb.pixelFormatFourCC)"
            : "无帧"
        let stageNote = hb.visionSummary ?? "收到JPEG(\(jpegData.count)B)"
        appendBlackBoxLog("[\(transport)][\(hb.stage.rawValue)#\(hb.frameHeartbeat)] \(resTag) | \(stageNote)")

        pendingTCPVideoFrame = (frame: incoming, transport: transport)
        drainPendingTCPVideoFrameIfNeeded()
    }

    private func drainPendingTCPVideoFrameIfNeeded() {
        guard !isProcessingTCPVideoFrame,
              let next = pendingTCPVideoFrame else {
            return
        }
        pendingTCPVideoFrame = nil
        isProcessingTCPVideoFrame = true

        guard let recognizer else {
            isProcessingTCPVideoFrame = false
            appendBlackBoxLog("[错误] 主 App 视觉引擎未初始化，无法解码 TCP 图像帧")
            return
        }

        let jpegData = next.frame.jpegData ?? Data()
        let hb = next.frame.envelope.heartbeat
        let activeConfig = latestLoopbackConfigSnapshot()
        let prevBadges = boundPipeline?.activeOpponentBadges ?? (nil, nil)
        let prevTopBadge = boundPipeline?.activeTopOpponentBadge
        let isPure = boundPipeline?.isPureCounterActive ?? activeConfig.variant.isPureCounterOnly
        let ruleProfile = boundPipeline?.activeRuleProfile ?? GameRuleProfile.profile(for: activeConfig.variant)
        let resolvedROI = boundPipeline?.activeResolvedROI
        let roiProfile = resolvedROI?.profile ?? PlatformROIProfile.defaultProfile(for: activeConfig.platform)
        let roiSummary = resolvedROI?.diagnosticSummary

        replayKitVisionQueue.async { [weak self] in
            let decodeT0 = CFAbsoluteTimeGetCurrent()
            let decodedBGR = BGRImageBuffer.decode(imageData: jpegData)
            let decodeMs = (CFAbsoluteTimeGetCurrent() - decodeT0) * 1000.0

            guard let bgr = decodedBGR else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.appendBlackBoxLog("[错误] TCP JPEG(#\(hb.frameHeartbeat)) 解码失败 bytes=\(jpegData.count)")
                    self.isProcessingTCPVideoFrame = false
                    self.drainPendingTCPVideoFrameIfNeeded()
                }
                return
            }

            do {
                let report = try recognizer.buildReport(
                    from: bgr,
                    sourceLabel: "ReplayKit·TCP#\(hb.frameHeartbeat)",
                    skipCoreMLWhenBothBadgesMissing: false,
                    ruleProfile: ruleProfile,
                    roiProfile: roiProfile,
                    skipActionButtonsScan: isPure,
                    previousOpponentBadges: prevBadges,
                    previousTopBadge: prevTopBadge,
                    roiResolutionSummary: roiSummary
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.applyBroadcastRecognitionReport(
                        report,
                        decodeMs: decodeMs,
                        seq: hb.frameHeartbeat,
                        sessionId: hb.sessionId
                    )
                    self.isProcessingTCPVideoFrame = false
                    self.drainPendingTCPVideoFrameIfNeeded()
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.appendBlackBoxLog("[异常] 主 App 满血识图失败(#\(hb.frameHeartbeat)): \(error.localizedDescription)")
                    self.isProcessingTCPVideoFrame = false
                    self.drainPendingTCPVideoFrameIfNeeded()
                }
            }
        }
    }

    private func latestLoopbackConfigSnapshot() -> BroadcastSessionConfig {
        loopbackConfigLock.lock()
        let snap = latestLoopbackConfig
        loopbackConfigLock.unlock()
        return snap
    }

    private func applyBroadcastRecognitionReport(
        _ report: ScreenshotRecognitionReport,
        decodeMs: Double,
        seq: Int,
        sessionId: String
    ) {
        if !sessionId.isEmpty {
            lastBroadcastSessionId = sessionId
        }
        lastBroadcastSeq = max(lastBroadcastSeq, seq)

        let handCount = report.confirmedHandCards.count
        let oppLeft = report.leftRemainingCount.map(String.init) ?? "-"
        let oppTop = report.topRemainingCount.map(String.init) ?? "-"
        let oppRight = report.rightRemainingCount.map(String.init) ?? "-"
        let roiTag = report.roiResolutionSummary.map { " | ROI:\($0)" } ?? ""
        let tableDesc = report.tableCards.isEmpty ? report.tableStatus : report.tableCards.map(\.displayTitle).joined()
        let coreMLMsText = report.coreMLRescueElapsedMs.map { String(format: "%.1fms", $0) } ?? "未触发"
        let summaryLine = "手牌\(handCount)张 | 桌面:\(tableDesc)(\(report.tableCards.count)张, rows=\(report.detectedTableRows)) | 左\(oppLeft)/顶\(oppTop)/右\(oppRight) | 解码=\(String(format: "%.1f", decodeMs))ms, 识图=\(String(format: "%.1f", report.processingTimeMs))ms, CoreML识图耗时=\(coreMLMsText)\(roiTag)"
        lastBroadcastRecognitionSummary = summaryLine
        appendBlackBoxLog("[满血识图#\(seq)] \(summaryLine) \(report.visionSourceTag)")
        for rescueLog in report.badgeDeltaRescueLogs {
            appendBlackBoxLog(rescueLog)
        }

        guard let tracker = boundTracker,
              let pipeline = boundPipeline,
              let pip = boundPiP else {
            appendBlackBoxLog("[警告] 主 App 满血识图完成但 tracker/pipeline/pip 尚未绑定")
            return
        }

        previousReport = lastReport
        lastReport = report
        lastComparison = FrameComparisonEngine.compare(previous: previousReport, current: report)

        if pipeline.isPureCounterActive {
            let gameBadge = pipeline.activeCatalogEntry.shortDisplayTitle
            let pureOutcome = pipeline.pureCounter.processReport(report, receivedAt: report.recognizedAt)
            let pipResult = bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            statusMessage = "[ReplayKit·\(gameBadge)] 第\(pipeline.pureCounter.roundSequence)局 · \(pureOutcome.deductedSummary)（\(String(format: "%.1f", report.processingTimeMs)) ms）"
            appendBlackBoxLog("[PiP刷新·\(gameBadge)] \(pureOutcome.deductedSummary) (enqueued=\(pipResult.0))")
            return
        }

        let outcome = pipeline.processReport(
            report,
            tracker: tracker,
            sourceKind: .replayKitBroadcast,
            actorHint: nil,
            receivedAt: report.recognizedAt,
            decodeMs: decodeMs
        ) {
            self.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
        }
        lastOutcome = outcome
        let ms = String(format: "%.1f", outcome.diagnostic.totalMs)
        statusMessage = "[ReplayKit·斗地主] 第\(tracker.roundSequence)局 · \(outcome.decision.rawValue)：\(outcome.summary)（总 \(ms) ms）"
        appendBlackBoxLog("[PiP刷新·斗地主] \(outcome.decision.rawValue): \(outcome.summary) (\(ms)ms)")
    }

    func handleIncomingBroadcastEnvelope(_ envelope: BroadcastWireEnvelope, transport: String) {
        let hb = envelope.heartbeat
        lastBroadcastTransportLabel = transport
        receivedBroadcastFrames = max(receivedBroadcastFrames + 1, hb.frameHeartbeat)
        isBroadcastExtensionActive = hb.isBroadcastActive
        lastBroadcastHeartbeatAt = Date(timeIntervalSince1970: hb.timestampEpoch)
        if hb.rawWidth > 0 && hb.rawHeight > 0 {
            lastBroadcastFrameResolution = "\(hb.rawWidth)×\(hb.rawHeight) → 正立 \(hb.uprightWidth)×\(hb.uprightHeight)"
        }
        if hb.pixelFormatFourCC != "none" {
            lastBroadcastPixelFormat = hb.pixelFormatFourCC
        }
        lastBroadcastOrientationRaw = hb.orientationRaw
        lastBroadcastSkipReason = hb.skipReason

        let resTag = hb.rawWidth > 0
            ? "\(hb.rawWidth)x\(hb.rawHeight)->\(hb.uprightWidth)x\(hb.uprightHeight),rot=\(hb.orientationRaw),\(hb.pixelFormatFourCC)"
            : "无帧"
        let stageNote = hb.visionSummary ?? hb.skipReason ?? "正常"
        appendBlackBoxLog("[\(transport)][\(hb.stage.rawValue)#\(hb.frameHeartbeat)] \(resTag) | \(stageNote)")

        if envelope.payload == nil, let vSummary = hb.visionSummary, hb.stage == .visionResult {
            lastBroadcastRecognitionSummary = vSummary
        }

        guard let payload = envelope.payload else {
            return
        }
        if !payload.sessionId.isEmpty {
            let sameSession = (payload.sessionId == lastBroadcastSessionId)
            if sameSession && payload.seq <= lastBroadcastSeq {
                return
            }
            lastBroadcastSessionId = payload.sessionId
        } else if payload.seq <= lastBroadcastSeq {
            return
        }
        lastBroadcastSeq = payload.seq

        let report = payload.toScreenshotRecognitionReport()
        // 丢弃超过 20 秒的跨会话陈旧残留帧，防止冷启动误扣
        guard abs(Date().timeIntervalSince(report.recognizedAt)) <= 20.0 else {
            appendBlackBoxLog("[丢弃陈旧帧] seq=\(payload.seq) 超过 20s 窗口")
            return
        }

        let handCount = report.confirmedHandCards.count
        let oppLeft = report.leftRemainingCount.map(String.init) ?? "-"
        let oppRight = report.rightRemainingCount.map(String.init) ?? "-"
        let tableDesc = report.tableCards.isEmpty ? report.tableStatus : report.tableCards.map(\.displayTitle).joined()
        if let vSummary = hb.visionSummary, !vSummary.isEmpty {
            lastBroadcastRecognitionSummary = vSummary
        } else {
            lastBroadcastRecognitionSummary = "手牌\(handCount)张 | 桌面:\(tableDesc)(\(report.tableCards.count)张, rows=\(report.detectedTableRows)) | 左\(oppLeft)/右\(oppRight) (\(String(format: "%.1f", report.processingTimeMs))ms)"
        }

        guard let tracker = boundTracker,
              let pipeline = boundPipeline,
              let pip = boundPiP else {
            appendBlackBoxLog("[警告] 收到识图包但 tracker/pipeline/pip 尚未绑定")
            return
        }

        previousReport = lastReport
        lastReport = report
        lastComparison = FrameComparisonEngine.compare(previous: previousReport, current: report)

        if pipeline.isPureCounterActive {
            let gameBadge = pipeline.activeCatalogEntry.shortDisplayTitle
            let pureOutcome = pipeline.pureCounter.processReport(report, receivedAt: report.recognizedAt)
            let pipResult = bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            statusMessage = "[ReplayKit·\(gameBadge)] 第\(pipeline.pureCounter.roundSequence)局 · \(pureOutcome.deductedSummary)（\(String(format: "%.1f", report.processingTimeMs)) ms）"
            appendBlackBoxLog("[PiP刷新·\(gameBadge)] \(pureOutcome.deductedSummary) (enqueued=\(pipResult.0))")
            return
        }

        let outcome = pipeline.processReport(
            report,
            tracker: tracker,
            sourceKind: .replayKitBroadcast,
            actorHint: nil,
            receivedAt: report.recognizedAt,
            decodeMs: 0
        ) {
            self.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
        }
        lastOutcome = outcome
        let ms = String(format: "%.1f", outcome.diagnostic.totalMs)
        statusMessage = "[ReplayKit·斗地主] 第\(tracker.roundSequence)局 · \(outcome.decision.rawValue)：\(outcome.summary)（总 \(ms) ms）"
        appendBlackBoxLog("[PiP刷新·斗地主] \(outcome.decision.rawValue): \(outcome.summary) (\(ms)ms)")
    }

    func appendBlackBoxLog(_ message: String) {
        let ts = Self.blackBoxFormatter.string(from: Date())
        let line = "[\(ts)] \(message)"
        blackBoxLogs.append(line)
        if blackBoxLogs.count > Self.maxBlackBoxEntries {
            blackBoxLogs.removeFirst(blackBoxLogs.count - Self.maxBlackBoxEntries)
        }
    }

    func clearBlackBoxLogs() {
        blackBoxLogs.removeAll()
        appendBlackBoxLog("日志已清空；当前监听: \(loopbackServerStatus)")
    }

    var blackBoxLogExportText: String {
        blackBoxLogs.isEmpty ? "（暂无黑匣子日志记录）" : blackBoxLogs.joined(separator: "\n")
    }

    func buildReplayKitDiagnosticSummaryText() -> String {
        let hbStr = lastBroadcastHeartbeatAt?.formatted(date: .omitted, time: .standard) ?? "无"
        return [
            "=== ReplayKit 跨进程诊断摘要 (v2.1.6 Build 48) ===",
            "TCP 监听状态: \(loopbackServerStatus)",
            "App Group 状态: \(appGroupDiagnosticText)",
            "当前通道 / 扩展存活: \(lastBroadcastTransportLabel) / \(isBroadcastExtensionActive ? "推帧中" : "未推帧")",
            "扩展最近心跳: \(hbStr)",
            "收到扩展帧计数: \(receivedBroadcastFrames)",
            "最近帧分辨率与方向: \(lastBroadcastFrameResolution) (rot=\(lastBroadcastOrientationRaw), fmt=\(lastBroadcastPixelFormat))",
            "最近跳帧/拦截原因: \(lastBroadcastSkipReason ?? "无")",
            "最近一次识别结果: \(lastBroadcastRecognitionSummary)",
            "--- 黑匣子日志（最近 \(blackBoxLogs.count) 条）---",
            blackBoxLogExportText,
            "================================================",
        ].joined(separator: "\n")
    }

    @discardableResult
    func bindActivePiPSession(
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager
    ) -> (Bool, Double) {
        let pipCtx = pipeline.activePiPGameContext(tracker: tracker)
        if pipeline.isPureCounterActive {
            let pure = pipeline.pureCounter
            return pip.bindSession(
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
                playStyle: pipeline.douZeroPlayStyle,
                isHardFuse: false,
                alertBanner: pure.alertBanner,
                rightPlayConfirmationText: nil,
                gameVariant: pipeline.gameVariant,
                gameContext: pipCtx
            )
        }
        try? SessionPersistence.save(pipeline.makeCombinedSnapshot(tracker: tracker))
        return pip.bindSession(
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
            rightPlayConfirmationText: pipeline.pipRightPlayConfirmationText,
            gameVariant: .doudizhu,
            gameContext: pipCtx
        )
    }

    func toggleBackgroundScreenshotMonitor() {
        if screenshotMonitor.isMonitoring {
            stopBackgroundScreenshotMonitor()
        } else {
            startBackgroundScreenshotMonitor()
        }
    }

    func startBackgroundScreenshotMonitor() {
        guard !screenshotMonitor.isMonitoring else { return }
        screenshotMonitor.startMonitoring()
        statusMessage = "已开启后台系统截屏监听（授权全部照片后生效）"
    }

    func stopBackgroundScreenshotMonitor() {
        guard screenshotMonitor.isMonitoring else { return }
        screenshotMonitor.stopMonitoring()
        statusMessage = "已停止后台系统截屏自动监听"
    }

    func handleBackgroundHeartbeat() {
        consumeLatestBroadcastPayloadIfAvailable()
        guard let tracker = boundTracker,
              let pipeline = boundPipeline,
              let pip = boundPiP else { return }
        screenshotMonitor.pollLatestScreenshotIfNeeded()
        consumePendingInbox(tracker: tracker, pipeline: pipeline, pip: pip)
    }

    func loadMultiple(
        items: [PhotosPickerItem],
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager
    ) async {
        guard !items.isEmpty else { return }
        bindDependencies(tracker: tracker, pipeline: pipeline, pip: pip)
        let kind: CaptureSourceKind = items.count > 1 ? .offlineMultiFrameReplay : .manualScreenshotFallback
        for (idx, item) in items.enumerated() {
            let receivedAt = Date()
            let t0 = CFAbsoluteTimeGetCurrent()
            let label = items.count > 1 ? "离线复盘#\(idx + 1)" : "相册截图"
            do {
                if let data = try await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    let decodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    enqueueImage(
                        image,
                        sourceLabel: label,
                        sourceKind: kind,
                        receivedAt: receivedAt,
                        decodeMs: decodeMs,
                        openReviewSheetOnAmbiguous: items.count == 1
                    )
                } else {
                    let decodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    pipeline.recordExternalFailure(
                        receivedAt: receivedAt,
                        sourceLabel: label,
                        sourceKind: kind,
                        imageSize: "未知",
                        reason: "UIImage 解码失败（非有效图片数据）",
                        decodeMs: decodeMs,
                        tracker: tracker
                    )
                    statusMessage = "[\(label)] 图片解码失败（已记入诊断）"
                }
            } catch {
                let decodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                pipeline.recordExternalFailure(
                    receivedAt: receivedAt,
                    sourceLabel: label,
                    sourceKind: kind,
                    imageSize: "未知",
                    reason: "相册读取错误: \(error.localizedDescription)",
                    decodeMs: decodeMs,
                    tracker: tracker
                )
                statusMessage = "[\(label)] 读取失败: \(error.localizedDescription)"
            }
        }
    }

    func handleIncomingURL(
        _ url: URL,
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager
    ) {
        bindDependencies(tracker: tracker, pipeline: pipeline, pip: pip)
        let receivedAt = Date()
        let t0 = CFAbsoluteTimeGetCurrent()
        if url.isFileURL {
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                let decodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                enqueueImage(
                    image,
                    sourceLabel: url.lastPathComponent,
                    sourceKind: .manualScreenshotFallback,
                    receivedAt: receivedAt,
                    decodeMs: decodeMs,
                    openReviewSheetOnAmbiguous: true
                )
            } else {
                pipeline.recordExternalFailure(
                    receivedAt: receivedAt,
                    sourceLabel: url.lastPathComponent,
                    sourceKind: .manualScreenshotFallback,
                    imageSize: "未知",
                    reason: "传入文件无法解码为图片",
                    tracker: tracker
                )
            }
            return
        }
        if url.scheme == "doudizhucounter" {
            consumePendingInbox(tracker: tracker, pipeline: pipeline, pip: pip)
        }
    }

    func consumePendingInbox(
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager
    ) {
        bindDependencies(tracker: tracker, pipeline: pipeline, pip: pip)
        guard !isDrainingInbox,
              let inbox = Self.inboxDirectoryURL,
              let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else {
            return
        }
        let sorted = files.sorted { $0.lastPathComponent < $1.lastPathComponent }

        for file in sorted where file.lastPathComponent.hasPrefix("cmd_") {
            let name = file.lastPathComponent
            try? FileManager.default.removeItem(at: file)
            if name == "cmd_toggle_pause.txt" {
                let nextPaused = !pipeline.isPaused
                pipeline.setPaused(nextPaused)
                pip.setProcessingPaused(nextPaused, counts: tracker.activeDisplayCounts, roundSequence: tracker.roundSequence, viewMode: tracker.viewMode, hasSelfHand: tracker.hasSelfHand)
                statusMessage = nextPaused ? "快捷指令：已暂停处理（牌库保持不变）" : "快捷指令：已恢复处理"
            } else if name == "cmd_reset_deck.txt" {
                pipeline.resetUnifiedRound(tracker: tracker, reason: "快捷指令重置")
                if !pipeline.gameVariant.isPureCounterOnly {
                    SessionPersistence.clear()
                }
                _ = bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                let label = pipeline.gameVariant.isPureCounterOnly
                    ? "\(pipeline.gameVariant.shortBadgeTitle)\(pipeline.activeRuleProfile.totalCards)张"
                    : "标准 54 张"
                statusMessage = "快捷指令：已重置为第 \(pipeline.activeDisplayRoundSequence(tracker: tracker)) 局\(label)"
            }
        }

        let imageFiles = sorted.filter { !$0.lastPathComponent.hasPrefix("cmd_") }
        guard !imageFiles.isEmpty else { return }

        isDrainingInbox = true
        defer { isDrainingInbox = false }
        for file in imageFiles {
            let receivedAt = Date()
            let t0 = CFAbsoluteTimeGetCurrent()
            let label = "快捷指令:\(file.lastPathComponent)"
            guard let data = try? Data(contentsOf: file),
                  let image = UIImage(data: data) else {
                try? FileManager.default.removeItem(at: file)
                pipeline.recordExternalFailure(
                    receivedAt: receivedAt,
                    sourceLabel: label,
                    sourceKind: .shortcutsBackTap,
                    imageSize: "未知",
                    reason: "快捷指令收件箱文件解码失败",
                    tracker: tracker
                )
                continue
            }
            let decodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            try? FileManager.default.removeItem(at: file)
            enqueueImage(
                image,
                sourceLabel: label,
                sourceKind: .shortcutsBackTap,
                receivedAt: receivedAt,
                decodeMs: decodeMs,
                openReviewSheetOnAmbiguous: false
            )
        }
    }

    func enqueueImage(
        _ image: UIImage,
        sourceLabel: String,
        sourceKind: CaptureSourceKind,
        receivedAt: Date = Date(),
        decodeMs: Double = 0,
        openReviewSheetOnAmbiguous: Bool = false
    ) {
        imageQueue.append(
            QueuedImageTask(
                image: image,
                sourceLabel: sourceLabel,
                sourceKind: sourceKind,
                receivedAt: receivedAt,
                decodeMs: decodeMs,
                openReviewSheetOnAmbiguous: openReviewSheetOnAmbiguous
            )
        )
        pendingQueueCount = imageQueue.count
        drainQueueIfNeeded()
    }

    private func drainQueueIfNeeded() {
        guard !isDrainingQueue else { return }
        isDrainingQueue = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isDrainingQueue = false
                self.pendingQueueCount = self.imageQueue.count
            }
            while !self.imageQueue.isEmpty {
                let task = self.imageQueue.removeFirst()
                self.pendingQueueCount = self.imageQueue.count
                await self.processQueuedTask(task)
            }
        }
    }

    private func processQueuedTask(_ task: QueuedImageTask) async {
        guard let tracker = boundTracker,
              let pipeline = boundPipeline,
              let pip = boundPiP else { return }

        lastImportedImage = task.image
        let pxW = Int((task.image.size.width * task.image.scale).rounded())
        let pxH = Int((task.image.size.height * task.image.scale).rounded())
        let sizeStr = "\(pxW)×\(pxH)"

        guard let recognizer else {
            pipeline.recordExternalFailure(
                receivedAt: task.receivedAt,
                sourceLabel: task.sourceLabel,
                sourceKind: task.sourceKind,
                imageSize: sizeStr,
                reason: "未能加载 known_layout_v1 模板资源",
                decodeMs: task.decodeMs,
                tracker: tracker
            )
            statusMessage = "未能加载 known_layout_v1 模板资源"
            return
        }

        do {
            let prevBadges = pipeline.activeOpponentBadges
            let prevTopBadge = pipeline.activeTopOpponentBadge
            let resolvedROI = pipeline.activeResolvedROI
            let report: ScreenshotRecognitionReport
            if pipeline.isPureCounterActive {
                guard let buffer = BGRImageBuffer.from(uiImage: task.image) else {
                    throw NSError(
                        domain: "KnownLayoutCardRecognizer",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "无法将截图解码为像素缓冲"]
                    )
                }
                report = try recognizer.buildReport(
                    from: buffer,
                    sourceLabel: task.sourceLabel,
                    ruleProfile: pipeline.activeRuleProfile,
                    roiProfile: resolvedROI.profile,
                    skipActionButtonsScan: true,
                    previousOpponentBadges: prevBadges,
                    previousTopBadge: prevTopBadge,
                    roiResolutionSummary: resolvedROI.diagnosticSummary
                )
            } else if let buffer = BGRImageBuffer.from(uiImage: task.image) {
                report = try recognizer.buildReport(
                    from: buffer,
                    sourceLabel: task.sourceLabel,
                    ruleProfile: .profile(for: .doudizhu),
                    roiProfile: resolvedROI.profile,
                    skipActionButtonsScan: false,
                    previousOpponentBadges: prevBadges,
                    previousTopBadge: prevTopBadge,
                    roiResolutionSummary: resolvedROI.diagnosticSummary
                )
            } else {
                report = try await recognizer.recognize(image: task.image, sourceLabel: task.sourceLabel)
            }
            previousReport = lastReport
            lastReport = report
            lastComparison = FrameComparisonEngine.compare(previous: previousReport, current: report)

            if pipeline.isPureCounterActive {
                let gameBadge = pipeline.activeCatalogEntry.shortDisplayTitle
                let pureOutcome = pipeline.pureCounter.processReport(report, receivedAt: task.receivedAt)
                _ = bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
                let ms = String(format: "%.1f", report.processingTimeMs)
                statusMessage = "[\(task.sourceKind.rawValue)·\(gameBadge)] 第\(pipeline.pureCounter.roundSequence)局 · \(pureOutcome.deductedSummary)（纯记牌 \(ms) ms）"
                return
            }

            let outcome = pipeline.processReport(
                report,
                tracker: tracker,
                sourceKind: task.sourceKind,
                actorHint: nil,
                receivedAt: task.receivedAt,
                decodeMs: task.decodeMs
            ) {
                self.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            }
            lastOutcome = outcome
            let ms = String(format: "%.1f", outcome.diagnostic.totalMs)
            statusMessage = "[\(task.sourceKind.rawValue)] 第\(tracker.roundSequence)局 · \(outcome.decision.rawValue)：\(outcome.summary)（总 \(ms) ms）"
            if task.openReviewSheetOnAmbiguous && (outcome.decision == .manualReviewRequired || outcome.decision == .anomalyRejected) {
                presentReviewSheet = true
            }
        } catch {
            pipeline.recordExternalFailure(
                receivedAt: task.receivedAt,
                sourceLabel: task.sourceLabel,
                sourceKind: task.sourceKind,
                imageSize: sizeStr,
                reason: error.localizedDescription,
                decodeMs: task.decodeMs,
                tracker: tracker
            )
            statusMessage = "[\(task.sourceLabel)] 拦截：\(error.localizedDescription)"
        }
    }

    func recordAppIntentOutcome(_ outcome: AutoFrameOutcome) {
        previousReport = lastReport
        lastReport = outcome.report
        lastComparison = outcome.comparison
        lastOutcome = outcome
        let ms = String(format: "%.1f", outcome.diagnostic.totalMs)
        statusMessage = "[快捷指令] 第\(outcome.diagnostic.roundSequence)局 · \(outcome.decision.rawValue)：\(outcome.summary)（总 \(ms) ms）"
    }
}
#endif
