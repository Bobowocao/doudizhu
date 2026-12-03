//
// V082ReleaseTests.swift
// DoudizhuCounterCoreTests (Alpha v0.8.2 - Dual/Single Row Bomb Highlight, PublicKittyRecognizer, Kitty Exclusion & DouZeroStateSnapshot)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreMedia)
import CoreGraphics
import CoreMedia
import CoreVideo
#endif

final class V082ReleaseTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    private func makeRecognizer() throws -> KnownLayoutCardRecognizer {
        let root = projectRootURL()
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        return KnownLayoutCardRecognizer(templateBank: bank)
    }

    // T_V082_1: 回归 8:1 (1600x200) 清爽单行 + 大厅余54零描边门控 + 开局后深炭灰背景保持不变 + 四张炸弹亮红/双王亮紫纯字体描边与纯白字心 + 消警归零
    @MainActor
    func testT_V082_1_DualAndSingleRowLayoutPersistenceBombRocketPixelHighlightAndNoOpacitySlider() throws {
        #if canImport(CoreGraphics) && canImport(CoreVideo) && canImport(CoreText)
        XCTAssertEqual(PiPAspectPreset.defaultPreset, .slim7to1)
        XCTAssertEqual(PiPAspectPreset.slim7to1.canvasSize, CGSize(width: 1600, height: 200))

        func countStrokePixels(
            in buffer: CVPixelBuffer,
            rect: CGRect
        ) -> (redStroke: Int, purpleStroke: Int, pureWhiteCore: Int) {
            let minX = max(0, Int(rect.minX.rounded(.down)))
            let maxX = min(CVPixelBufferGetWidth(buffer) - 1, Int(rect.maxX.rounded(.up)))
            let minY = max(0, Int(rect.minY.rounded(.down)))
            let maxY = min(CVPixelBufferGetHeight(buffer) - 1, Int(rect.maxY.rounded(.up)))
            var redCount = 0
            var purpleCount = 0
            var whiteCount = 0
            for y in minY...maxY {
                for x in minX...maxX {
                    guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: buffer, x: x, y: y) else {
                        continue
                    }
                    let r = Int(px.r)
                    let g = Int(px.g)
                    let b = Int(px.b)
                    if r >= 190 && (r - g) >= 95 && (r - b) >= 95 {
                        redCount += 1
                    } else if b >= 190 && r >= 135 && (b - g) >= 70 && (r - g) >= 40 {
                        purpleCount += 1
                    }
                    if r >= 230 && g >= 230 && b >= 230 {
                        whiteCount += 1
                    }
                }
            }
            return (redCount, purpleCount, whiteCount)
        }

        // 1. 大厅未开局状态（hasSelfHand = false, 余54）：零彩色描边
        let lobbyCounts = CardRank.initialCountMap()
        XCTAssertFalse(PiPThreatStyleResolver.shouldEnableThreatHighlight(hasSelfHand: false, counts: lobbyCounts))
        let lobbyBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(counts: lobbyCounts, hasSelfHand: false)
        )
        XCTAssertEqual(CVPixelBufferGetWidth(lobbyBuf), 1600)
        XCTAssertEqual(CVPixelBufferGetHeight(lobbyBuf), 200)
        for rank in CardRank.allCases {
            let stats = countStrokePixels(
                in: lobbyBuf,
                rect: PiPCoreGraphicsBackdropRenderer.singleRowCellRect(for: rank)
            )
            XCTAssertEqual(stats.redStroke, 0, "Lobby state must not show red bomb stroke on \(rank)")
            XCTAssertEqual(stats.purpleStroke, 0, "Lobby state must not show purple rocket stroke on \(rank)")
        }

        // 2. 已录入己方手牌正式开局（hasSelfHand = true, 外边余 <= 37）：背景恒为深炭灰，仅炸弹/王炸文字纯外描边
        var counts = CardRank.emptyCountMap()
        counts[.bigJoker] = 1
        counts[.smallJoker] = 1
        counts[.six] = 4
        counts[.seven] = 2
        counts[.three] = 0
        XCTAssertTrue(PiPThreatStyleResolver.shouldEnableThreatHighlight(hasSelfHand: true, counts: counts))

        let activeBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(counts: counts, hasSelfHand: true)
        )

        // 背景安全点必须全部保持深炭灰，炸弹/王炸格底色与常规格一致（无红/橙底与亮黄边框）
        let bgSeven = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(
                in: activeBuf,
                x: PiPCoreGraphicsBackdropRenderer.cellBackgroundSamplePoint(for: .seven).x,
                y: PiPCoreGraphicsBackdropRenderer.cellBackgroundSamplePoint(for: .seven).y
            )
        )
        XCTAssertLessThan(bgSeven.r, 55)
        XCTAssertLessThan(bgSeven.g, 55)
        XCTAssertLessThan(bgSeven.b, 65)

        for rank in [CardRank.six, .bigJoker, .smallJoker] {
            let pt = PiPCoreGraphicsBackdropRenderer.cellBackgroundSamplePoint(for: rank)
            let bg = try XCTUnwrap(PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: activeBuf, x: pt.x, y: pt.y))
            XCTAssertLessThanOrEqual(abs(Int(bg.r) - Int(bgSeven.r)), 2)
            XCTAssertLessThanOrEqual(abs(Int(bg.g) - Int(bgSeven.g)), 2)
            XCTAssertLessThanOrEqual(abs(Int(bg.b) - Int(bgSeven.b)), 2)
        }

        let sixStats = countStrokePixels(in: activeBuf, rect: PiPCoreGraphicsBackdropRenderer.singleRowCellRect(for: .six))
        XCTAssertGreaterThanOrEqual(sixStats.redStroke, 20)
        XCTAssertEqual(sixStats.purpleStroke, 0)
        XCTAssertGreaterThanOrEqual(sixStats.pureWhiteCore, 20)

        for joker in [CardRank.bigJoker, .smallJoker] {
            let jStats = countStrokePixels(in: activeBuf, rect: PiPCoreGraphicsBackdropRenderer.singleRowCellRect(for: joker))
            XCTAssertGreaterThanOrEqual(jStats.purpleStroke, 20)
            XCTAssertEqual(jStats.redStroke, 0)
            XCTAssertGreaterThanOrEqual(jStats.pureWhiteCore, 20)
        }

        let sevenStats = countStrokePixels(in: activeBuf, rect: PiPCoreGraphicsBackdropRenderer.singleRowCellRect(for: .seven))
        XCTAssertEqual(sevenStats.redStroke, 0)
        XCTAssertEqual(sevenStats.purpleStroke, 0)

        let threeStats = countStrokePixels(in: activeBuf, rect: PiPCoreGraphicsBackdropRenderer.singleRowCellRect(for: .three))
        XCTAssertEqual(threeStats.redStroke, 0)
        XCTAssertEqual(threeStats.purpleStroke, 0)

        // 3. 炸弹降为 3 张、小王打出后：亮红/亮紫描边立即完全消失
        counts[.six] = 3
        counts[.smallJoker] = 0
        let cooledBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(counts: counts, hasSelfHand: true)
        )
        for rank in [CardRank.six, .bigJoker, .smallJoker] {
            let stats = countStrokePixels(
                in: cooledBuf,
                rect: PiPCoreGraphicsBackdropRenderer.singleRowCellRect(for: rank)
            )
            XCTAssertEqual(stats.redStroke, 0)
            XCTAssertEqual(stats.purpleStroke, 0)
        }
        #else
        throw XCTSkip("CoreGraphics/CoreVideo/CoreText required")
        #endif
    }

    // T_V082_2: 实拍顶部 3 张明底牌（fig1 5/3/3）+ 加倍放大底牌（fig_1000 K/Q/10）精准识别与整局锁定、换局清零及遮挡安全返回 nil
    @MainActor
    func testT_V082_2_RealTopCenterAndDoublingPublicKittyRecognitionLockResetAndOcclusionGuard() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let v070Dir = root.appendingPathComponent("dataset/real_regression_v070_20261130")
        let v071Dir = root.appendingPathComponent("dataset/real_regression_v071_20261130")
        let v073Dir = root.appendingPathComponent("dataset/real_game_v073_20261130")
        let recognizer = try makeRecognizer()

        // 1. fig1 无遮挡顶中 3 张小底牌: 5♥ 3♠ 3♣
        let fig1Buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v070Dir.appendingPathComponent("fig1_0831_self_drop_15_30bcda66.jpg")))
        let fig1Rep = try recognizer.buildReport(from: fig1Buf, sourceLabel: "fig1_kitty")
        XCTAssertEqual(fig1Rep.publicKittyDetected, [.five, .three, .three])
        XCTAssertEqual(fig1Rep.publicKittySource, .topCenterMini)

        let tracker = GameTrackerState(roundId: "v082-kitty-lock")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        _ = pipeline.processReport(fig1Rep, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(pipeline.lockedPublicKitty, [.five, .three, .three])
        XCTAssertEqual(pipeline.publicKittyLockSource, .topCenterMini)
        XCTAssertEqual(tracker.publicKitty, [.five, .three, .three])

        tracker.startNewRound(archiveReason: "test_kitty_reset")
        pipeline.resetPipelineHistory()
        XCTAssertTrue(pipeline.lockedPublicKitty.isEmpty)
        XCTAssertNil(pipeline.publicKittyLockSource)
        XCTAssertTrue(pipeline.landlordGuaranteedKitty.isEmpty)
        XCTAssertTrue(tracker.publicKitty.isEmpty)

        // 2. fig_1000 加倍居中放大底牌: K Q 10
        let fig1000Buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v071Dir.appendingPathComponent("fig_1000_double_kitty_05165448.jpg")))
        let fig1000Rep = try recognizer.buildReport(from: fig1000Buf, sourceLabel: "fig1000_kitty")
        XCTAssertEqual(fig1000Rep.publicKittyDetected, [.king, .queen, .ten])
        XCTAssertEqual(fig1000Rep.publicKittySource, .doublingCenterEnlarged)

        // 3. 顶部被画中画遮挡样本（f01 与 fig3）必须安全返回 nil / 空数组，绝不盲猜
        let f01Buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v073Dir.appendingPathComponent("f01_0253_open_r20_e635c578.jpg")))
        let f01Rep = try recognizer.buildReport(from: f01Buf, sourceLabel: "f01_occluded_kitty")
        XCTAssertTrue(f01Rep.publicKittyDetected.isEmpty)
        XCTAssertNil(f01Rep.publicKittySource)

        let fig3Buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v070Dir.appendingPathComponent("fig3_0843_r11_midgame_44443333_d4239e60.jpg")))
        let fig3Rep = try recognizer.buildReport(from: fig3Buf, sourceLabel: "fig3_occluded_kitty")
        XCTAssertTrue(fig3Rep.publicKittyDetected.isEmpty)
        XCTAssertNil(fig3Rep.publicKittySource)
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // T_V082_3: 明底牌（农民池剪枝唯一解 + 地主漏记残局挤压 + 地主未解悬案保守安全锁）
    @MainActor
    func testT_V082_3_PublicKittyFarmerPruningLandlordSqueezeAndConservativeSafetyLock() {
        let baseSelf17: [CardRank] = [
            .bigJoker, .smallJoker, .two, .two,
            .ace, .ace, .king, .king, .king,
            .queen, .queen, .queen, .jack, .jack, .jack,
            .nine, .nine,
        ]

        // 用例 A: 右家地主锁定底牌 [K, Q, 10]，之前已可见打出 Q 与 10（保底未出只剩 K），外边仅剩 {J:1, K:1}，左家农民漏 1 张单牌 -> 唯一解自动补扣 J!
        do {
            let tracker = GameTrackerState(roundId: "kitty-A")
            let engine = MissingPlayExclusionEngine()
            XCTAssertTrue(tracker.setSelfHand(baseSelf17))
            tracker.setLockedLandlordIfNeeded(.right)
            tracker.setLockedPublicKittyMetadata([.king, .queen, .ten])

            // 构造其余外边已出牌（使外边未知牌精确收束为 {K:1, J:1, Q:1, 10:1} -> 再打掉右家 Q 与 10，剩 {K:1, J:1}）
            let initialLeftDraws: [(String, PlayerSeat, [CardRank])] = [
                ("a-l1", .left, [.three, .three, .three, .three]),
                ("a-l2", .left, [.four, .four, .four, .four]),
                ("a-l3", .left, [.five, .five, .five, .five]),
                ("a-l4", .left, [.six, .six, .six, .six]),
            ]
            let initialRightDraws: [(String, PlayerSeat, [CardRank])] = [
                ("a-r1", .right, [.seven, .seven, .seven, .seven]),
                ("a-r2", .right, [.eight, .eight, .eight, .eight]),
                ("a-r3", .right, [.nine, .nine, .ten, .ten, .ten]), // invalid? Let's use legal single/triple/straight!
            ]
            _ = initialRightDraws

            let validLeft: [(String, PlayerSeat, [CardRank])] = [
                ("a-l1", .left, [.three, .three, .three, .three]),
                ("a-l2", .left, [.four, .four, .four, .four]),
                ("a-l3", .left, [.five, .five, .five, .five]),
                ("a-l4", .left, [.six, .six, .six, .six]),
            ]
            let validRight: [(String, PlayerSeat, [CardRank])] = [
                ("a-r1", .right, [.seven, .seven, .seven, .seven]),
                ("a-r2", .right, [.eight, .eight, .eight, .eight]),
                ("a-r3", .right, [.nine, .nine]),
                ("a-r4", .right, [.ten, .ten, .ten]),
                ("a-r5", .right, [.ace, .ace]),
                ("a-r6", .right, [.two, .two]),
                ("a-r7", .right, [.queen]),
                ("a-r8", .right, [.ten]),
            ]
            var regPlays: [(seat: PlayerSeat, cards: [CardRank])] = []
            for item in validLeft + validRight {
                XCTAssertTrue(tracker.recordPlay(eventId: item.0, player: item.1, cards: item.2, confidence: 0.96, enforceBeatRule: false))
                regPlays.append((item.1, item.2))
            }
            _ = initialLeftDraws

            // 此时 left 出 16 张余 1，right 出 18 张余 2? 统计一下 right 出的张数: 4+4+2+3+2+2+1+1 = 19 张，右剩 1 张 (正是 K)!
            XCTAssertEqual(tracker.unknownOutsideHandTotal, 2)
            XCTAssertEqual(tracker.unknownOutsideHand[.king], 1)
            XCTAssertEqual(tracker.unknownOutsideHand[.jack], 1)

            let pre = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 1,
                screenRightCount: 1,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: regPlays,
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .queen, .ten]
            )
            XCTAssertEqual(pre.summary.landlordGuaranteedKitty, [.king])
            XCTAssertTrue(pre.summary.landlordEndgameKittyLocked)

            // 左家农民漏截打出唯一可出的 1 张单牌（cL: 1 -> 0, cR: 1）
            let step = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 0,
                screenRightCount: 1,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: [],
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .queen, .ten]
            )
            XCTAssertTrue(step.didMutateDeck)
            XCTAssertEqual(step.deducedPlays.count, 1)
            XCTAssertEqual(step.deducedPlays.first?.seat, .left)
            XCTAssertEqual(step.deducedPlays.first?.cards, [.jack])
            XCTAssertEqual(step.summary.alertLevel, .normal)
            XCTAssertNil(step.summary.pipAlertText)
            XCTAssertTrue(step.summary.exclusionRuleHits.contains(where: { $0.contains("明底牌农民池剪枝") }))
        }

        // 用例 B: 地主漏记挤压（右地主保底底牌 [K, K, 10] 共 3 张，外边剩 {K:2, 10:1, 9:2}；地主漏截 2 张后余 1 张 -> 必须含 >= 2 张底牌 -> 仅 [K, K] 合法收敛！）
        do {
            let selfB: [CardRank] = [
                .bigJoker, .smallJoker, .two, .two,
                .ace, .ace, .king, .king,
                .queen, .queen, .queen, .queen, .jack, .jack, .jack, .jack, .ten,
            ]
            let tracker = GameTrackerState(roundId: "kitty-B")
            let engine = MissingPlayExclusionEngine()
            XCTAssertTrue(tracker.setSelfHand(selfB))
            tracker.setLockedLandlordIfNeeded(.right)
            tracker.setLockedPublicKittyMetadata([.king, .king, .ten])

            let prepPlays: [(String, PlayerSeat, [CardRank])] = [
                ("b-l1", .left, [.three, .three, .three, .three]),
                ("b-l2", .left, [.four, .four, .four, .four]),
                ("b-l3", .left, [.five, .five, .five, .five]),
                ("b-l4", .left, [.ten, .ten]),
                ("b-l5", .left, [.six]), // left 15 played, 2 left (farmer playing 10s must NOT decrement landlord K_min[10])
                ("b-r1", .right, [.seven, .seven, .seven, .seven]),
                ("b-r2", .right, [.eight, .eight, .eight, .eight]),
                ("b-r3", .right, [.nine, .nine]),
                ("b-r4", .right, [.six, .six, .six]),
                ("b-r5", .right, [.ace, .ace]),
                ("b-r6", .right, [.two, .two]), // right 17 played, 3 left (landlord played 0 K and 0 10)
            ]
            var regPlays: [(seat: PlayerSeat, cards: [CardRank])] = []
            for item in prepPlays {
                XCTAssertTrue(tracker.recordPlay(eventId: item.0, player: item.1, cards: item.2, confidence: 0.96, enforceBeatRule: false))
                regPlays.append((item.1, item.2))
            }
            XCTAssertEqual(tracker.unknownOutsideHandTotal, 5) // {K:2, 10:1, 9:2}

            _ = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 2,
                screenRightCount: 3,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: regPlays,
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .king, .ten]
            )

            // 地主漏截 2 张后余牌 c_R = 1 (K_sum=3 > c_R=1 -> 至少消耗 2 张底牌，直接淘汰 [9, 9] 收敛到 [K, K]!)
            let squeeze = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 2,
                screenRightCount: 1,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: [],
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .king, .ten]
            )
            XCTAssertTrue(squeeze.didMutateDeck)
            XCTAssertEqual(squeeze.deducedPlays.first?.seat, .right)
            XCTAssertEqual(squeeze.deducedPlays.first?.cards, [.king, .king])
            XCTAssertEqual(squeeze.summary.landlordGuaranteedKitty, [.ten])
            XCTAssertTrue(squeeze.summary.landlordEndgameKittyLocked)
        }

        // 用例 C: 保守安全锁（地主名下存在未解漏记悬案时，禁止用明底牌剪枝农民候选，确保 0% 误扣）
        do {
            let tracker = GameTrackerState(roundId: "kitty-C")
            let engine = MissingPlayExclusionEngine()
            XCTAssertTrue(tracker.setSelfHand(baseSelf17))
            tracker.setLockedLandlordIfNeeded(.right)
            tracker.setLockedPublicKittyMetadata([.king, .queen, .ten])

            let prepC: [(String, PlayerSeat, [CardRank])] = [
                ("c-l1", .left, [.three, .three, .three, .three]),
                ("c-l2", .left, [.four, .four, .four, .four]),
                ("c-l3", .left, [.five, .five, .five, .five]),
                ("c-l4", .left, [.six, .six, .six]), // left played 15 -> 2 left
                ("c-r1", .right, [.seven, .seven, .seven, .seven]),
                ("c-r2", .right, [.eight, .eight, .eight, .eight]),
                ("c-r3", .right, [.nine]),
                ("c-r4", .right, [.ten, .ten, .ten]),
                ("c-r5", .right, [.ace, .ace]),
                ("c-r6", .right, [.two, .two]),
                ("c-r7", .right, [.queen]),
                ("c-r8", .right, [.ten]), // right played 18 -> 2 left; unknown = {K:1, J:1, 9:1, 6:1} (4 cards)
            ]
            var regPlays: [(seat: PlayerSeat, cards: [CardRank])] = []
            for item in prepC {
                XCTAssertTrue(tracker.recordPlay(eventId: item.0, player: item.1, cards: item.2, confidence: 0.96, enforceBeatRule: false))
                regPlays.append((item.1, item.2))
            }
            _ = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 2,
                screenRightCount: 2,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: regPlays,
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .queen, .ten]
            )

            // Step 1: 地主先漏截 1 张 (c_R: 2 -> 1)，留下地主未解悬案（多候选）
            let llMiss = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 2,
                screenRightCount: 1,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: [],
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .queen, .ten]
            )
            XCTAssertFalse(llMiss.didMutateDeck)
            XCTAssertEqual(engine.activeMysteries.filter { $0.seat == .right && $0.status == .pending }.count, 1)

            // Step 2: 接着农民左家也漏截 1 张 (c_L: 2 -> 1)。由于地主名下存在未解悬案，保守安全锁必须禁止用 K_min=[K] 剪枝农民，绝不误扣！
            let farmerMiss = engine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: [],
                screenLeftCount: 1,
                screenRightCount: 1,
                leftRejectionReason: nil,
                rightRejectionReason: nil,
                registeredPlaysThisFrame: [],
                selfHealedCountThisFrame: 0,
                lockedPublicKitty: [.king, .queen, .ten]
            )
            XCTAssertFalse(farmerMiss.didMutateDeck)
            XCTAssertTrue(farmerMiss.deducedPlays.isEmpty)
            XCTAssertEqual(farmerMiss.summary.delta, 2)
            XCTAssertEqual(farmerMiss.summary.pipAlertText, "漏2张")
            XCTAssertFalse(farmerMiss.summary.exclusionRuleHits.contains(where: { $0.contains("明底牌农民池剪枝") }))
        }
    }

    // T_V082_4: DouZeroStateSnapshot 只读数据契约完整性校验（全 11 帧实拍回放 + 明底牌锁定场景）
    @MainActor
    func testT_V082_4_DouZeroStateSnapshotCompletenessOnFullGame() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let v073Dir = root.appendingPathComponent("dataset/real_game_v073_20261130")
        let v070Dir = root.appendingPathComponent("dataset/real_regression_v070_20261130")
        let recognizer = try makeRecognizer()

        // 1. 跑完 11 帧实拍对局后导出只读快照，校验手牌、角色、未知余牌与出牌历史序列 100% 同步
        let tracker = GameTrackerState(roundId: "douzero-snap-11")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let files = [
            "f01_0253_open_r20_e635c578.jpg",
            "f02_0253_l7_r6red_d19028ff.jpg",
            "f03_0253_lk_rq_r18_ca13ceb5.jpg",
            "f04_0254_lsj_r2_3e13c096.jpg",
            "f05_0254_l76543_89658f76.jpg",
            "f06_0254_r87654_901b5cfd.jpg",
            "f07_0254_rj_c58ebe8a.jpg",
            "f08_0254_la_l8_71904e39.jpg",
            "f09_0254_rbj_l8_r10_0517f839.jpg",
            "f10_0254_22299_aaa33_50398573.jpg",
            "f11_0254_r10101010_e0b3e564.jpg",
        ]
        for (idx, file) in files.enumerated() {
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v073Dir.appendingPathComponent(file)))
            _ = try pipeline.processRawBuffer(
                buf,
                sourceLabel: file,
                recognizer: recognizer,
                tracker: tracker,
                sourceKind: .appIntent,
                receivedAt: Date().addingTimeInterval(Double(idx))
            )
        }

        let snap = pipeline.makeDouZeroStateSnapshot(tracker: tracker)
        XCTAssertEqual(snap.roundSequence, tracker.roundSequence)
        XCTAssertEqual(snap.roundId, tracker.roundId)
        XCTAssertEqual(snap.selfHand, tracker.knownHand)
        XCTAssertEqual(snap.selfHandCards.count, 16)
        XCTAssertEqual(snap.landlordSeat, .rightOpponent)
        XCTAssertEqual(snap.selfRole, .landlordUpriver)
        XCTAssertEqual(snap.unknownOutsideHand, tracker.unknownOutsideHand)
        XCTAssertEqual(snap.leftRemainingCount, 3)
        XCTAssertEqual(snap.rightRemainingCount, 1)
        XCTAssertFalse(snap.playHistory.isEmpty)
        XCTAssertEqual(snap.lastValidPlay, snap.playHistory.last)
        XCTAssertEqual(snap.lastValidPlay?.seat, .right)
        XCTAssertEqual(snap.lastValidPlay?.cards, [.ten, .ten, .ten, .ten])
        XCTAssertTrue(snap.isLedgerClean)

        // 2. 在含顶部明底牌的无遮挡样本 (fig1) 中校验 publicKittyCards 与 landlordSeat 字段一致性
        let trackerK = GameTrackerState(roundId: "douzero-snap-kitty")
        let pipelineK = AutoFramePipeline(traceLogURL: nil)
        let fig1Buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v070Dir.appendingPathComponent("fig1_0831_self_drop_15_30bcda66.jpg")))
        _ = try pipelineK.processRawBuffer(fig1Buf, sourceLabel: "fig1", recognizer: recognizer, tracker: trackerK, sourceKind: .appIntent)
        let snapK = pipelineK.makeDouZeroStateSnapshot(tracker: trackerK)
        XCTAssertEqual(snapK.landlordSeat, .selfPlayer)
        XCTAssertEqual(snapK.selfRole, .landlord)
        XCTAssertEqual(snapK.publicKittyCards, [.five, .three, .three])
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }
}
