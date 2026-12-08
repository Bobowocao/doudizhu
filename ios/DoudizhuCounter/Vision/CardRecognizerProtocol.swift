//
// CardRecognizerProtocol.swift
// DoudizhuCounterCore (Pure Swift Vision Core - Pending macOS/Xcode build)
// Decouples structured visual card recognition output from GameTrackerState.
//
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(UIKit)
import UIKit
#endif

enum GameVisualRegion: String, Codable, Sendable {
    case hand
    case table
    case kitty
    case settlement
    case unknown
}

enum RecognitionOutcomeStatus: String, Codable, Sendable {
    case confirmed
    case reviewRequired
    case failed
}

struct RecognizedCardReading: Identifiable, Codable, Sendable {
    let id: UUID
    let rank: CardRank?
    let count: Int
    let box: IntRect
    let confidence: Double
    let margin: Double
    let gameRegion: GameVisualRegion
    let sourceLabel: String
    let recognizedAt: Date
    let status: RecognitionOutcomeStatus
    let anomalyNote: String?
}

struct TableSeatPlay: Codable, Sendable, Equatable {
    let seat: PlayerSeat
    let status: String
    let cards: [CardRank]
    let box: IntRect
    let fingerprint: String?
    let minConfidence: Double?
    let minMargin: Double?
    var isCoreMLRescued: Bool = false
    var detectedRows: Int = 1

    init(
        seat: PlayerSeat,
        status: String,
        cards: [CardRank],
        box: IntRect,
        fingerprint: String?,
        minConfidence: Double?,
        minMargin: Double?,
        isCoreMLRescued: Bool = false,
        detectedRows: Int = 1
    ) {
        self.seat = seat
        self.status = status
        self.cards = cards
        self.box = box
        self.fingerprint = fingerprint
        self.minConfidence = minConfidence
        self.minMargin = minMargin
        self.isCoreMLRescued = isCoreMLRescued
        self.detectedRows = max(1, detectedRows)
    }
}

struct ScreenshotRecognitionReport: Codable, Sendable {
    let engineVersion: String
    let readings: [RecognizedCardReading]
    let handRanks: [CardRank?]
    let tableStatus: String
    let tableCards: [CardRank]
    let tableBox: IntRect?
    let tableGuide: IntRect?
    let tableFingerprint: String?
    let tablePlays: [TableSeatPlay]
    let leftRemainingCount: Int?
    let rightRemainingCount: Int?
    var topRemainingCount: Int? = nil
    let leftCountConfidence: Double?
    let rightCountConfidence: Double?
    var topCountConfidence: Double? = nil
    let leftCountRejectionReason: String?
    let rightCountRejectionReason: String?
    var topCountRejectionReason: String? = nil
    var roiResolutionSummary: String? = nil
    let publicKittyDetected: [CardRank]
    let normalized: Bool
    let imageWidth: Int
    let imageHeight: Int
    let sourceLabel: String
    let recognizedAt: Date
    let processingTimeMs: Double
    let anomalyState: String?
    var landlordHatResult: LandlordHatDetectionResult? = nil
    var publicKittySource: PublicKittySource? = nil
    var isBiddingOrDoublingStage: Bool = false
    var isSelfActionTurnVisible: Bool = false
    var isFreeLeadTurn: Bool = false
    var isCannotBeatVisible: Bool = false
    var selfTurnHitFeatures: [String] = []
    var biddingUIMode: BiddingUIMode = .waitingPreview
    var visionSourceTag: String = "[Vision:Template]"
    var coreMLRescueElapsedMs: Double? = nil
    var coreMLRescueMinConfidence: Double? = nil
    var detectedTableRows: Int = 0
    var badgeDeltaRescueLogs: [String] = []

    init(
        engineVersion: String,
        readings: [RecognizedCardReading],
        handRanks: [CardRank?],
        tableStatus: String,
        tableCards: [CardRank],
        tableBox: IntRect?,
        tableGuide: IntRect?,
        tableFingerprint: String?,
        tablePlays: [TableSeatPlay] = [],
        leftRemainingCount: Int? = nil,
        rightRemainingCount: Int? = nil,
        topRemainingCount: Int? = nil,
        leftCountConfidence: Double? = nil,
        rightCountConfidence: Double? = nil,
        topCountConfidence: Double? = nil,
        leftCountRejectionReason: String? = nil,
        rightCountRejectionReason: String? = nil,
        topCountRejectionReason: String? = nil,
        roiResolutionSummary: String? = nil,
        publicKittyDetected: [CardRank] = [],
        publicKittySource: PublicKittySource? = nil,
        normalized: Bool,
        imageWidth: Int,
        imageHeight: Int,
        sourceLabel: String,
        recognizedAt: Date,
        processingTimeMs: Double,
        anomalyState: String?,
        landlordHatResult: LandlordHatDetectionResult? = nil,
        isBiddingOrDoublingStage: Bool = false,
        isSelfActionTurnVisible: Bool = false,
        isFreeLeadTurn: Bool = false,
        isCannotBeatVisible: Bool = false,
        selfTurnHitFeatures: [String] = [],
        biddingUIMode: BiddingUIMode = .waitingPreview,
        visionSourceTag: String = "[Vision:Template]",
        coreMLRescueElapsedMs: Double? = nil,
        coreMLRescueMinConfidence: Double? = nil,
        detectedTableRows: Int = 0,
        badgeDeltaRescueLogs: [String] = []
    ) {
        self.engineVersion = engineVersion
        self.readings = readings
        self.handRanks = handRanks
        self.tableStatus = tableStatus
        self.tableCards = tableCards
        self.tableBox = tableBox
        self.tableGuide = tableGuide
        self.tableFingerprint = tableFingerprint
        self.tablePlays = tablePlays
        self.leftRemainingCount = leftRemainingCount
        self.rightRemainingCount = rightRemainingCount
        self.topRemainingCount = topRemainingCount
        self.leftCountConfidence = leftCountConfidence
        self.rightCountConfidence = rightCountConfidence
        self.topCountConfidence = topCountConfidence
        self.leftCountRejectionReason = leftCountRejectionReason
        self.rightCountRejectionReason = rightCountRejectionReason
        self.topCountRejectionReason = topCountRejectionReason
        self.roiResolutionSummary = roiResolutionSummary
        self.publicKittyDetected = publicKittyDetected
        self.normalized = normalized
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.sourceLabel = sourceLabel
        self.recognizedAt = recognizedAt
        self.processingTimeMs = processingTimeMs
        self.anomalyState = anomalyState
        self.landlordHatResult = landlordHatResult
        self.publicKittySource = publicKittySource
        self.isBiddingOrDoublingStage = isBiddingOrDoublingStage
        self.isSelfActionTurnVisible = isSelfActionTurnVisible
        self.isFreeLeadTurn = isFreeLeadTurn
        self.isCannotBeatVisible = isCannotBeatVisible
        self.selfTurnHitFeatures = selfTurnHitFeatures
        self.biddingUIMode = biddingUIMode
        self.visionSourceTag = visionSourceTag
        self.coreMLRescueElapsedMs = coreMLRescueElapsedMs
        self.coreMLRescueMinConfidence = coreMLRescueMinConfidence
        self.detectedTableRows = detectedTableRows
        self.badgeDeltaRescueLogs = badgeDeltaRescueLogs
    }

    var selfHand: [CardRank] { confirmedHandCards }
    var publicKitty: [CardRank] { publicKittyDetected }
    var leftPlayed: [CardRank] {
        tablePlays.filter { $0.seat == .left && $0.status == "visible" }.flatMap(\.cards)
    }
    var topPlayed: [CardRank] {
        tablePlays.filter { $0.seat == .top && $0.status == "visible" }.flatMap(\.cards)
    }
    var rightPlayed: [CardRank] {
        tablePlays.filter { $0.seat == .right && $0.status == "visible" }.flatMap(\.cards)
    }
    var selfPlayed: [CardRank] {
        tablePlays.filter { $0.seat == .selfSeat && $0.status == "visible" }.flatMap(\.cards)
    }

    var handUnrecognizedCount: Int {
        handRanks.filter { $0 == nil }.count
    }

    var confirmedHandCards: [CardRank] {
        handRanks.compactMap { $0 }
    }
}

#if canImport(UIKit)
protocol CardRecognizing {
    var engineVersion: String { get }
    func recognize(image: UIImage, sourceLabel: String) async throws -> ScreenshotRecognitionReport
}
#endif
