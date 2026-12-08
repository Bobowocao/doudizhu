//
// CardRank.swift
// DoudizhuCounter (iOS Skeleton - Pending macOS/Xcode Build)
//
import Foundation

/// Standard 54-card deck ranks in fixed display order: 大, 小, 2, A, K, Q, J, 10, 9, 8, 7, 6, 5, 4, 3.
enum CardRank: String, CaseIterable, Codable, Identifiable, Sendable {
    case bigJoker = "BJ"
    case smallJoker = "SJ"
    case two = "2"
    case ace = "A"
    case king = "K"
    case queen = "Q"
    case jack = "J"
    case ten = "10"
    case nine = "9"
    case eight = "8"
    case seven = "7"
    case six = "6"
    case five = "5"
    case four = "4"
    case three = "3"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .bigJoker: return "大"
        case .smallJoker: return "小"
        default: return rawValue
        }
    }

    var initialCount: Int {
        switch self {
        case .bigJoker, .smallJoker: return 1
        default: return 4
        }
    }

    /// Power ranking: 3(0) < 4(1) < ... < A(11) < 2(12) < SJ(13) < BJ(14).
    var power: Int {
        switch self {
        case .three: return 0
        case .four: return 1
        case .five: return 2
        case .six: return 3
        case .seven: return 4
        case .eight: return 5
        case .nine: return 6
        case .ten: return 7
        case .jack: return 8
        case .queen: return 9
        case .king: return 10
        case .ace: return 11
        case .two: return 12
        case .smallJoker: return 13
        case .bigJoker: return 14
        }
    }

    var canFormSequence: Bool {
        power <= CardRank.ace.power
    }

    static func emptyCountMap() -> [CardRank: Int] {
        Dictionary(uniqueKeysWithValues: Self.allCases.map { ($0, 0) })
    }

    static func initialCountMap() -> [CardRank: Int] {
        Dictionary(uniqueKeysWithValues: Self.allCases.map { ($0, $0.initialCount) })
    }
}

enum PlayerSeat: String, Codable, CaseIterable, Sendable {
    case selfSeat = "self"
    case left = "left"
    case top = "top"
    case right = "right"

    var shortChineseTitle: String {
        switch self {
        case .selfSeat: return "己"
        case .left: return "左"
        case .top: return "顶"
        case .right: return "右"
        }
    }

    var chineseTitle: String {
        switch self {
        case .selfSeat: return "本方"
        case .left: return "左侧"
        case .top: return "顶家"
        case .right: return "右侧"
        }
    }

    static func activeOpponentSeats(forPlayerCount playerCount: Int) -> [PlayerSeat] {
        switch playerCount {
        case 2: return [.top]
        case 4: return [.left, .top, .right]
        default: return [.left, .right]
        }
    }
}
