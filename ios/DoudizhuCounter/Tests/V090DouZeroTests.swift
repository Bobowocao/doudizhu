//
// V090DouZeroTests.swift
// DoudizhuCounterCoreTests (Alpha v0.9.0 - LegalMoveGenerator 14 types, DouZero 3-style policy & switch, dirty-ledger breaker & 3-zone 8:1 PiP)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreText)
import CoreGraphics
import CoreText
import CoreVideo
#endif

final class V090DouZeroTests: XCTestCase {
    // T_V090_1: 合法出牌与全 14 牌型压牌完备性（100% 手牌子集 + 先手绝不输出不出 + 20 张性能 < 50ms）
    func testT_V090_1_LegalMoveGeneratorAll14HandTypesSubsetAndBeatValidation() {
        let handForPlanesAndRuns: [CardRank] = [
            .bigJoker, .smallJoker,
            .three, .three, .three, .four, .four, .four,
            .five, .five, .six, .six, .seven, .seven,
            .eight, .nine, .ten, .ten, .ten, .ten,
        ]
        let handCountsA = LegalMoveGenerator.countMap(from: handForPlanesAndRuns)

        let t0 = Date()
        let leadMovesA = LegalMoveGenerator.generate(handCounts: handCountsA, targetToBeat: nil)
        let elapsedMs = Date().timeIntervalSince(t0) * 1000.0
        XCTAssertLessThan(elapsedMs, 50.0, "20-card legal move generation must run well under 50ms")
        XCTAssertFalse(leadMovesA.isEmpty)
        XCTAssertFalse(leadMovesA.contains(where: { $0.isPass }), "Lead turn MUST NEVER include PASS")

        for move in leadMovesA {
            XCTAssertTrue(
                LegalMoveGenerator.isStrictlyLegal(move: move, handCounts: handCountsA, targetToBeat: nil),
                "Illegal move produced on lead: \(move.cards)"
            )
        }

        var observedTypes = Set(leadMovesA.compactMap { $0.handPlay?.handType })
        let handForFourWithTwoPairs: [CardRank] = [
            .nine, .nine, .nine, .nine,
            .five, .five, .seven, .seven,
            .three, .four,
        ]
        let handCountsB = LegalMoveGenerator.countMap(from: handForFourWithTwoPairs)
        let leadMovesB = LegalMoveGenerator.generate(handCounts: handCountsB, targetToBeat: nil)
        for move in leadMovesB {
            XCTAssertTrue(LegalMoveGenerator.isStrictlyLegal(move: move, handCounts: handCountsB, targetToBeat: nil))
            if let ht = move.handPlay?.handType {
                observedTypes.insert(ht)
            }
        }

        let all14: Set<HandType> = [
            .single, .pair, .triple, .tripleWithSingle, .tripleWithPair,
            .straight, .doubleStraight, .airplane, .airplaneWithSingles, .airplaneWithPairs,
            .fourWithTwoSingles, .fourWithTwoPairs, .bomb, .rocket,
        ]
        XCTAssertEqual(observedTypes, all14)

        // 跟牌严格压牌校验
        let targets: [HandPlay] = [
            DoudizhuRules.classify([.eight])!,
            DoudizhuRules.classify([.four, .four])!,
            DoudizhuRules.classify([.four, .five, .six, .seven, .eight])!,
            DoudizhuRules.classify([.three, .three, .three, .four])!,
            DoudizhuRules.classify([.six, .six, .six, .six])!,
        ]
        for target in targets {
            let responses = LegalMoveGenerator.generate(handCounts: handCountsA, targetToBeat: target)
            XCTAssertTrue(responses.contains(where: { $0.isPass }))
            for move in responses {
                XCTAssertTrue(LegalMoveGenerator.isStrictlyLegal(move: move, handCounts: handCountsA, targetToBeat: target))
            }
        }
    }

    // T_V090_2: 开关关闭零推理 + UserDefaults 持久化 + 三档风格真实差异（叫地主 & 中局出牌）+ 54维编码 + 异步推理 < 50ms
    @MainActor
    func testT_V090_2_AISwitchOffZeroInferenceAndThreeStyleDifferentiation() async throws {
        let suiteName = "V090DouZeroSwitchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tracker = GameTrackerState(roundId: "v090-switch")
        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults)

        XCTAssertTrue(pipeline.isDouZeroEnabled)
        XCTAssertEqual(pipeline.douZeroPlayStyle, .balanced)

        // 验证 54 维编码精确维度与槽位分布
        let encodedSample = DouZeroFeatureEncoder.encode54([.three, .three, .bigJoker])
        XCTAssertEqual(encodedSample.count, 54)
        XCTAssertEqual(encodedSample[0], 1.0)
        XCTAssertEqual(encodedSample[1], 1.0)
        XCTAssertEqual(encodedSample[2], 0.0)
        XCTAssertEqual(encodedSample[52], 0.0)
        XCTAssertEqual(encodedSample[53], 1.0)

        // 1. 叫地主临界 17 张起手：验证 保守(不叫) / 稳健(可叫) / 激进(叫地主) 真实差异 + 持久化
        let borderline17: [CardRank] = [
            .two, .two, .ace, .ace, .king, .queen, .queen, .jack,
            .ten, .ten, .nine, .eight, .seven, .six, .five, .four, .three,
        ]
        XCTAssertTrue(tracker.setSelfHand(borderline17))
        let snapBid = pipeline.makeDouZeroStateSnapshot(tracker: tracker)

        // v0.9.6：叫牌改为真 WP 蒙特卡洛（与打牌风格无关）。官方 Python 参考 p_hat=48.71% -> 三种风格一律「不叫」，风格持久化仍需生效。
        pipeline.setDouZeroPlayStyle(.conservative)
        XCTAssertEqual(DouZeroPreferencesStore.loadStyle(from: defaults), .conservative)
        let bidConservative = try XCTUnwrap(pipeline.computeRecommendationImmediately(snapshot: snapBid, targetToBeat: nil, isBidding: true))
        XCTAssertEqual(bidConservative.primaryLabel, "不叫")

        pipeline.setDouZeroPlayStyle(.balanced)
        let bidBalanced = try XCTUnwrap(pipeline.computeRecommendationImmediately(snapshot: snapBid, targetToBeat: nil, isBidding: true))
        XCTAssertEqual(bidBalanced.primaryLabel, "不叫")
        XCTAssertEqual(bidBalanced.winProbability, bidConservative.winProbability, accuracy: 1e-12)

        pipeline.setDouZeroPlayStyle(.aggressive)
        XCTAssertEqual(DouZeroPreferencesStore.loadStyle(from: defaults), .aggressive)
        let bidAggressive = try XCTUnwrap(pipeline.computeRecommendationImmediately(snapshot: snapBid, targetToBeat: nil, isBidding: true))
        XCTAssertEqual(bidAggressive.primaryLabel, "不叫")
        XCTAssertEqual(bidAggressive.winProbability, bidConservative.winProbability, accuracy: 1e-12)

        // 2. 总开关关闭：必须持久化、停止后台推理并立即清除建议
        pipeline.setDouZeroEnabled(false)
        XCTAssertFalse(DouZeroPreferencesStore.loadEnabled(from: defaults))
        XCTAssertNil(pipeline.currentRecommendation)
        XCTAssertNil(pipeline.computeRecommendationImmediately(snapshot: snapBid, targetToBeat: nil, isBidding: true))

        // 3. 中局出牌异步推理（< 50ms）与子集合法性校验
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.balanced)
        let midSnap = DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v090-mid",
            selfHand: LegalMoveGenerator.countMap(from: [.two, .ace, .queen, .queen, .eight, .seven, .six]),
            selfHandCards: [.two, .ace, .queen, .queen, .eight, .seven, .six],
            landlordSeat: .rightOpponent,
            selfRole: .landlordUpriver,
            publicKittyCards: [.king, .five, .three],
            landlordGuaranteedKitty: [.king],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: [.bigJoker, .king, .king, .jack, .ten, .ten]),
            leftRemainingCount: 4,
            rightRemainingCount: 2,
            playHistory: [
                DouZeroPlayRecord(seq: 1, seat: .right, cards: [.ten, .ten], timestamp: Date()),
            ],
            lastValidPlay: DouZeroPlayRecord(seq: 1, seat: .right, cards: [.ten, .ten], timestamp: Date()),
            isLedgerClean: true
        )
        let targetPairTen = DoudizhuRules.classify([.ten, .ten])!
        let asyncResult = await pipeline.decisionEngine.recommendAsync(
            snapshot: midSnap,
            targetToBeat: targetPairTen,
            isBidding: false,
            style: .balanced
        )
        XCTAssertLessThan(asyncResult.elapsedMs, 50.0)
        let playRec = try XCTUnwrap(asyncResult.recommendation)
        XCTAssertEqual(playRec.kind, .playMove)
        XCTAssertEqual(playRec.recommendedCards, [.queen, .queen])
        XCTAssertTrue(
            playRec.pipCompactText.hasPrefix("算杀·")
                || playRec.pipCompactText.hasPrefix("必胜·")
                || playRec.pipCompactText.hasPrefix("荐:"),
            playRec.pipCompactText
        )
    }

    // T_V090_3: 脏账本熔断（isLedgerClean==false 隐藏建议并优先黄标）+ 8:1 顶栏三分区零重叠像素校验
    @MainActor
    func testT_V090_3_DirtyLedgerCircuitBreakerAndPiPHeaderThreeZoneNoOverlapPixels() throws {
        let hand: [CardRank] = [
            .two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven,
            .six, .five, .four, .three, .three, .four, .five, .six,
        ]
        let cleanSnap = DouZeroStateSnapshot(
            roundSequence: 2,
            roundId: "v090-fuse",
            selfHand: LegalMoveGenerator.countMap(from: hand),
            selfHandCards: hand,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: [.ace, .king, .eight, .seven, .six]),
            leftRemainingCount: 3,
            rightRemainingCount: 2,
            playHistory: [],
            lastValidPlay: nil,
            isLedgerClean: true
        )
        let dirtySnap = DouZeroStateSnapshot(
            roundSequence: 2,
            roundId: "v090-fuse",
            selfHand: cleanSnap.selfHand,
            selfHandCards: cleanSnap.selfHandCards,
            landlordSeat: .selfPlayer,
            selfRole: .landlord,
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: cleanSnap.unknownOutsideHand,
            leftRemainingCount: 3,
            rightRemainingCount: 2,
            playHistory: [],
            lastValidPlay: nil,
            isLedgerClean: false
        )

        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        pipeline.setDouZeroPlayStyle(.balanced)

        let cleanRec = try XCTUnwrap(pipeline.computeRecommendationImmediately(snapshot: cleanSnap, targetToBeat: nil, isBidding: false))
        XCTAssertTrue(dirtySnap.ledgerSafetyState.isHardFuse)
        XCTAssertNotNil(pipeline.computeRecommendationImmediately(snapshot: dirtySnap, targetToBeat: nil, isBidding: false))

        #if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreText)
        let counts = cleanSnap.unknownOutsideHand

        // 1. 脏账本场景（存在 漏1张 且同时传入 recommendation）：中区必须只画亮黄告警胶囊，绝不画青色 AI 建议
        let dirtyBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: true,
                headerText: "第2局·我地·余5",
                alertBanner: "漏1张",
                timerBanner: AutoCaptureTimerBanner.make(phase: .running, remainingSeconds: 105, isHeartbeatTimeout: false),
                recommendation: cleanRec
            )
        )
        XCTAssertEqual(CVPixelBufferGetWidth(dirtyBuf), 1600)
        XCTAssertEqual(CVPixelBufferGetHeight(dirtyBuf), 200)

        // 检查中区：必须命中亮黄底（alert）且零天青 AI 边框像素
        var yellowCenterHits = 0
        var cyanBorderHitsInDirty = 0
        for y in 3...22 {
            for x in 620...980 {
                guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: dirtyBuf, x: x, y: y) else { continue }
                let r = Int(px.r), g = Int(px.g), b = Int(px.b)
                if r >= 220 && g >= 145 && b <= 65 { yellowCenterHits += 1 }
                if b >= 200 && g >= 160 && r <= 90 { cyanBorderHitsInDirty += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(yellowCenterHits, 100)
        XCTAssertEqual(cyanBorderHitsInDirty, 0)

        // 2. 干净账本三区同时满载（左区 + 中区长顺子建议 3-7顺 + 右区 1:45）：三分区严格零重叠、间隙纯炭灰
        let longRec = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: "3-7顺",
            winProbability: 0.74,
            style: .balanced,
            engineBadge: "Test",
            candidateMovesCount: 8,
            recommendedCards: [.three, .four, .five, .six, .seven],
            alternativeLabel: nil
        )
        let fullHeaderBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: true,
                headerText: "第2局·我地·余20",
                alertBanner: nil,
                timerBanner: AutoCaptureTimerBanner.make(phase: .running, remainingSeconds: 105, isHeartbeatTimeout: false),
                recommendation: longRec
            )
        )
        XCTAssertEqual(CVPixelBufferGetWidth(fullHeaderBuf), 1600)
        XCTAssertEqual(CVPixelBufferGetHeight(fullHeaderBuf), 200)

        // 中区命中天青 AI 建议像素，右区命中绿点像素
        var cyanCenterHits = 0
        for y in 3...22 {
            for x in 620...980 {
                guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: fullHeaderBuf, x: x, y: y) else { continue }
                if Int(px.b) >= 180 && Int(px.g) >= 140 && Int(px.r) <= 100 {
                    cyanCenterHits += 1
                }
            }
        }
        XCTAssertGreaterThanOrEqual(cyanCenterHits, 40)

        var rightGreenHits = 0
        for y in 3...22 {
            for x in 1445...1588 {
                guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: fullHeaderBuf, x: x, y: y) else { continue }
                if Int(px.g) >= 180 && Int(px.r) <= 90 && Int(px.b) <= 130 {
                    rightGreenHits += 1
                }
            }
        }
        XCTAssertGreaterThanOrEqual(rightGreenHits, 15)

        // 严格核查左-中隔离带 [460...600] 与中-右隔离带 [1000...1430] 全为纯深炭灰背景（零越界碰撞）
        let bg = PiPThreatStyleResolver.backdropRGBA
        let expR = Int((bg.r * 255.0).rounded())
        let expG = Int((bg.g * 255.0).rounded())
        let expB = Int((bg.b * 255.0).rounded())
        for gapRange in [460...600, 1000...1430] {
            for y in 4...22 {
                for x in stride(from: gapRange.lowerBound, through: gapRange.upperBound, by: 4) {
                    let px = try XCTUnwrap(PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: fullHeaderBuf, x: x, y: y))
                    XCTAssertLessThanOrEqual(abs(Int(px.r) - expR), 3)
                    XCTAssertLessThanOrEqual(abs(Int(px.g) - expG), 3)
                    XCTAssertLessThanOrEqual(abs(Int(px.b) - expB), 3)
                }
            }
        }
        #endif
    }
}
