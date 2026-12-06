//
// V122AntiSelfLockoutTests.swift
// DoudizhuCounterCoreTests (v1.2.2 Build 33 - 状态机防自锁根治版 5 项闭环单测)
//
@testable import DoudizhuCounterCore
import Foundation
import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif

final class V122AntiSelfLockoutTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeReport(
        label: String,
        hand: [CardRank?],
        tableStatus: String? = nil,
        tablePlays: [TableSeatPlay] = [],
        leftCount: Int?,
        rightCount: Int?,
        kitty: [CardRank] = [],
        isBidding: Bool = false,
        isSelfTurn: Bool = false,
        isFreeLead: Bool = false,
        hitFeatures: [String] = [],
        recognizedAt: Date = Date()
    ) -> ScreenshotRecognitionReport {
        let readings: [RecognizedCardReading] = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 140 + idx * 75, y: 740, width: 65, height: 110),
                confidence: rank != nil ? 0.99 : 0.40,
                margin: rank != nil ? 0.35 : 0.02,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: recognizedAt,
                status: rank != nil ? .confirmed : .failed,
                anomalyNote: nil
            )
        }
        let visiblePlays = tablePlays.filter { $0.status == "visible" && !$0.cards.isEmpty }
        let hasObscured = tablePlays.contains { $0.status != "visible" }
        let resolvedStatus = tableStatus ?? (hasObscured ? "obscured" : (visiblePlays.isEmpty ? "empty" : "visible"))
        let fp = visiblePlays.isEmpty ? nil : visiblePlays.map { "\($0.seat.rawValue):\($0.fingerprint ?? "")" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v2-dual-coreml",
            readings: readings,
            handRanks: hand,
            tableStatus: resolvedStatus,
            tableCards: visiblePlays.flatMap(\.cards),
            tableBox: visiblePlays.first?.box,
            tableGuide: nil,
            tableFingerprint: fp,
            tablePlays: tablePlays,
            leftRemainingCount: leftCount,
            rightRemainingCount: rightCount,
            leftCountConfidence: leftCount != nil ? 0.99 : nil,
            rightCountConfidence: rightCount != nil ? 0.99 : nil,
            leftCountRejectionReason: nil,
            rightCountRejectionReason: nil,
            publicKittyDetected: kitty,
            publicKittySource: kitty.count == 3 ? .topCenterMini : nil,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: recognizedAt,
            processingTimeMs: 22.0,
            anomalyState: nil,
            landlordHatResult: nil,
            isBiddingOrDoublingStage: isBidding,
            isSelfActionTurnVisible: isSelfTurn,
            isFreeLeadTurn: isFreeLead,
            isCannotBeatVisible: false,
            selfTurnHitFeatures: hitFeatures
        )
    }

    private func seatPlay(_ seat: PlayerSeat, _ cards: [CardRank], tag: String) -> TableSeatPlay {
        let midX = seat == .left ? 650 : (seat == .right ? 1900 : 1260)
        return TableSeatPlay(
            seat: seat,
            status: "visible",
            cards: cards,
            box: IntRect(x: midX - 60, y: 260, width: 120, height: 150),
            fingerprint: "v122-\(tag)",
            minConfidence: 0.99,
            minMargin: 0.35
        )
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    private func loadCalibratedBuffer(_ relativePath: String) throws -> BGRImageBuffer {
        let url = projectRootURL().appendingPathComponent(relativePath)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw NSError(domain: "V122", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot load image at \(url.path)"])
        }
        let targetW = BGRImageBuffer.calibratedWidth
        let targetH = BGRImageBuffer.calibratedHeight
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let ctx = CGContext(
            data: &rgba,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        var bgr = [UInt8](repeating: 0, count: targetW * targetH * 3)
        for i in 0..<(targetW * targetH) {
            bgr[i * 3 + 0] = rgba[i * 4 + 2]
            bgr[i * 3 + 1] = rgba[i * 4 + 1]
            bgr[i * 3 + 2] = rgba[i * 4 + 0]
        }
        return BGRImageBuffer(width: targetW, height: targetH, bytes: bgr)
    }
    #endif

    // MARK: - 1. 真机局 1 完整回放 (19:16:18 -> 19:16:22(16出大误读5) -> 19:16:26(15) -> 19:16:48)

    @MainActor
    func testT_V122_1_RealRound1Replay_191618_to_191648_ZeroFalseResetZeroFuse() throws {
        let tracker = GameTrackerState(roundId: "v122-r1-replay")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)

        let t0 = Date(timeIntervalSince1970: 1_764_950_000)
        let self17: [CardRank] = [
            .smallJoker, .two, .two, .ace, .ace, .king, .queen, .queen, .jack,
            .ten, .nine, .eight, .seven, .six, .five, .four, .four,
        ]
        let kitty: [CardRank] = [.king, .queen, .ten]

        // 开局：右地主20、左农民17、我方17
        let fOpen = pipeline.processReport(
            makeReport(label: "19:16:10_open", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20, kitty: kitty, recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        XCTAssertFalse(fOpen.diagnostic.autoResetTriggered)

        // 19:16:18：右地主出三带一 3 3 3 5（20 -> 16）
        let r18 = pipeline.processReport(
            makeReport(label: "19:16:18_r3335", hand: self17.map { Optional($0) }, tablePlays: [seatPlay(.right, [.three, .three, .three, .five], tag: "r3335")], leftCount: 17, rightCount: 16, kitty: kitty, recognizedAt: t0.addingTimeInterval(4)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(4)
        )
        XCTAssertEqual(r18.decision, .acceptedAutoRegistered)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 16)

        // 19:16:20：我方出 三带一 4 4 + 待算；简化为先出 7 7 -> 等下步，先由我方跟 三带一 Q Q Q 4? 让右家到单牌轮次：
        // 我方出 10..，改为右家出 单K (16->15)? 不，题意现场是「16 出大王剩 15 却误读成 5」：
        // 所以令左家先出 2，我方要不起/过牌，下一帧 19:16:22 右家出 大王（16 -> 15 但误读成 5）！
        let r19Left = pipeline.processReport(
            makeReport(label: "19:16:20_left_2", hand: self17.map { Optional($0) }, tablePlays: [seatPlay(.left, [.two], tag: "l2")], leftCount: 16, rightCount: 16, kitty: kitty, recognizedAt: t0.addingTimeInterval(7)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(7)
        )
        XCTAssertEqual(r19Left.decision, .acceptedAutoRegistered)

        // 19:16:22：关键现场！右家打出大王（实际 16 - 1 = 15），但十位 '1' 被大王特效遮挡导致视觉报 right = 5！
        let r22 = pipeline.processReport(
            makeReport(label: "19:16:22_rBJ_occluded5", hand: self17.map { Optional($0) }, tablePlays: [seatPlay(.right, [.bigJoker], tag: "rbj")], leftCount: 16, rightCount: 5, kitty: kitty, recognizedAt: t0.addingTimeInterval(10)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(tracker.roundSequence, 1, "同手牌 + 可见出牌十位补全绝不允许触发换局")
        XCTAssertFalse(r22.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 15, "16 出大王误读 5 必须自动补全十位为 15")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI)
        XCTAssertEqual(tracker.playedCards[.bigJoker], 1)

        // 19:16:26：右家角标清晰恢复 15，桌面转入左家过/我方出对4 (17 -> 15)
        let self15 = Array(self17.dropLast(2)) // drops .four, .four
        let r26 = pipeline.processReport(
            makeReport(label: "19:16:26_clear15", hand: self15.map { Optional($0) }, tablePlays: [seatPlay(.selfSeat, [.four, .four], tag: "s44")], leftCount: 16, rightCount: 15, kitty: kitty, recognizedAt: t0.addingTimeInterval(14)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(14)
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertFalse(r26.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI)

        // 19:16:48：平滑推进至中后盘（左家 9 8 7 6 5 -> 11，右家 K -> 14）轮到我方，斗零正常触发推理
        _ = pipeline.processReport(
            makeReport(label: "19:16:38_lstr", hand: self15.map { Optional($0) }, tablePlays: [seatPlay(.left, [.nine, .eight, .seven, .six, .five], tag: "lstr")], leftCount: 11, rightCount: 15, kitty: kitty, recognizedAt: t0.addingTimeInterval(20)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(20)
        )
        let r48 = pipeline.processReport(
            makeReport(label: "19:16:48_rK_selfTurn", hand: self15.map { Optional($0) }, tablePlays: [seatPlay(.right, [.king], tag: "rk")], leftCount: 11, rightCount: 14, kitty: kitty, isSelfTurn: true, recognizedAt: t0.addingTimeInterval(30)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(30)
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertFalse(r48.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI)
        let snap = pipeline.makeDouZeroStateSnapshot(tracker: tracker, isFreeLead: false)
        let rec = try XCTUnwrap(pipeline.decisionEngine.recommendPlay(snapshot: snap, targetToBeat: DoudizhuRules.classify([.king]), style: .balanced))
        XCTAssertFalse(rec.primaryLabel.isEmpty)
    }

    // MARK: - 2. 角标十位遮挡几何 + 左半侧高能特效校验

    func testT_V122_2_OpponentBadgeSingleDigitGeometryRejectsOccludedTensDigit() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let clean = try loadCalibratedBuffer("dataset/real_game_v073_20261130/f05_0254_l76543_89658f76.jpg")
        let cleanReading = OpponentCountRecognizer.recognize(calibratedBuffer: clean)
        let cleanLeft = try XCTUnwrap(cleanReading.left.count, "真实居中个位数角标应正常识别")
        let cleanRight = try XCTUnwrap(cleanReading.right.count, "真实两位数右角标应正常识别")
        XCTAssertGreaterThanOrEqual(cleanRight, 10)

        let w = clean.width
        let h = clean.height

        // 场景 A：纯角标蓝遮掉右家十位 '1'（x=2184..2212），仅露出右偏个位数字 -> 必须因 centerX 明显偏右直接返回 nil
        var bytesOffCenter = clean.bytes
        for y in 262..<352 {
            let row = y * w
            for x in 2184..<2212 {
                let p = (row + x) * 3
                bytesOffCenter[p + 0] = 178 // B
                bytesOffCenter[p + 1] = 122 // G
                bytesOffCenter[p + 2] = 90  // R
            }
        }
        let bufOffCenter = BGRImageBuffer(width: w, height: h, bytes: bytesOffCenter)
        let resOffCenter = OpponentCountRecognizer.recognize(calibratedBuffer: bufOffCenter)
        XCTAssertEqual(resOffCenter.left.count, cleanLeft)
        XCTAssertNil(resOffCenter.right.count, "两位数左半侧被遮仅剩右偏个位数字时，严禁误报为高置信个位数")
        XCTAssertTrue(resOffCenter.right.badgeDetected)

        // 场景 B：大王金红高能光斑覆盖角标左半侧（同时盖住十位 '1' 并产生左半侧非标准色偏）-> 直接判遮挡返回 nil
        var bytesVFX = clean.bytes
        for y in 265..<348 {
            let row = y * w
            for x in 2184..<2212 {
                let p = (row + x) * 3
                bytesVFX[p + 0] = 75   // low B
                bytesVFX[p + 1] = 155  // gold G
                bytesVFX[p + 2] = 235  // warm R (left strip VFX glow)
            }
        }
        let bufVFX = BGRImageBuffer(width: w, height: h, bytes: bytesVFX)
        let resVFX = OpponentCountRecognizer.recognize(calibratedBuffer: bufVFX)
        XCTAssertNil(resVFX.right.count, "十位被金红大王光效遮挡时严禁输出假个位数")
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // MARK: - 3. 农民满 17 张未出牌时 15 -> 5 -> 15（全张数同手牌锁局 + 回弹自愈）

    @MainActor
    func testT_V122_3_Full17FarmerHand_15_to_5_to_15_NoFalseResetAndAutoHeals() {
        let tracker = GameTrackerState(roundId: "v122-full17-rebound")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let t0 = Date(timeIntervalSince1970: 1_764_951_000)

        let self17: [CardRank] = [
            .bigJoker, .two, .ace, .ace, .king, .king, .queen, .queen,
            .jack, .jack, .ten, .ten, .nine, .eight, .seven, .six, .five,
        ]

        // 开局右地主 20、左农民 17、我方满 17 未出牌
        _ = pipeline.processReport(
            makeReport(label: "open", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20, kitty: [.king, .four, .three], recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        // 右家出 5 张顺子（20 -> 15），我方仍满 17 张未出牌
        _ = pipeline.processReport(
            makeReport(label: "r_str5", hand: self17.map { Optional($0) }, tablePlays: [seatPlay(.right, [.seven, .six, .five, .four, .three], tag: "rstr")], leftCount: 17, rightCount: 15, kitty: [.king, .four, .three], recognizedAt: t0.addingTimeInterval(3)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(3)
        )
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 15)

        // 帧 1：无桌面牌突然 15 -> 5 -> 触发 1 帧缓刑，暂维持 15，0 换局 0 悬案
        let fDrop1 = pipeline.processReport(
            makeReport(label: "drop1_5", hand: self17.map { Optional($0) }, tablePlays: [], leftCount: 17, rightCount: 5, kitty: [.king, .four, .three], recognizedAt: t0.addingTimeInterval(6)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(6)
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertFalse(fDrop1.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 15, "无牌暴跌第 1 帧必须进入缓刑暂维持 15")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)

        // 帧 2：连续第 2 帧无桌面牌仍读成 5 -> 正式放行计入 10 张漏牌悬案（不触发换局）
        let fDrop2 = pipeline.processReport(
            makeReport(label: "drop2_5", hand: self17.map { Optional($0) }, tablePlays: [], leftCount: 17, rightCount: 5, kitty: [.king, .four, .three], recognizedAt: t0.addingTimeInterval(9)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(9)
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertFalse(fDrop2.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 5)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 10)

        // 帧 3：清晰帧右家角标恢复为 15（我方仍持原 17 张未变）-> 绝对禁止换局、严禁报「异常跳升忽略」、自动消案！
        let fRecover = pipeline.processReport(
            makeReport(label: "recover_15", hand: self17.map { Optional($0) }, tablePlays: [], leftCount: 17, rightCount: 15, kitty: [.king, .four, .three], recognizedAt: t0.addingTimeInterval(12)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(12)
        )
        XCTAssertEqual(tracker.roundSequence, 1, "我方手牌无新牌时，对手角标 5 -> 15 绝不能误切第 2 局")
        XCTAssertFalse(fRecover.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 15, "角标恢复 15 必须被接纳并向上修正")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0, "假漏牌悬案差额必须自动回滚清零")
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI)
        XCTAssertFalse(fRecover.summary.contains("异常跳升"), "合法范围内回弹严禁报异常跳升忽略: \(fRecover.summary)")
    }

    // MARK: - 4. 己方手牌伴随对手出牌误触发 syncSelfHandReduction 后次帧清晰回滚

    @MainActor
    func testT_V122_4_SelfHandTransientOcclusionHealRollbackWithOpponentPlay() {
        let tracker = GameTrackerState(roundId: "v122-self-rollback")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let t0 = Date(timeIntervalSince1970: 1_764_952_000)

        let open17: [CardRank] = [
            .king, .queen, .queen, .queen, .queen, .jack, .ten, .nine, .eight,
            .seven, .six, .five, .four, .four, .four, .three, .three,
        ]
        let afterSelf7: [CardRank] = [
            .king, .queen, .queen, .queen, .queen, .four, .four, .four, .three, .three,
        ]
        let occluded8: [CardRank] = [
            .king, .queen, .queen, .four, .four, .four, .three, .three,
        ]

        _ = pipeline.processReport(
            makeReport(label: "open", hand: open17.map { Optional($0) }, leftCount: 20, rightCount: 17, recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        _ = pipeline.processReport(
            makeReport(label: "l2", hand: open17.map { Optional($0) }, tablePlays: [seatPlay(.left, [.two], tag: "l2")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(2)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(2)
        )
        _ = pipeline.processReport(
            makeReport(label: "self_str", hand: afterSelf7.map { Optional($0) }, tablePlays: [seatPlay(.selfSeat, [.five, .six, .seven, .eight, .nine, .ten, .jack], tag: "sstr")], leftCount: 19, rightCount: 17, recognizedAt: t0.addingTimeInterval(5)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(tracker.knownHandTotal, 10)

        // 遮挡帧同时伴随右家出牌 对K（17 -> 15），导致 hasActionableOpponentSignal == true 下误扣手牌 Q Q
        let outOccluded = pipeline.processReport(
            makeReport(label: "occluded_with_rKK", hand: occluded8.map { Optional($0) }, tablePlays: [seatPlay(.right, [.king, .king], tag: "rkk")], leftCount: 19, rightCount: 15, recognizedAt: t0.addingTimeInterval(8)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(8)
        )
        XCTAssertEqual(outOccluded.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 8)

        // 下一帧清晰手牌恢复 10 张（Q Q 重现），同时左家出 单2 (19 -> 18) -> 必须自动回滚 Q Q，绝不报「局中手牌异常新增」
        let outRecovered = pipeline.processReport(
            makeReport(label: "recovered10", hand: afterSelf7.map { Optional($0) }, tablePlays: [seatPlay(.left, [.two], tag: "l2b")], leftCount: 18, rightCount: 15, recognizedAt: t0.addingTimeInterval(11)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(11)
        )
        XCTAssertEqual(outRecovered.decision, .acceptedAutoRegistered, "恢复原手牌绝不能被判异常拦截: \(outRecovered.diagnostic.failureOrRejectionReason ?? "")")
        XCTAssertFalse((outRecovered.diagnostic.failureOrRejectionReason ?? "").contains("局中手牌异常新增"))
        XCTAssertEqual(tracker.knownHandTotal, 10)
        XCTAssertEqual(tracker.knownHand[.queen], 4)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    // MARK: - 5. 熔断可逆复活测试：假悬案触发熔断 -> 次帧清晰角标回弹自愈 -> 当帧解除熔断并恢复斗零

    @MainActor
    func testT_V122_5_ReversibleConflictFuseAutoUnsealsAndResumesDouZero() throws {
        let tracker = GameTrackerState(roundId: "v122-reversible-fuse")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        pipeline.setDouZeroEnabled(true)
        let t0 = Date(timeIntervalSince1970: 1_764_953_000)

        let self17: [CardRank] = [
            .bigJoker, .two, .two, .ace, .king, .queen, .queen, .jack, .ten,
            .nine, .eight, .seven, .six, .five, .four, .three, .three,
        ]
        let self16 = Array(self17.dropFirst()) // Self plays 大王 -> leaves 16 cards

        // 开局：右地主 20，左 17，己方 17
        _ = pipeline.processReport(
            makeReport(label: "open", hand: self17.map { Optional($0) }, leftCount: 17, rightCount: 20, kitty: [.ace, .king, .ten], recognizedAt: t0),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0
        )
        // 右地主先出 单7 (20 -> 19)
        _ = pipeline.processReport(
            makeReport(label: "r7", hand: self17.map { Optional($0) }, tablePlays: [seatPlay(.right, [.seven], tag: "r7")], leftCount: 17, rightCount: 19, kitty: [.ace, .king, .ten], recognizedAt: t0.addingTimeInterval(3)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(3)
        )
        // 我方打出 大王 (17 -> 16)
        _ = pipeline.processReport(
            makeReport(label: "selfBJ", hand: self16.map { Optional($0) }, tablePlays: [seatPlay(.selfSeat, [.bigJoker], tag: "sbj")], leftCount: 17, rightCount: 19, kitty: [.ace, .king, .ten], recognizedAt: t0.addingTimeInterval(6)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(6)
        )

        // 假角标下降：右家误读 19 -> 18（无人能单张大过已出大王，1 张悬案规则 2 候选归零 -> 安全降级 .opaque 不熔断，斗零持续在线不罢工）
        let fConflict = pipeline.processReport(
            makeReport(label: "fake_r18_conflict", hand: self16.map { Optional($0) }, tablePlays: [], leftCount: 17, rightCount: 18, kitty: [.ace, .king, .ten], isSelfTurn: true, isFreeLead: true, recognizedAt: t0.addingTimeInterval(9)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(9)
        )
        XCTAssertNotEqual(fConflict.decision, .anomalyRejected)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .missingWarning)
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI, "v2.0.1 永久禁止矛盾熔断锁死斗零")
        let degradedSnap = pipeline.makeDouZeroStateSnapshot(tracker: tracker, isFreeLead: true)
        XCTAssertTrue(degradedSnap.ledgerSafetyState.allowsRecommendation)
        XCTAssertNotNil(pipeline.decisionEngine.recommendPlay(snapshot: degradedSnap, targetToBeat: nil, style: .balanced))

        // 次帧清晰恢复：右家角标回弹至真实 19 -> 当帧解除熔断，delta == 0，斗零立即复活输出合法出牌
        let fHealed = pipeline.processReport(
            makeReport(label: "healed_r19", hand: self16.map { Optional($0) }, tablePlays: [], leftCount: 17, rightCount: 19, kitty: [.ace, .king, .ten], isSelfTurn: true, isFreeLead: true, recognizedAt: t0.addingTimeInterval(12)),
            tracker: tracker, sourceKind: .appIntent, receivedAt: t0.addingTimeInterval(12)
        )
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertFalse(fHealed.diagnostic.autoResetTriggered)
        XCTAssertEqual(pipeline.exclusionEngine.lastValidRightCount, 19)
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertEqual(pipeline.reconciliationSummary.alertLevel, .normal, "角标回弹自愈后必须立即撤消矛盾熔断")
        XCTAssertNil(pipeline.reconciliationSummary.conflictReason)
        XCTAssertFalse(pipeline.isHardLedgerFuseForAI, "AI 熔断锁必须可逆自动解封")

        let resumedSnap = pipeline.makeDouZeroStateSnapshot(tracker: tracker, isFreeLead: true)
        XCTAssertTrue(resumedSnap.ledgerSafetyState.allowsRecommendation)
        let rec = try XCTUnwrap(pipeline.decisionEngine.recommendPlay(snapshot: resumedSnap, targetToBeat: nil, style: .balanced))
        XCTAssertFalse(rec.recommendedCards.isEmpty)
    }
}
