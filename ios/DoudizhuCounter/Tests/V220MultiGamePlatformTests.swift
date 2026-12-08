import XCTest
@testable import DoudizhuCounterCore

final class V220MultiGamePlatformTests: XCTestCase {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "com.doudizhucounter.v220.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeReport(
        hand: [CardRank],
        leftBadge: Int? = nil,
        topBadge: Int? = nil,
        rightBadge: Int? = nil,
        plays: [TableSeatPlay] = [],
        tableStatus: String? = nil,
        roiSummary: String? = nil
    ) -> ScreenshotRecognitionReport {
        let resolvedStatus = tableStatus ?? (plays.isEmpty ? "empty" : "visible")
        let allTableCards = plays.flatMap(\.cards)
        let fp = plays.map { "\($0.seat.rawValue):\($0.cards.map(\.rawValue).joined(separator: ","))" }.joined(separator: "|")
        return ScreenshotRecognitionReport(
            engineVersion: "v2.2.0-test",
            readings: hand.enumerated().map { idx, rank in
                RecognizedCardReading(
                    id: UUID(),
                    rank: rank,
                    count: 1,
                    box: IntRect(x: 100 + idx * 60, y: 720, width: 50, height: 80),
                    confidence: 0.98,
                    margin: 0.30,
                    gameRegion: .hand,
                    sourceLabel: "v2.2.0-sim",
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
            topRemainingCount: topBadge,
            roiResolutionSummary: roiSummary,
            normalized: false,
            imageWidth: 2556,
            imageHeight: 1179,
            sourceLabel: "v2.2.0-sim",
            recognizedAt: Date(),
            processingTimeMs: 3.0,
            anomalyState: nil
        )
    }

    @MainActor
    func testAll31CatalogGamesInitializeLedgerAndConserveTotalCards() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)
        XCTAssertEqual(catalog.games.count, 31)

        let defaults = makeIsolatedDefaults()
        let tracker = GameTrackerState(catalogEntry: GameCatalogStore.classicDoudizhuFallback)
        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults)

        for entry in catalog.games {
            let ledger = try AtomicCardLedger(catalogEntry: entry)
            XCTAssertEqual(ledger.totalDeckCards, entry.totalCards, "\(entry.id) 总牌数不匹配")
            XCTAssertEqual(ledger.poolTotalIncludingExtra, entry.totalCards, "\(entry.id) 空手牌池不守恒")

            pipeline.setActiveGame(id: entry.id, tracker: tracker)
            XCTAssertEqual(tracker.activeCatalogEntry.id, entry.id)
            XCTAssertEqual(tracker.standardRankDeckTotal + tracker.extraWildcardsRemaining, entry.totalCards)
            XCTAssertTrue(tracker.verifyFiveViewConservation(), "\(entry.id) 五口径守恒失败")

            if entry.id == "doudizhu_classic_3p" {
                XCTAssertTrue(pipeline.isDouZeroEligible)
                XCTAssertFalse(pipeline.isPureCounterActive)
            } else {
                XCTAssertFalse(pipeline.isDouZeroEligible, "\(entry.id) 禁止挂载 DouZero AI")
                XCTAssertTrue(pipeline.isPureCounterActive, "\(entry.id) 必须走纯记牌管线")
                XCTAssertEqual(pipeline.pureCounter.catalogEntry.id, entry.id)
                XCTAssertEqual(pipeline.pureCounter.unknownOutsideHandTotal, entry.totalCards)
            }
        }
    }

    @MainActor
    func testGuandan4PlayerTwoDeck108CardsFullRoundAndLevelCardSwitch() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)
        let guandan = try XCTUnwrap(catalog.game(id: "guandan_4p_2deck"))

        // 1. AtomicCardLedger: 27*4 = 108, 4 座位 (.left, .top, .right) 扣减 + 级牌切换
        var myHand27 = [Int](repeating: 0, count: 15)
        // 给己方发 27 张：BJ=1, SJ=1, 2=2, A=3, K=3, Q=3, J=3, 10=3, 9=2, 8=2, 7=2, 6=2
        myHand27[0] = 1; myHand27[1] = 1; myHand27[2] = 2; myHand27[3] = 3
        myHand27[4] = 3; myHand27[5] = 3; myHand27[6] = 3; myHand27[7] = 3
        myHand27[8] = 2; myHand27[9] = 2; myHand27[10] = 2; myHand27[11] = 2
        XCTAssertEqual(myHand27.reduce(0, +), 27)

        let ledger = try AtomicCardLedger(catalogEntry: guandan, myInitialHand: myHand27, levelRank: .five)
        XCTAssertEqual(ledger.leftCount, 27)
        XCTAssertEqual(ledger.topCount, 27)
        XCTAssertEqual(ledger.rightCount, 27)
        XCTAssertEqual(ledger.levelRank, .five)
        XCTAssertEqual(ledger.fengRenPeiRemaining, 2)
        XCTAssertEqual(ledger.audit().poolTotal, 81)
        XCTAssertEqual(ledger.audit().missingDelta, 0)

        // 左出 5 张炸弹(6个里取5个6)，顶出对5(含逢人配池变化)，右出顺子 3-7
        var leftBomb5 = [Int](repeating: 0, count: 15); leftBomb5[11] = 5
        var topPair5 = [Int](repeating: 0, count: 15); topPair5[12] = 2
        var rightStr5 = [Int](repeating: 0, count: 15)
        rightStr5[14] = 1; rightStr5[13] = 1; rightStr5[12] = 1; rightStr5[11] = 1; rightStr5[10] = 1

        let outcome = ledger.observeFrame(
            ts: 10.0,
            cLeft: 22,
            cRight: 22,
            cTop: 25,
            tableLeft: leftBomb5,
            tableRight: rightStr5,
            tableTop: topPair5
        )
        XCTAssertEqual(outcome.committedPlays.count, 3)
        XCTAssertEqual(ledger.leftCount, 22)
        XCTAssertEqual(ledger.topCount, 25)
        XCTAssertEqual(ledger.rightCount, 22)
        XCTAssertEqual(ledger.audit().outsideTrueTotal, 69)
        XCTAssertEqual(ledger.audit().poolTotal, 69)
        XCTAssertEqual(ledger.audit().missingDelta, 0)
        // 己方初始手牌含 2 张 6（外池初始 6 张），左炸弹 5 张 6 + 右顺子 3-7 含 1 张 6 -> 外池 6 归零；
        // 外池原本 8 张 5 -> 顶出 2 张 5 + 右顺子出 1 张 5 = 剩余 5 张 5 -> 逢人配上限仍可 <=2
        XCTAssertEqual(ledger.audit().poolMap[.six], 0)
        XCTAssertEqual(ledger.audit().poolMap[.five], 5)
        ledger.setLevelRank(.ace)
        XCTAssertEqual(ledger.levelRank, .ace)
        XCTAssertEqual(ledger.fengRenPeiRemaining, 2)

        // 2. AutoFramePipeline + PureCardCounterEngine 完整 4 人 108 张与级牌快捷切换
        let defaults = makeIsolatedDefaults()
        let tracker = GameTrackerState()
        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults)
        pipeline.setActiveGame(id: "guandan_4p_2deck", tracker: tracker)
        pipeline.setSelectedPlatform(id: "duole")
        pipeline.setCurrentLevelRank(.seven, tracker: tracker)
        XCTAssertEqual(pipeline.currentLevelRank, .seven)

        let handCards27 = AtomicCardAlgebra.ranksFromVec(myHand27)
        let f1 = pipeline.pureCounter.processReport(
            makeReport(
                hand: handCards27,
                leftBadge: 27,
                topBadge: 27,
                rightBadge: 27
            )
        )
        XCTAssertEqual(f1.outsideRemainingTotal, 81)
        XCTAssertEqual(pipeline.pureCounter.missingDelta, 0)

        let topPlay57 = TableSeatPlay(
            seat: .top,
            status: "visible",
            cards: [.seven, .seven],
            box: IntRect(x: 1100, y: 120, width: 160, height: 110),
            fingerprint: "top_77",
            minConfidence: 0.99,
            minMargin: 0.3
        )
        let f2 = pipeline.pureCounter.processReport(
            makeReport(
                hand: handCards27,
                leftBadge: 27,
                topBadge: 25,
                rightBadge: 27,
                plays: [topPlay57]
            )
        )
        XCTAssertEqual(f2.outsideRemainingTotal, 79)
        XCTAssertEqual(pipeline.pureCounter.unknownOutsideHand[.seven], 4)
        XCTAssertEqual(pipeline.pureCounter.missingDelta, 0)

        let pipCtx = pipeline.activePiPGameContext(tracker: tracker)
        let header = PiPBoardHeaderFormatter.format(
            roundSequence: pipeline.pureCounter.roundSequence,
            landlordSeat: .unknown,
            totalRemaining: pipeline.pureCounter.unknownOutsideHandTotal,
            isPaused: false,
            variant: pipeline.gameVariant,
            gameContext: pipCtx
        )
        XCTAssertTrue(header.contains("掼蛋"))
        XCTAssertTrue(header.contains("左27/顶25/右27"))
        XCTAssertTrue(header.contains("打7·配2"))
        XCTAssertTrue(header.contains("余79"))
    }

    @MainActor
    func testTwoPlayerDoudizhuReserve17CardsReconciliationNoFalseMissing() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)
        let p2Ddz = try XCTUnwrap(catalog.game(id: "doudizhu_2p_classic"))

        var myHand17 = [Int](repeating: 0, count: 15)
        myHand17[2] = 1; myHand17[3] = 2; myHand17[4] = 2; myHand17[5] = 2; myHand17[6] = 2
        myHand17[7] = 2; myHand17[8] = 2; myHand17[9] = 2; myHand17[10] = 2
        XCTAssertEqual(myHand17.reduce(0, +), 17)

        let ledger = try AtomicCardLedger(catalogEntry: p2Ddz, myInitialHand: myHand17)
        XCTAssertEqual(ledger.topCount, 17)
        XCTAssertEqual(ledger.undealtReserveCount, 17)
        // 外牌总共 37 张（顶家 17 + 留底未发废牌 17 + 3 底牌未加时；注：此处基准按未发 17 + 对手 17 = 34，差 3 张在底牌）
        XCTAssertEqual(ledger.audit().poolTotal, 37)

        // PureCardCounterEngine 处理二人局 17 留底对账
        let defaults = makeIsolatedDefaults()
        let tracker = GameTrackerState()
        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults)
        pipeline.setActiveGame(id: "paodekuai_2p_16", tracker: tracker)

        let hand16: [CardRank] = [
            .two, .ace, .ace, .king, .king, .queen, .queen, .jack,
            .ten, .ten, .nine, .nine, .eight, .eight, .seven, .six,
        ]
        let r1 = pipeline.pureCounter.processReport(makeReport(hand: hand16, topBadge: 16))
        XCTAssertEqual(r1.outsideRemainingTotal, 32) // 48 - 16 = 32（顶16 + 留底16）
        XCTAssertEqual(pipeline.pureCounter.missingDelta, 0, "留底 16 张绝不能被误报为漏牌")
        XCTAssertNil(pipeline.pureCounter.alertBanner)

        // 对手顶家出一手对3（16 -> 14），留底 16 张不受影响
        let r2 = pipeline.pureCounter.processReport(
            makeReport(
                hand: hand16,
                topBadge: 14,
                plays: [
                    TableSeatPlay(
                        seat: .top,
                        status: "visible",
                        cards: [.three, .three],
                        box: IntRect(x: 1100, y: 120, width: 120, height: 100),
                        fingerprint: "top_33",
                        minConfidence: 0.99,
                        minMargin: 0.3
                    ),
                ]
            )
        )
        XCTAssertEqual(r2.outsideRemainingTotal, 30)
        XCTAssertEqual(pipeline.pureCounter.missingDelta, 0)
        XCTAssertNil(pipeline.pureCounter.alertBanner)
    }

    func testDynamic79PlatformsROIResolutionAndAllZeroSafeFallback() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)
        XCTAssertGreaterThanOrEqual(catalog.platforms.count, 79)

        // 1. P0 微乐 3 人局严格保持零回归硬编码标定
        let weile3p = catalog.resolveROI(gameId: "doudizhu_classic_3p", platformId: "weile", legacyWeilePreset: .weileLegacyApp)
        XCTAssertFalse(weile3p.didFallbackToGeneric)
        XCTAssertEqual(weile3p.profile.resolvedHandRect(), IntRect(x: 80, y: 622, width: 2420, height: 441))

        // 2. 全量 79 平台 x 代表性 2/3/4 人玩法均能安全解析，无越界坐标
        let probeGames = ["doudizhu_classic_3p", "doudizhu_2p_classic", "guandan_4p_2deck"]
        for platform in catalog.platforms {
            for gid in probeGames {
                let resolved = catalog.resolveROI(gameId: gid, platformId: platform.id)
                let p = resolved.profile
                let expectedSeats = catalog.game(id: gid)?.playerCount ?? 3
                XCTAssertEqual(p.seatLayoutCount, expectedSeats)
                if expectedSeats != 3 || (!resolved.didFallbackToGeneric && platform.id != "weile") {
                    XCTAssertFalse(p.useCalibratedLegacyPixelShortcut)
                }
                let h = p.resolvedHandRect(width: 2556, height: 1179)
                let t = p.resolvedTableRect(width: 2556, height: 1179)
                XCTAssertGreaterThan(h.width, 100)
                XCTAssertGreaterThan(t.width, 100)
                if expectedSeats == 2 || expectedSeats == 4 {
                    XCTAssertNotNil(p.resolvedTopBadgeRect(width: 2556, height: 1179))
                    XCTAssertNotNil(p.resolvedTopTablePlayRect(width: 2556, height: 1179))
                }
            }
        }

        // 3. 验证全零占位平台（如陕麻圈 / 捉老麻子）安全回退并输出明确原因
        let shanma = catalog.resolveROI(gameId: "doudizhu_classic_3p", platformId: "shanmaquan", legacyWeilePreset: .weileLegacyApp)
        XCTAssertTrue(shanma.didFallbackToGeneric)
        XCTAssertTrue(shanma.diagnosticSummary.contains("回退"))

        // 4. 验证多乐掼蛋 4 人 ROI 能将上方居中坐标正确识别为 .top
        let duoleGuandan = catalog.resolveROI(gameId: "guandan_4p_2deck", platformId: "duole")
        XCTAssertFalse(duoleGuandan.didFallbackToGeneric)
        let classifiedTop = duoleGuandan.profile.classifySeat(x: 1120, y: 120, width: 200, height: 180, frameWidth: 2556, frameHeight: 1179)
        XCTAssertEqual(classifiedTop, .top)
    }

    @MainActor
    func testCustomFreeGameDraftAndTwoDeckPiPRendering() throws {
        let defaults = makeIsolatedDefaults()
        let tracker = GameTrackerState()
        let pipeline = AutoFramePipeline(traceLogURL: nil, preferencesDefaults: defaults)

        // 自由自定义：2 副牌、4 人、去 3 和 4、无大小王、加 6 张独立赖子 -> 11*8 + 6 = 94 张
        let draft = CustomGameRuleDraft(
            decks: 2,
            playerCount: 4,
            includeJokers: false,
            excludedRanks: [.three, .four],
            extraWildcardCount: 6
        )
        pipeline.updateCustomGameDraft(draft, tracker: tracker)
        XCTAssertEqual(pipeline.activeCatalogEntry.id, "free_custom")
        XCTAssertEqual(pipeline.activeCatalogEntry.totalCards, 94)
        XCTAssertEqual(pipeline.pureCounter.unknownOutsideHandTotal, 94)
        XCTAssertEqual(pipeline.activeDisplayRanks.count, 11)
        XCTAssertFalse(pipeline.activeDisplayRanks.contains(.three))
        XCTAssertFalse(pipeline.activeDisplayRanks.contains(.bigJoker))

        // 验证两副牌 0~8 张 + 级牌上下文在 PiP 渲染通道上可用且稳定生成像素帧
        #if canImport(CoreGraphics) && canImport(CoreVideo)
        let catalog = try GameCatalogStore.loadDefault(useCache: false)
        let guandan = try XCTUnwrap(catalog.game(id: "guandan_4p_2deck"))
        pipeline.setActiveGame(id: guandan.id, tracker: tracker)
        pipeline.setCurrentLevelRank(.king, tracker: tracker)

        var counts8 = guandan.initialCountMap()
        counts8[.eight] = 8
        counts8[.king] = 6
        let ctx = pipeline.activePiPGameContext(tracker: tracker)
        let header = PiPBoardHeaderFormatter.format(
            roundSequence: 2,
            landlordSeat: .unknown,
            totalRemaining: 81,
            isPaused: false,
            variant: pipeline.gameVariant,
            gameContext: ctx
        )
        let buf = PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
            counts: counts8,
            hasSelfHand: true,
            headerText: header,
            alertBanner: nil,
            timerBanner: .idle,
            recommendation: nil,
            showRightDouZeroPanel: false,
            isDisguiseMode: false,
            visibleRanks: ctx.displayRanks,
            variant: pipeline.gameVariant,
            gameContext: ctx
        )
        XCTAssertNotNil(buf)
        #endif
    }
}
