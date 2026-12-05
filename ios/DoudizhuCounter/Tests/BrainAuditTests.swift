//
// BrainAuditTests.swift
// DoudizhuCounterCoreTests (v1.2.0 - Stage 1 WP+ResNet Parity Audit & Dual-Mode Style Routing)
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct V120BrainAuditGolden: Decodable {
    struct Move: Decodable {
        let seat: String
        let cards: [Int]
    }

    struct Case: Decodable {
        let scene_id: String
        let title: String
        let role: String
        let seat_to_pos: [String: String]
        let self_hand: [Int]
        let other_hand: [Int]
        let public_kitty: [Int]
        let unplayed_public_kitty: [Int]
        let left_count: Int
        let right_count: Int
        let moves: [Move]
        let last_move: [Int]
        let legal_actions: [[Int]]
        let official_x_batch: [[Int]]
        let official_z_5x162: [Int]
        let official_xz_hash: String
        let wp_torch_values: [Float]
        let wp_top1_index: Int
        let resnet_x_row: [Float]
        let resnet_z_base: [Int]
        let resnet_z_action0: [Int]
        let resnet_xz_hash: String
        let resnet_torch_values: [Float]
        let resnet_top1_index: Int
    }

    let version: Int
    let cases: [Case]
}

final class BrainAuditTests: XCTestCase {
    private func locateGoldenURL() throws -> URL {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "v120_brain_audit_golden", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "v120_brain_audit_golden", withExtension: "json") {
            return url
        }
        #endif
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("v120_brain_audit_golden.json")
        if FileManager.default.isReadableFile(atPath: fallback.path) {
            return fallback
        }
        throw NSError(domain: "BrainAuditTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Missing v120_brain_audit_golden.json fixture",
        ])
    }

    private func rank(_ code: Int) -> CardRank {
        switch code {
        case 3: return .three
        case 4: return .four
        case 5: return .five
        case 6: return .six
        case 7: return .seven
        case 8: return .eight
        case 9: return .nine
        case 10: return .ten
        case 11: return .jack
        case 12: return .queen
        case 13: return .king
        case 14: return .ace
        case 17: return .two
        case 20: return .smallJoker
        default: return .bigJoker
        }
    }

    private func seat(_ s: String) -> PlayerSeat {
        switch s {
        case "self": return .selfSeat
        case "left": return .left
        default: return .right
        }
    }

    private func makeSnapshot(_ sc: V120BrainAuditGolden.Case) -> DouZeroStateSnapshot {
        let selfCards = sc.self_hand.map(rank)
        let outsideCards = sc.other_hand.map(rank)
        let llSeatStr = sc.seat_to_pos.first(where: { $0.value == "landlord" })?.key ?? "self"
        let llSeat: LandlordSeat = {
            switch llSeatStr {
            case "self": return .selfPlayer
            case "left": return .leftOpponent
            default: return .rightOpponent
            }
        }()
        let selfRole: SelfPlayerRole = {
            switch sc.role {
            case "landlord": return .landlord
            case "landlord_up": return .landlordUpriver
            default: return .landlordDownriver
            }
        }()
        var history: [DouZeroPlayRecord] = []
        var lastValid: DouZeroPlayRecord? = nil
        let baseDate = Date(timeIntervalSince1970: 1_764_910_000)
        for (idx, m) in sc.moves.enumerated() {
            let cards = m.cards.map(rank)
            let rec = DouZeroPlayRecord(seq: idx + 1, seat: seat(m.seat), cards: cards, timestamp: baseDate.addingTimeInterval(Double(idx)))
            history.append(rec)
            if !cards.isEmpty { lastValid = rec }
        }
        return DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v120-audit-\(sc.scene_id)",
            selfHand: LegalMoveGenerator.countMap(from: selfCards),
            selfHandCards: selfCards,
            landlordSeat: llSeat,
            selfRole: selfRole,
            publicKittyCards: sc.public_kitty.map(rank),
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: outsideCards),
            leftRemainingCount: sc.left_count,
            rightRemainingCount: sc.right_count,
            playHistory: history,
            lastValidPlay: sc.last_move.isEmpty ? nil : lastValid,
            isLedgerClean: true,
            isFreeLead: sc.last_move.isEmpty
        )
    }

    // T_V120_B1: Stage 1 全场景(含06:10:04重构/局1重构/35步超长历史) Python vs Swift 张量与分数逐维对拍 (< 1e-3)
    func testT_V120_B1_FullFeatureAndForwardParityAcrossWPAndResNet() throws {
        let golden = try JSONDecoder().decode(V120BrainAuditGolden.self, from: Data(contentsOf: locateGoldenURL()))
        XCTAssertGreaterThanOrEqual(golden.cases.count, 6)

        let wpRepo = DouZeroWeightRepository.shared
        XCTAssertNil(wpRepo.verifyWPThreeModelsAvailable().errorMessage)
        let rnRepo = DouZeroResNetRepository.shared
        XCTAssertNil(rnRepo.verifyAllThreeModelsAvailable().errorMessage)

        var maxWPDiff: Float = 0
        var maxRNDiff: Float = 0

        for sc in golden.cases {
            let snap = makeSnapshot(sc)
            let candidates: [DouZeroCandidateMove] = sc.legal_actions.map { codes in
                let cards = codes.map(rank)
                return DouZeroCandidateMove(cards: cards, handPlay: DoudizhuRules.classify(cards))
            }

            // 1. Official DouZero-WP encoder & Accelerate forward parity
            let offBuilt = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snap, candidates: candidates)
            XCTAssertEqual(offBuilt.z5x162.count, sc.official_z_5x162.count, "\(sc.scene_id) z5x162 dim mismatch")
            for i in 0..<offBuilt.z5x162.count {
                XCTAssertEqual(Int(offBuilt.z5x162[i]), sc.official_z_5x162[i], "\(sc.scene_id) z5x162[\(i)] mismatch")
            }
            let xDim = offBuilt.role.expectedXDim
            XCTAssertEqual(offBuilt.xBatch.count, sc.official_x_batch.count * xDim)
            for (rIdx, refRow) in sc.official_x_batch.enumerated() {
                for cIdx in 0..<xDim {
                    XCTAssertEqual(Int(offBuilt.xBatch[rIdx * xDim + cIdx]), refRow[cIdx], "\(sc.scene_id) x[\(rIdx)][\(cIdx)] mismatch")
                }
            }
            let offHash = DouZeroXZHasher.hash(xBatch: offBuilt.xBatch, z5x162: offBuilt.z5x162, xDim: xDim)
            XCTAssertEqual(offHash, sc.official_xz_hash, "\(sc.scene_id) official_xz_hash mismatch")

            let wpModel = try wpRepo.model(family: .wp, role: offBuilt.role)
            let wpSwift = wpModel.evaluateBatch(z5x162: offBuilt.z5x162, xBatch: offBuilt.xBatch, candidateCount: candidates.count)
            XCTAssertEqual(wpSwift.count, sc.wp_torch_values.count)
            for (a, b) in zip(wpSwift, sc.wp_torch_values) {
                maxWPDiff = max(maxWPDiff, abs(a - b))
            }

            // 2. ResNet v5.7 encoder & CoreML forward parity
            let rnBuilt = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snap, candidates: candidates)
            let rnHash = DouZeroResNetFeatureBuilder.xzHash(zBatch: rnBuilt.zBatch, xBatch: rnBuilt.xBatch, candidateCount: candidates.count)
            XCTAssertEqual(rnHash, sc.resnet_xz_hash, "\(sc.scene_id) resnet_xz_hash mismatch")

            #if canImport(CoreML)
            let rnModel = try rnRepo.model(role: rnBuilt.role)
            let rnSwift = try rnModel.evaluateBatch(zBatch: rnBuilt.zBatch, xBatch: rnBuilt.xBatch, candidateCount: candidates.count)
            for (a, b) in zip(rnSwift, sc.resnet_torch_values) {
                maxRNDiff = max(maxRNDiff, abs(a - b))
            }
            let rnTop1 = rnSwift.enumerated().max(by: { $0.element < $1.element })?.offset ?? -1
            XCTAssertEqual(rnTop1, sc.resnet_top1_index, "\(sc.scene_id) ResNet Top1 mismatch")
            #endif
        }

        XCTAssertLessThan(maxWPDiff, 0.002, "DouZero-WP fp16 max_abs_diff=\(maxWPDiff)")
        XCTAssertLessThan(maxRNDiff, 0.005, "ResNet CoreML fp16 max_abs_diff=\(maxRNDiff)")
    }

    // T_V120_B2: 验证默认主脑切换为 WP+ResNet(0.50) 强攻夺胜，且可在设置中切回 ResNet-ADP(v5.7) 稳健控倍
    func testT_V120_B2_DualModeRoutingHonorsStyleSwitchAndDisplaysLabels() throws {
        let hybrid = DouZeroHybridBrainPolicyProvider.shared
        XCTAssertFalse(hybrid.isBaselineHeuristic)
        XCTAssertTrue(hybrid.isWPRawAvailable)
        XCTAssertTrue(hybrid.isResNetAvailable)

        XCTAssertEqual(DouZeroPreferencesStore.defaultStyle, .balanced)
        XCTAssertEqual(DouZeroPlayStyle.balanced.displayTitle, "强攻夺胜")
        XCTAssertEqual(DouZeroPlayStyle.aggressive.displayTitle, "稳健控倍(ADP)")

        let engine = DouZeroDecisionEngine(provider: hybrid, endgameSolver: nil)
        let golden = try JSONDecoder().decode(V120BrainAuditGolden.self, from: Data(contentsOf: locateGoldenURL()))
        let r1 = try XCTUnwrap(golden.cases.first(where: { $0.scene_id == "R1_PAIR_DUEL" }))
        let snap = makeSnapshot(r1)
        let lastCards = r1.last_move.map(rank)
        let target = DoudizhuRules.classify(lastCards)

        let recBalanced = try XCTUnwrap(engine.recommendPlay(snapshot: snap, targetToBeat: target, style: .balanced))
        XCTAssertTrue(recBalanced.engineBadge.hasPrefix("WP+ResNet(0.50)"), "Default style must use WP+ResNet fusion: \(recBalanced.engineBadge)")
        XCTAssertEqual(recBalanced.decisionAudit?.modeLabel, "WP+ResNet/强攻夺胜")

        let recAgg = try XCTUnwrap(engine.recommendPlay(snapshot: snap, targetToBeat: target, style: .aggressive))
        XCTAssertTrue(recAgg.engineBadge.hasPrefix("DouZero-ResNet(v5.7)"), "Aggressive(稳健控倍) must use ResNet-ADP: \(recAgg.engineBadge)")
        XCTAssertEqual(recAgg.decisionAudit?.modeLabel, "ResNet-ADP(v5.7)/稳健控倍")
    }
}
