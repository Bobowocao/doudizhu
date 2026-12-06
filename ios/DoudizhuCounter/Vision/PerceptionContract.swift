import Foundation

/// 三态视觉信号契约：明确区分可信空屏、受遮挡不可信、与有效识别。
enum PerceptionSignal<Value: Sendable>: Equatable, Sendable where Value: Equatable {
    case clean(Value)
    case occluded(reason: String)
    case empty

    var isOccluded: Bool {
        if case .occluded = self { return true }
        return false
    }

    var isClean: Bool {
        if case .clean = self { return true }
        return false
    }

    var value: Value? {
        if case let .clean(v) = self { return v }
        return nil
    }
}

/// 叫地主 / 叫分阶段底部按钮栏模式（由视觉直接判定，零手动开关）。
enum BiddingUIMode: Codable, Equatable, Hashable, Sendable {
    /// 亲友房 4 键叫分制：`[不叫] [1分] [2分] [3分]`，记录当前高亮/可点的最低分（1/2/3）
    case scoreMode(minCallableScore: Int)
    /// 匹配场 / 经典 2 键制：`[不叫/不抢] [叫/抢地主]`
    case grabMode
    /// 尚未轮到己方或未扫到清晰按钮栏，仅作提前预估参考
    case waitingPreview

    var isScoreMode: Bool {
        if case .scoreMode = self { return true }
        return false
    }

    var minCallableScore: Int? {
        if case let .scoreMode(score) = self { return score }
        return nil
    }

    var logDescription: String {
        switch self {
        case .scoreMode(let minCallableScore):
            return "亲友房叫分制(最低可叫=\(minCallableScore)分)"
        case .grabMode:
            return "经典抢地主制(双键)"
        case .waitingPreview:
            return "等待叫牌轮次(预估)"
        }
    }

    var token: String {
        switch self {
        case .scoreMode(let minCallableScore):
            return "score:\(minCallableScore)"
        case .grabMode:
            return "grab"
        case .waitingPreview:
            return "preview"
        }
    }
}
