//
// FrameComparisonEngine.swift
// DoudizhuCounterCore (1:1 port of tracking/frame_comparison.py::compare_frames)
//
import Foundation

enum FrameComparisonStatus: String, Codable, Sendable {
    case unavailable
    case unreadableHand = "unreadable_hand"
    case roundBoundary = "round_boundary"
    case handGrowth = "hand_growth"
    case empty
    case obscured
    case settlement
    case selfCandidate = "self_candidate"
    case gap
    case repeatedCandidate = "repeated_candidate"
    case unresolved
}

struct FrameComparisonResult: Equatable, Sendable {
    let status: FrameComparisonStatus
    let removed: [CardRank]
    let added: [CardRank]

    var descriptionText: String {
        switch status {
        case .unavailable: return "首帧或尺寸不适配，出牌座位待核实"
        case .unreadableHand: return "手牌含待核对字形，出牌座位待核实"
        case .roundBoundary: return "上一帧为结算画面，请确认是否进入新一局"
        case .handGrowth: return "手牌数量增加，请核对底牌/发牌或截图顺序"
        case .empty: return "当前为空桌"
        case .obscured: return "当前桌面存在特效或遮挡，点数待人工核对"
        case .settlement: return "当前为结算画面"
        case .selfCandidate: return "手牌减少与桌面出牌一致，候选座位：本方"
        case .gap: return "手牌减少与桌面出牌不一致，可能存在漏拍回合"
        case .repeatedCandidate: return "手牌未变且桌面像素一致，疑似同一出牌重复截图"
        case .unresolved: return "画面变化不足以自动判断座位，请人工核实"
        }
    }
}

enum FrameComparisonEngine {
    static func compare(previous: ScreenshotRecognitionReport?, current: ScreenshotRecognitionReport?) -> FrameComparisonResult {
        guard let prev = previous, let curr = current else {
            return FrameComparisonResult(status: .unavailable, removed: [], added: [])
        }
        if prev.handUnrecognizedCount > 0 || curr.handUnrecognizedCount > 0 {
            return FrameComparisonResult(status: .unreadableHand, removed: [], added: [])
        }

        let before = countMap(prev.confirmedHandCards)
        let after = countMap(curr.confirmedHandCards)
        let removed = diffCards(from: before, minus: after)
        let added = diffCards(from: after, minus: before)

        if prev.tableStatus == "settlement" {
            return FrameComparisonResult(status: .roundBoundary, removed: removed, added: added)
        }
        if !added.isEmpty {
            return FrameComparisonResult(status: .handGrowth, removed: removed, added: added)
        }
        if curr.tableStatus != "visible" {
            let mapped = FrameComparisonStatus(rawValue: curr.tableStatus) ?? .unresolved
            return FrameComparisonResult(status: mapped, removed: removed, added: added)
        }
        if !removed.isEmpty && countMap(removed) == countMap(curr.tableCards) {
            return FrameComparisonResult(status: .selfCandidate, removed: removed, added: added)
        }
        if !removed.isEmpty {
            return FrameComparisonResult(status: .gap, removed: removed, added: added)
        }
        if prev.tableStatus == "visible",
           let curFP = curr.tableFingerprint,
           let prevFP = prev.tableFingerprint,
           curFP == prevFP {
            return FrameComparisonResult(status: .repeatedCandidate, removed: removed, added: added)
        }
        return FrameComparisonResult(status: .unresolved, removed: removed, added: added)
    }

    private static func countMap(_ cards: [CardRank]) -> [CardRank: Int] {
        var map: [CardRank: Int] = [:]
        for c in cards { map[c, default: 0] += 1 }
        return map
    }

    private static func diffCards(from lhs: [CardRank: Int], minus rhs: [CardRank: Int]) -> [CardRank] {
        var result: [CardRank] = []
        for rank in CardRank.allCases {
            let delta = (lhs[rank] ?? 0) - (rhs[rank] ?? 0)
            if delta > 0 {
                result.append(contentsOf: repeatElement(rank, count: delta))
            }
        }
        return result
    }
}
