//
// AlphaV03PipelineTests.swift
// DoudizhuCounterCoreTests (Alpha v0.4.0 - Lifecycle isolation, 5-view audit, diagnostics & real multi-round verification)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

final class AlphaV03PipelineTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    @MainActor
    func testStandard54DeckInitializationAndJ9Integrity() {
        let tracker = GameTrackerState(roundId: "std-init")
        XCTAssertTrue(tracker.isStandardInitialDeck)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        XCTAssertEqual(tracker.unplayedTotalCount, 54)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 54)
        XCTAssertEqual(tracker.unknownOutsideHand[.jack], 4)
        XCTAssertEqual(tracker.unknownOutsideHand[.nine], 4)
        XCTAssertEqual(tracker.unknownOutsideHand[.bigJoker], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.smallJoker], 1)
    }

    @MainActor
    func testLegacyOrCrossVersionSnapshotIsQuarantinedToPreventJ9Pollution() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ddz_persist_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("active_session.json")

        let legacyJSON = """
        {
          "formatVersion": "ios-tracker-session-v1",
          "roundId": "old-v01",
          "phaseRaw": "对局中",
          "hasSelfHand": false,
          "kittyMerged": false,
          "knownHand": {},
          "publicKitty": [],
          "playedCards": {"J": 1, "9": 1},
          "confirmedEventIds": [],
          "consecutivePasses": 0,
          "viewModeRaw": "排除己方手牌后的未知牌"
        }
        """
        try Data(legacyJSON.utf8).write(to: fileURL)

        let loaded = SessionPersistence.load(from: fileURL, expectedVersion: "0.8.2", expectedBuild: "14")
        XCTAssertNil(loaded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let tracker = GameTrackerState(roundId: "v4-round")
        tracker.manualDecrement(.queen)
        XCTAssertTrue(tracker.undoLastManualChange())
        XCTAssertTrue(tracker.isStandardInitialDeck)

        let snap = tracker.makeSnapshot()
        try SessionPersistence.save(snap, to: fileURL)
        let sameVerLoaded = SessionPersistence.load(from: fileURL)
        XCTAssertNotNil(sameVerLoaded)

        let diffBuildLoaded = SessionPersistence.load(from: fileURL, expectedVersion: "0.8.2", expectedBuild: "999")
        XCTAssertNil(diffBuildLoaded)
    }

    @MainActor
    func testAutomatedPipelineEndToEndConservationAndPauseHideIsolation() {
        let tracker = GameTrackerState(roundId: "auto-sim")
        let pipeline = AutoFramePipeline()

        let outcomes = pipeline.runBuiltInOfflineSimulation(tracker: tracker) {
            (true, 1.5)
        }
        XCTAssertEqual(outcomes.count, 5)
        XCTAssertEqual(outcomes[0].decision, .acceptedAutoRegistered)
        XCTAssertEqual(outcomes[1].decision, .acceptedAutoRegistered)
        XCTAssertEqual(outcomes[2].decision, .duplicateSkipped)
        XCTAssertEqual(outcomes[3].decision, .anomalyRejected)
        XCTAssertEqual(outcomes[4].decision, .acceptedAutoRegistered)
        XCTAssertEqual(pipeline.diagnosticRecords.count, 5)

        XCTAssertTrue(tracker.verifyFiveViewConservation())
        XCTAssertEqual(tracker.knownHandTotal, 15)
        XCTAssertEqual(tracker.playedCardsTotal, 4)
        XCTAssertEqual(tracker.unplayedTotalCount, 50)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 35)

        // Pause gate must preserve deck completely
        pipeline.setPaused(true)
        let extraFrame = ScreenshotRecognitionReport(
            engineVersion: "sim",
            readings: [],
            handRanks: [],
            tableStatus: "visible",
            tableCards: [.two],
            tableBox: nil,
            tableGuide: nil,
            tableFingerprint: "fp-paused-2",
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: "paused_frame",
            recognizedAt: Date(),
            processingTimeMs: 12.0,
            anomalyState: nil
        )
        let pausedOutcome = pipeline.processReport(extraFrame, tracker: tracker, sourceKind: .offlineMultiFrameReplay, actorHint: .right)
        XCTAssertEqual(pausedOutcome.decision, .pausedSkipped)
        XCTAssertEqual(tracker.playedCardsTotal, 4)

        tracker.startNewRound(archiveReason: "手动重置")
        pipeline.resetPipelineHistory()
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertTrue(tracker.isStandardInitialDeck)
    }

    private func makeReport(
        label: String,
        hand: [CardRank?],
        tableStatus: String,
        tableCards: [CardRank],
        tableMidX: Int,
        fp: String?
    ) -> ScreenshotRecognitionReport {
        let readings = hand.enumerated().map { idx, rank in
            RecognizedCardReading(
                id: UUID(),
                rank: rank,
                count: 1,
                box: IntRect(x: 100 + idx * 90, y: 700, width: 60, height: 90),
                confidence: rank == nil ? 0.40 : 0.95,
                margin: rank == nil ? 0.02 : 0.30,
                gameRegion: .hand,
                sourceLabel: label,
                recognizedAt: Date(),
                status: rank == nil ? .failed : .confirmed,
                anomalyNote: nil
            )
        }
        return ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: readings,
            handRanks: hand,
            tableStatus: tableStatus,
            tableCards: tableCards,
            tableBox: tableStatus == "visible" ? IntRect(x: tableMidX - 80, y: 300, width: 160, height: 140) : nil,
            tableGuide: nil,
            tableFingerprint: fp,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: label,
            recognizedAt: Date(),
            processingTimeMs: 55.0,
            anomalyState: nil
        )
    }

    @MainActor
    func testContinuousMultiRoundLifecycleKittyNoDoubleCountAndHealing() {
        let tracker = GameTrackerState(roundId: "r1")
        let pipeline = AutoFramePipeline()

        // Round 1: Deal 17 cards -> Landlord picks up 3 kitty cards (20 total) -> play -> occluded settlement -> Round 2 restarts cleanly
        let deal17: [CardRank] = [.bigJoker, .two, .ace, .king, .queen, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three]
        let kitty3: [CardRank] = [.smallJoker, .two, .seven]
        let hand20 = deal17 + kitty3

        let r1f1 = pipeline.processReport(
            makeReport(label: "r1_deal", hand: deal17.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r1f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Add exact 3 kitty cards -> must merge without double-counting unknownOutsideHand
        let r1f2 = pipeline.processReport(
            makeReport(label: "r1_kitty", hand: hand20.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r1f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 20)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.unplayedTotalCount, 54)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 34)
        XCTAssertEqual(tracker.publicKitty.count, 3)

        // Missed self play frame (self dropped [.three, .three]) + opponent immediately played [.ace]
        let afterMissedSelf = (Array(deal17.dropLast(2)) + kitty3).map { Optional($0) } // dropped the two .three cards
        let r1f3 = pipeline.processReport(
            makeReport(label: "r1_healed_self_plus_opp", hand: Array(afterMissedSelf), tableStatus: "visible", tableCards: [.ace], tableMidX: 650, fp: "r1-opp-A"),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r1f3.decision, .acceptedAutoRegistered)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        XCTAssertEqual(tracker.knownHandTotal, 18)
        XCTAssertEqual(tracker.playedCards[.three], 2)
        XCTAssertEqual(tracker.playedCards[.ace], 1)
        XCTAssertEqual(tracker.playedCardsTotal, 3)
        XCTAssertEqual(tracker.unplayedTotalCount, 51)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 33)

        // Both counting modes must expose distinct non-double-counted views
        XCTAssertEqual(tracker.toPiPPayload(mode: .unplayedTotal).totalCount, 51)
        XCTAssertEqual(tracker.toPiPPayload(mode: .unknownOutsideHand).totalCount, 33)

        // Occluded settlement screen (contains nil hand glyph!) MUST still end round 1 cleanly
        let r1f4 = pipeline.processReport(
            makeReport(label: "r1_occluded_settle", hand: [nil, .king], tableStatus: "settlement", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r1f4.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.phase, .settlement)

        // Round 2 starts -> Round 1 must be archived, old playedCards/dedup cleared, new independent roundId & sequence 2
        let round1Id = tracker.roundId
        let r2Hand17: [CardRank] = [.ace, .ace, .king, .king, .queen, .jack, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three, .three, .three]
        let r2f1 = pipeline.processReport(
            makeReport(label: "r2_deal", hand: r2Hand17.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r2f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertNotEqual(tracker.roundId, round1Id)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.roundHistory[0].playedTotal, 3)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.publicKitty.count, 0)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unplayedTotalCount, 54)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)

        // Round 2 opponent plays Ace with SAME fingerprint "r1-opp-A" from Round 1 -> MUST NOT be suppressed by old round dedup
        let r2f2 = pipeline.processReport(
            makeReport(label: "r2_opp_A", hand: r2Hand17.map { Optional($0) }, tableStatus: "visible", tableCards: [.ace], tableMidX: 650, fp: "r1-opp-A"),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r2f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.ace], 1)

        // Round 3 without seeing settlement screen (sudden new 17-card deal after playedCardsTotal > 0) -> auto-archives Round 2
        let r3f1 = pipeline.processReport(
            makeReport(label: "r3_sudden_restart", hand: deal17.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 1.0) }
        XCTAssertEqual(r3f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.roundSequence, 3)
        XCTAssertEqual(tracker.roundHistory.count, 2)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
    }

    @MainActor
    func testRealScreenshotsTwoRoundIsolationEndToEnd() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)
        let tracker = GameTrackerState(roundId: "real-r1")
        let pipeline = AutoFramePipeline()

        // Round 1: photo_6 (17 cards empty) -> photo_4 (settlement) -> Round 2: photo_9 (17 cards empty) -> duplicate photo_9
        let files = ["photo_6.jpg", "photo_4.jpg", "photo_9.jpg", "photo_9.jpg"]
        var outputs: [AutoFrameOutcome] = []
        for (idx, name) in files.enumerated() {
            let url = root.appendingPathComponent("dataset/raw/\(name)")
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: url), name)
            let out = try pipeline.processRawBuffer(
                buf,
                sourceLabel: "\(idx)_\(name)",
                recognizer: recognizer,
                tracker: tracker,
                sourceKind: .offlineMultiFrameReplay
            ) { (true, 1.2) }
            outputs.append(out)
        }

        XCTAssertEqual(outputs[0].decision, .acceptedAutoRegistered) // R1 photo_6 synced
        XCTAssertEqual(outputs[1].decision, .acceptedAutoRegistered) // R1 photo_4 settlement
        XCTAssertEqual(outputs[2].decision, .acceptedAutoRegistered) // R2 photo_9 started new round 2!
        XCTAssertEqual(outputs[3].decision, .duplicateSkipped)       // duplicate photo_9 skipped!

        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
        XCTAssertEqual(pipeline.diagnosticRecords.count, 4)
        for rec in pipeline.diagnosticRecords {
            XCTAssertGreaterThan(rec.recognizeMs, 0)
        }
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    @MainActor
    func testReal15ScreenshotsMultiSeatAndCumulativeAccuracy() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let holdoutDir = root.appendingPathComponent("dataset/real_holdout_20261130")
        let metaURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
        let binURL = root.appendingPathComponent("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)
        let tracker = GameTrackerState(roundId: "holdout-g1")
        let pipeline = AutoFramePipeline()

        // 1. Replay Game 1 (7 real iPhone 15 screenshots) followed immediately by Game 2 (7 screenshots)
        let g1Files = [
            "g1_01_c428282f.jpg",
            "g1_02_ffd7bd2b.jpg",
            "g1_03_744080fb.jpg",
            "g1_04_3366877a.jpg",
            "g1_05_3235db50.jpg",
            "g1_06_44f403f1.jpg",
            "g1_07_0eff7626.jpg",
        ]
        var g1Outcomes: [AutoFrameOutcome] = []
        for file in g1Files {
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: holdoutDir.appendingPathComponent(file)), file)
            let out = try pipeline.processRawBuffer(
                buf,
                sourceLabel: file,
                recognizer: recognizer,
                tracker: tracker,
                sourceKind: .offlineMultiFrameReplay
            ) { (true, 0.8) }
            g1Outcomes.append(out)
            XCTAssertLessThan(out.diagnostic.recognizeMs, 500.0, file)
            XCTAssertTrue(tracker.verifyFiveViewConservation(), file)
            print("[HoldoutG1] \(file) -> \(out.decision.rawValue) | \(out.diagnostic.recognizedTableSummary) | opp:\(out.diagnostic.opponentCountsSummary ?? "-") | \(out.diagnostic.afterFiveViews) | \(String(format: "%.1f", out.diagnostic.recognizeMs))ms")
        }

        // Verify calibrated pure-Swift opponent remaining badge counts across Game 1 (zero vision cold-start overhead, zero false alarms)
        XCTAssertEqual(g1Outcomes[0..<6].map { $0.report.leftRemainingCount }, [17, 13, 13, 13, 9, 5])
        XCTAssertEqual(g1Outcomes[0..<6].map { $0.report.rightRemainingCount }, [17, 17, 13, 9, 5, 5])
        XCTAssertEqual(g1Outcomes[0..<6].map { $0.diagnostic.reconciliationDelta }, [0, 0, 0, 0, 0, 0])

        // Exact frame-by-frame cumulative checks for Game 1 (9s, 3s, 6s, Js, Ks, AAA8, QQQSJ, 10101088)
        XCTAssertEqual(g1Outcomes.map(\.decision), Array(repeating: .acceptedAutoRegistered, count: 7))
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 4)
        XCTAssertEqual(tracker.playedCardsTotal, 45)
        XCTAssertEqual(tracker.unplayedTotalCount, 9)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 5)
        XCTAssertEqual(tracker.playedCards[.nine], 4)
        XCTAssertEqual(tracker.playedCards[.three], 4)
        XCTAssertEqual(tracker.playedCards[.six], 4)
        XCTAssertEqual(tracker.playedCards[.jack], 4)
        XCTAssertEqual(tracker.playedCards[.king], 4)
        XCTAssertEqual(tracker.playedCards[.ace], 3)
        XCTAssertEqual(tracker.playedCards[.smallJoker], 1)
        XCTAssertEqual(tracker.playedCards[.queen], 3)
        XCTAssertEqual(tracker.playedCards[.ten], 4)
        XCTAssertEqual(tracker.playedCards[.eight], 4)
        // Right end-game reveal BJ 2 A Q 5 must be rejected by legal-play guard without polluting deck:
        XCTAssertEqual(tracker.unknownOutsideHand[.bigJoker], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.two], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.ace], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.queen], 1)
        XCTAssertEqual(tracker.unknownOutsideHand[.five], 1)
        XCTAssertNotNil(g1Outcomes[6].diagnostic.failureOrRejectionReason)

        // 2. Game 2 (7 screenshots): auto-archives Game 1 on new 20-card deal, handles single Q/8, raised AAAA, dedup 10101010, and 3-seat 2222+AAA+7777
        let g2Files = [
            "g2_01_08e97c72.jpg",
            "g2_02_03de0bc3.jpg",
            "g2_03_37a08130.jpg",
            "g2_04_f7039f77.jpg",
            "g2_05_2ef49131.jpg",
            "g2_06_8343968e.jpg",
            "g2_07_34b2775a.jpg",
        ]
        var g2Outcomes: [AutoFrameOutcome] = []
        for file in g2Files {
            let buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: holdoutDir.appendingPathComponent(file)), file)
            let out = try pipeline.processRawBuffer(
                buf,
                sourceLabel: file,
                recognizer: recognizer,
                tracker: tracker,
                sourceKind: .offlineMultiFrameReplay
            ) { (true, 0.8) }
            g2Outcomes.append(out)
            XCTAssertLessThan(out.diagnostic.recognizeMs, 500.0, file)
            XCTAssertTrue(tracker.verifyFiveViewConservation(), file)
            print("[HoldoutG2] \(file) -> \(out.decision.rawValue) | \(out.diagnostic.recognizedTableSummary) | opp:\(out.diagnostic.opponentCountsSummary ?? "-") | \(out.diagnostic.afterFiveViews) | \(String(format: "%.1f", out.diagnostic.recognizeMs))ms")
        }

        XCTAssertEqual(g2Outcomes[0..<6].map { $0.report.leftRemainingCount }, [17, 16, 12, 4, 4, 4])
        XCTAssertEqual(g2Outcomes[0..<6].map { $0.report.rightRemainingCount }, [17, 16, 16, 16, 12, 12])
        XCTAssertEqual(g2Outcomes[2].diagnostic.reconciliationDelta, 4)

        XCTAssertEqual(g2Outcomes[0].decision, .acceptedAutoRegistered) // round 2 started
        XCTAssertEqual(g2Outcomes[1].decision, .acceptedAutoRegistered) // sync 3 + L:Q + R:8
        XCTAssertEqual(g2Outcomes[2].decision, .acceptedAutoRegistered) // sync 10 cards
        XCTAssertEqual(g2Outcomes[3].decision, .acceptedAutoRegistered) // L:666555QQ
        XCTAssertEqual(g2Outcomes[4].decision, .acceptedAutoRegistered) // R:10101010
        XCTAssertEqual(g2Outcomes[5].decision, .duplicateSkipped)       // duplicate R:10101010 skipped
        XCTAssertEqual(g2Outcomes[6].decision, .acceptedAutoRegistered) // 3-seat: L:2222 + S:AAA + R:7777
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.roundHistory[0].playedTotal, 45)
        XCTAssertEqual(tracker.knownHandTotal, 6)
        XCTAssertEqual(tracker.playedCardsTotal, 36)
        XCTAssertEqual(tracker.unplayedTotalCount, 18)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 12)

        // 3. Game 3 mid-game single frame with flying bomb FX: L:3333 + Center:10101010
        let g3Tracker = GameTrackerState(roundId: "holdout-g3")
        let g3Pipeline = AutoFramePipeline()
        let g3Buf = try XCTUnwrap(BGRImageBuffer.load(fileURL: holdoutDir.appendingPathComponent("g3_01_5426bec6.jpg")))
        let g3Out = try g3Pipeline.processRawBuffer(
            g3Buf,
            sourceLabel: "g3_01_5426bec6.jpg",
            recognizer: recognizer,
            tracker: g3Tracker,
            sourceKind: .offlineMultiFrameReplay
        ) { (true, 0.8) }
        XCTAssertEqual(g3Out.decision, .acceptedAutoRegistered)
        XCTAssertLessThan(g3Out.diagnostic.recognizeMs, 500.0)
        XCTAssertTrue(g3Tracker.verifyFiveViewConservation())
        XCTAssertEqual(g3Tracker.knownHandTotal, 7)
        XCTAssertEqual(g3Tracker.playedCardsTotal, 8)
        XCTAssertEqual(g3Tracker.playedCards[.three], 4)
        XCTAssertEqual(g3Tracker.playedCards[.ten], 4)
        XCTAssertEqual(g3Tracker.unplayedTotalCount, 46)
        XCTAssertEqual(g3Tracker.unknownOutsideHandTotal, 39)
        XCTAssertEqual(pipeline.diagnosticRecords.count, 14)
        XCTAssertEqual(g3Pipeline.diagnosticRecords.count, 1)
        #else
        throw XCTSkip("ImageIO/CoreGraphics required")
        #endif
    }

    @MainActor
    func testThreeRoundAutoResetConflictRefillAndZeroResidue() {
        let tracker = GameTrackerState(roundId: "auto-r1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        // Round 1: Deal 17 cards -> left plays bomb 4x4 (so played[.four] == 4).
        let r1Hand: [CardRank] = [.two, .ace, .king, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .three, .three, .three, .bigJoker, .smallJoker]
        let f1 = pipeline.processReport(
            makeReport(label: "r1_deal", hand: r1Hand.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(f1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.roundSequence, 1)

        let f2 = pipeline.processReport(
            makeReport(label: "r1_bomb_4", hand: r1Hand.map { Optional($0) }, tableStatus: "visible", tableCards: [.four, .four, .four, .four], tableMidX: 600, fp: "same-fp-bomb"),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.four], 4)

        // Round 2 opens immediately (no settlement shot) with .four in hand -> physical deck conflict (1 + 4 > 4).
        // r2Hand intentionally excludes .six so Left can play 4x.six with the same fingerprint "same-fp-bomb" from Round 1.
        // Current frame must NOT be dropped: it must reset cleanly AND register its hand + left Ace play into Round 2.
        let r2Hand: [CardRank] = [.two, .ace, .king, .queen, .queen, .jack, .jack, .ten, .nine, .eight, .seven, .five, .four, .three, .three, .three, .smallJoker]
        let r2f1 = pipeline.processReport(
            makeReport(label: "r2_conflict_open", hand: r2Hand.map { Optional($0) }, tableStatus: "visible", tableCards: [.ace], tableMidX: 600, fp: "r2-open-A"),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.7) }
        XCTAssertEqual(r2f1.decision, .acceptedAutoRegistered)
        XCTAssertTrue(r2f1.diagnostic.autoResetTriggered)
        XCTAssertEqual(r2f1.diagnostic.autoResetRule, AutoResetRule.physicalDeckConflict.rawValue)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertEqual(tracker.roundHistory.count, 1)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.playedCards[.four], 0)
        XCTAssertEqual(tracker.playedCards[.ace], 1)
        XCTAssertEqual(tracker.playedCardsTotal, 1)
        XCTAssertEqual(tracker.unplayedTotalCount, 53)
        XCTAssertTrue(tracker.verifyFiveViewConservation())

        // Verify previousRound/fingerprint cache was completely cleared: identical fingerprint "same-fp-bomb" works in Round 2.
        let r2f2 = pipeline.processReport(
            makeReport(label: "r2_same_fp_bomb", hand: r2Hand.map { Optional($0) }, tableStatus: "visible", tableCards: [.six, .six, .six, .six], tableMidX: 600, fp: "same-fp-bomb"),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.6) }
        XCTAssertEqual(r2f2.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.playedCards[.six], 4)

        // Advance Round 2 down to 10 cards via self plays, so Round 3 triggers Condition B (hand refill <= 12 -> 17) without physical conflict.
        let r2Low10 = Array(r2Hand.dropLast(7)) // drops .seven, .five, .four, .three x3, .smallJoker
        let r2f3Pre = pipeline.processReport(
            makeReport(label: "r2_low_10_frame1", hand: r2Low10.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertFalse(r2f3Pre.diagnostic.autoResetTriggered)
        let r2f3 = pipeline.processReport(
            makeReport(label: "r2_low_10", hand: r2Low10.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.5) }
        XCTAssertEqual(r2f3.decision, .acceptedAutoRegistered)
        XCTAssertEqual(tracker.knownHandTotal, 10)
        XCTAssertFalse(r2f3.diagnostic.autoResetTriggered)

        // Round 3 opening 17 cards stays within Round 2 remaining budget to isolate Condition B (handCountRefill).
        let r3Hand: [CardRank] = [.bigJoker, .two, .two, .two, .king, .king, .king, .queen, .queen, .jack, .jack, .ten, .ten, .nine, .nine, .eight, .seven]
        let r3f1 = pipeline.processReport(
            makeReport(label: "r3_refill_17", hand: r3Hand.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 0.6) }
        XCTAssertEqual(r3f1.decision, .acceptedAutoRegistered)
        XCTAssertTrue(r3f1.diagnostic.autoResetTriggered)
        XCTAssertEqual(r3f1.diagnostic.autoResetRule, AutoResetRule.handCountRefill.rawValue)
        XCTAssertEqual(tracker.roundSequence, 3)
        XCTAssertEqual(tracker.roundHistory.count, 2)
        XCTAssertEqual(tracker.playedCardsTotal, 0)
        XCTAssertEqual(tracker.knownHandTotal, 17)
        XCTAssertEqual(tracker.unplayedTotalCount, 54)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, 37)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    @MainActor
    func testNoFalseAutoResetOnMidRoundOcclusionOrMissedPlays() {
        let tracker = GameTrackerState(roundId: "guard-r1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let deal17: [CardRank] = [.bigJoker, .two, .ace, .king, .queen, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three]
        let kitty3: [CardRank] = [.smallJoker, .two, .seven]
        _ = pipeline.processReport(
            makeReport(label: "deal_17", hand: deal17.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        let afterKitty = pipeline.processReport(
            makeReport(label: "kitty_20", hand: (deal17 + kitty3).map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(afterKitty.decision, .acceptedAutoRegistered)
        XCTAssertFalse(afterKitty.diagnostic.autoResetTriggered)
        XCTAssertNil(pipeline.lastAutoResetSnapshot)
        XCTAssertEqual(tracker.roundSequence, 1)

        // Occluded mid-game screenshot must be rejected, NEVER trigger reset.
        let occluded = pipeline.processReport(
            makeReport(label: "mid_occluded", hand: [nil, .ace, .king], tableStatus: "obscured", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(occluded.decision, .anomalyRejected)
        XCTAssertFalse(occluded.diagnostic.autoResetTriggered)
        XCTAssertNil(pipeline.lastAutoResetSnapshot)
        XCTAssertEqual(tracker.roundSequence, 1)

        // Low-confidence mid-game screenshot (confidence 0.42 < 0.60) must be rejected, NEVER trigger reset.
        let lowConfReading = RecognizedCardReading(
            id: UUID(),
            rank: .ace,
            count: 1,
            box: IntRect(x: 100, y: 700, width: 60, height: 90),
            confidence: 0.42,
            margin: 0.25,
            gameRegion: .hand,
            sourceLabel: "mid_low_conf",
            recognizedAt: Date(),
            status: .confirmed,
            anomalyNote: nil
        )
        let lowConfReport = ScreenshotRecognitionReport(
            engineVersion: "known-layout-v1-swift",
            readings: [lowConfReading],
            handRanks: [.ace],
            tableStatus: "empty",
            tableCards: [],
            tableBox: nil,
            tableGuide: nil,
            tableFingerprint: nil,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: "mid_low_conf",
            recognizedAt: Date(),
            processingTimeMs: 35.0,
            anomalyState: nil
        )
        let lowConfOut = pipeline.processReport(lowConfReport, tracker: tracker, sourceKind: .appIntent)
        XCTAssertEqual(lowConfOut.decision, .anomalyRejected)
        XCTAssertFalse(lowConfOut.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 1)

        // Missed intermediate self plays (20 -> 12 cards dropped safely) must heal after 2 clean frames, NOT reset.
        let hand12 = Array(deal17.prefix(12))
        let missedPre = pipeline.processReport(
            makeReport(label: "mid_drop_to_12_frame1", hand: hand12.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertFalse(missedPre.diagnostic.autoResetTriggered)
        let missedOut = pipeline.processReport(
            makeReport(label: "mid_drop_to_12", hand: hand12.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertEqual(missedOut.decision, .acceptedAutoRegistered)
        XCTAssertFalse(missedOut.diagnostic.autoResetTriggered)
        XCTAssertNil(pipeline.lastAutoResetSnapshot)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.knownHandTotal, 12)
        XCTAssertEqual(tracker.playedCardsTotal, 8)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    @MainActor
    func testUndoAutoResetRestoresExactPreviousRoundStateAndPiP() {
        let tracker = GameTrackerState(roundId: "undo-r1")
        let pipeline = AutoFramePipeline(traceLogURL: nil)

        let r1Hand: [CardRank] = [.two, .ace, .king, .king, .queen, .jack, .ten, .nine, .eight, .seven]
        _ = pipeline.processReport(
            makeReport(label: "r1_open", hand: r1Hand.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        _ = pipeline.processReport(
            makeReport(label: "r1_opp_bomb3", hand: r1Hand.map { Optional($0) }, tableStatus: "visible", tableCards: [.three, .three, .three, .three], tableMidX: 600, fp: "fp-3333"),
            tracker: tracker,
            sourceKind: .appIntent
        )

        let savedId = tracker.roundId
        let savedKnown = tracker.knownHand
        let savedPlayed = tracker.playedCards
        let savedUnknownTotal = tracker.unknownOutsideHandTotal
        let savedUnplayedTotal = tracker.unplayedTotalCount

        // Trigger auto-reset via conflict on .three.
        let r2Hand: [CardRank] = [.two, .ace, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .four, .three, .three, .bigJoker, .smallJoker]
        let triggerOut = pipeline.processReport(
            makeReport(label: "r2_trigger", hand: r2Hand.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        )
        XCTAssertTrue(triggerOut.diagnostic.autoResetTriggered)
        XCTAssertEqual(tracker.roundSequence, 2)
        XCTAssertNotNil(pipeline.lastAutoResetSnapshot)

        // Undo auto-reset -> must restore 100% of Round 1 counts, roundId, roundSequence and invoke PiP refresh.
        var pipRefreshedOnUndo = 0
        let undone = pipeline.undoLastAutoReset(tracker: tracker) {
            pipRefreshedOnUndo += 1
            return (true, 0.9)
        }
        XCTAssertTrue(undone)
        XCTAssertEqual(pipRefreshedOnUndo, 1)
        XCTAssertNil(pipeline.lastAutoResetSnapshot)
        XCTAssertEqual(tracker.roundSequence, 1)
        XCTAssertEqual(tracker.roundId, savedId)
        XCTAssertEqual(tracker.knownHand, savedKnown)
        XCTAssertEqual(tracker.playedCards, savedPlayed)
        XCTAssertEqual(tracker.unknownOutsideHandTotal, savedUnknownTotal)
        XCTAssertEqual(tracker.unplayedTotalCount, savedUnplayedTotal)
        XCTAssertEqual(tracker.roundHistory.count, 0)
        XCTAssertTrue(tracker.verifyFiveViewConservation())
    }

    @MainActor
    func testDecisionTraceLogCapturesAutoResetAndAppIntentZeroSilentDrops() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ddz_trace_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let traceURL = tmpDir.appendingPathComponent("decision_trace.jsonl")

        let tracker = GameTrackerState(roundId: "trace-r1")
        let pipeline = AutoFramePipeline(traceLogURL: traceURL)
        pipeline.pipErrorProvider = { "mock_pip_warning" }

        let hand17: [CardRank] = [.two, .ace, .king, .king, .queen, .jack, .ten, .ten, .eight, .seven, .six, .five, .four, .four, .three, .three, .three]
        let o1 = pipeline.processReport(
            makeReport(label: "intent_1", hand: hand17.map { Optional($0) }, tableStatus: "visible", tableCards: [.nine, .nine, .nine, .nine], tableMidX: 1950, fp: "fp-9999"),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 1.1) }
        XCTAssertEqual(o1.decision, .acceptedAutoRegistered)
        XCTAssertEqual(o1.diagnostic.sourceCode, "app_intent")
        XCTAssertFalse(o1.diagnostic.dedupBlocked)
        XCTAssertFalse(o1.diagnostic.autoResetTriggered)
        XCTAssertEqual(o1.diagnostic.remainingTotalAfter, 33)

        // Duplicate frame -> must still emit full trace log with dedupBlocked = true.
        let o2 = pipeline.processReport(
            makeReport(label: "intent_2_dup", hand: hand17.map { Optional($0) }, tableStatus: "visible", tableCards: [.nine, .nine, .nine, .nine], tableMidX: 1950, fp: "fp-9999"),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 1.0) }
        XCTAssertEqual(o2.decision, .duplicateSkipped)
        XCTAssertTrue(o2.diagnostic.dedupBlocked)

        // Physical conflict -> logs autoResetTriggered + rule.
        var handConflict = hand17
        handConflict[0] = .nine
        let o3 = pipeline.processReport(
            makeReport(label: "intent_3_reset", hand: handConflict.map { Optional($0) }, tableStatus: "empty", tableCards: [], tableMidX: 0, fp: nil),
            tracker: tracker,
            sourceKind: .appIntent
        ) { (true, 1.2) }
        XCTAssertTrue(o3.diagnostic.autoResetTriggered)
        XCTAssertEqual(o3.diagnostic.autoResetRule, AutoResetRule.physicalDeckConflict.rawValue)

        // External decode failure -> logged, zero silent drops.
        pipeline.recordExternalFailure(
            receivedAt: Date(),
            sourceLabel: "intent_4_bad",
            sourceKind: .appIntent,
            imageSize: "未知",
            reason: "解码失败",
            tracker: tracker
        )

        let diskRecords = DecisionTraceLogger.loadAll(from: traceURL)
        XCTAssertEqual(diskRecords.count, 4)
        let plainText = DecisionTraceLogger.formatPlainText(records: diskRecords)
        let jsonText = DecisionTraceLogger.formatJSON(records: diskRecords)
        XCTAssertTrue(plainText.contains("来源=app_intent"))
        XCTAssertTrue(plainText.contains("物理牌库冲突"))
        XCTAssertTrue(plainText.contains("去重拦截=是"))
        XCTAssertTrue(jsonText.contains("mock_pip_warning"))
    }
}
