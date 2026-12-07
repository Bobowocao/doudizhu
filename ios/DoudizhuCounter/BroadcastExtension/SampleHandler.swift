//
// SampleHandler.swift
// BroadcastUploadExtension (v2.1.6 Build 48 - 零识图 2 FPS JPEG 采集 + POSIX TCP 127.0.0.1:18999 推帧)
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
    private var consecutiveSendFailures: Int = 0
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
        consecutiveSendFailures = 0
        lastProcessedTime = 0
        isProcessingFrame = false
        isBroadcastFinished = false
        if let groupCfg = bridge.readConfig() {
            cachedConfig = groupCfg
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
            skipReason: "扩展已启动(零识图极低内存)，POSIX TCP(127.0.0.1:18999)首包握手中",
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
        loopbackClient.send(
            envelope: BroadcastWireEnvelope(heartbeat: stopHeartbeat, payload: nil),
            jpegData: nil,
            timeoutInterval: 0.3
        ) { [weak self] _ in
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
        stateLock.unlock()

        defer {
            stateLock.lock()
            isProcessingFrame = false
            stateLock.unlock()
        }

        // 竖屏或非兼容比例帧：仅发轻量 TCP 心跳包，避免无谓 JPEG 编码
        let isLandscapeCompatible = BGRImageBuffer.isCompatibleUprightDimensions(width: upW, height: upH)
        guard isLandscapeCompatible else {
            let skipText = upW < upH
                ? "竖屏画面(\(upW)x\(upH), rot=\(orientationRaw))等待横屏"
                : "比例不兼容(\(upW)x\(upH), rot=\(orientationRaw))"
            let preHeartbeat = BroadcastHeartbeat(
                sessionId: sid,
                frameHeartbeat: hbSeq,
                rawWidth: rawW,
                rawHeight: rawH,
                uprightWidth: upW,
                uprightHeight: upH,
                orientationRaw: orientationRaw,
                pixelFormatFourCC: fourCC,
                skipReason: skipText,
                isBroadcastActive: true,
                stage: .preVisionHeartbeat,
                visionSummary: nil
            )
            sendEnvelope(BroadcastWireEnvelope(heartbeat: preHeartbeat, payload: nil), jpegData: nil, sessionId: sid)
            return
        }

        let roiProfile = PlatformROIProfile.defaultProfile(for: activeConfig.platform)

        // 横屏兼容帧：零识图直接转正立原生尺寸并编码 JPEG (quality=0.85) 通过 POSIX TCP 推往主 App
        autoreleasepool {
            let t0 = CFAbsoluteTimeGetCurrent()
            guard let rawBGR = BGRImageBuffer.from(
                pixelBuffer: pixelBuffer,
                orientation: orientationRaw,
                scaleToCalibrated: false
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
                    stage: .preVisionHeartbeat,
                    visionSummary: failSummary
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: failHB, payload: nil), jpegData: nil, sessionId: sid)
                return
            }

            let health = rawBGR.computeHealthMetrics(
                handRect: roiProfile.resolvedHandRect(width: rawBGR.width, height: rawBGR.height),
                topRect: roiProfile.resolvedSettlementRect(width: rawBGR.width, height: rawBGR.height)
            )
            guard let jpegData = rawBGR.encodeJPEG(quality: 0.85) else {
                let encodeErrSummary = "JPEG 编码失败(\(rawBGR.width)x\(rawBGR.height))"
                let failHB = BroadcastHeartbeat(
                    sessionId: sid,
                    frameHeartbeat: hbSeq,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    uprightWidth: upW,
                    uprightHeight: upH,
                    orientationRaw: orientationRaw,
                    pixelFormatFourCC: fourCC,
                    skipReason: encodeErrSummary,
                    isBroadcastActive: true,
                    stage: .preVisionHeartbeat,
                    visionSummary: encodeErrSummary
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: failHB, payload: nil), jpegData: nil, sessionId: sid)
                return
            }

            let encodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let kb = Double(jpegData.count) / 1024.0
            let frameSummary = String(
                format: "TCP推图(%.1fKB, 耗时=%.1fms, 模式=%@/%@) | %@",
                kb,
                encodeMs,
                activeConfig.variant.shortBadgeTitle,
                activeConfig.platform.shortLabel,
                health.summaryText
            )
            let frameHB = BroadcastHeartbeat(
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
                stage: .videoFrame,
                visionSummary: frameSummary
            )
            sendEnvelope(BroadcastWireEnvelope(heartbeat: frameHB, payload: nil), jpegData: jpegData, sessionId: sid)
        }
    }

    private func sendEnvelope(_ envelope: BroadcastWireEnvelope, jpegData: Data?, sessionId expectedSid: String) {
        bridge.writeHeartbeat(envelope.heartbeat)
        loopbackClient.send(envelope: envelope, jpegData: jpegData, timeoutInterval: 0.3) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.stateLock.lock()
                self.consecutiveSendFailures = 0
                self.stateLock.unlock()
            case .failure(let error):
                self.stateLock.lock()
                self.consecutiveSendFailures += 1
                let streak = self.consecutiveSendFailures
                self.stateLock.unlock()
                if streak >= 3 {
                    self.reportFailureAndFinishBroadcast(
                        error: error,
                        title: "TCP(127.0.0.1:18999) 连续推帧失败(\(streak)次)",
                        sessionId: expectedSid
                    )
                }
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
