//
// V096WPParityAuditTests.swift
// DoudizhuCounterCoreTests (v0.9.6 audit - 官方 kwai/DouZero WP vs iOS 三个真机现场逐元素对拍)
//
// golden 由 tests/audit_v096_wp_three_scenes.py 生成：官方 GameEnv 逐步回放 + 官方 get_obs + 官方 models.py(torch) 推理。
// 本测试用 iOS 真实链路（DouZeroStateSnapshot -> DouZeroOfficialFeatureBuilder / LegalMoveGenerator / DouZeroNeuralModel）
// 逐元素比对 x_batch、z_batch、合法动作集合与原始 Q 值。
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct V096Golden: Decodable {
    struct Segment: Decodable {
        let name: String
        let length: Int
    }

    struct Move: Decodable {
        let seat: String
        let cards: [Int]
    }

    struct DeviceTop: Decodable {
        let label: String
        let score: Double
    }

    struct Case: Decodable {
        let scene_id: String
        let title: String
        let role: String
        let seat_to_pos: [String: String]
        let self_hand: [Int]
        let other_hand: [Int]
        let left_count: Int
        let right_count: Int
        let moves: [Move]
        let last_move: [Int]
        let legal_actions: [[Int]]
        let segments: [Segment]
        let x_batch: [[Int]]
        let z_5x162: [Int]
        let ref_values: [Double]
        let ref_engine: String
        let bin_numpy_values: [Double]
        let ios_device_top3: [DeviceTop]
    }

    let version: Int
    let family: String
    let cases: [Case]
}

final class V096WPParityAuditTests: XCTestCase {
    private func locateGoldenURL() throws -> URL {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "v096_wp_three_scene_golden", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "v096_wp_three_scene_golden", withExtension: "json") {
            return url
        }
        #endif
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("v096_wp_three_scene_golden.json")
        if FileManager.default.isReadableFile(atPath: fallback.path) {
            return fallback
        }
        throw NSError(domain: "V096WPParityAuditTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Missing v096_wp_three_scene_golden.json fixture",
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

    private func envCode(_ r: CardRank) -> Int {
        switch r {
        case .three: return 3
        case .four: return 4
        case .five: return 5
        case .six: return 6
        case .seven: return 7
        case .eight: return 8
        case .nine: return 9
        case .ten: return 10
        case .jack: return 11
        case .queen: return 12
        case .king: return 13
        case .ace: return 14
        case .two: return 17
        case .smallJoker: return 20
        case .bigJoker: return 30
        }
    }

    private func key(_ codes: [Int]) -> String {
        codes.isEmpty ? "PASS" : codes.sorted().map(String.init).joined(separator: ",")
    }

    private func key(_ move: DouZeroCandidateMove) -> String {
        key(move.cards.map(envCode))
    }

    private func label(_ codes: [Int]) -> String {
        guard !codes.isEmpty else { return "不出" }
        let cards = codes.map(rank)
        return DouZeroCandidateMove(cards: cards, handPlay: DoudizhuRules.classify(cards)).compactLabel
    }

    private func seat(_ s: String) -> PlayerSeat {
        switch s {
        case "self": return .selfSeat
        case "left": return .left
        default: return .right
        }
    }

    private func modelRole(_ s: String) -> DouZeroModelRole {
        switch s {
        case "landlord": return .landlord
        case "landlord_up": return .landlordUp
        default: return .landlordDown
        }
    }

    /// 只用真机日志层面的信息（己方手牌 / 外边余牌 / 左右余数 / 出牌历史 / 地主座位）构造 iOS 快照，与官方状态语义一一对应。
    private func makeSnapshot(_ c: V096Golden.Case) -> DouZeroStateSnapshot {
        let selfCards = c.self_hand.map(rank)
        let landlordSeatKey = c.seat_to_pos.first(where: { $0.value == "landlord" })?.key ?? "self"
        let landlordSeat: LandlordSeat = {
            switch landlordSeatKey {
            case "self": return .selfPlayer
            case "left": return .leftOpponent
            default: return .rightOpponent
            }
        }()
        var history: [DouZeroPlayRecord] = []
        for (idx, mv) in c.moves.enumerated() where !mv.cards.isEmpty {
            history.append(DouZeroPlayRecord(seq: idx + 1, seat: seat(mv.seat), cards: mv.cards.map(rank), timestamp: Date()))
        }
        let isFreeLead = c.last_move.isEmpty
        return DouZeroStateSnapshot(
            roundSequence: 1,
            roundId: "v096-audit-\(c.scene_id)",
            selfHand: LegalMoveGenerator.countMap(from: selfCards),
            selfHandCards: selfCards,
            landlordSeat: landlordSeat,
            selfRole: SelfPlayerRole.derived(from: landlordSeat),
            publicKittyCards: [],
            landlordGuaranteedKitty: [],
            unknownOutsideHand: LegalMoveGenerator.countMap(from: c.other_hand.map(rank)),
            leftRemainingCount: c.left_count,
            rightRemainingCount: c.right_count,
            playHistory: history,
            lastValidPlay: isFreeLead ? nil : history.last,
            isLedgerClean: true,
            isFreeLead: isFreeLead
        )
    }

    private func segmentName(_ col: Int, _ segments: [V096Golden.Segment]) -> String {
        var start = 0
        for seg in segments {
            if col < start + seg.length {
                return "\(seg.name)[\(col - start)]"
            }
            start += seg.length
        }
        return "out_of_range[\(col)]"
    }

    // T_V096_1: 三个真机现场 x_batch / z_batch 逐元素差异 = 0；官方 x/z 直接喂 iOS 模型 max|diff| < 0.001；iOS 端到端 Top3 与官方一致
    func testT_V096_1_WPThreeSceneBitExactParityAgainstOfficialDouZero() throws {
        let golden = try JSONDecoder().decode(V096Golden.self, from: Data(contentsOf: locateGoldenURL()))
        XCTAssertEqual(golden.family, "douzero_WP")
        XCTAssertEqual(golden.cases.count, 3)

        let repo = DouZeroWeightRepository.shared
        let provider = DouZeroRealNeuralPolicyProvider(repository: repo)
        var report: [String] = ["", "===== [V096 WP 对拍报告] 官方 kwai/DouZero(torch) vs iOS ====="]

        for c in golden.cases {
            let role = modelRole(c.role)
            let snap = makeSnapshot(c)
            XCTAssertEqual(DouZeroModelRole.from(selfRole: snap.selfRole), role, "\(c.scene_id): 座次/角色映射错误")
            let target: HandPlay? = c.last_move.isEmpty ? nil : DoudizhuRules.classify(c.last_move.map(rank))

            // 1. 合法动作集合
            let iosCandidates = LegalMoveGenerator.generate(handCounts: snap.selfHand, targetToBeat: target).filter {
                LegalMoveGenerator.isStrictlyLegal(move: $0, handCounts: snap.selfHand, targetToBeat: target)
            }
            let iosKeys = Set(iosCandidates.map(key))
            let pyKeys = Set(c.legal_actions.map(key))
            let missing = pyKeys.subtracting(iosKeys).sorted()
            let extra = iosKeys.subtracting(pyKeys).sorted()

            // 2. x_batch / z_batch：按官方动作顺序喂给 iOS 编码器逐元素比对
            let pyCandidates = c.legal_actions.map { codes -> DouZeroCandidateMove in
                let cards = codes.map(rank)
                return DouZeroCandidateMove(cards: cards, handPlay: cards.isEmpty ? nil : DoudizhuRules.classify(cards))
            }
            let built = DouZeroOfficialFeatureBuilder.buildBatchInputs(snapshot: snap, candidates: pyCandidates)
            XCTAssertEqual(built.role, role)
            let xDim = role.expectedXDim
            let xPy = c.x_batch.flatMap { $0.map(Float.init) }
            let zPy = c.z_5x162.map(Float.init)
            XCTAssertEqual(c.segments.reduce(0) { $0 + $1.length }, xDim)
            XCTAssertEqual(built.xBatch.count, xPy.count, "\(c.scene_id): x_batch 维度不符")
            XCTAssertEqual(built.z5x162.count, zPy.count, "\(c.scene_id): z 维度不符")

            var xDiffs: [String] = []
            var segDiffCount: [String: Int] = [:]
            for i in 0..<min(built.xBatch.count, xPy.count) where built.xBatch[i] != xPy[i] {
                let col = i % xDim
                let segName = segmentName(col, c.segments)
                segDiffCount[String(segName.prefix(while: { $0 != "[" })), default: 0] += 1
                if xDiffs.count < 20 {
                    xDiffs.append("row\(i / xDim)/\(segName): iOS=\(built.xBatch[i]) 官方=\(xPy[i])")
                }
            }
            var zDiffs: [String] = []
            for i in 0..<min(built.z5x162.count, zPy.count) where built.z5x162[i] != zPy[i] {
                if zDiffs.count < 20 {
                    zDiffs.append("t\(i / 162)/move\((i % 162) / 54)/bit\(i % 54): iOS=\(built.z5x162[i]) 官方=\(zPy[i])")
                }
            }
            let zDiffTotal = zip(built.z5x162, zPy).filter { $0.0 != $0.1 }.count
            let xDiffTotal = zip(built.xBatch, xPy).filter { $0.0 != $0.1 }.count

            // 3. 官方 x/z 直接喂 iOS 模型（DZWT0001 fp16 权重 + Accelerate 前向）
            let model = try repo.model(family: .wp, role: role)
            let iosOnPy = model.evaluateBatch(z5x162: zPy, xBatch: xPy, candidateCount: c.legal_actions.count)
            XCTAssertEqual(iosOnPy.count, c.ref_values.count)
            let modelMaxDiff = zip(iosOnPy, c.ref_values).map { abs(Double($0.0) - $0.1) }.max() ?? .infinity

            // 4. iOS 端到端（iOS 自己的合法动作 + 自己的编码 + 自己的模型）
            let scored = provider.evaluateCandidates(iosCandidates, snapshot: snap, targetToBeat: target, style: .balanced)
                .sorted { $0.rankScore > $1.rankScore }
            let pyOrder = c.ref_values.indices.sorted { c.ref_values[$0] > c.ref_values[$1] }
            let pyTop3 = pyOrder.prefix(3).map { (key(c.legal_actions[$0]), label(c.legal_actions[$0]), c.ref_values[$0]) }
            let iosTop3 = scored.prefix(3).map { (key($0.move), $0.move.compactLabel, $0.rankScore) }
            var e2eMaxDiff = 0.0
            for s in scored {
                if let idx = c.legal_actions.firstIndex(where: { key($0) == key(s.move) }) {
                    e2eMaxDiff = max(e2eMaxDiff, abs(s.rankScore - c.ref_values[idx]))
                }
            }

            report.append("[\(c.scene_id)] \(c.title) | role=\(c.role) | 参考=\(c.ref_engine)")
            report.append("  合法动作: 官方=\(pyKeys.count) iOS=\(iosKeys.count) iOS缺=\(missing.count)\(missing.isEmpty ? "" : " \(missing.prefix(8))") iOS多=\(extra.count)\(extra.isEmpty ? "" : " \(extra.prefix(8))")")
            report.append("  x_batch 逐元素差异=\(xDiffTotal) 分段=\(c.segments.map { "\($0.name):\(segDiffCount[$0.name] ?? 0)" }.joined(separator: ","))")
            report.append("  z_batch(5x162) 逐元素差异=\(zDiffTotal)")
            report.append(String(format: "  官方x/z喂iOS模型 max|diff|=%.6f ; iOS端到端 max|diff|=%.6f", modelMaxDiff, e2eMaxDiff))
            report.append("  官方Top3: " + pyTop3.map { "\($0.1)(" + String(format: "%.4f", $0.2) + ")" }.joined(separator: "; "))
            report.append("  iOS Top3: " + iosTop3.map { "\($0.1)(" + String(format: "%.4f", $0.2) + ")" }.joined(separator: "; "))
            report.append("  真机日志: " + c.ios_device_top3.map { "\($0.label)(" + String(format: "%.3f", $0.score) + ")" }.joined(separator: "; "))

            XCTAssertEqual(xDiffTotal, 0, "\(c.scene_id) x_batch 存在差异: \(xDiffs)")
            XCTAssertEqual(zDiffTotal, 0, "\(c.scene_id) z_batch 存在差异: \(zDiffs)")
            XCTAssertLessThan(modelMaxDiff, 0.001, "\(c.scene_id) 模型前向误差超标")
            XCTAssertLessThan(e2eMaxDiff, 0.001, "\(c.scene_id) 端到端分数误差超标")
            XCTAssertEqual(iosTop3.map { $0.0 }, pyTop3.map { $0.0 }, "\(c.scene_id) Top3 与官方不一致")
        }
        print(report.joined(separator: "\n"))
    }
}
