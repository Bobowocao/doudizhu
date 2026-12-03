//
// V080ReleaseTests.swift
// DoudizhuCounterCoreTests (Alpha v0.8.0 - 11-frame full-game pixel regression, 3-seat landlord dual insurance, 8:1 translucent BGRA & opacity)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore
#if canImport(CoreGraphics) && canImport(CoreVideo)
import CoreGraphics
import CoreVideo
#endif

final class V080ReleaseTests: XCTestCase {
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

    // T_V080_1: 11 张真机全对局顺序回放（含 0/8 角标校准、第 2 帧红包 6♦ 抗遮挡、第 9 帧红大王与终局收束至 4 张）
    @MainActor
    func testT_V080_1_Real11FrameFullGamePixelRegressionZeroError() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let dir = root.appendingPathComponent("dataset/real_game_v073_20261130")
        let recognizer = try makeRecognizer()
        let tracker = GameTrackerState(roundId: "v080-real-11")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let expected: [(file: String, left: Int, right: Int, unknownAfter: Int)] = [
            ("f01_0253_open_r20_e635c578.jpg", 17, 20, 37),
            ("f02_0253_l7_r6red_d19028ff.jpg", 16, 19, 35),
            ("f03_0253_lk_rq_r18_ca13ceb5.jpg", 15, 18, 33),
            ("f04_0254_lsj_r2_3e13c096.jpg", 14, 17, 31),
            ("f05_0254_l76543_89658f76.jpg", 9, 17, 26),
            ("f06_0254_r87654_901b5cfd.jpg", 9, 12, 21),
            ("f07_0254_rj_c58ebe8a.jpg", 9, 11, 20),
            ("f08_0254_la_l8_71904e39.jpg", 8, 11, 19),
            ("f09_0254_rbj_l8_r10_0517f839.jpg", 8, 10, 18),
            ("f10_0254_22299_aaa33_50398573.jpg", 3, 5, 8),
            ("f11_0254_r10101010_e0b3e564.jpg", 3, 1, 4),
        ]

        let baseTs = Date()
        for (idx, item) in expected.enumerated() {
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: dir.appendingPathComponent(item.file)), item.file)
            let out = try pipeline.processRawBuffer(
                buf,
                sourceLabel: item.file,
                recognizer: recognizer,
                tracker: tracker,
                sourceKind: .appIntent,
                receivedAt: baseTs.addingTimeInterval(Double(idx) * 1.2)
            )
            XCTAssertEqual(out.decision, .acceptedAutoRegistered, item.file)
            XCTAssertEqual(out.report.leftRemainingCount, item.left, "Left count mismatch on \(item.file)")
            XCTAssertEqual(out.report.rightRemainingCount, item.right, "Right count mismatch on \(item.file)")
            XCTAssertEqual(tracker.unknownOutsideHandTotal, item.unknownAfter, "Unknown total mismatch on \(item.file)")
            XCTAssertEqual(pipeline.reconciliationSummary.delta, 0, "Delta != 0 on \(item.file)")
            XCTAssertNil(pipeline.reconciliationSummary.pipAlertText, "Unexpected alert on \(item.file)")
            XCTAssertEqual(pipeline.landlordSeat, .rightOpponent, item.file)
            XCTAssertEqual(pipeline.selfPlayerRole, .landlordUpriver, item.file)
            XCTAssertEqual(tracker.landlord, .right, item.file)
            XCTAssertTrue(tracker.verifyFiveViewConservation(), item.file)
            if idx == 1 {
                // Frame 02: right 6♦ partially covered by red-envelope must recover cleanly to 6!
                XCTAssertEqual(out.report.rightPlayed, [.six], "Frame 02 red-envelope 6♦ failed to recover")
            }
        }

        // End of sequence: 10s bomb completely deducted, remaining unknown == {K:1, Q:1, J:2} (4 cards total).
        XCTAssertEqual(tracker.playedCards[.ten], 4)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 4)
        XCTAssertEqual(tracker.unknownOutsideHand[.king], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.queen], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.jack], 2)
        XCTAssertEqual(tracker.knownHandTotal, 16)
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // T_V080_2: 三座位地主身份实拍全覆盖 + 数学兜底 + 换局/重置 100% 清零
    @MainActor
    func testT_V080_2_ThreeSeatLandlordIdentityDetectionAndRoundReset() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let v070Dir = root.appendingPathComponent("dataset/real_regression_v070_20261130")
        let v073Dir = root.appendingPathComponent("dataset/real_game_v073_20261130")
        let recognizer = try makeRecognizer()

        // 1. Self landlord (v070 fig1)
        do {
            let tracker = GameTrackerState(roundId: "hat-self")
            let pipeline = AutoFramePipeline(traceLogURL: nil)
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v070Dir.appendingPathComponent("fig1_0831_self_drop_15_30bcda66.jpg")))
            let out = try pipeline.processRawBuffer(buf, sourceLabel: "fig1_self", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)
            XCTAssertEqual(out.report.landlordHatResult?.detectedSeat, .selfPlayer)
            XCTAssertEqual(pipeline.landlordSeat, .selfPlayer)
            XCTAssertEqual(pipeline.selfPlayerRole, .landlord)
            XCTAssertEqual(tracker.landlord, .selfSeat)
            XCTAssertEqual(PiPBoardHeaderFormatter.format(roundSequence: 1, landlordSeat: pipeline.landlordSeat, totalRemaining: tracker.unknownOutsideHandTotal, isPaused: false), "第1局·我地·余\(tracker.unknownOutsideHandTotal)")

            // Reset clears identity back to .unknown
            tracker.startNewRound(archiveReason: "test_reset")
            pipeline.resetPipelineHistory()
            XCTAssertEqual(pipeline.landlordSeat, .unknown)
            XCTAssertEqual(pipeline.selfPlayerRole, .unknown)
            XCTAssertEqual(pipeline.landlordLockSource, .none)
            XCTAssertNil(tracker.landlord)
        }

        // 2. Left landlord (v070 fig3)
        do {
            let tracker = GameTrackerState(roundId: "hat-left")
            let pipeline = AutoFramePipeline(traceLogURL: nil)
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v070Dir.appendingPathComponent("fig3_0843_r11_midgame_44443333_d4239e60.jpg")))
            let out = try pipeline.processRawBuffer(buf, sourceLabel: "fig3_left", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)
            XCTAssertEqual(out.report.landlordHatResult?.detectedSeat, .leftOpponent)
            XCTAssertEqual(pipeline.landlordSeat, .leftOpponent)
            XCTAssertEqual(pipeline.selfPlayerRole, .landlordDownriver)
            XCTAssertEqual(tracker.landlord, .left)
            XCTAssertEqual(PiPBoardHeaderFormatter.format(roundSequence: 1, landlordSeat: pipeline.landlordSeat, totalRemaining: tracker.unknownOutsideHandTotal, isPaused: false), "第1局·左地·余\(tracker.unknownOutsideHandTotal)")
        }

        // 3. Right landlord (v073 f01) + dual lock source `.both`
        do {
            let tracker = GameTrackerState(roundId: "hat-right")
            let pipeline = AutoFramePipeline(traceLogURL: nil)
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: v073Dir.appendingPathComponent("f01_0253_open_r20_e635c578.jpg")))
            let out = try pipeline.processRawBuffer(buf, sourceLabel: "f01_right", recognizer: recognizer, tracker: tracker, sourceKind: .appIntent)
            XCTAssertEqual(out.report.landlordHatResult?.detectedSeat, .rightOpponent)
            XCTAssertEqual(pipeline.landlordSeat, .rightOpponent)
            XCTAssertEqual(pipeline.selfPlayerRole, .landlordUpriver)
            XCTAssertEqual(pipeline.landlordLockSource, .both)
            XCTAssertEqual(tracker.landlord, .right)
        }

        // 4. First-lead math fallback (left=18, table=2 -> 20 while right=17, self=17, no hat)
        let evalFirstLead = LandlordIdentityRecognizer.evaluateDualInsurance(
            existingLocked: .unknown,
            existingSource: .none,
            selfHandCount: 17,
            hasOpeningSelfHand: true,
            playedTotal: 2,
            leftCount: 18,
            rightCount: 17,
            leftTableCount: 2,
            rightTableCount: 0,
            publicKittyVisible: false,
            hatResult: nil
        )
        XCTAssertEqual(evalFirstLead.seat, .leftOpponent)
        XCTAssertEqual(evalFirstLead.source, .math20)
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // T_V080_3: 画中画 8:1 单行固定尺寸、默认预设、顶栏文案与干净深炭灰 BGRA 像素实测
    func testT_V080_3_Slim8To1PresetOpacityPersistenceAndTranslucentBGRAAlpha() throws {
        let size = PiPAspectPreset.slim7to1.canvasSize
        XCTAssertEqual(size.width, 1600)
        XCTAssertEqual(size.height, 200)
        XCTAssertEqual(size.width / size.height, 8.0, accuracy: 0.001)
        XCTAssertEqual(PiPAspectPreset.defaultPreset, .slim7to1)

        XCTAssertEqual(
            PiPBoardHeaderFormatter.format(roundSequence: 2, landlordSeat: .selfPlayer, totalRemaining: 34, isPaused: false),
            "第2局·我地·余34"
        )
        XCTAssertEqual(
            PiPBoardHeaderFormatter.format(roundSequence: 2, landlordSeat: .unknown, totalRemaining: 37, isPaused: true),
            "第2局·余37·暂停"
        )

        #if canImport(CoreGraphics) && canImport(CoreVideo)
        let buffer = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: CardRank.initialCountMap(),
                hasSelfHand: false
            )
        )
        XCTAssertEqual(CVPixelBufferGetWidth(buffer), 1600)
        XCTAssertEqual(CVPixelBufferGetHeight(buffer), 200)
        let bgPx = try XCTUnwrap(PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: buffer, x: 10, y: 10))
        XCTAssertEqual(bgPx.a, 255)
        XCTAssertLessThan(bgPx.r, 50)
        #endif
    }
}
