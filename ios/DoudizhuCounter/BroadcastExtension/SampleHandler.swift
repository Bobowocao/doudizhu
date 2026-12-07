//
// SampleHandler.swift
// BroadcastUploadExtension (v2.1.3 - IPv4 UDP 127.0.0.1:18999 先发心跳再识图 + 异常强弹窗诊断)
//
import CoreMedia
import CoreVideo
import Foundation
import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
    private let stateLock = NSLock()
    private var isProcessingFrame = false
    private var isBroadcastFinished = false
    private var lastProcessedTime: CFTimeInterval = 0
    private var sessionId: String = UUID().uuidString
    private var frameHeartbeat: Int = 0
    private var payloadSeq: Int = 0
    private var recognizer: KnownLayoutCardRecognizer?
    private var cachedConfig: BroadcastSessionConfig = BroadcastSessionConfig()

    private let bridge = SharedBroadcastBridge()
    private let loopbackClient = LocalBroadcastLoopbackClient()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        SharedBroadcastBridge.postDarwinProbe(SharedBroadcastBridge.darwinExtStartedName)
        super.broadcastStarted(withSetupInfo: setupInfo)
        let newSessionId = UUID().uuidString
        stateLock.lock()
        sessionId = newSessionId
        frameHeartbeat = 0
        payloadSeq = 0
        lastProcessedTime = 0
        isProcessingFrame = false
        isBroadcastFinished = false
        if let groupCfg = bridge.readConfig() {
            cachedConfig = groupCfg
        }
        if recognizer == nil {
            recognizer = try? KnownLayoutCardRecognizer(bundle: .main)
        }
        stateLock.unlock()

        loopbackClient.onConfigUpdated = { [weak self] cfg in
            self?.updateCachedConfig(cfg)
        }

        if var groupCfg = bridge.readConfig() {
            groupCfg.isActive = true
            bridge.writeConfig(groupCfg)
        }

        let startHeartbeat = BroadcastHeartbeat(
            sessionId: newSessionId,
            frameHeartbeat: 0,
            rawWidth: 0,
            rawHeight: 0,
            uprightWidth: 0,
            uprightHeight: 0,
            orientationRaw: 1,
            pixelFormatFourCC: "none",
            skipReason: "扩展已启动，UDP(127.0.0.1:18999)首包握手中",
            isBroadcastActive: true,
            stage: .startupProbe,
            visionSummary: nil
        )
        bridge.writeHeartbeat(startHeartbeat)
        let envelope = BroadcastWireEnvelope(heartbeat: startHeartbeat, payload: nil)
        loopbackClient.sendStartupProbeWithRetries(
            envelope: envelope,
            maxAttempts: 3,
            timeoutInterval: 0.6,
            retryDelaySeconds: 0.2
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let remoteConfig):
                self.updateCachedConfig(remoteConfig)
            case .failure(let error):
                self.reportFailureAndFinishBroadcast(
                    error: error,
                    title: "ReplayKit 扩展启动包连接主 App 失败",
                    sessionId: newSessionId
                )
            }
        }
    }

    override func broadcastPaused() {
        super.broadcastPaused()
    }

    override func broadcastResumed() {
        super.broadcastResumed()
    }

    override func broadcastFinished() {
        super.broadcastFinished()
        if var groupCfg = bridge.readConfig() {
            groupCfg.isActive = false
            bridge.writeConfig(groupCfg)
        }

        stateLock.lock()
        isBroadcastFinished = true
        let sid = sessionId
        let hbCount = frameHeartbeat
        recognizer = nil
        isProcessingFrame = false
        stateLock.unlock()

        let stopHeartbeat = BroadcastHeartbeat(
            sessionId: sid,
            frameHeartbeat: hbCount,
            rawWidth: 0,
            rawHeight: 0,
            uprightWidth: 0,
            uprightHeight: 0,
            orientationRaw: 1,
            pixelFormatFourCC: "none",
            skipReason: "录屏已停止",
            isBroadcastActive: false,
            stage: .stopped,
            visionSummary: nil
        )
        bridge.writeHeartbeat(stopHeartbeat)
        loopbackClient.send(envelope: BroadcastWireEnvelope(heartbeat: stopHeartbeat, payload: nil)) { [weak self] _ in
            self?.loopbackClient.close()
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let orientationNumber = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber
        let orientationRaw = orientationNumber?.uint32Value ?? 1
        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        let (upW, upH) = BGRImageBuffer.uprightDimensions(width: rawW, height: rawH, orientation: orientationRaw)
        let fourCC = BGRImageBuffer.fourCCString(for: CVPixelBufferGetPixelFormatType(pixelBuffer))

        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        frameHeartbeat += 1
        let hbSeq = frameHeartbeat
        let sid = sessionId
        if hbSeq == 1 {
            SharedBroadcastBridge.postDarwinProbe(SharedBroadcastBridge.darwinExtFrameName)
        }
        if let groupCfg = bridge.readConfig() {
            cachedConfig = groupCfg
        }
        let activeConfig = cachedConfig
        let clampedFPS = min(4.0, max(1.0, activeConfig.targetFPS))
        let minInterval = 1.0 / clampedFPS
        if isProcessingFrame || (hbSeq > 1 && (now - lastProcessedTime) < minInterval) {
            stateLock.unlock()
            return
        }
        isProcessingFrame = true
        lastProcessedTime = now
        if recognizer == nil {
            recognizer = try? KnownLayoutCardRecognizer(bundle: .main)
        }
        let activeRecognizer = recognizer
        stateLock.unlock()

        defer {
            stateLock.lock()
            isProcessingFrame = false
            stateLock.unlock()
        }

        // 第一步（先发心跳）：无论当前帧是否兼容、尚未跑识图前，先发一条轻量 UDP 心跳给主 App
        let preCompatible = BGRImageBuffer.isCompatibleUprightDimensions(width: upW, height: upH)
        let preSkipReason: String? = preCompatible
            ? nil
            : (upW < upH
                ? "竖屏画面(\(upW)x\(upH), rot=\(orientationRaw))等待横屏"
                : "比例不兼容(\(upW)x\(upH), rot=\(orientationRaw))")

        let preHeartbeat = BroadcastHeartbeat(
            sessionId: sid,
            frameHeartbeat: hbSeq,
            rawWidth: rawW,
            rawHeight: rawH,
            uprightWidth: upW,
            uprightHeight: upH,
            orientationRaw: orientationRaw,
            pixelFormatFourCC: fourCC,
            skipReason: preSkipReason,
            isBroadcastActive: true,
            stage: .preVisionHeartbeat,
            visionSummary: preCompatible ? "准备识图(\(activeConfig.variant.shortBadgeTitle)/\(activeConfig.platform.shortLabel))" : nil
        )
        sendEnvelope(BroadcastWireEnvelope(heartbeat: preHeartbeat, payload: nil), sessionId: sid)

        guard preCompatible else {
            return
        }

        guard let activeRecognizer else {
            let err = NSError(
                domain: "BroadcastUploadExtension.Vision",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: "扩展模板库 known_layout_v1.bin 加载失败"]
            )
            reportFailureAndFinishBroadcast(error: err, title: "识图初始化失败", sessionId: sid)
            return
        }

        let ruleProfile = GameRuleProfile.profile(for: activeConfig.variant)
        let roiProfile = PlatformROIProfile.defaultProfile(for: activeConfig.platform)

        // 第二步（再跑识图）& 第三步（发识图结果包，含 0 张牌状态与耗时）
        autoreleasepool {
            guard let rawBGR = BGRImageBuffer.from(
                pixelBuffer: pixelBuffer,
                orientation: orientationRaw,
                scaleToCalibrated: true
            ) else {
                let failSummary = "像素转换失败(fmt=\(fourCC), \(rawW)x\(rawH)->\(upW)x\(upH))"
                let failHB = BroadcastHeartbeat(
                    sessionId: sid,
                    frameHeartbeat: hbSeq,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    uprightWidth: upW,
                    uprightHeight: upH,
                    orientationRaw: orientationRaw,
                    pixelFormatFourCC: fourCC,
                    skipReason: failSummary,
                    isBroadcastActive: true,
                    stage: .visionResult,
                    visionSummary: failSummary
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: failHB, payload: nil), sessionId: sid)
                return
            }

            do {
                let health = rawBGR.computeHealthMetrics(
                    handRect: roiProfile.resolvedHandRect(width: rawBGR.width, height: rawBGR.height),
                    topRect: roiProfile.resolvedSettlementRect(width: rawBGR.width, height: rawBGR.height)
                )
                let report = try activeRecognizer.buildReport(
                    from: rawBGR,
                    sourceLabel: "ReplayKit扩展",
                    skipCoreMLWhenBothBadgesMissing: true,
                    ruleProfile: ruleProfile,
                    roiProfile: roiProfile,
                    skipActionButtonsScan: activeConfig.variant.isPureCounterOnly
                )
                stateLock.lock()
                payloadSeq += 1
                let nextPayloadSeq = payloadSeq
                stateLock.unlock()

                let handCount = report.confirmedHandCards.count
                let leftStr = report.leftRemainingCount.map(String.init) ?? "-"
                let rightStr = report.rightRemainingCount.map(String.init) ?? "-"
                let resultSummary = "识图完成(\(String(format: "%.1f", report.processingTimeMs))ms): 手牌\(handCount)张, 桌面[\(report.tableStatus):\(report.tableCards.count)张], 左\(leftStr)/右\(rightStr) | \(health.summaryText)"

                let payload = BroadcastRecognitionPayload.from(
                    report: report,
                    seq: nextPayloadSeq,
                    sessionId: sid,
                    variant: activeConfig.variant,
                    platform: activeConfig.platform
                )
                let resultHB = BroadcastHeartbeat(
                    sessionId: sid,
                    frameHeartbeat: hbSeq,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    uprightWidth: upW,
                    uprightHeight: upH,
                    orientationRaw: orientationRaw,
                    pixelFormatFourCC: fourCC,
                    skipReason: nil,
                    isBroadcastActive: true,
                    stage: .visionResult,
                    visionSummary: resultSummary
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: resultHB, payload: payload), sessionId: sid)
            } catch {
                reportFailureAndFinishBroadcast(error: error, title: "扩展识图异常", sessionId: sid)
            }
        }
    }

    private func sendEnvelope(_ envelope: BroadcastWireEnvelope, sessionId expectedSid: String) {
        bridge.writeHeartbeat(envelope.heartbeat)
        if let payload = envelope.payload {
            bridge.publishPayload(payload)
        }
        loopbackClient.send(envelope: envelope) { [weak self] result in
            if case .failure(let error) = result {
                self?.reportFailureAndFinishBroadcast(
                    error: error,
                    title: "UDP(127.0.0.1:18999) 发送失败",
                    sessionId: expectedSid
                )
            }
        }
    }

    private func reportFailureAndFinishBroadcast(error: Error, title: String, sessionId expectedSid: String) {
        stateLock.lock()
        let alreadyFinished = isBroadcastFinished || (sessionId != expectedSid)
        if !alreadyFinished {
            isBroadcastFinished = true
        }
        stateLock.unlock()
        guard !alreadyFinished else { return }

        let nsErr = error as NSError
        let diagError = NSError(
            domain: nsErr.domain,
            code: nsErr.code,
            userInfo: [
                NSLocalizedDescriptionKey: "\(title) (errno/code=\(nsErr.code), domain=\(nsErr.domain))。\n请确认主 App 在前台/后台画中画保活状态。\n\(nsErr.localizedDescription)"
            ]
        )
        DispatchQueue.main.async {
            self.finishBroadcastWithError(diagError)
        }
    }

    private func updateCachedConfig(_ config: BroadcastSessionConfig) {
        stateLock.lock()
        cachedConfig = config
        stateLock.unlock()
    }
}
