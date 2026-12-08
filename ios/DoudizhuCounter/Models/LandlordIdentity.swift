//
// LandlordIdentity.swift
// DoudizhuCounterCore (Alpha v0.8.0 - Landlord identity dual-insurance types & DouZero role mapping)
//
import Foundation

enum LandlordSeat: String, Codable, Sendable, Equatable {
    case unknown
    case selfPlayer
    case leftOpponent
    case rightOpponent

    /// Compact 2-character label rendered in the slim PiP header bar.
    var shortPiPBadge: String? {
        switch self {
        case .unknown: return nil
        case .selfPlayer: return "我地"
        case .leftOpponent: return "左地"
        case .rightOpponent: return "右地"
        }
    }

    var displayTitle: String {
        switch self {
        case .unknown: return "未定"
        case .selfPlayer: return "我方(地主)"
        case .leftOpponent: return "左家(地主)"
        case .rightOpponent: return "右家(地主)"
        }
    }

    var playerSeat: PlayerSeat? {
        switch self {
        case .unknown: return nil
        case .selfPlayer: return .selfSeat
        case .leftOpponent: return .left
        case .rightOpponent: return .right
        }
    }

    static func from(playerSeat: PlayerSeat?) -> LandlordSeat {
        guard let playerSeat else { return .unknown }
        switch playerSeat {
        case .selfSeat: return .selfPlayer
        case .left: return .leftOpponent
        case .top: return .unknown
        case .right: return .rightOpponent
        }
    }
}

/// Exact player role derived strictly from play order (己方 -> 右家/下家 -> 左家/上家 -> 己方).
enum SelfPlayerRole: String, Codable, Sendable, Equatable {
    case unknown = "未定"
    case landlord = "地主"
    case landlordDownriver = "地主下家(左地)"
    case landlordUpriver = "地主上家(右地)"

    static func derived(from landlord: LandlordSeat) -> SelfPlayerRole {
        switch landlord {
        case .unknown: return .unknown
        case .selfPlayer: return .landlord
        case .leftOpponent: return .landlordDownriver
        case .rightOpponent: return .landlordUpriver
        }
    }
}

enum LandlordLockSource: String, Codable, Sendable, Equatable {
    case none
    case math20
    case hatBadge
    case both
}

struct LandlordHatDetectionResult: Codable, Sendable, Equatable {
    let detectedSeat: LandlordSeat
    let confidence: Double
    let selfScore: Double
    let leftScore: Double
    let rightScore: Double
}
