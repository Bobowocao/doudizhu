//
// SampleHandler.swift
// BroadcastUploadExtension (v2.1.1 - ReplayKit 扩展内轻量纯 Swift 模板识图 + 127.0.0.1 本地回环主通道)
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
            skipReason: "扩展已启动，正在探测 127.0.0.1 主App通道",
            isBroadcastActive: true
        )
        bridge.writeHeartbeat(startHeartbeat)
        let envelope = BroadcastWireEnvelope(heartbeat: startHeartbeat, payload: nil)
        loopbackClient.sendWithRetries(
            envelope: envelope,
            maxAttempts: 3,
            timeoutInterval: 1.0,
            retryDelaySeconds: 0.25
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let remoteConfig):
                self.updateCachedConfig(remoteConfig)
            case .failure(let error):
                self.stateLock.lock()
                let alreadyFinished = self.isBroadcastFinished
                let currentSid = self.sessionId
                self.stateLock.unlock()
                guard !alreadyFinished, currentSid == newSessionId else { return }
                let nsErr = error as NSError
                let diagError = NSError(
                    domain: nsErr.domain,
                    code: nsErr.code,
                    userInfo: [
                        NSLocalizedDescriptionKey: "录屏扩展连接主 App 失败 (code=\(nsErr.code), domain=\(nsErr.domain))。\n请先打开主 App 保持后台画中画/监听运行后再开录屏。\n\(nsErr.localizedDescription)"
                    ]
                )
                self.finishBroadcastWithError(diagError)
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
            isBroadcastActive: false
        )
        bridge.writeHeartbeat(stopHeartbeat)
        loopbackClient.send(envelope: BroadcastWireEnvelope(heartbeat: stopHeartbeat, payload: nil), allowDropWhenBusy: false, timeoutInterval: 0.5)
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
        if let groupCfg = bridge.readConfig() {
            cachedConfig = groupCfg
        }
        let activeConfig = cachedConfig
        let clampedFPS = min(4.0, max(2.0, activeConfig.targetFPS))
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

        // 布局预检：若用户尚停留在竖屏界面或尺寸比例非微乐横屏，仍上报心跳诊断但不做无效大图解码
        guard BGRImageBuffer.isCompatibleUprightDimensions(width: upW, height: upH) else {
            let skipMsg = upW < upH
                ? "竖屏画面(\(upW)x\(upH), rot=\(orientationRaw))等待横屏"
                : "比例不兼容(\(upW)x\(upH), rot=\(orientationRaw))"
            let hb = BroadcastHeartbeat(
                sessionId: sid,
                frameHeartbeat: hbSeq,
                rawWidth: rawW,
                rawHeight: rawH,
                uprightWidth: upW,
                uprightHeight: upH,
                orientationRaw: orientationRaw,
                pixelFormatFourCC: fourCC,
                skipReason: skipMsg,
                isBroadcastActive: true
            )
            sendEnvelope(BroadcastWireEnvelope(heartbeat: hb, payload: nil))
            return
        }

        guard let activeRecognizer else {
            let hb = BroadcastHeartbeat(
                sessionId: sid,
                frameHeartbeat: hbSeq,
                rawWidth: rawW,
                rawHeight: rawH,
                uprightWidth: upW,
                uprightHeight: upH,
                orientationRaw: orientationRaw,
                pixelFormatFourCC: fourCC,
                skipReason: "扩展模板库 known_layout_v1.bin 加载失败",
                isBroadcastActive: true
            )
            sendEnvelope(BroadcastWireEnvelope(heartbeat: hb, payload: nil))
            return
        }

        let ruleProfile = GameRuleProfile.profile(for: activeConfig.variant)
        let roiProfile = PlatformROIProfile.defaultProfile(for: activeConfig.platform)

        autoreleasepool {
            guard let rawBGR = BGRImageBuffer.from(
                pixelBuffer: pixelBuffer,
                orientation: orientationRaw,
                scaleToCalibrated: true
            ) else {
                let hb = BroadcastHeartbeat(
                    sessionId: sid,
                    frameHeartbeat: hbSeq,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    uprightWidth: upW,
                    uprightHeight: upH,
                    orientationRaw: orientationRaw,
                    pixelFormatFourCC: fourCC,
                    skipReason: "像素格式不支持(\(fourCC))",
                    isBroadcastActive: true
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: hb, payload: nil))
                return
            }

            do {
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

                let payload = BroadcastRecognitionPayload.from(
                    report: report,
                    seq: nextPayloadSeq,
                    sessionId: sid,
                    variant: activeConfig.variant,
                    platform: activeConfig.platform
                )
                let hb = BroadcastHeartbeat(
                    sessionId: sid,
                    frameHeartbeat: hbSeq,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    uprightWidth: upW,
                    uprightHeight: upH,
                    orientationRaw: orientationRaw,
                    pixelFormatFourCC: fourCC,
                    skipReason: nil,
                    isBroadcastActive: true
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: hb, payload: payload))
            } catch {
                let hb = BroadcastHeartbeat(
                    sessionId: sid,
                    frameHeartbeat: hbSeq,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    uprightWidth: upW,
                    uprightHeight: upH,
                    orientationRaw: orientationRaw,
                    pixelFormatFourCC: fourCC,
                    skipReason: "识图异常: \(error.localizedDescription)",
                    isBroadcastActive: true
                )
                sendEnvelope(BroadcastWireEnvelope(heartbeat: hb, payload: nil))
            }
        }
    }

    private func sendEnvelope(_ envelope: BroadcastWireEnvelope) {
        bridge.writeHeartbeat(envelope.heartbeat)
        if let payload = envelope.payload {
            bridge.publishPayload(payload)
        }
        loopbackClient.send(envelope: envelope, allowDropWhenBusy: true) { [weak self] result in
            if case .success(let remoteConfig) = result {
                self?.updateCachedConfig(remoteConfig)
            }
        }
    }

    private func updateCachedConfig(_ config: BroadcastSessionConfig) {
        stateLock.lock()
        cachedConfig = config
        stateLock.unlock()
    }
}
