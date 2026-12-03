//
// V101VoiceAndPiPIntentTests.swift
// DoudizhuCounterCoreTests (v1.0.1 Build 27 - 微信原声文案/TTS全牌型校验 + 小白点显隐/伪装模式单测)
//
@testable import DoudizhuCounterCore
import Foundation
import XCTest
#if canImport(CoreGraphics) && canImport(CoreVideo)
import CoreGraphics
import CoreVideo
#endif

@MainActor
private final class V101MockAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind]

    init(ports: [AudioOutputPortKind]) {
        self.currentOutputPorts = ports
    }

    func simulateRouteChange(to ports: [AudioOutputPortKind]) {
        currentOutputPorts = ports
        onRouteChanged?(ports)
    }
}

@MainActor
private final class V101MockSpeechSynthesizer: SpeechSynthesizing {
    private(set) var isSpeaking: Bool = false
    private(set) var spokenTexts: [String] = []
    private(set) var stopCallCount: Int = 0

    func speak(text: String, rate: Float) {
        _ = rate
        isSpeaking = true
        spokenTexts.append(text)
    }

    func stopSpeakingImmediately() {
        stopCallCount += 1
        isSpeaking = false
    }
}

final class V101VoiceAndPiPIntentTests: XCTestCase {
    // T_V101_1: 覆盖全部 14 牌型（含单/对/三/三带一/三带对/四带两单/四带两对/顺子/连对/飞机不带/飞机带单/飞机带对/炸弹/王炸）+ 叫牌/过牌/必胜短路
    @MainActor
    func testT_V101_1_All14HandTypesBiddingPassAndGuaranteedWinFormatting() throws {
        struct MoveExpectation {
            let cards: [CardRank]
            let visual: String
            let spoken: String
            let line1: String
            let line2: String?
        }

        let cases: [MoveExpectation] = [
            // 1. 单张
            MoveExpectation(cards: [.king], visual: "单K", spoken: "K", line1: "单K", line2: nil),
            MoveExpectation(cards: [.ace], visual: "单A", spoken: "尖", line1: "单A", line2: nil),
            MoveExpectation(cards: [.two], visual: "单2", spoken: "二", line1: "单2", line2: nil),
            MoveExpectation(cards: [.nine], visual: "单9", spoken: "九", line1: "单9", line2: nil),
            MoveExpectation(cards: [.bigJoker], visual: "大王", spoken: "大王", line1: "大王", line2: nil),
            MoveExpectation(cards: [.smallJoker], visual: "小王", spoken: "小王", line1: "小王", line2: nil),
            // 2. 对子
            MoveExpectation(cards: [.ten, .ten], visual: "对10", spoken: "对十", line1: "对10", line2: nil),
            MoveExpectation(cards: [.queen, .queen], visual: "对Q", spoken: "对圈", line1: "对Q", line2: nil),
            MoveExpectation(cards: [.ace, .ace], visual: "对A", spoken: "对尖", line1: "对A", line2: nil),
            // 3. 三不带
            MoveExpectation(cards: [.king, .king, .king], visual: "三K", spoken: "三个K", line1: "三K", line2: nil),
            // 4. 三带一
            MoveExpectation(cards: [.seven, .seven, .seven, .ace], visual: "三7带A", spoken: "三个七带尖", line1: "三7", line2: "带A"),
            MoveExpectation(cards: [.queen, .queen, .queen, .ace], visual: "三Q带A", spoken: "三个圈带尖", line1: "三Q", line2: "带A"),
            MoveExpectation(cards: [.jack, .jack, .jack, .ten], visual: "三J带10", spoken: "三个勾带十", line1: "三J", line2: "带10"),
            // 5. 三带一对
            MoveExpectation(cards: [.seven, .seven, .seven, .four, .four], visual: "三7带对4", spoken: "三个七带对四", line1: "三7", line2: "带对4"),
            // 6. 四带两单（降序展开散牌）
            MoveExpectation(cards: [.king, .four, .four, .four, .four, .three], visual: "四4带K3", spoken: "四个四，带K和三", line1: "四4", line2: "带K3"),
            // 7. 四带两对（降序展开对子）
            MoveExpectation(cards: [.nine, .nine, .eight, .eight, .eight, .eight, .three, .three], visual: "四8带对9对3", spoken: "四个八，带对九对三", line1: "四8", line2: "带对9对3"),
            // 8. 顺子
            MoveExpectation(cards: [.eight, .nine, .ten, .jack, .queen], visual: "8-Q顺", spoken: "顺子，八到圈", line1: "8-Q", line2: "5顺"),
            // 9. 连对
            MoveExpectation(cards: [.three, .three, .four, .four, .five, .five], visual: "3-5连对", spoken: "连对，三到五", line1: "3-5", line2: "连对"),
            // 10. 飞机不带
            MoveExpectation(cards: [.seven, .seven, .seven, .eight, .eight, .eight], visual: "飞机78", spoken: "飞机七八", line1: "飞机78", line2: nil),
            // 11. 飞机带单（含同点数边角翅膀：7777 888 3 -> 机身78，翅膀3、7）
            MoveExpectation(cards: [.seven, .seven, .seven, .eight, .eight, .eight, .three, .four], visual: "飞机78带34", spoken: "飞机七八，带三和四", line1: "飞机78", line2: "带34"),
            MoveExpectation(cards: [.seven, .seven, .seven, .seven, .eight, .eight, .eight, .three], visual: "飞机78带37", spoken: "飞机七八，带三和七", line1: "飞机78", line2: "带37"),
            // 12. 飞机带对
            MoveExpectation(cards: [.seven, .seven, .seven, .eight, .eight, .eight, .three, .three, .four, .four], visual: "飞机78带对3对4", spoken: "飞机七八，带对三对四", line1: "飞机78", line2: "带对3对4"),
            // 13. 炸弹
            MoveExpectation(cards: [.eight, .eight, .eight, .eight], visual: "炸弹8", spoken: "炸弹，八", line1: "炸弹8", line2: nil),
            // 14. 王炸
            MoveExpectation(cards: [.smallJoker, .bigJoker], visual: "王炸", spoken: "王炸", line1: "王炸", line2: nil),
        ]

        for item in cases {
            let play = try XCTUnwrap(DoudizhuRules.classify(item.cards), "无法识别牌型: \(item.cards)")
            let move = DouZeroCandidateMove(cards: play.cards, handPlay: play)
            XCTAssertEqual(move.compactLabel, item.visual)

            let rec = DouZeroRecommendation(
                kind: .playMove,
                primaryLabel: move.compactLabel,
                winProbability: 0.72,
                style: .balanced,
                engineBadge: "v1.0.1-test",
                candidateMovesCount: 3,
                recommendedCards: play.cards,
                alternativeLabel: nil
            )
            XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: rec), item.spoken)
            let panel = DouZeroRightPanelFormatter.format(recommendation: rec, style: .balanced, alertBanner: nil, isHardFuse: false)
            XCTAssertEqual(panel.line1, item.line1)
            XCTAssertEqual(panel.line2, item.line2)
        }

        // 叫牌三档与过牌校验
        let bidGrab = DouZeroRecommendation(
            kind: .bidding, primaryLabel: DouZeroBiddingTier.mustGrab.visualLabel, winProbability: 0.72,
            style: .balanced, engineBadge: "mc", candidateMovesCount: 25, recommendedCards: [], alternativeLabel: nil
        )
        XCTAssertEqual(bidGrab.primaryLabel, "抢地主")
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: bidGrab), "抢地主")
        XCTAssertEqual(DouZeroRightPanelFormatter.format(recommendation: bidGrab, style: .balanced, alertBanner: nil, isHardFuse: false).line1, "抢地主")

        let bidPass = DouZeroRecommendation(
            kind: .bidding, primaryLabel: DouZeroBiddingTier.pass.visualLabel, winProbability: 0.35,
            style: .balanced, engineBadge: "mc", candidateMovesCount: 25, recommendedCards: [], alternativeLabel: nil
        )
        XCTAssertEqual(bidPass.primaryLabel, "不叫")
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: bidPass), "不叫")

        let passRec = DouZeroRecommendation(
            kind: .pass, primaryLabel: DouZeroCandidateMove.pass.compactLabel, winProbability: 0.55,
            style: .balanced, engineBadge: "wp", candidateMovesCount: 2, recommendedCards: [], alternativeLabel: nil
        )
        XCTAssertEqual(passRec.primaryLabel, "不要")
        XCTAssertEqual(passRec.pipCompactText, "荐:不要")
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: passRec), "不要")
        XCTAssertEqual(DouZeroRightPanelFormatter.format(recommendation: passRec, style: .balanced, alertBanner: nil, isHardFuse: false).line1, "不要")

        // 必胜短路实测样例：[9 9 8 8 8 8 3 3] 与 [K 4 4 4 4 3]
        let engine = DouZeroDecisionEngine(provider: DouZeroBaselinePolicyProvider())
        let winFourPairsHand: [CardRank] = [.nine, .nine, .eight, .eight, .eight, .eight, .three, .three]
        let snap1 = DouZeroStateSnapshot(
            roundSequence: 1, roundId: "v101-win-1",
            selfHand: LegalMoveGenerator.countMap(from: winFourPairsHand), selfHandCards: winFourPairsHand,
            landlordSeat: .selfPlayer, selfRole: .landlord,
            publicKittyCards: [], landlordGuaranteedKitty: [],
            unknownOutsideHand: [.ace: 1], leftRemainingCount: 1, rightRemainingCount: 2,
            playHistory: [], lastValidPlay: nil, isLedgerClean: true, isFreeLead: true
        )
        let winRec1 = try XCTUnwrap(engine.recommendPlay(snapshot: snap1, targetToBeat: nil, style: .balanced))
        XCTAssertTrue(winRec1.isGuaranteedWin)
        XCTAssertEqual(winRec1.pipCompactText, "必胜·四8带对9对3")
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: winRec1), "必胜，四个八，带对九对三")

        let winFourSinglesHand: [CardRank] = [.king, .four, .four, .four, .four, .three]
        let snap2 = DouZeroStateSnapshot(
            roundSequence: 2, roundId: "v101-win-2",
            selfHand: LegalMoveGenerator.countMap(from: winFourSinglesHand), selfHandCards: winFourSinglesHand,
            landlordSeat: .selfPlayer, selfRole: .landlord,
            publicKittyCards: [], landlordGuaranteedKitty: [],
            unknownOutsideHand: [.two: 1], leftRemainingCount: 2, rightRemainingCount: 1,
            playHistory: [], lastValidPlay: nil, isLedgerClean: true, isFreeLead: true
        )
        let winRec2 = try XCTUnwrap(engine.recommendPlay(snapshot: snap2, targetToBeat: nil, style: .balanced))
        XCTAssertTrue(winRec2.isGuaranteedWin)
        XCTAssertEqual(winRec2.pipCompactText, "必胜·四4带K3")
        XCTAssertEqual(VoiceAdvisorEngine.formatSpokenText(for: winRec2), "必胜，四个四，带K和三")
    }

    // T_V101_2: 验证新文案下同回合防复读与蓝牙/有线耳机独占锁保持 100% 有效
    @MainActor
    func testT_V101_2_VoiceDedupAndEarpieceHardLockPreserved() throws {
        let route = V101MockAudioRouteInspector(ports: [.builtInSpeaker])
        let synth = V101MockSpeechSynthesizer()
        let voice = VoiceAdvisorEngine(routeInspector: route, synthesizer: synth)

        let play = try XCTUnwrap(DoudizhuRules.classify([.seven, .seven, .seven, .eight, .eight, .eight, .three, .three, .four, .four]))
        let rec = DouZeroRecommendation(
            kind: .playMove,
            primaryLabel: DoudizhuMoveFormatter.visualLabel(for: play),
            winProbability: 0.85,
            style: .balanced,
            engineBadge: "resnet",
            candidateMovesCount: 4,
            recommendedCards: play.cards,
            alternativeLabel: nil
        )

        // 外放禁止发声
        XCTAssertEqual(voice.handleRecommendation(rec, turnToken: "r1:t1", mode: .earpieceOnly), .blockedNoEarpiece(.builtInSpeaker))
        XCTAssertEqual(synth.spokenTexts, [])

        // 蓝牙耳机允许发声，且同回合不复读
        route.simulateRouteChange(to: [.bluetoothA2DP])
        XCTAssertEqual(voice.handleRecommendation(rec, turnToken: "r1:t1", mode: .visualAndEarpiece), .spoken("飞机七八，带对三对四"))
        XCTAssertEqual(voice.handleRecommendation(rec, turnToken: "r1:t1", mode: .visualAndEarpiece), .skippedDuplicateSameTurn)
        XCTAssertEqual(synth.spokenTexts, ["飞机七八，带对三对四"])

        // 断开耳机立刻打断播报
        route.simulateRouteChange(to: [.builtInReceiver])
        XCTAssertFalse(synth.isSpeaking)
        XCTAssertGreaterThanOrEqual(synth.stopCallCount, 1)
    }

    // T_V101_3: Intent 1「切换记牌器显示」隐显分支、持久化 pendingAutoStartPiP 与状态不丢失
    @MainActor
    func testT_V101_3_ToggleCounterPiPDisplayIntentStateAndPersistence() {
        let suite = "v101.pip.display.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state1 = PiPVisibilityCoordinatorState(defaults: defaults)
        var hideCount = 0
        var startCount = 0

        // 1. 当前显示时触发 -> 静默隐藏并返回 "已隐藏"，pendingAutoStartPiP=false
        let rHide = state1.toggleDisplay(isCurrentlyVisible: true) {
            hideCount += 1
        }
        XCTAssertEqual(rHide, "已隐藏")
        XCTAssertEqual(hideCount, 1)
        XCTAssertFalse(state1.pendingAutoStartPiP)

        // 2. 当前已关闭时触发 -> 持久化 pendingAutoStartPiP=true 并返回 "需唤醒"
        let rWake = state1.toggleDisplay(isCurrentlyVisible: false) {
            hideCount += 1
        }
        XCTAssertEqual(rWake, "需唤醒")
        XCTAssertEqual(hideCount, 1)
        XCTAssertTrue(state1.pendingAutoStartPiP)

        // 3. 模拟 App 被挂起后重新实例化恢复 -> 从 UserDefaults 消费 pendingAutoStartPiP 并自动启动 PiP
        let state2 = PiPVisibilityCoordinatorState(defaults: defaults)
        XCTAssertTrue(state2.pendingAutoStartPiP)
        let consumed = state2.consumePendingAutoStartIfNeeded {
            startCount += 1
        }
        XCTAssertTrue(consumed)
        XCTAssertEqual(startCount, 1)
        XCTAssertFalse(state2.pendingAutoStartPiP)

        // 二次消费幂等不重复触发
        XCTAssertFalse(state2.consumePendingAutoStartIfNeeded { startCount += 1 })
        XCTAssertEqual(startCount, 1)
    }

    // T_V101_4: Intent 2「切换记牌器伪装模式」原地切换与纯黑极简「0」像素零泄密验收
    @MainActor
    func testT_V101_4_ToggleCounterPiPDisguiseModeAndPixelPrivacy() throws {
        let suite = "v101.pip.disguise.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let state = PiPVisibilityCoordinatorState(defaults: defaults)
        var renderHistory: [Bool] = []
        XCTAssertEqual(state.toggleDisguiseMode { renderHistory.append($0) }, "已伪装")
        XCTAssertTrue(state.isDisguiseMode)
        XCTAssertEqual(state.toggleDisguiseMode { renderHistory.append($0) }, "已恢复")
        XCTAssertFalse(state.isDisguiseMode)
        XCTAssertEqual(renderHistory, [true, false])

        #if canImport(CoreGraphics) && canImport(CoreVideo)
        let counts = CardRank.initialCountMap()
        let rec = DouZeroRecommendation(
            kind: .playMove, primaryLabel: "对9", winProbability: 0.76,
            style: .balanced, engineBadge: "resnet", candidateMovesCount: 5,
            recommendedCards: [.nine, .nine], alternativeLabel: nil
        )

        // 伪装帧：左侧记牌区域与顶部状态条必须全黑零泄漏，右侧存在极简计算器「0」
        let disguisedBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: true,
                headerText: "第1局·我地·余20",
                recommendation: rec,
                showRightDouZeroPanel: true,
                isDisguiseMode: true
            )
        )
        for sampleX in [20, 200, 500, 900, 1298, 1320] {
            for sampleY in [2, 20, 100, 180] {
                let px = try XCTUnwrap(PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: disguisedBuf, x: sampleX, y: sampleY))
                XCTAssertEqual(px.r, 0, "伪装态左区 (\(sampleX),\(sampleY)) 不得残留牌面或分隔线")
                XCTAssertEqual(px.g, 0)
                XCTAssertEqual(px.b, 0)
            }
        }
        var digitPixels = 0
        for y in 60...140 {
            for x in 1470...1560 {
                guard let px = PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: disguisedBuf, x: x, y: y) else { continue }
                if px.r > 80 || px.g > 80 || px.b > 80 {
                    digitPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(digitPixels, 80, "伪装态右侧必须渲染极简计算器数字「0」")

        // 切回正常帧：记牌面板像素完整恢复
        let normalBuf = try XCTUnwrap(
            PiPCoreGraphicsBackdropRenderer.renderSingleRowBoardBuffer(
                counts: counts,
                hasSelfHand: true,
                headerText: "第1局·我地·余20",
                recommendation: rec,
                showRightDouZeroPanel: true,
                isDisguiseMode: false
            )
        )
        let normalCellPx = try XCTUnwrap(PiPCoreGraphicsBackdropRenderer.samplePixelBGRA(in: normalBuf, x: 500, y: 100))
        XCTAssertGreaterThan(Int(normalCellPx.r) + Int(normalCellPx.g) + Int(normalCellPx.b), 30, "恢复正常态后记牌区应立即可见")
        #endif
    }
}
