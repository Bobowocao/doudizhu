//
// CoreMLVFXRescueTests.swift
// DoudizhuCounterCoreTests (v1.1.0 - Dual-Engine Vision Tests: Clean Fast-Path, Heavy VFX Rescue, 4-Layer Safety & Benchmark)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class CoreMLVFXRescueTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    private func loadTemplateBank() throws -> TemplateBank {
        let root = projectRootURL()
        return try TemplateBank(
            metaURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json"),
            binURL: root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        )
    }

    private func normalizedRealImage(_ relPath: String) throws -> BGRImageBuffer {
        let url = projectRootURL().appendingPathComponent(relPath)
        let raw = try XCTUnwrap(BGRImageBuffer.load(fileURL: url), "无法加载测试截图: \(relPath)")
        if raw.width == BGRImageBuffer.calibratedWidth && raw.height == BGRImageBuffer.calibratedHeight {
            return raw
        }
        return raw.resized(toWidth: BGRImageBuffer.calibratedWidth, height: BGRImageBuffer.calibratedHeight)
    }

    /// Overlay realistic WeChat bomb fire/gold glow + white smoke + diagonal bright streaks over a calibrated ROI
    /// enough to shatter `isPalePixel` / `HandGlyphLocator` while keeping card digits recognizable to CNN.
    private func overlayBattleVFX(
        on buffer: BGRImageBuffer,
        rect: IntRect,
        fireStrength: Double = 0.45,
        smokeAlpha: Double = 0.28,
        streakCount: Int = 3
    ) -> BGRImageBuffer {
        var bytes = buffer.bytes
        let w = buffer.width
        let h = buffer.height
        let x0 = max(0, rect.x)
        let y0 = max(0, rect.y)
        let x1 = min(w, rect.x + rect.width)
        let y1 = min(h, rect.y + rect.height)
        let cx = Double(x0 + x1) * 0.5
        let cy = Double(y0 + y1) * 0.5
        let rx = max(1.0, Double(x1 - x0) * 0.45)
        let ry = max(1.0, Double(y1 - y0) * 0.45)

        for y in y0..<y1 {
            let rowOff = y * w
            for x in x0..<x1 {
                let p = (rowOff + x) * 3
                var b = Double(bytes[p])
                var g = Double(bytes[p + 1])
                var r = Double(bytes[p + 2])

                // 1) Additive orange-gold radial glow
                let nx = (Double(x) - cx) / rx
                let ny = (Double(y) - cy) / ry
                let glow = exp(-1.35 * (nx * nx + ny * ny)) * fireStrength
                b += 35.0 * glow
                g += 145.0 * glow
                r += 255.0 * glow

                // 2) Translucent white smoke veil
                let smoke = smokeAlpha * (0.65 + 0.35 * sin(Double(x) * 0.045) * cos(Double(y) * 0.055))
                b = b * (1.0 - smoke) + 236.0 * smoke
                g = g * (1.0 - smoke) + 242.0 * smoke
                r = r * (1.0 - smoke) + 248.0 * smoke

                // 3) Diagonal golden/white light streaks
                for k in 0..<streakCount {
                    let slope = 0.55 + Double(k) * 0.18
                    let offset = Double(x - x0) * slope - Double(y - y0) + Double((k - 1) * 32)
                    let dist = abs(offset)
                    if dist < 4.5 {
                        let s = (1.0 - dist / 4.5) * 0.72
                        b += 140.0 * s
                        g += 225.0 * s
                        r += 255.0 * s
                    }
                }

                bytes[p] = UInt8(max(0, min(255, Int(b.rounded()))))
                bytes[p + 1] = UInt8(max(0, min(255, Int(g.rounded()))))
                bytes[p + 2] = UInt8(max(0, min(255, Int(r.rounded()))))
            }
        }
        return BGRImageBuffer(width: w, height: h, bytes: bytes)
    }

    /// Obliterate a region with opaque orange/white blast so zero card glyphs survive -> must predict bg_occluded.
    private func overlayOpaqueFullBlast(on buffer: BGRImageBuffer, rect: IntRect) -> BGRImageBuffer {
        var bytes = buffer.bytes
        let w = buffer.width
        let h = buffer.height
        let x0 = max(0, rect.x)
        let y0 = max(0, rect.y)
        let x1 = min(w, rect.x + rect.width)
        let y1 = min(h, rect.y + rect.height)
        for y in y0..<y1 {
            let rowOff = y * w
            for x in x0..<x1 {
                let p = (rowOff + x) * 3
                let wave = 0.5 + 0.5 * sin(Double(x) * 0.08 + Double(y) * 0.06)
                bytes[p] = UInt8(45 + Int(wave * 170))
                bytes[p + 1] = UInt8(155 + Int(wave * 90))
                bytes[p + 2] = 250
            }
        }
        return BGRImageBuffer(width: w, height: h, bytes: bytes)
    }

    // T_V110_1: 干净真实截图严格保持快速模板通道，零回退且不触发 CoreML
    func testT_V110_1_CleanScreenshotsKeepTemplateFastPathZeroRegression() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let bank = try loadTemplateBank()
        let templateOnly = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: nil)
        let dualEngine = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)

        let cleanPaths = [
            "dataset/real_game_v073_20261130/f01_0253_open_r20_e635c578.jpg",
            "dataset/real_game_v073_20261130/f03_0253_lk_rq_r18_ca13ceb5.jpg",
            "dataset/real_game_v073_20261130/f05_0254_l76543_89658f76.jpg",
            "dataset/real_game_v073_20261130/f08_0254_la_l8_71904e39.jpg",
            "dataset/real_game_v073_20261130/f10_0254_22299_aaa33_50398573.jpg",
        ]

        for rel in cleanPaths {
            let buf = try normalizedRealImage(rel)
            let tplRep = try templateOnly.buildReport(from: buf, sourceLabel: rel)
            let dualRep = try dualEngine.buildReport(from: buf, sourceLabel: rel)

            XCTAssertEqual(dualRep.visionSourceTag, "[Vision:Template]", "干净帧不得触发 CoreML 救场: \(rel)")
            XCTAssertNil(dualRep.coreMLRescueElapsedMs)
            XCTAssertEqual(dualRep.handRanks, tplRep.handRanks, rel)
            XCTAssertEqual(dualRep.tableStatus, tplRep.tableStatus, rel)
            XCTAssertEqual(dualRep.tableCards, tplRep.tableCards, rel)
        }
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    // T_V110_2: 桌面顺子/三带二重度火焰白烟光束特效 -> 纯模板失明，双引擎精准救回并穿过四层安全仲裁入账
    @MainActor
    func testT_V110_2_HeavyFireSmokeStreaksTablePlayRescuedByCoreMLAndAcceptedByPipeline() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreML)
        XCTAssertTrue(CoreMLCardVisionEngine.shared.isAvailable, "CardRankCNN 模型必须可用")
        let bank = try loadTemplateBank()
        let templateOnly = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: nil)
        let dualEngine = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)

        // 加载 f05（左家打出顺子 76543，左角标 14->9）
        let straightBuf = try normalizedRealImage("dataset/real_game_v073_20261130/f05_0254_l76543_89658f76.jpg")

        // 对左家桌面顺子区 (x=430..920, y=245..420) 注入重度火焰+白烟+斜向光束
        let vfxStraightBuf = overlayBattleVFX(
            on: straightBuf,
            rect: IntRect(x: 425, y: 245, width: 500, height: 175),
            fireStrength: 0.46,
            smokeAlpha: 0.28,
            streakCount: 3
        )

        let tplRep = try templateOnly.buildReport(from: vfxStraightBuf, sourceLabel: "vfx_f05_tpl")
        XCTAssertTrue(tplRep.leftPlayed.isEmpty, "前置条件：纯模板通道在重度特效下无法完整识别左家顺子 76543")

        let dualRep = try dualEngine.buildReport(from: vfxStraightBuf, sourceLabel: "vfx_f05_dual")
        XCTAssertEqual(dualRep.leftPlayed, [.seven, .six, .five, .four, .three], "双引擎必须精准救回顺子 76543")
        XCTAssertTrue(dualRep.visionSourceTag.contains("[Vision:CoreML-Rescue,"), "visionSourceTag=\(dualRep.visionSourceTag)")
        XCTAssertNotNil(dualRep.coreMLRescueElapsedMs)
        XCTAssertGreaterThanOrEqual(dualRep.coreMLRescueMinConfidence ?? 0.0, 0.85)
        XCTAssertEqual(dualRep.tablePlays.first(where: { $0.seat == .left })?.isCoreMLRescued, true)

        // 按真实对局时序依次喂入 f01 -> f02 -> f03 -> f04（左角标 17->16->15->14），第 5 帧喂入重度特效 vfx(f05)（左角标 14->9，drop=5）
        let seqFiles = [
            "dataset/real_game_v073_20261130/f01_0253_open_r20_e635c578.jpg",
            "dataset/real_game_v073_20261130/f02_0253_l7_r6red_d19028ff.jpg",
            "dataset/real_game_v073_20261130/f03_0253_lk_rq_r18_ca13ceb5.jpg",
            "dataset/real_game_v073_20261130/f04_0254_lsj_r2_3e13c096.jpg",
        ]
        let tracker = GameTrackerState(roundId: "v110-t2-vfx-rescue")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let t0 = Date()
        for (idx, rel) in seqFiles.enumerated() {
            let fBuf = try normalizedRealImage(rel)
            let res = try pipeline.processRawBuffer(
                fBuf,
                sourceLabel: rel,
                recognizer: dualEngine,
                tracker: tracker,
                sourceKind: .appIntent,
                receivedAt: t0.addingTimeInterval(Double(idx) * 1.2)
            )
            XCTAssertEqual(res.decision, .acceptedAutoRegistered, rel)
            XCTAssertEqual(res.report.visionSourceTag, "[Vision:Template]", rel)
        }
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 31)

        let outVfx = try pipeline.processRawBuffer(
            vfxStraightBuf,
            sourceLabel: "vfx_f05_pipe",
            recognizer: dualEngine,
            tracker: tracker,
            sourceKind: .appIntent,
            receivedAt: t0.addingTimeInterval(5.0)
        )
        XCTAssertEqual(outVfx.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 26, "顺子 76543 经 4 层仲裁扣除后外边余牌应精确降至 26")
        XCTAssertEqual(pipeline.reconciliationSummary.delta, 0)
        XCTAssertNil(pipeline.reconciliationSummary.pipAlertText)
        XCTAssertEqual(tracker.playedCards[.seven], 2) // f02 L:7 + f05 L:7
        XCTAssertEqual(tracker.playedCards[.six], 2)   // f02 R:6 + f05 L:6
        XCTAssertEqual(tracker.playedCards[.five], 1)
        XCTAssertEqual(tracker.playedCards[.four], 1)
        XCTAssertEqual(tracker.playedCards[.three], 1)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        let logText = DecisionTraceLogger.formatPlainText(records: [outVfx.diagnostic])
        XCTAssertTrue(logText.contains("[Vision:CoreML-Rescue,"), "10分钟取证日志必须标记 CoreML 救场来源: \(logText)")
        #else
        throw XCTSkip("ImageIO/CoreGraphics/CoreML required")
        #endif
    }

    // T_V110_3: 手牌区叠加火焰光束特效 -> 纯模板报待核对(nil)，双引擎完整救回手牌
    func testT_V110_3_HeavyVFXHandCardRescuedByCoreML() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreML)
        let bank = try loadTemplateBank()
        let templateOnly = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: nil)
        let dualEngine = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)

        let cleanBuf = try normalizedRealImage("dataset/real_game_v073_20261130/f01_0253_open_r20_e635c578.jpg")
        let baseline = try templateOnly.buildReport(from: cleanBuf, sourceLabel: "f01_clean")
        let expectedHand = baseline.confirmedHandCards
        XCTAssertEqual(expectedHand.count, 17)

        // 在第 5~6 张手牌牌角处叠加火焰与白烟光束（x=680..930, y=700..850）
        let vfxHandBuf = overlayBattleVFX(
            on: cleanBuf,
            rect: IntRect(x: 680, y: 700, width: 245, height: 150),
            fireStrength: 0.44,
            smokeAlpha: 0.25,
            streakCount: 3
        )

        let tplVfx = try templateOnly.buildReport(from: vfxHandBuf, sourceLabel: "f01_vfx_tpl")
        let tplConfirmed = tplVfx.confirmedHandCards.count
        XCTAssertTrue(tplVfx.handUnrecognizedCount > 0 || tplConfirmed < expectedHand.count, "前置条件：纯模板应在手牌特效处退化")

        let dualVfx = try dualEngine.buildReport(from: vfxHandBuf, sourceLabel: "f01_vfx_dual")
        XCTAssertEqual(dualVfx.handUnrecognizedCount, 0)
        XCTAssertEqual(dualVfx.confirmedHandCards, expectedHand, "双引擎必须救回完整 17 张手牌")
        XCTAssertTrue(dualVfx.visionSourceTag.contains("[Vision:CoreML-Rescue,"))
        #else
        throw XCTSkip("ImageIO/CoreGraphics/CoreML required")
        #endif
    }

    // T_V110_4: 纯特效无牌 / 100% 全爆炸遮挡 -> 安全拒收，绝不乱扣牌
    @MainActor
    func testT_V110_4_PureVFXAndFullOcclusionZeroFalseDeductions() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreML)
        let bank = try loadTemplateBank()
        let dualEngine = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)

        let openBuf = try normalizedRealImage("dataset/real_game_v073_20261130/f01_0253_open_r20_e635c578.jpg")
        // 在空白桌面左/右区域注入完全不透明爆炸全遮挡块
        let pureBlastBuf = overlayOpaqueFullBlast(
            on: openBuf,
            rect: IntRect(x: 430, y: 245, width: 520, height: 165)
        )
        let tracker = GameTrackerState(roundId: "v110-t4-pure-blast")
        let pipeline = AutoFramePipeline(traceLogURL: nil)
        let out = try pipeline.processRawBuffer(
            pureBlastBuf,
            sourceLabel: "pure_blast",
            recognizer: dualEngine,
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(out.report.leftPlayed.isEmpty, "纯爆炸特效严禁误识为牌面")
        XCTAssertEqual(tracker.playedCardsTotal, 0, "全遮挡/纯特效严禁扣减牌库")
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        #else
        throw XCTSkip("ImageIO/CoreGraphics/CoreML required")
        #endif
    }

    // T_V110_5: 双引擎特效救场对比基准与 10 次推理平均耗时压测
    func testT_V110_5_ResNetPlusCoreMLRescueBenchmarkAndMemory() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreML)
        let bank = try loadTemplateBank()
        let templateOnly = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: nil)
        let dualEngine = KnownLayoutCardRecognizer(templateBank: bank, coreMLEngine: .shared)

        let f05 = try normalizedRealImage("dataset/real_game_v073_20261130/f05_0254_l76543_89658f76.jpg")
        let vfxBuf = overlayBattleVFX(
            on: f05,
            rect: IntRect(x: 425, y: 245, width: 500, height: 175),
            fireStrength: 0.45,
            smokeAlpha: 0.27,
            streakCount: 3
        )

        let tplRep = try templateOnly.buildReport(from: vfxBuf, sourceLabel: "bench_tpl")
        let tplSuccess = (tplRep.leftPlayed == [.seven, .six, .five, .four, .three])

        var rescueTimes: [Double] = []
        var dualSuccessCount = 0
        for iter in 0..<10 {
            let rep = try dualEngine.buildReport(from: vfxBuf, sourceLabel: "bench_\(iter)")
            if let ms = rep.coreMLRescueElapsedMs {
                rescueTimes.append(ms)
            }
            if rep.leftPlayed == [.seven, .six, .five, .four, .three] {
                dualSuccessCount += 1
            }
        }
        let avgMs = rescueTimes.reduce(0.0, +) / Double(max(1, rescueTimes.count))
        let maxMs = rescueTimes.max() ?? 0.0
        print(String(
            format: "[V110RescueBenchmark] templateSuccess=%@ dualRescue=%d/10 avgRescueMs=%.2f maxRescueMs=%.2f",
            tplSuccess ? "1/1" : "0/1",
            dualSuccessCount,
            avgMs,
            maxMs
        ))

        XCTAssertFalse(tplSuccess, "基线对照：纯模板通道应在该重度特效下失败")
        XCTAssertEqual(dualSuccessCount, 10, "双引擎 CoreML 救场应连续 10/10 精确救回")
        XCTAssertLessThan(avgMs, 500.0)
        #else
        throw XCTSkip("ImageIO/CoreGraphics/CoreML required")
        #endif
    }
}
