//
// CrossLanguageContractTests.swift
// DoudizhuCounterTests (Pending macOS / Xcode compilation and `swift test` execution)
// Consumes the shared JSON test vectors in contracts/cross_language_v1/ to assert
// 100% parity between Python (rules/doudizhu_rules.py, state/game_tracker.py) and Swift.
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct ClassifyCase: Decodable {
    let id: String
    let cards: [String]
    let expected_type: String?
    let expected_main: String?
    let expected_len: Int?
    let expected_seq: Int?
}

private struct BeatCase: Decodable {
    let id: String
    let play: [String]
    let target: [String]
    let expected: Bool
}

private struct RulesVectorsDoc: Decodable {
    let classify_cases: [ClassifyCase]
    let beat_cases: [BeatCase]
}

private struct KittySpec: Decodable {
    let cards: [String]
    let landlord: String
    let merge_into_self_hand: Bool
}

private struct TrackerStep: Decodable {
    let op: String
    let event_id: String?
    let player: String?
    let cards: [String]?
    let confidence: Double?
    let landlord: String?
    let merge_into_self_hand: Bool?
    let expected_ok: Bool?
}

private struct ExpectedTotals: Decodable {
    let deck: Int
    let known_hand: Int
    let played_cards: Int
    let unplayed_total: Int
    let unknown_outside_hand: Int
}

private struct ExpectedViews: Decodable {
    let totals: ExpectedTotals
    let public_kitty: [String]
    let played_subset: [String: Int]
    let unknown_subset: [String: Int]
    let pip_order: [String]
    let pip_unknown_total: Int
    let min_anomalies: Int
}

private struct TrackerScenario: Decodable {
    let id: String
    let round_id: String
    let self_hand: [String]
    let kitty: KittySpec
    let steps: [TrackerStep]
    let expected_views: ExpectedViews
}

private struct TrackerVectorsDoc: Decodable {
    let scenarios: [TrackerScenario]
}

final class CrossLanguageContractTests: XCTestCase {
    private func contractURL(_ filename: String) throws -> URL {
        // Resolve ../../contracts/cross_language_v1/<filename> relative to ios/DoudizhuCounter/Tests/
        let thisFile = URL(fileURLWithPath: #filePath)
        let projectRoot = thisFile
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
        let url = projectRoot
            .appendingPathComponent("contracts")
            .appendingPathComponent("cross_language_v1")
            .appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: url.path) {
            throw XCTSkip("Shared contract file not found at \(url.path)")
        }
        return url
    }

    private func toRanks(_ tokens: [String]) throws -> [CardRank] {
        try tokens.map { token in
            guard let r = CardRank(rawValue: token) else {
                throw NSError(domain: "Contract", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown rank \(token)"])
            }
            return r
        }
    }

    func testSwiftMatchesRulesContract() throws {
        let data = try Data(contentsOf: try contractURL("rules_vectors.json"))
        let doc = try JSONDecoder().decode(RulesVectorsDoc.self, from: data)

        for item in doc.classify_cases {
            let ranks = try toRanks(item.cards)
            let play = DoudizhuRules.classify(ranks)
            if let expectedType = item.expected_type {
                let unwrapped = try XCTUnwrap(play, "Expected \(expectedType) for \(item.id)")
                XCTAssertEqual(unwrapped.handType.rawValue, expectedType, item.id)
                XCTAssertEqual(unwrapped.mainRank.rawValue, item.expected_main, item.id)
                XCTAssertEqual(unwrapped.length, item.expected_len, item.id)
                XCTAssertEqual(unwrapped.sequenceLength, item.expected_seq, item.id)
            } else {
                XCTAssertNil(play, "Expected nil for \(item.id)")
            }
        }

        for item in doc.beat_cases {
            let play = try XCTUnwrap(DoudizhuRules.classify(try toRanks(item.play)), item.id)
            let target = try XCTUnwrap(DoudizhuRules.classify(try toRanks(item.target)), item.id)
            XCTAssertEqual(DoudizhuRules.canBeat(play, target: target), item.expected, item.id)
        }
    }

    @MainActor
    func testSwiftMatchesTrackerContract() throws {
        let data = try Data(contentsOf: try contractURL("tracker_vectors.json"))
        let doc = try JSONDecoder().decode(TrackerVectorsDoc.self, from: data)

        for scenario in doc.scenarios {
            let tracker = GameTrackerState(roundId: scenario.round_id)
            XCTAssertTrue(tracker.setSelfHand(try toRanks(scenario.self_hand)), scenario.id)
            let kittySeat = try XCTUnwrap(PlayerSeat(rawValue: scenario.kitty.landlord))
            XCTAssertTrue(
                tracker.setPublicKitty(
                    try toRanks(scenario.kitty.cards),
                    landlord: kittySeat,
                    mergeIntoSelfHand: scenario.kitty.merge_into_self_hand
                ),
                scenario.id
            )

            for step in scenario.steps {
                switch step.op {
                case "set_public_kitty_again":
                    let seat = try XCTUnwrap(PlayerSeat(rawValue: step.landlord ?? ""))
                    _ = tracker.setPublicKitty(
                        try toRanks(step.cards ?? []),
                        landlord: seat,
                        mergeIntoSelfHand: step.merge_into_self_hand ?? false
                    )
                case "play":
                    let seat = try XCTUnwrap(PlayerSeat(rawValue: step.player ?? ""))
                    let ok = tracker.recordPlay(
                        eventId: step.event_id ?? "",
                        player: seat,
                        cards: try toRanks(step.cards ?? []),
                        confidence: step.confidence
                    )
                    XCTAssertEqual(ok, step.expected_ok, "\(scenario.id) \(step.event_id ?? "")")
                case "pass":
                    let seat = try XCTUnwrap(PlayerSeat(rawValue: step.player ?? ""))
                    let ok = tracker.recordPass(eventId: step.event_id ?? "", player: seat)
                    XCTAssertEqual(ok, step.expected_ok, "\(scenario.id) \(step.event_id ?? "")")
                default:
                    XCTFail("Unsupported op \(step.op)")
                }
            }

            let exp = scenario.expected_views
            XCTAssertEqual(tracker.knownHandTotal, exp.totals.known_hand, scenario.id)
            XCTAssertEqual(tracker.playedCardsTotal, exp.totals.played_cards, scenario.id)
            XCTAssertEqual(tracker.unplayedTotalCount, exp.totals.unplayed_total, scenario.id)
            XCTAssertEqual(tracker.unknownOutsideHandTotal, exp.totals.unknown_outside_hand, scenario.id)
            XCTAssertEqual(tracker.publicKitty.map(\.rawValue), exp.public_kitty, scenario.id)

            for (rawRank, count) in exp.played_subset {
                let r = try XCTUnwrap(CardRank(rawValue: rawRank))
                XCTAssertEqual(tracker.playedCards[r], count, "\(scenario.id) played \(rawRank)")
            }
            for (rawRank, count) in exp.unknown_subset {
                let r = try XCTUnwrap(CardRank(rawValue: rawRank))
                XCTAssertEqual(tracker.unknownOutsideHand[r], count, "\(scenario.id) unknown \(rawRank)")
            }

            let pip = tracker.toPiPPayload(mode: .unknownOutsideHand)
            XCTAssertEqual(pip.columns.map(\.rank.rawValue), exp.pip_order, scenario.id)
            XCTAssertEqual(pip.totalCount, exp.pip_unknown_total, scenario.id)
            XCTAssertGreaterThanOrEqual(tracker.anomalies.count, exp.min_anomalies, scenario.id)
        }
    }
}
