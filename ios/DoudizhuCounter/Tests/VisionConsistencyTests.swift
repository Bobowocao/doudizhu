//
// VisionConsistencyTests.swift
// DoudizhuCounterCoreTests (Pending macOS / Xcode compilation & `swift test` execution)
// Verifies pure Swift KnownLayoutCardRecognizer against Python vision_vectors.json on all 10 real images.
//
import Foundation
import XCTest
@testable import DoudizhuCounterCore

private struct PythonExpectedOutput: Decodable {
    let hand_ranks: [String?]
    let table_status: String
    let table_cards: [String]
}

private struct VisionVectorCase: Decodable {
    let filename: String
    let image_relative_path: String
    let width: Int
    let height: Int
    let human_hand_ranks: [String]
    let python_expected: PythonExpectedOutput
}

private struct VisionVectorsDoc: Decodable {
    let cases: [VisionVectorCase]
}

final class VisionConsistencyTests: XCTestCase {
    private func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DoudizhuCounter
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // project
    }

    func testSwiftVisionMatchesPythonOnTenRealScreenshots() throws {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        let root = projectRootURL()
        let vectorsURL = root
            .appendingPathComponent("contracts")
            .appendingPathComponent("cross_language_v1")
            .appendingPathComponent("vision_vectors.json")
        let metaURL = root
            .appendingPathComponent("ios")
            .appendingPathComponent("DoudizhuCounter")
            .appendingPathComponent("Resources")
            .appendingPathComponent("known_layout_v1_meta.json")
        let binURL = root
            .appendingPathComponent("ios")
            .appendingPathComponent("DoudizhuCounter")
            .appendingPathComponent("Resources")
            .appendingPathComponent("known_layout_v1.bin")

        let bank = try TemplateBank(metaURL: metaURL, binURL: binURL)
        let recognizer = KnownLayoutCardRecognizer(templateBank: bank)
        let doc = try JSONDecoder().decode(VisionVectorsDoc.self, from: Data(contentsOf: vectorsURL))
        XCTAssertEqual(doc.cases.count, 10)

        var elapsedList: [Double] = []
        for item in doc.cases {
            let imgURL = root.appendingPathComponent(item.image_relative_path)
            let buffer = try XCTUnwrap(BGRImageBuffer.load(fileURL: imgURL), "Failed to decode \(item.filename)")
            XCTAssertEqual(buffer.width, item.width, item.filename)
            XCTAssertEqual(buffer.height, item.height, item.filename)

            let report = try recognizer.buildReport(from: buffer, sourceLabel: item.filename)
            elapsedList.append(report.processingTimeMs)
            print(String(format: "[VisionBenchmark] %@ -> %.2f ms (hand=%d, table=%@)", item.filename, report.processingTimeMs, report.handRanks.count, report.tableStatus))

            let swiftHand = report.handRanks.map { $0?.rawValue }
            XCTAssertEqual(swiftHand, item.python_expected.hand_ranks, "Hand mismatch on \(item.filename)")
            XCTAssertEqual(report.tableStatus, item.python_expected.table_status, "Table status mismatch on \(item.filename)")
            XCTAssertEqual(report.tableCards.map(\.rawValue), item.python_expected.table_cards, "Table cards mismatch on \(item.filename)")
        }
        let avgMs = elapsedList.reduce(0, +) / Double(max(1, elapsedList.count))
        let maxMs = elapsedList.max() ?? 0
        print(String(format: "[VisionBenchmark] Summary: count=%d avg=%.2f ms max=%.2f ms", elapsedList.count, avgMs, maxMs))
        #else
        throw XCTSkip("ImageIO/CoreGraphics required for JPEG decoding on Apple platforms")
        #endif
    }
}
