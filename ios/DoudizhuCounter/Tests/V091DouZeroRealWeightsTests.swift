//
// V091DouZeroRealWeightsTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.1 - Real DouZero WP/ADP weights parity, 1600x200 right big-font panel, mild missing tolerance & PiP anti-resurrection)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreText)
import CoreGraphics
import CoreText
import CoreVideo
#endif

private struct GoldenParityFile: Decodable {
    struct Scenario: Decodable {
        let name: String
        let role: String
        let candidate_count: Int
        let z_5x162: [[Float]]
        let x_batch: [[Float]]
        let wp_ref_values: [Float]
        let adp_ref_values: [Float]
        let wp_top1_index: Int
        let adp_top1_index: Int
    }

    let scenarios_count: Int
    let evaluations_count: Int
    let scenarios: [Scenario]
}

@MainActor
private final class MockPiPLifecycleBridge: PiPLifecycleBridge {
    var bridgeIsPictureInPictureActive: Bool = false
    var bridgeCanStartAutomaticallyFromInline: Bool = true
    var audioActiveHistory: [Bool] = []
    var invalidateCount: Int = 0
    var startCount: Int = 0
    var stopCount: Int = 0
    var flushCount: Int = 0
    var enqueueCount: Int = 0
    var keepaliveHistory: [Bool] = []

    func bridgeSetAudioSessionActive(_ active: Bool) {
        audioActiveHistory.append(active)
    }

    func bridgeInvalidatePlaybackState() {
        invalidateCount += 1
    }

    func bridgeStartPictureInPicture() {
        startCount += 1
        bridgeIsPictureInPictureActive = true
    }

    func bridgeStopPictureInPicture() {
        stopCount += 1
        bridgeIsPictureInPictureActive = false
    }

    func bridgeFlushAndRemoveDisplayImage() {
        flushCount += 1
    }

    func bridgeEnqueueBoardFrame() {
        enqueueCount += 1
    }

    func bridgeSetKeepaliveTimerActive(_ active: Bool) {
        keepaliveHistory.append(active)
    }
}

final class V091DouZeroRealWeightsTests: XCTestCase {
    private func locateGoldenParityURL() throws -> URL {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "douzero_parity_golden", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "douzero_parity_golden", withExtension: "json") {
            return url
        }
        #endif
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("douzero_parity_golden.json")
        if FileManager.default.isReadableFile(atPath: fallback.path) {
            return fallback
        }
        throw NSError(domain: "V091DouZeroRealWeightsTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Missing douzero_parity_golden.json fixture",
        ])
    }

    // T_V091_1: 真实权重加载（WP×3 + ADP×3）、PyTorch 30局面×2族=60组数值对齐（max_abs_diff < 1e-2, Top-1=100%）及端到端 < 50ms
    func testT_V091_1_RealWeightsLoadParityAndThreeRoleInference() throws {
        let repo = DouZeroWeightRepository.shared
        let avail = repo.verifyAllSixModelsAvailable()
        XCTAssertNil(avail.errorMessage, "All 6 real DouZero weights must load cleanly: \(avail.errorMessage ?? "")")
        XCTAssertEqual(avail.loadedCount, 6)
        XCTAssertGreaterThan(avail.totalBytes, 20_000_000)

        let provider = DouZeroRealNeuralPolicyProvider(repository: repo)
        XCTAssertFalse(provider.isBaselineHeuristic, "Real neural weights must run in non-fallback mode")

        let goldenURL = try locateGoldenParityURL()
        let golden = try JSONDecoder().decode(GoldenParityFile.self, from: Data(contentsOf: goldenURL))
        XCTAssertGreaterThanOrEqual(golden.scenarios.count, 30)

        var maxAbsDiff: Float = 0
        var top1Matches = 0
        var totalEvaluations = 0

        for sc in golden.scenarios {
            let role: DouZeroModelRole = {
                switch sc.role {
                case "landlord": return .landlord
                case "landlord_up": return .landlordUp
                default: return .landlordDown
                }
            }()
            let zFlat = sc.z_5x162.flatMap { $0 }
            let xFlat = sc.x_batch.flatMap { $0 }

            let wpModel = try repo.model(family: .wp, role: role)
            let wpSwift = wpModel.evaluateBatch(z5x162: zFlat, xBatch: xFlat, candidateCount: sc.candidate_count)
            XCTAssertEqual(wpSwift.count, sc.wp_ref_values.count)
            for (a, b) in zip(wpSwift, sc.wp_ref_values) {
                maxAbsDiff = max(maxAbsDiff, abs(a - b))
            }
            let wpTop1 = wpSwift.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
            if wpTop1 == sc.wp_top1_index { top1Matches += 1 }
            totalEvaluations += 1

            let adpModel = try repo.model(family: .adp, role: role)
            let adpSwift = adpModel.evaluateBatch(z5x162: zFlat, xBatch: xFlat, candidateCount: sc.candidate_count)
            XCTAssertEqual(adpSwift.count, sc.adp_ref_values.count)
            for (a, b) in zip(adpSwift, sc.adp_ref_values) {
                maxAbsDiff = max(maxAbsDiff, abs(a - b))
            }
            let adpTop1 = adpSwift.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
            if adpTop1 == sc.adp_top1_index { top1Matches += 1 }
            totalEvaluations += 1
        }

        XCTAssertLessThan(maxAbsDiff, 0.01, "Swift Accelerate forward max_abs_diff must stay < 1e-2 (got \(maxAbsDiff))")
        XCTAssertEqual(top1Matches, totalEvaluations, "Top-1 recommendation parity must be 100%")

        // 端到端 DouZeroDecisionEngine 三角色 + WP/ADP/Conservative 验证与性能断言 (< 50ms)
        let engine = DouZeroDecisionEngine(provider: provider)
        let roles: [(LandlordSeat, SelfPlayerRole, Int, Int)] = [
            (.selfPlayer, .landlord, 6, 5),
            (.rightOpponent, .landlordUpriver, 5, 4),
            (.leftOpponent, .landlordDownriver, 4, 6),
        ]
        let hand: [CardRank] = [.two, .ace, .queen, .queen, .ten, .nine, .eight, .seven, .six, .five]
        let outside = LegalMoveGenerator.countMap(from: [.bigJoker, .king, .king, .jack, .jack, .four, .three])

        for (llSeat, selfRole, leftC, rightC) in roles {
            let snap = DouZeroStateSnapshot(
                roundSequence: 1,
                roundId: "v091-e2e-\(selfRole.rawValue)",
                selfHand: LegalMoveGenerator.countMap(from: hand),
                selfHandCards: hand,
                landlordSeat: llSeat,
                selfRole: selfRole,
                publicKittyCards: [],
                landlordGuaranteedKitty: [],
                unknownOutsideHand: outside,
                leftRemainingCount: leftC,
                rightRemainingCount: rightC,
                playHistory: [],
                lastValidPlay: nil,
                isLedgerClean: true
            )
            for style in DouZeroPlayStyle.allCases {
                let t0 = Date()
                let rec = try XCTUnwrap(engine.recommendPlay(snapshot: snap, targetToBeat: nil, style: style))
                let ms = Date().timeIntervalSince(t0) * 1000.0
                XCTAssertLessThan(ms, 50.0, "Real neural inference took \(ms)ms (>= 50ms)")
                XCTAssertFalse(rec.usedFallbackBaseline, "Must NOT silently fall back to heuristic baseline")
                let expectedPrefix = (style == .aggressive) ? "kwai/douzero_ADP" : "kwai/douzero_WP"
                XCTAssertTrue(rec.engineBadge.hasPrefix(expectedPrefix), "Unexpected badge: \(rec.engineBadge)")
                let chosen = DouZeroCandidateMove(cards: rec.recommendedCards, handPlay: DoudizhuRules.classify(rec.recommendedCards))
                XCTAssertTrue(LegalMoveGenerator.isStrictlyLegal(move: chosen, handCounts: snap.selfHand, targetToBeat: nil))
            }
        }
    }

    // T_V091_2: 1600x200 左侧压缩15列(x<1296) + x=1298分隔线 + 右侧全高300x200斗零大字区（含短牌、长顺、三带、不出、参·漏1与硬熔断；关开关铺满1600）
    func testT_V091_2_RightDedicatedBigFontDouZeroZonePixelAndLayout() throws {
        #if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreText)
        let counts = LegalMoveGenerator.countMap(from: [.bigJoker, .smallJoker, .two, .two, .ace, .king, .six, .six, .six, .six, .five, .three])

        // 1. 左侧15列几何范围检验（开启 AI 面板时必须严格在 x <= 1296 内；关闭 AI 面板时铺满 1600）
        let leftThreeWithAI = PiPCoreGraphicsBackdropRenderer.singleRowCellRect(
            for: .three,
            areaWidth: PiPCoreGraphicsBackdropRenderer.leftBoardWidthWithAI,
            topOffset: PiPCoreGraphicsBackdropRenderer.headerHeightWithAI,
            boardHeight: 200 - PiPCoreGraphicsBackdropRenderer.headerHeightWithAI
        )
        XCTAssertLessThanOrEqual(leftThreeWithAI.maxX, PiPCoreGraphicsBackdropRenderer.leftBoardWidthWithAI)
        XCTAssertGreaterThan(leftThreeWithAI.width, 75.0)

        let leftThreeNoAI = PiPCoreGraphicsBackdropRenderer.singleRowCellRect(
            for: .three,
            areaWidth: 1600
        )
        XCTAssertGreaterThan(leftThreeNoAI.maxX, 1585.0)

        func countNonBackdropPixels(in buf: CVPixelBuffer, xRange: ClosedRange<Int>, yRange: ClosedRange<Int>) -> Int {
            let bg = PiPThreatStyleResolver.backdropRGBA
            let rightBg = PiPThreatStyleResolver.rightPanelBackdropRGBA
            let expR = Int((bg.r * 255.0).rounded())
            let expG = Int((bg.g * 255.0).rounded())
            let expB = Int((bg.b * 255.0).rounded())
            let rBgR = Int((rightBg.r * 255.0).rounded())
            let rBgG = Int((rightBg.g * 255.0).rounded())
            let rBgB = Int((rightBg.b * 255.0).rounded())
            var hits = 0
            for y in yRange {
                for x in xRange {
                    guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: buf, x: x, y: y) else { continue }
                    let isCharcoal = abs(Int(px.r) - expR) <= 4 && abs(Int(px.g) - expG) <= 4 && abs(Int(px.b) - expB) <= 4
                    let isRightBg = abs(Int(px.r) - rBgR) <= 4 && abs(Int(px.g) - rBgG) <= 4 && abs(Int(px.b) - rBgB) <= 4
                    if !isCharcoal && !isRightBg {
                        hits += 1
                    }
                }
            }
            return hits
        }

        // 2. 逐一验证各种推荐结果渲染（对9 / 3-9顺 / 888带3 / 不出 / 参·漏1 / 漏3张硬熔断）
        let cases: [(DouZeroRecommendation?, String?, Bool, String)] = [
            (DouZeroRecommendation(kind: .playMove, primaryLabel: "对9", winProbability: 0.78, style: .balanced, engineBadge: "kwai/douzero_WP", candidateMovesCount: 5, recommendedCards: [.nine, .nine], alternativeLabel: nil), nil, false, "对9"),
            (DouZeroRecommendation(kind: .playMove, primaryLabel: "3-9顺", winProbability: 0.81, style: .balanced, engineBadge: "kwai/douzero_WP", candidateMovesCount: 5, recommendedCards: [.three, .four, .five, .six, .seven, .eight, .nine], alternativeLabel: nil), nil, false, "3-9顺"),
            (DouZeroRecommendation(kind: .playMove, primaryLabel: "三8带3", winProbability: 0.72, style: .aggressive, engineBadge: "kwai/douzero_ADP", candidateMovesCount: 4, recommendedCards: [.eight, .eight, .eight, .three], alternativeLabel: nil), nil, false, "三8带3"),
            (DouZeroRecommendation(kind: .pass, primaryLabel: "不要", winProbability: 0.65, style: .conservative, engineBadge: "kwai/douzero_WP", candidateMovesCount: 3, recommendedCards: [], alternativeLabel: nil), nil, false, "不要"),
            (DouZeroRecommendation(kind: .playMove, primaryLabel: "对9", winProbability: 0.70, style: .balanced, engineBadge: "kwai/douzero_WP", candidateMovesCount: 5, recommendedCards: [.nine, .nine], alternativeLabel: nil, missingCardWarningCount: 1), "漏1张", false, "参·漏1"),
            (nil, "漏3张", true, "漏3张硬熔断"),
        ]

        for (rec, alert, hardFuse, label) in cases {
            let buf = try XCTUnwrap(
                PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                    counts: counts,
                    hasSelfHand: true,
                    headerText: "第1局·我地·余20",
                    alertBanner: alert,
                    timerBanner: AutoCaptureTimerBanner.make(phase: .running, remainingSeconds: 95, isHeartbeatTimeout: false),
                    recommendation: rec,
                    showRightDouZeroPanel: true,
                    playStyle: .balanced,
                    isHardFuse: hardFuse
                )
            )
            XCTAssertEqual(CVPixelBufferGetWidth(buf), 1600)
            XCTAssertEqual(CVPixelBufferGetHeight(buf), 200)

            let mainGlyphPixels = countNonBackdropPixels(in: buf, xRange: 1315...1585, yRange: 48...190)
            XCTAssertGreaterThan(mainGlyphPixels, 350, "Right DouZero big text missing for \(label)")

            // Top micro tag region should have orange pixels when mild missing (参·漏1)
            if label == "参·漏1" {
                var orangeHits = 0
                for y in 10...38 {
                    for x in 1350...1550 {
                        guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: buf, x: x, y: y) else { continue }
                        if Int(px.r) >= 210 && Int(px.g) >= 110 && Int(px.g) <= 185 && Int(px.b) <= 50 {
                            orangeHits += 1
                        }
                    }
                }
                XCTAssertGreaterThan(orangeHits, 30, "Mild missing must paint orange 参·漏1 micro-tag")
            }
        }

        // Verify right panel formatter rules explicitly
        let straightSpec = DouZeroRightPanelFormatter.format(
            recommendation: cases[1].0,
            style: .balanced,
            alertBanner: nil,
            isHardFuse: false
        )
        XCTAssertEqual(straightSpec.line1, "3-9")
        XCTAssertEqual(straightSpec.line2, "7顺")
        XCTAssertGreaterThanOrEqual(straightSpec.line1FontSize, 44)
        XCTAssertGreaterThanOrEqual(straightSpec.line2FontSize, 44)

        let tripleSpec = DouZeroRightPanelFormatter.format(
            recommendation: cases[2].0,
            style: .aggressive,
            alertBanner: nil,
            isHardFuse: false
        )
        XCTAssertEqual(tripleSpec.line1, "三8")
        XCTAssertEqual(tripleSpec.line2, "带3")
        XCTAssertGreaterThanOrEqual(tripleSpec.line1FontSize, 44)

        let pairSpec = DouZeroRightPanelFormatter.format(
            recommendation: cases[0].0,
            style: .balanced,
            alertBanner: nil,
            isHardFuse: false
        )
        XCTAssertEqual(pairSpec.line1, "对9")
        XCTAssertNil(pairSpec.line2)
        XCTAssertGreaterThanOrEqual(pairSpec.line1FontSize, 62)

        // 3. 关闭 AI 开关时，右侧 1305...1595 内部只存在第15列记牌单元格（x=1493...1597），不再出现右侧面板顶部 accent 条
        let pureBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: true,
                headerText: "第1局·我地·余20",
                showRightDouZeroPanel: false
            )
        )
        let borderTopPx = try XCTUnwrap(PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: pureBuf, x: 1400, y: 2))
        XCTAssertLessThan(Int(borderTopPx.b), 60, "Right AI accent strip must be absent when AI panel is disabled")
        #endif
    }

    // T_V091_3: 轻度漏 1~2 张放行输出参·漏N，漏 >= 3 / 多扣 / 逻辑冲突触发硬熔断
    @MainActor
    func testT_V091_3_MildMissingAllowanceVsSevereHardFuse() throws {
        let hand: [CardRank] = [.two, .ace, .queen, .queen, .ten, .nine, .eight, .seven, .six, .five]
        let outside = LegalMoveGenerator.countMap(from: [.bigJoker, .king, .king, .jack, .jack, .four, .three])
        let engine = DouZeroDecisionEngine(provider: DouZeroRealNeuralPolicyProvider.shared)

        func makeSnap(isClean: Bool, delta: Int?, conflict: Bool, alert: String?) -> DouZeroStateSnapshot {
            DouZeroStateSnapshot(
                roundSequence: 1,
                roundId: "v091-mild",
                selfHand: LegalMoveGenerator.countMap(from: hand),
                selfHandCards: hand,
                landlordSeat: .selfPlayer,
                selfRole: .landlord,
                publicKittyCards: [],
                landlordGuaranteedKitty: [],
                unknownOutsideHand: outside,
                leftRemainingCount: 4,
                rightRemainingCount: 3,
                playHistory: [],
                lastValidPlay: nil,
                isLedgerClean: isClean,
                reconciliationDelta: delta,
                hasLedgerConflict: conflict,
                ledgerAlertText: alert
            )
        }

        let mild1 = makeSnap(isClean: false, delta: 1, conflict: false, alert: "漏1张")
        XCTAssertEqual(mild1.ledgerSafetyState, .mildMissing(1))
        let rec1 = try XCTUnwrap(engine.recommendPlay(snapshot: mild1, targetToBeat: nil, style: .balanced))
        XCTAssertEqual(rec1.missingCardWarningCount, 1)
        XCTAssertEqual(DouZeroRightPanelFormatter.format(recommendation: rec1, style: .balanced, alertBanner: "漏1张", isHardFuse: false).microTag, "参·漏1")

        let mild2 = makeSnap(isClean: false, delta: 2, conflict: false, alert: "漏2张")
        XCTAssertEqual(mild2.ledgerSafetyState, .mildMissing(2))
        let rec2 = try XCTUnwrap(engine.recommendPlay(snapshot: mild2, targetToBeat: nil, style: .balanced))
        XCTAssertEqual(rec2.missingCardWarningCount, 2)

        // v0.9.6 策略调整：漏 >= 3 张不再罢工，降级为「参·漏N」参考建议；多扣 / 逻辑矛盾仍硬熔断。
        let severe3 = makeSnap(isClean: false, delta: 3, conflict: false, alert: "漏3张")
        XCTAssertEqual(severe3.ledgerSafetyState, .mildMissing(3))
        let rec3 = try XCTUnwrap(engine.recommendPlay(snapshot: severe3, targetToBeat: nil, style: .balanced))
        XCTAssertEqual(rec3.missingCardWarningCount, 3)
        XCTAssertEqual(DouZeroRightPanelFormatter.format(recommendation: rec3, style: .balanced, alertBanner: "漏3张", isHardFuse: false).microTag, "参·漏3")

        // v2.0.1 策略：对账多扣/异常仅标记状态并在算杀层门控跳过，WP+ResNet 主脑保持 100% 在线不断流。
        let overDeduct = makeSnap(isClean: false, delta: -1, conflict: false, alert: "多扣1张")
        XCTAssertTrue(overDeduct.ledgerSafetyState.isHardFuse)
        XCTAssertTrue(overDeduct.ledgerSafetyState.allowsRecommendation)
        XCTAssertNotNil(engine.recommendPlay(snapshot: overDeduct, targetToBeat: nil, style: .balanced))

        let conflict = makeSnap(isClean: false, delta: 1, conflict: true, alert: "账本矛盾")
        XCTAssertTrue(conflict.ledgerSafetyState.isHardFuse)
        XCTAssertTrue(conflict.ledgerSafetyState.allowsRecommendation)
        XCTAssertNotNil(engine.recommendPlay(snapshot: conflict, targetToBeat: nil, style: .balanced))
    }

    // T_V091_4: 画中画关停防复活生命周期测试（stop 与 手动点 × 均彻底撤防且退后台零推帧、零弹起）
    @MainActor
    func testT_V091_4_PiPDisarmLifecyclePreventsBackgroundResurrection() {
        let bridge = MockPiPLifecycleBridge()
        let controller = PiPLifecycleController(bridge: bridge)
        let timer = AutoCaptureTimerManager()

        controller.onSessionDidStop = {
            timer.stopToIdle()
        }

        // 1. 启动前：禁止预武装自动画中画
        XCTAssertFalse(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertFalse(controller.isUserArmed)
        XCTAssertTrue(controller.isPlaybackPaused)

        // 2. 点击「一键启动」：武装并开始画中画 + 自动截屏计时
        controller.start()
        controller.handleSystemDidStartPictureInPicture()
        timer.startSession(durationSeconds: 135)

        XCTAssertTrue(controller.isUserArmed)
        XCTAssertTrue(controller.isActive)
        XCTAssertFalse(controller.isPlaybackPaused)
        XCTAssertTrue(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertTrue(controller.isAudioSessionActive)
        XCTAssertTrue(controller.isKeepaliveTimerRunning)
        XCTAssertEqual(timer.currentBanner.phase, .running)

        let pushesBeforeStop = bridge.enqueueCount

        // 3. 点击「运行中 · 点击关闭」：必须彻底撤防
        controller.stop()
        XCTAssertFalse(controller.isUserArmed)
        XCTAssertFalse(controller.isActive)
        XCTAssertTrue(controller.isPlaybackPaused)
        XCTAssertFalse(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertFalse(controller.isAudioSessionActive)
        XCTAssertFalse(controller.isKeepaliveTimerRunning)
        XCTAssertEqual(bridge.stopCount, 1)
        XCTAssertGreaterThanOrEqual(bridge.flushCount, 1)
        XCTAssertEqual(timer.currentBanner.phase, .idle)

        // 4. 退后台 + 音频中断结束 + 图层解码失败回调：绝不允许重新推帧或拉起画中画
        controller.handleAppDidEnterBackground()
        controller.handleAudioInterruptionEnded()
        controller.handleDisplayLayerFailedToDecode()

        XCTAssertEqual(bridge.enqueueCount, pushesBeforeStop, "Stopped PiP must NEVER push frames in background")
        XCTAssertEqual(bridge.startCount, 1)
        XCTAssertFalse(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertTrue(controller.isPlaybackPaused)
        XCTAssertFalse(controller.isAudioSessionActive)

        // 5. 再次点击「一键启动」后点画中画自带「×」关闭：同样彻底撤防
        controller.start()
        controller.handleSystemDidStartPictureInPicture()
        timer.startSession(durationSeconds: 135)
        bridge.bridgeIsPictureInPictureActive = false
        controller.handleSystemDidStopPictureInPicture()

        XCTAssertFalse(controller.isUserArmed)
        XCTAssertFalse(controller.isActive)
        XCTAssertTrue(controller.isPlaybackPaused)
        XCTAssertFalse(bridge.bridgeCanStartAutomaticallyFromInline)
        XCTAssertFalse(controller.isAudioSessionActive)
        XCTAssertEqual(timer.currentBanner.phase, .idle)
        let pushesAfterManualClose = bridge.enqueueCount
        controller.handleAppDidEnterBackground()
        XCTAssertEqual(bridge.enqueueCount, pushesAfterManualClose)
    }
}
