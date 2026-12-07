import XCTest
@testable import DoudizhuCounterCore

@MainActor
private final class V210MockAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind]

    init(ports: [AudioOutputPortKind]) {
        self.currentOutputPorts = ports
    }
}

@MainActor
private final class V210MockSpeechSynthesizer: SpeechSynthesizing {
    private(set) var isSpeaking: Bool = false
    private(set) var spokenTexts: [String] = []

    func speak(text: String, rate: Float) {
        _ = rate
        isSpeaking = true
        spokenTexts.append(text)
    }

    func stopSpeakingImmediately() {
        isSpeaking = false
    }
}

final class V210MultiGameCounterTests: XCTestCase {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "com.doudizhucounter.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeReport(
        hand: [CardRank],
        leftBadge: Int? = nil,
        rightBadge: Int? = nil,
        plays: [TableSeatPlay] = [],
        tableStatus: String? = nil,
        fingerprint: String? = nil
    ) -> ScreenshotRecognitionReport {
        let resolvedStatus = tableStatus ?? (plays.isEmpty ? "empty" : "visible")
        let allTableCards = plays.flatMap(\.cards)
        let fp = fingerprint ?? plays.map { "\($0.seat.rawValue):\($0.cards.map(\.rawValue).joined(separator: ","))" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "v2.1.0-test",
            readings: hand.enumerated().map { idx, rank in
                RecognizedCardReading(
                    id: UUID(),
                    rank: rank,
                    count: 1,
                    box: IntRect(x: 120 + idx * 80, y: 740, width: 60, height: 90),
                    confidence: 0.98,
                    margin: 0.30,
                    gameRegion: .hand,
                    sourceLabel: "v2.1.0-sim",
                    recognizedAt: Date(),
                    status: .confirmed,
                    anomalyNote: nil
                )
            },
            handRanks: hand.map { Optional($0) },
            tableStatus: resolvedStatus,
            tableCards: allTableCards,
            tableBox: plays.first?.box,
            tableGuide: nil,
            tableFingerprint: fp.isEmpty ? nil : fp,
            tablePlays: plays,
            leftRemainingCount: leftBadge,
            rightRemainingCount: rightBadge,
            publicKittyDetected: [],
            normalized: true,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: "v2.1.0-sim",
            recognizedAt: Date(),
            processingTimeMs: 4.5,
            anomalyState: nil
        )
    }

    func testT1_GameVariantRulesAndPiPDisplayOrder() {
        let ddz = GameRuleProfile.profile(for: .doudizhu)
        let wk = GameRuleProfile.profile(for: .wakeng)
        let sd = GameRuleProfile.profile(for: .sandai)

        XCTAssertEqual(ddz.totalCards, 54)
        XCTAssertTrue(ddz.hasJokers)
        XCTAssertTrue(ddz.allowsAI)
        XCTAssertTrue(ddz.allowsVoice)
        XCTAssertEqual(ddz.displayRanks.count, 15)

        XCTAssertEqual(wk.totalCards, 52)
        XCTAssertFalse(wk.hasJokers)
        XCTAssertFalse(wk.allowsAI)
        XCTAssertFalse(wk.allowsVoice)
        XCTAssertEqual(wk.maxCount(for: .bigJoker), 0)
        XCTAssertEqual(wk.maxCount(for: .smallJoker), 0)
        XCTAssertEqual(wk.maxCount(for: .three), 4)
        XCTAssertEqual(wk.initialCountMap().values.reduce(0, +), 52)

        XCTAssertEqual(sd.totalCards, 51)
        XCTAssertFalse(sd.hasJokers)
        XCTAssertFalse(sd.allowsAI)
        XCTAssertFalse(sd.allowsVoice)
        XCTAssertEqual(sd.maxCount(for: .bigJoker), 0)
        XCTAssertEqual(sd.maxCount(for: .smallJoker), 0)
        XCTAssertEqual(sd.maxCount(for: .three), 3)
        XCTAssertEqual(sd.initialCountMap().values.reduce(0, +), 51)

        // 用户确认的陕西挖坑/三代 13 列头牌顺序：3 | 2 | A | K | Q | J | 10 | 9 | 8 | 7 | 6 | 5 | 4
        let expectedOrder: [CardRank] = [
            .three, .two, .ace, .king, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four,
        ]
        XCTAssertEqual(wk.displayRanks, expectedOrder)
        XCTAssertEqual(sd.displayRanks, expectedOrder)

        // 三代点 3 剩余满 3 张在进局阈值下高亮红色炸弹威胁；20 张阶段高亮关闭
        var sandaiLateCounts = sd.initialCountMap()
        sandaiLateCounts[.three] = 3
        sandaiLateCounts[.two] = 1
        for rank in CardRank.allCases where rank != .three && rank != .two {
            sandaiLateCounts[rank] = min(sandaiLateCounts[rank] ?? 0, 2)
        }
        XCTAssertEqual(
            PiPThreatStyleResolver.threatLevel(for: .three, counts: sandaiLateCounts, hasSelfHand: true, variant: .sandai),
            .fourBomb
        )

        XCTAssertEqual(
            PiPBoardHeaderFormatter.format(roundSequence: 2, landlordSeat: .unknown, totalRemaining: 32, isPaused: false, variant: .wakeng),
            "挖坑·第2局·余32"
        )
        XCTAssertEqual(
            PiPBoardHeaderFormatter.format(roundSequence: 5, landlordSeat: .unknown, totalRemaining: 28, isPaused: false, variant: .sandai),
            "三代·第5局·余28"
        )
    }

    @MainActor
    func testT2_WakengFullRoundBiddingLockAndKittyMerge() {
        let engine = PureCardCounterEngine(variant: .wakeng)
        let initial16: [CardRank] = [
            .four, .four, .five, .five, .six, .six, .seven, .seven,
            .eight, .nine, .ten, .jack, .queen, .king, .ace, .two,
        ]

        // 1. 首帧 16 张进入叫分锁定期，外余 52 - 16 = 36
        let f1 = engine.processReport(makeReport(hand: initial16, leftBadge: 16, rightBadge: 16))
        XCTAssertEqual(f1.phase, .bidding)
        XCTAssertEqual(engine.unknownOutsideHandTotal, 36)

        // 2. 叫分阶段气泡干扰（如上家显示“单3/单2”叫分气泡且角标仍 16/16），严禁误扣
        let biddingNoise = [TableSeatPlay(seat: .left, status: "visible", cards: [.three], box: IntRect(x: 420, y: 260, width: 80, height: 100), fingerprint: "bid-3", minConfidence: 0.9, minMargin: 0.2, isCoreMLRescued: false)]
        let f2 = engine.processReport(makeReport(hand: initial16, leftBadge: 16, rightBadge: 16, plays: biddingNoise))
        XCTAssertEqual(f2.phase, .bidding)
        XCTAssertEqual(engine.unknownOutsideHandTotal, 36)
        XCTAssertEqual(engine.opponentPlayedTotal, 0)

        // 3. 己方叫分拿到 4 张底牌（16 -> 20），平滑合入初始锚点且不触发换局，外余 32 张
        let kitty4: [CardRank] = [.three, .ace, .king, .four]
        let f3 = engine.processReport(makeReport(hand: initial16 + kitty4, leftBadge: 16, rightBadge: 16))
        XCTAssertTrue(f3.didMergeKitty)
        XCTAssertFalse(f3.didResetRound)
        XCTAssertEqual(f3.phase, .playing)
        XCTAssertEqual(engine.initialSelfHandTotal, 20)
        XCTAssertEqual(engine.unknownOutsideHandTotal, 32)
        XCTAssertEqual(engine.unknownOutsideHand[.four], 1) // 总4张 - 手中3张(.four) = 1

        // 4. 下家打出挖坑 4-5-6 顺子，外余 29 张且与角标 16+13=29 对账零误差
        let rightSeq = [
            TableSeatPlay(seat: .right, status: "visible", cards: [.four, .five, .six], box: IntRect(x: 1750, y: 260, width: 220, height: 110), fingerprint: "r-456", minConfidence: 0.95, minMargin: 0.25, isCoreMLRescued: false)
        ]
        let f4 = engine.processReport(makeReport(hand: initial16 + kitty4, leftBadge: 16, rightBadge: 13, plays: rightSeq))
        XCTAssertTrue(f4.didMutate)
        XCTAssertEqual(engine.unknownOutsideHandTotal, 29)
        XCTAssertEqual(engine.unknownOutsideHand[.four], 0)
        XCTAssertEqual(engine.missingDelta, 0)
        XCTAssertNil(engine.alertBanner)
    }

    @MainActor
    func testT3_SandaiFullRoundThreeCapAndNoBiddingLock() {
        let engine = PureCardCounterEngine(variant: .sandai)
        let hand17: [CardRank] = [
            .three, .three, .two, .ace, .ace, .king, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .four, .seven,
        ]

        // 1. 首帧 17 张无叫分锁，直接进入 .playing，外余 51 - 17 = 34，点数 3 外余 = 3 - 2 = 1
        let f1 = engine.processReport(makeReport(hand: hand17, leftBadge: nil, rightBadge: nil))
        XCTAssertEqual(f1.phase, .playing)
        XCTAssertEqual(engine.unknownOutsideHandTotal, 34)
        XCTAssertEqual(engine.unknownOutsideHand[.three], 1)

        // 2. 连续 2 帧无角标自动判定为无角标亲友房，绝不报假漏牌
        let f2 = engine.processReport(makeReport(hand: hand17, leftBadge: nil, rightBadge: nil))
        XCTAssertTrue(engine.isBadgeHiddenRoom)
        XCTAssertEqual(engine.missingDelta, 0)
        XCTAssertNil(engine.alertBanner)
        XCTAssertEqual(f2.phase, .playing)

        // 3. 左家打出三代自由三带两单（8-8-8-5-9）与幽灵大王干扰，大王应被过滤且点数8/5/9准确扣减
        let play = [
            TableSeatPlay(seat: .left, status: "visible", cards: [.eight, .eight, .eight, .five, .nine, .bigJoker], box: IntRect(x: 420, y: 260, width: 280, height: 110), fingerprint: "l-88859", minConfidence: 0.94, minMargin: 0.25, isCoreMLRescued: false)
        ]
        let f3 = engine.processReport(makeReport(hand: hand17, leftBadge: nil, rightBadge: nil, plays: play))
        XCTAssertTrue(f3.didMutate)
        XCTAssertEqual(engine.opponentPlayedCards[.eight], 3)
        XCTAssertEqual(engine.opponentPlayedCards[.five], 1)
        XCTAssertEqual(engine.opponentPlayedCards[.nine], 1)
        XCTAssertEqual(engine.opponentPlayedCards[.bigJoker] ?? 0, 0)
        XCTAssertEqual(engine.unknownOutsideHandTotal, 29)
        XCTAssertEqual(engine.unknownOutsideHand[.eight], 0)

        // 4. 再出 3 张点 3 也不应将总消费超出 3 张上限
        let extraThrees = [
            TableSeatPlay(seat: .right, status: "visible", cards: [.three, .three], box: IntRect(x: 1750, y: 260, width: 160, height: 110), fingerprint: "r-33", minConfidence: 0.95, minMargin: 0.25, isCoreMLRescued: false)
        ]
        _ = engine.processReport(makeReport(hand: hand17, leftBadge: nil, rightBadge: nil, plays: extraThrees))
        XCTAssertEqual(engine.opponentPlayedCards[.three], 1) // 3上限 - 手中2 = 最多1
        XCTAssertEqual(engine.unknownOutsideHand[.three], 0)
    }

    func testT4_PlatformROIProfileAndSharedBroadcastBridge() throws {
        let legacy = PlatformROIProfile.defaultProfile(for: .weileLegacyApp)
        XCTAssertEqual(legacy.resolvedHandRect(width: 2556, height: 1179), IntRect(x: 80, y: 622, width: 2420, height: 441))
        XCTAssertEqual(legacy.resolvedTableRect(width: 2556, height: 1179), IntRect(x: 350, y: 195, width: 1870, height: 423))
        XCTAssertEqual(legacy.resolvedLeftBadgeRect(width: 2556, height: 1179), IntRect(x: 305, y: 258, width: 70, height: 98))
        XCTAssertEqual(legacy.resolvedRightBadgeRect(width: 2556, height: 1179), IntRect(x: 2180, y: 258, width: 70, height: 98))

        let mini = PlatformROIProfile.defaultProfile(for: .weileMiniProgram)
        let jsonData = try mini.encodeJSON()
        let decoded = try PlatformROIProfile.decode(from: jsonData)
        XCTAssertEqual(decoded, mini)

        let defaults = makeIsolatedDefaults()
        let bridge = SharedBroadcastBridge(userDefaults: defaults)
        let cfg = BroadcastSessionConfig(variant: .sandai, platform: .weileMiniProgram, isActive: true, targetFPS: 3.5)
        bridge.writeConfig(cfg)
        XCTAssertEqual(bridge.readConfig(), cfg)

        let report = makeReport(hand: [.three, .two, .ace], leftBadge: 14, rightBadge: 17)
        bridge.nextSequenceAndPublishPayload { seq in
            BroadcastRecognitionPayload.from(report: report, seq: seq, variant: .sandai, platform: .weileMiniProgram)
        }
        let consumed = bridge.consumeLatestPayloadIfNewer(lastConsumedSeq: 0)
        XCTAssertNotNil(consumed)
        XCTAssertEqual(consumed?.seq, 1)
        XCTAssertEqual(consumed?.variantRaw, GameVariant.sandai.rawValue)
        XCTAssertEqual(consumed?.platformRaw, PlatformPreset.weileMiniProgram.rawValue)
        XCTAssertNil(bridge.consumeLatestPayloadIfNewer(lastConsumedSeq: 1))
    }

    @MainActor
    func testT5_DoudizhuZeroRegressionAndPureCounterIsolation() {
        let defaults = makeIsolatedDefaults()
        let voice = VoiceAdvisorEngine(
            routeInspector: V210MockAudioRouteInspector(ports: [.builtInSpeaker]),
            synthesizer: V210MockSpeechSynthesizer()
        )
        let pipeline = AutoFramePipeline(
            traceLogURL: nil,
            preferencesDefaults: defaults,
            voiceAdvisor: voice
        )
        let tracker = GameTrackerState()

        // 默认外放静音锁严格生效，防止未戴耳机泄密；关闭锁才放行
        XCTAssertTrue(pipeline.isSpeakerMuteLockEnabled)
        XCTAssertTrue(voice.isSpeakerMuteLockEnabled)
        let rec = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: "三带一",
            winProbability: 0.72,
            style: .balanced,
            engineBadge: "WP+ResNet",
            candidateMovesCount: 3,
            recommendedCards: [.three, .three, .three, .four],
            alternativeLabel: nil
        )
        let blocked = voice.handleRecommendation(rec, turnToken: "turn-1", mode: .visualAndEarpiece)
        XCTAssertFalse(blocked.didSpeak)

        pipeline.setSpeakerMuteLockEnabled(false)
        XCTAssertFalse(voice.isSpeakerMuteLockEnabled)
        let spoken = voice.handleRecommendation(rec, turnToken: "turn-2", mode: .visualAndEarpiece)
        XCTAssertTrue(spoken.didSpeak)

        // 切换模式时清空各自账本，且纯记牌模式下不产生任何 AI 推荐或语音
        pipeline.setGameVariant(.wakeng, tracker: tracker)
        XCTAssertEqual(pipeline.gameVariant, .wakeng)
        XCTAssertNil(pipeline.currentRecommendation)
        XCTAssertTrue(pipeline.pureCounter.applyManualDecrement(rank: .ace))
        XCTAssertEqual(pipeline.activeDisplayCounts(tracker: tracker)[.ace], 3)

        pipeline.setGameVariant(.sandai, tracker: tracker)
        XCTAssertEqual(pipeline.gameVariant, .sandai)
        XCTAssertEqual(pipeline.activeDisplayCounts(tracker: tracker)[.three], 3)
        XCTAssertEqual(pipeline.activeDisplayCounts(tracker: tracker)[.ace], 4)
    }

    func testT6_LoopbackServerClientRoundTripAndConfigSync() throws {
        #if canImport(Darwin)
        final class StateBox: @unchecked Sendable {
            private let lock = NSLock()
            var receivedEnvelopes: [BroadcastWireEnvelope] = []
            var returnedConfig: BroadcastSessionConfig?

            func appendEnvelope(_ env: BroadcastWireEnvelope) {
                lock.lock(); receivedEnvelopes.append(env); lock.unlock()
            }
            func setConfig(_ cfg: BroadcastSessionConfig) {
                lock.lock(); returnedConfig = cfg; lock.unlock()
            }
        }

        let box = StateBox()
        let expectedConfig = BroadcastSessionConfig(
            variant: .wakeng,
            platform: .weileMiniProgram,
            isActive: true,
            targetFPS: 3.5
        )
        let receivedExp = expectation(description: "udp server received both pre-vision heartbeat and vision result")
        receivedExp.expectedFulfillmentCount = 2
        let configExp = expectation(description: "udp client received config ack")
        configExp.assertForOverFulfill = false

        let server = LocalBroadcastLoopbackServer(
            port: 0,
            configProvider: { expectedConfig },
            onEnvelopeReceived: { env in
                box.appendEnvelope(env)
                receivedExp.fulfill()
            }
        )
        server.start()
        defer { server.stop() }

        let deadline = Date().addingTimeInterval(2.0)
        while (!server.isListening || server.boundPort == 0) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(server.isListening, "UDP NWListener 应在 127.0.0.1 顺利进入监听态")
        XCTAssertGreaterThan(server.boundPort, 0)

        let client = LocalBroadcastLoopbackClient(host: "127.0.0.1", port: server.boundPort)
        defer { client.close() }
        client.onConfigUpdated = { cfg in
            box.setConfig(cfg)
            configExp.fulfill()
        }

        // 1. 先发轻量心跳包
        let preHB = BroadcastHeartbeat(
            sessionId: "sess-udp-1",
            frameHeartbeat: 7,
            rawWidth: 1179,
            rawHeight: 2556,
            uprightWidth: 2556,
            uprightHeight: 1179,
            orientationRaw: 6,
            pixelFormatFourCC: "420v",
            skipReason: nil,
            isBroadcastActive: true,
            stage: .preVisionHeartbeat,
            visionSummary: "准备识图"
        )
        let preSendExp = expectation(description: "send pre-vision heartbeat")
        client.send(envelope: BroadcastWireEnvelope(heartbeat: preHB, payload: nil)) { res in
            if case .failure(let err) = res {
                XCTFail("先发心跳包不应报错: \(err)")
            }
            preSendExp.fulfill()
        }
        wait(for: [preSendExp, configExp], timeout: 3.0)

        // 2. 再发识图结果包
        let report = makeReport(hand: [.three, .two, .ace], leftBadge: 14, rightBadge: 16)
        let payload = BroadcastRecognitionPayload.from(
            report: report,
            seq: 1,
            sessionId: "sess-udp-1",
            variant: .wakeng,
            platform: .weileMiniProgram
        )
        let resultHB = BroadcastHeartbeat(
            sessionId: "sess-udp-1",
            frameHeartbeat: 7,
            rawWidth: 1179,
            rawHeight: 2556,
            uprightWidth: 2556,
            uprightHeight: 1179,
            orientationRaw: 6,
            pixelFormatFourCC: "420v",
            skipReason: nil,
            isBroadcastActive: true,
            stage: .visionResult,
            visionSummary: "识图完成: 手牌3张"
        )
        client.send(envelope: BroadcastWireEnvelope(heartbeat: resultHB, payload: payload))

        wait(for: [receivedExp], timeout: 3.0)
        XCTAssertEqual(box.receivedEnvelopes.count, 2)
        XCTAssertEqual(box.receivedEnvelopes.first?.heartbeat.stage, .preVisionHeartbeat)
        XCTAssertNil(box.receivedEnvelopes.first?.payload)
        XCTAssertEqual(box.receivedEnvelopes.last?.heartbeat.stage, .visionResult)
        XCTAssertEqual(box.receivedEnvelopes.last?.heartbeat.pixelFormatFourCC, "420v")
        XCTAssertEqual(box.receivedEnvelopes.last?.payload?.seq, 1)
        XCTAssertEqual(box.receivedEnvelopes.last?.payload?.toScreenshotRecognitionReport().confirmedHandCards.count, 3)
        XCTAssertEqual(box.returnedConfig, expectedConfig)
        #else
        throw XCTSkip("Network.framework unavailable on this platform")
        #endif
    }

    func testT7_OrientationRotationAndPixelDiagnostics() {
        XCTAssertEqual(BGRImageBuffer.fourCCString(for: 0x34323076), "420v")
        XCTAssertEqual(BGRImageBuffer.fourCCString(for: 0x34323066), "420f")
        XCTAssertEqual(BGRImageBuffer.fourCCString(for: 0x42475241), "BGRA")

        // 竖屏像素缓冲 1179x2556 在 ReplayKit RPVideoSampleOrientationKey = 6/8 时正立为 2556x1179 合法横屏布局
        XCTAssertFalse(BGRImageBuffer.isCompatibleUprightDimensions(width: 1179, height: 2556))
        let up6 = BGRImageBuffer.uprightDimensions(width: 1179, height: 2556, orientation: 6)
        XCTAssertEqual(up6.width, 2556)
        XCTAssertEqual(up6.height, 1179)
        XCTAssertTrue(BGRImageBuffer.isCompatibleUprightDimensions(width: up6.width, height: up6.height))

        let up8 = BGRImageBuffer.uprightDimensions(width: 886, height: 1920, orientation: 8)
        XCTAssertEqual(up8.width, 1920)
        XCTAssertEqual(up8.height, 886)
        XCTAssertTrue(BGRImageBuffer.isCompatibleUprightDimensions(width: up8.width, height: up8.height))

        // 2x4 像素四角旋转精确验证
        var bytes = [UInt8](repeating: 0, count: 2 * 4 * 3)
        func setPx(_ x: Int, _ y: Int, _ b: UInt8, _ g: UInt8, _ r: UInt8) {
            let idx = (y * 2 + x) * 3
            bytes[idx] = b; bytes[idx + 1] = g; bytes[idx + 2] = r
        }
        setPx(0, 0, 10, 0, 0)
        setPx(1, 0, 0, 20, 0)
        setPx(0, 3, 0, 0, 30)
        setPx(1, 3, 40, 40, 40)
        let buf = BGRImageBuffer(width: 2, height: 4, bytes: bytes)

        func getPx(_ target: BGRImageBuffer, _ x: Int, _ y: Int) -> [UInt8] {
            let idx = (y * target.width + x) * 3
            return Array(target.bytes[idx..<(idx + 3)])
        }

        let rot6 = buf.rotated(orientation: 6)
        XCTAssertEqual(rot6.width, 4)
        XCTAssertEqual(rot6.height, 2)
        // ReplayKit rot=6 (.right): 逆时针 90° 复原，电源键侧(x=1)落到顶边(y=0)，音量键侧(x=0)落到底边(y=1)
        XCTAssertEqual(getPx(rot6, 0, 0), [0, 20, 0])
        XCTAssertEqual(getPx(rot6, 0, 1), [10, 0, 0])
        XCTAssertEqual(getPx(rot6, 3, 0), [40, 40, 40])
        XCTAssertEqual(getPx(rot6, 3, 1), [0, 0, 30])

        let rot8 = buf.rotated(orientation: 8)
        XCTAssertEqual(rot8.width, 4)
        XCTAssertEqual(rot8.height, 2)
        // ReplayKit rot=8 (.left): 顺时针 90° 复原，逆向互为反变换
        XCTAssertEqual(getPx(rot8, 0, 0), [0, 0, 30])
        XCTAssertEqual(getPx(rot8, 0, 1), [40, 40, 40])
        XCTAssertEqual(getPx(rot8, 3, 0), [10, 0, 0])
        XCTAssertEqual(getPx(rot8, 3, 1), [0, 20, 0])

        let rot3 = buf.rotated(orientation: 3)
        XCTAssertEqual(rot3.width, 2)
        XCTAssertEqual(rot3.height, 4)
        XCTAssertEqual(getPx(rot3, 1, 3), [10, 0, 0])
        XCTAssertEqual(getPx(rot3, 0, 0), [40, 40, 40])
    }

    func testT8_LoopbackStartupProbeRetriesAndErrorDiagnostics() throws {
        #if canImport(Darwin)
        final class ProbeResultBox: @unchecked Sendable {
            private let lock = NSLock()
            var config: BroadcastSessionConfig?
            var error: NSError?

            func setConfig(_ cfg: BroadcastSessionConfig) {
                lock.lock(); config = cfg; lock.unlock()
            }
            func setError(_ err: NSError) {
                lock.lock(); error = err; lock.unlock()
            }
        }

        let probeHeartbeat = BroadcastHeartbeat(
            sessionId: "sess-probe-t8",
            frameHeartbeat: 0,
            rawWidth: 0,
            rawHeight: 0,
            uprightWidth: 0,
            uprightHeight: 0,
            orientationRaw: 1,
            pixelFormatFourCC: "none",
            skipReason: "UDP 启动包探测",
            isBroadcastActive: true,
            stage: .startupProbe
        )
        let probeEnvelope = BroadcastWireEnvelope(heartbeat: probeHeartbeat, payload: nil)
        let expectedCfg = BroadcastSessionConfig(
            variant: .doudizhu,
            platform: .weileLegacyApp,
            isActive: true,
            targetFPS: 3.5
        )

        let server = LocalBroadcastLoopbackServer(
            port: 0,
            configProvider: { expectedCfg },
            onEnvelopeReceived: { _ in }
        )
        server.start()
        let deadline = Date().addingTimeInterval(2.0)
        while (!server.isListening || server.boundPort == 0) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(server.isListening)
        let allocatedPort = server.boundPort
        XCTAssertGreaterThan(allocatedPort, 0)

        // 场景 A：活跃 UDP 监听端口下 sendStartupProbeWithRetries 一次探测成功并取回主 App 配置
        let okBox = ProbeResultBox()
        let okExp = expectation(description: "udp startup probe succeeds")
        let okClient = LocalBroadcastLoopbackClient(host: "127.0.0.1", port: allocatedPort)
        defer { okClient.close() }
        okClient.sendStartupProbeWithRetries(
            envelope: probeEnvelope,
            maxAttempts: 3,
            timeoutInterval: 0.7,
            retryDelaySeconds: 0.05
        ) { result in
            if case .success(let cfg) = result {
                okBox.setConfig(cfg)
            }
            okExp.fulfill()
        }
        wait(for: [okExp], timeout: 3.0)
        XCTAssertEqual(okBox.config, expectedCfg)

        // 场景 B：关闭端口后连续 3 次探测失败，必须返回携带底层错误码与 3 次详情的诊断 NSError
        server.stop()
        Thread.sleep(forTimeInterval: 0.05)

        let failBox = ProbeResultBox()
        let failExp = expectation(description: "udp startup probe fails after 3 retries")
        let failClient = LocalBroadcastLoopbackClient(host: "127.0.0.1", port: allocatedPort)
        defer { failClient.close() }
        failClient.sendStartupProbeWithRetries(
            envelope: probeEnvelope,
            maxAttempts: 3,
            timeoutInterval: 0.25,
            retryDelaySeconds: 0.05
        ) { result in
            if case .failure(let err) = result {
                failBox.setError(err as NSError)
            }
            failExp.fulfill()
        }
        wait(for: [failExp], timeout: 3.0)

        let capturedErr = try XCTUnwrap(failBox.error)
        XCTAssertNotEqual(capturedErr.code, 0)
        let desc = capturedErr.localizedDescription
        XCTAssertTrue(desc.contains("连续重试 3 次"), "错误文案应明确包含重试次数: \(desc)")
        XCTAssertTrue(desc.contains("第1次") && desc.contains("第2次") && desc.contains("第3次"), "应包含全部 3 次探测错误详情: \(desc)")
        #else
        throw XCTSkip("Network.framework unavailable on this platform")
        #endif
    }

    func testT9_FullRangeYUVToBGRAndHealthMetrics() {
        // 1. 验证默认扩展限流为 2.0 FPS (0.5 秒省电模式)
        let defaultCfg = BroadcastSessionConfig()
        XCTAssertEqual(defaultCfg.targetFPS, 2.0, accuracy: 1e-6)

        // 2. 验证 420f (BT.709 & BT.601 Full Range) 与 420v (BT.709 Video Range) -> [B, G, R] 精度
        struct ColorSample {
            let name: String
            let r: Int
            let g: Int
            let b: Int
        }
        let samples = [
            ColorSample(name: "绿桌布", r: 35, g: 130, b: 65),
            ColorSample(name: "亮白牌", r: 240, g: 240, b: 240),
            ColorSample(name: "红牌字", r: 195, g: 42, b: 45),
            ColorSample(name: "蓝角标", r: 40, g: 120, b: 210),
        ]

        for s in samples {
            // BT.709 Full Range
            let y709f = 0.2126 * Double(s.r) + 0.7152 * Double(s.g) + 0.0722 * Double(s.b)
            let cb709f = Int(((Double(s.b) - y709f) / 1.8556).rounded())
            let cr709f = Int(((Double(s.r) - y709f) / 1.5748).rounded())
            let out709f = BGRImageBuffer.yuvToBGR(
                y: Int(y709f.rounded()),
                cb: cb709f,
                cr: cr709f,
                isFullRange: true,
                useBT709: true
            )
            XCTAssertLessThanOrEqual(abs(Int(out709f.b) - s.b), 3, "BT.709 Full B 偏差过高: \(s.name)")
            XCTAssertLessThanOrEqual(abs(Int(out709f.g) - s.g), 3, "BT.709 Full G 偏差过高: \(s.name)")
            XCTAssertLessThanOrEqual(abs(Int(out709f.r) - s.r), 3, "BT.709 Full R 偏差过高: \(s.name)")

            // BT.601 Full Range
            let y601f = 0.299 * Double(s.r) + 0.587 * Double(s.g) + 0.114 * Double(s.b)
            let cb601f = Int((-0.168736 * Double(s.r) - 0.331264 * Double(s.g) + 0.5 * Double(s.b)).rounded())
            let cr601f = Int((0.5 * Double(s.r) - 0.418688 * Double(s.g) - 0.081312 * Double(s.b)).rounded())
            let out601f = BGRImageBuffer.yuvToBGR(
                y: Int(y601f.rounded()),
                cb: cb601f,
                cr: cr601f,
                isFullRange: true,
                useBT709: false
            )
            XCTAssertLessThanOrEqual(abs(Int(out601f.b) - s.b), 3, "BT.601 Full B 偏差过高: \(s.name)")
            XCTAssertLessThanOrEqual(abs(Int(out601f.g) - s.g), 3, "BT.601 Full G 偏差过高: \(s.name)")
            XCTAssertLessThanOrEqual(abs(Int(out601f.r) - s.r), 3, "BT.601 Full R 偏差过高: \(s.name)")

            // BT.709 Video Range
            let y709v = 16.0 + (219.0 / 255.0) * y709f
            let cb709v = Int(((224.0 / 255.0) * (Double(s.b) - y709f) / 1.8556).rounded())
            let cr709v = Int(((224.0 / 255.0) * (Double(s.r) - y709f) / 1.5748).rounded())
            let out709v = BGRImageBuffer.yuvToBGR(
                y: Int(y709v.rounded()),
                cb: cb709v,
                cr: cr709v,
                isFullRange: false,
                useBT709: true
            )
            XCTAssertLessThanOrEqual(abs(Int(out709v.b) - s.b), 3, "BT.709 Video B 偏差过高: \(s.name)")
            XCTAssertLessThanOrEqual(abs(Int(out709v.g) - s.g), 3, "BT.709 Video G 偏差过高: \(s.name)")
            XCTAssertLessThanOrEqual(abs(Int(out709v.r) - s.r), 3, "BT.709 Video R 偏差过高: \(s.name)")

            if s.name == "绿桌布" {
                XCTAssertGreaterThan(out709f.g, out709f.r)
                XCTAssertGreaterThan(out709f.g, out709f.b)
                XCTAssertGreaterThan(out601f.g, out601f.r)
                XCTAssertGreaterThan(out601f.g, out601f.b)
            }
        }

        // 3. 验证 computeHealthMetrics 在 1918x886 上的亮度与桌面中心 BGR 统计
        let w = 1918
        let h = 886
        let roiProfile = PlatformROIProfile.defaultProfile(for: .weileLegacyApp)
        let handRect = roiProfile.resolvedHandRect(width: w, height: h)
        let topRect = roiProfile.resolvedSettlementRect(width: w, height: h)
        var raw = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            let bVal: UInt8
            let gVal: UInt8
            let rVal: UInt8
            if y < topRect.y + topRect.height {
                // 顶部：深绿/暗色顶栏
                bVal = 25; gVal = 65; rVal = 20
            } else if y >= handRect.y {
                // 底部：高亮度手牌白牌区
                bVal = 220; gVal = 220; rVal = 220
            } else {
                // 中央：绿桌布
                bVal = 55; gVal = 130; rVal = 38
            }
            let rowStart = y * w * 3
            for x in 0..<w {
                let idx = rowStart + x * 3
                raw[idx] = bVal
                raw[idx + 1] = gVal
                raw[idx + 2] = rVal
            }
        }
        let img = BGRImageBuffer(width: w, height: h, bytes: raw)
        let metrics = img.computeHealthMetrics(
            handRect: handRect,
            topRect: topRect
        )
        XCTAssertEqual(metrics.bottomHandAvgLuma, 220)
        XCTAssertLessThan(metrics.topSettlementAvgLuma, 60)
        XCTAssertEqual(metrics.centerTableAvgB, 55)
        XCTAssertEqual(metrics.centerTableAvgG, 130)
        XCTAssertEqual(metrics.centerTableAvgR, 38)
        XCTAssertTrue(metrics.summaryText.contains("底手牌亮=220"))
        XCTAssertTrue(metrics.summaryText.contains("桌面BGR=(55,130,38)"))
    }

    func testT10_SimulatedReplayKit1918x886Rot6AndNativeScaling() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)
        let roiProfile = PlatformROIProfile.defaultProfile(for: .weileLegacyApp)

        // A. 验证出牌实战帧 photo_2.jpg 在 1918x886 + rot=6 往返旋转与原生动态阈值下的识图准确度
        let photo2URL = root.appendingPathComponent("dataset/raw/photo_2.jpg")
        let src2 = try XCTUnwrap(BGRImageBuffer.load(fileURL: photo2URL))
        let frame1918_2 = src2.resized(toWidth: 1918, height: 886)
        // 模拟 ReplayKit RPVideoSampleOrientationKey = 6 的竖屏原始缓冲（886x1918）
        let portraitRaw2 = frame1918_2.rotated(orientation: 8)
        XCTAssertEqual(portraitRaw2.width, 886)
        XCTAssertEqual(portraitRaw2.height, 1918)

        let restored2 = portraitRaw2.rotated(orientation: 6)
        XCTAssertEqual(restored2.width, 1918)
        XCTAssertEqual(restored2.height, 886)
        XCTAssertEqual(restored2.bytes, frame1918_2.bytes)

        let report2 = try recognizer.buildReport(from: restored2, sourceLabel: "sim-rot6-photo2")
        XCTAssertEqual(report2.tableStatus, "visible")
        XCTAssertEqual(report2.confirmedHandCards.count, 6)
        XCTAssertGreaterThanOrEqual(report2.tableCards.count, 8)

        let native2 = try recognizer.detectTableAndHandAtNativeScale(buffer: restored2, roiProfile: roiProfile)
        XCTAssertEqual(native2.table.status, "visible")
        XCTAssertGreaterThanOrEqual(native2.hand.compactMap(\.rank).count, 5)
        XCTAssertGreaterThanOrEqual(native2.table.cards.count, 7)

        // B. 验证 17 张满手牌空闲桌面帧 photo-5.jpg 在 1918x886 + rot=6 下无 settlement 误报且体检指标正常
        let photo5URL = root.appendingPathComponent("dataset/raw/photo-5.jpg")
        let src5 = try XCTUnwrap(BGRImageBuffer.load(fileURL: photo5URL))
        let frame1918_5 = src5.resized(toWidth: 1918, height: 886)
        let restored5 = frame1918_5.rotated(orientation: 8).rotated(orientation: 6)
        XCTAssertEqual(restored5.bytes, frame1918_5.bytes)

        let report5 = try recognizer.buildReport(from: restored5, sourceLabel: "sim-rot6-photo5")
        XCTAssertEqual(report5.tableStatus, "empty")
        XCTAssertEqual(report5.confirmedHandCards.count, 17)

        let health5 = restored5.computeHealthMetrics(
            handRect: roiProfile.resolvedHandRect(width: restored5.width, height: restored5.height),
            topRect: roiProfile.resolvedSettlementRect(width: restored5.width, height: restored5.height)
        )
        XCTAssertGreaterThan(health5.bottomHandAvgLuma, health5.topSettlementAvgLuma)
        XCTAssertGreaterThan(health5.centerTableAvgG, health5.centerTableAvgR)
        #else
        throw XCTSkip("ImageIO/CoreGraphics required for JPEG decoding on Apple platforms")
        #endif
    }

    func testT11_POSIXTCPLengthPrefixedJPEGFrameRoundTripAndTimeout() throws {
        #if canImport(Darwin) && canImport(ImageIO) && canImport(CoreGraphics)
        final class TCPCaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            var frames: [BroadcastIncomingFrame] = []
            func append(_ f: BroadcastIncomingFrame) {
                lock.lock(); frames.append(f); lock.unlock()
            }
        }

        // 1. 构造测试 BGR 图并编码为 quality=0.85 JPEG
        let w = 640
        let h = 296
        var raw = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                raw[p] = UInt8((x * 2) % 255)
                raw[p + 1] = 140
                raw[p + 2] = UInt8((y * 2) % 255)
            }
        }
        let srcBuf = BGRImageBuffer(width: w, height: h, bytes: raw)
        let jpegData = try XCTUnwrap(srcBuf.encodeJPEG(quality: 0.85), "JPEG 编码不应失败")
        XCTAssertGreaterThan(jpegData.count, 500)

        let capture = TCPCaptureBox()
        let expectedCfg = BroadcastSessionConfig(
            variant: .wakeng,
            platform: .weileLegacyApp,
            isActive: true,
            targetFPS: 2.0
        )
        let frameExp = expectation(description: "tcp server received length-prefixed JPEG frame")
        let ackExp = expectation(description: "tcp client received session config ack")

        let server = LocalBroadcastLoopbackServer(
            port: 0,
            configProvider: { expectedCfg },
            onEnvelopeReceived: { _ in },
            onFrameReceived: { incoming in
                capture.append(incoming)
                frameExp.fulfill()
            }
        )
        server.start()
        defer { server.stop() }

        let deadline = Date().addingTimeInterval(2.0)
        while (!server.isListening || server.boundPort == 0) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertTrue(server.isListening)
        let tcpPort = server.boundPort
        XCTAssertGreaterThan(tcpPort, 0)

        let client = LocalBroadcastLoopbackClient(host: "127.0.0.1", port: tcpPort)
        defer { client.close() }
        client.onConfigUpdated = { cfg in
            if cfg == expectedCfg {
                ackExp.fulfill()
            }
        }

        let hb = BroadcastHeartbeat(
            sessionId: "sess-tcp-11",
            frameHeartbeat: 48,
            rawWidth: 886,
            rawHeight: 1918,
            uprightWidth: 1918,
            uprightHeight: 886,
            orientationRaw: 6,
            pixelFormatFourCC: "420f",
            skipReason: nil,
            isBroadcastActive: true,
            stage: .videoFrame,
            visionSummary: "TCP推图测试"
        )
        let sendExp = expectation(description: "tcp client send completed")
        client.send(envelope: BroadcastWireEnvelope(heartbeat: hb, payload: nil), jpegData: jpegData, timeoutInterval: 0.3) { res in
            if case .failure(let err) = res {
                XCTFail("POSIX TCP 发送带图帧不应失败: \(err)")
            }
            sendExp.fulfill()
        }

        wait(for: [sendExp, frameExp, ackExp], timeout: 3.0)
        XCTAssertEqual(capture.frames.count, 1)
        let received = try XCTUnwrap(capture.frames.first)
        XCTAssertEqual(received.envelope.heartbeat.stage, .videoFrame)
        XCTAssertEqual(received.envelope.heartbeat.frameHeartbeat, 48)
        XCTAssertEqual(received.jpegData, jpegData)

        let decoded = try XCTUnwrap(BGRImageBuffer.decode(imageData: received.jpegData ?? Data()))
        XCTAssertEqual(decoded.width, w)
        XCTAssertEqual(decoded.height, h)

        // 2. 服务端停止后，验证 0.3s 防阻塞超时发送在 1s 内快速返回失败
        server.stop()
        Thread.sleep(forTimeInterval: 0.05)
        let deadClient = LocalBroadcastLoopbackClient(host: "127.0.0.1", port: tcpPort)
        defer { deadClient.close() }
        let failExp = expectation(description: "tcp send fails fast on closed port")
        let t0 = CFAbsoluteTimeGetCurrent()
        deadClient.send(envelope: BroadcastWireEnvelope(heartbeat: hb, payload: nil), jpegData: jpegData, timeoutInterval: 0.3) { res in
            if case .success = res {
                XCTFail("端口已关闭时发送必须返回错误")
            }
            failExp.fulfill()
        }
        wait(for: [failExp], timeout: 2.0)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertLessThan(elapsed, 1.0, "0.3s 超时控制不应阻塞超过 1 秒")
        #else
        throw XCTSkip("Darwin/ImageIO/CoreGraphics required")
        #endif
    }

    func testT12_MultiRow12CardBigPlayAndBadgeDeltaCoreMLRescue() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreML)
        XCTAssertTrue(CoreMLCardVisionEngine.shared.isAvailable, "CardRankCNN 模型必须可用")
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let dualRecognizer = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)
        let tplOnlyRecognizer = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: nil)

        // 1. 加载 f05 真机战局截图（左家余牌角标=9，桌面左家 5 张出牌 7,6,5,4,3 位于 x=455..930, y=260..420）
        let imgURL = root.appendingPathComponent("dataset/real_game_v073_20261130/f05_0254_l76543_89658f76.jpg")
        let rawImg = try XCTUnwrap(BGRImageBuffer.load(fileURL: imgURL))
        let base2556 = rawImg.resized(toWidth: 2556, height: 1179)

        func pastePatch(_ dst: inout [UInt8], dstW: Int, src: BGRImageBuffer, srcRect: IntRect, dstX: Int, dstY: Int) {
            let patch = src.crop(x: srcRect.x, y: srcRect.y, width: srcRect.width, height: srcRect.height)
            for py in 0..<patch.height {
                let targetY = dstY + py
                if targetY < 0 || targetY >= BGRImageBuffer.calibratedHeight { continue }
                for px in 0..<patch.width {
                    let targetX = dstX + px
                    if targetX < 0 || targetX >= dstW { continue }
                    let sIdx = (py * patch.width + px) * 3
                    let dIdx = (targetY * dstW + targetX) * 3
                    dst[dIdx] = patch.bytes[sIdx]
                    dst[dIdx + 1] = patch.bytes[sIdx + 1]
                    dst[dIdx + 2] = patch.bytes[sIdx + 2]
                }
            }
        }

        // 2. 在左家出牌区使用 f05 真实完整牌高 250px 合成上下两排共 12 张大牌：
        //    上排 8 张（y=261..511, x=455..1155）：[7,6,5] + [7,6,5,4,3]
        //    下排 4 张（y=365..615, x=455..847）：[7,6] + [4,3]（合并连通域高度约 354px，对齐真机双排几何）
        var canvasBytes = base2556.bytes
        pastePatch(&canvasBytes, dstW: 2556, src: base2556, srcRect: IntRect(x: 455, y: 261, width: 225, height: 250), dstX: 455, dstY: 261)
        pastePatch(&canvasBytes, dstW: 2556, src: base2556, srcRect: IntRect(x: 455, y: 261, width: 475, height: 250), dstX: 680, dstY: 261)
        pastePatch(&canvasBytes, dstW: 2556, src: base2556, srcRect: IntRect(x: 455, y: 261, width: 155, height: 250), dstX: 455, dstY: 365)
        pastePatch(&canvasBytes, dstW: 2556, src: base2556, srcRect: IntRect(x: 688, y: 261, width: 237, height: 250), dstX: 610, dstY: 365)
        let multiRow12Buf = BGRImageBuffer(width: 2556, height: 1179, bytes: canvasBytes)

        // 3. 场景 A（干净双排 12 张大牌）：必须完整检出全部 12 张且 detectedRows == 2
        let cleanReport = try dualRecognizer.buildReport(from: multiRow12Buf, sourceLabel: "sim-12cards-clean")
        XCTAssertEqual(cleanReport.leftRemainingCount, 9)
        XCTAssertEqual(cleanReport.tableStatus, "visible")
        XCTAssertEqual(cleanReport.leftPlayed.count, 12, "双排 12 张大牌必须零漏认，实际仅得 \(cleanReport.leftPlayed.map(\.displayTitle))")
        XCTAssertEqual(cleanReport.detectedTableRows, 2, "必须识别出 2 排出牌")

        // 4. 场景 B（第 2 排叠加彩色橙红特效破坏纯模板 paleMask，但角标差值 21->9=12 触发扩框低阈值 CoreML 强校验）
        var vfxBytes = multiRow12Buf.bytes
        for y in 358..<500 {
            let rowOff = y * 2556
            for x in 445..<860 {
                let p = (rowOff + x) * 3
                let b = max(0, Int(vfxBytes[p]) - 55)
                let g = min(255, Int(vfxBytes[p + 1]) + 20)
                let r = min(255, Int(vfxBytes[p + 2]) + 75)
                vfxBytes[p] = UInt8(b)
                vfxBytes[p + 1] = UInt8(g)
                vfxBytes[p + 2] = UInt8(r)
            }
        }
        let vfxRow2Buf = BGRImageBuffer(width: 2556, height: 1179, bytes: vfxBytes)

        let tplOnlyReport = try tplOnlyRecognizer.buildReport(from: vfxRow2Buf, sourceLabel: "sim-12cards-vfx-tpl")
        XCTAssertLessThanOrEqual(tplOnlyReport.leftPlayed.count, 8, "前置条件：纯模板通道在第 2 排受色偏特效遮挡时仅能认出上排 <=8 张")

        let rescuedReport = try dualRecognizer.buildReport(
            from: vfxRow2Buf,
            sourceLabel: "sim-12cards-vfx-rescue",
            skipCoreMLWhenBothBadgesMissing: false,
            previousOpponentBadges: (left: 21, right: nil)
        )
        XCTAssertGreaterThan(rescuedReport.leftPlayed.count, tplOnlyReport.leftPlayed.count, "角标差值 21->9=12 必须触发 CoreML 扩框补扫并召回第 2 排牌面")
        XCTAssertGreaterThanOrEqual(rescuedReport.leftPlayed.count, 10, "补扫后应稳定召回双排大牌，实际=\(rescuedReport.leftPlayed.count)")
        XCTAssertGreaterThanOrEqual(rescuedReport.detectedTableRows, 2)
        XCTAssertNotNil(rescuedReport.coreMLRescueElapsedMs)
        XCTAssertTrue(rescuedReport.tablePlays.contains(where: { $0.seat == .left && $0.isCoreMLRescued }))
        XCTAssertFalse(rescuedReport.badgeDeltaRescueLogs.isEmpty, "必须写入角标差值强校验补扫日志")
        #else
        throw XCTSkip("ImageIO/CoreGraphics/CoreML required")
        #endif
    }
}
