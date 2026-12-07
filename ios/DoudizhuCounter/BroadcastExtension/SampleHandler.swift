//
// SampleHandler.swift
// BroadcastUploadExtension (v2.1.0 - ReplayKit 扩展内轻量纯 Swift 模板识图，严禁加载 CoreML，内存远低于 50MB)
//
import CoreMedia
import CoreVideo
import Foundation
import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
    private let stateLock = NSLock()
    private var isProcessingFrame = false
    private var lastProcessedTime: CFTimeInterval = 0
    private var recognizer: KnownLayoutCardRecognizer?
    private let bridge = SharedBroadcastBridge()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        super.broadcastStarted(withSetupInfo: setupInfo)
        stateLock.lock()
        lastProcessedTime = 0
        isProcessingFrame = false
        if recognizer == nil {
            recognizer = try? KnownLayoutCardRecognizer(bundle: .main)
        }
        stateLock.unlock()

        var config = bridge.readConfig()
        config.isActive = true
        bridge.writeConfig(config)
    }

    override func broadcastPaused() {
        super.broadcastPaused()
    }

    override func broadcastResumed() {
        super.broadcastResumed()
    }

    override func broadcastFinished() {
        super.broadcastFinished()
        var config = bridge.readConfig()
        config.isActive = false
        bridge.writeConfig(config)

        stateLock.lock()
        recognizer = nil
        isProcessingFrame = false
        stateLock.unlock()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let config = bridge.readConfig()
        let clampedFPS = min(4.0, max(2.0, config.targetFPS))
        let minInterval = 1.0 / clampedFPS
        let now = CFAbsoluteTimeGetCurrent()

        stateLock.lock()
        if isProcessingFrame || (now - lastProcessedTime) < minInterval {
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

        guard let activeRecognizer else { return }
        let ruleProfile = GameRuleProfile.profile(for: config.variant)
        let roiProfile = PlatformROIProfile.defaultProfile(for: config.platform)

        autoreleasepool {
            guard let rawBGR = BGRImageBuffer.from(pixelBuffer: pixelBuffer),
                  rawBGR.isCompatibleLayout else {
                return
            }
            guard let report = try? activeRecognizer.buildReport(
                from: rawBGR,
                sourceLabel: "ReplayKit扩展",
                skipCoreMLWhenBothBadgesMissing: true,
                ruleProfile: ruleProfile,
                roiProfile: roiProfile,
                skipActionButtonsScan: config.variant.isPureCounterOnly
            ) else {
                return
            }
            bridge.nextSequenceAndPublishPayload { seq in
                BroadcastRecognitionPayload.from(
                    report: report,
                    seq: seq,
                    variant: config.variant,
                    platform: config.platform
                )
            }
        }
    }
}
