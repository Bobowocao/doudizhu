//
// GameVariant.swift
// DoudizhuCounterCore (v2.1.0 - 一壳三模：斗地主 / 陕西挖坑 / 陕西三代 规则与偏好契约)
//
import Foundation

enum GameVariant: String, CaseIterable, Codable, Identifiable, Sendable {
    case doudizhu = "doudizhu"
    case wakeng = "wakeng"
    case sandai = "sandai"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .doudizhu: return "斗地主"
        case .wakeng: return "陕西挖坑"
        case .sandai: return "陕西三代"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .doudizhu: return "54张 · AI推荐"
        case .wakeng: return "52张 · 纯记牌"
        case .sandai: return "51张 · 纯记牌"
        }
    }

    var systemIconName: String {
        switch self {
        case .doudizhu: return "crown.fill"
        case .wakeng: return "hammer.fill"
        case .sandai: return "rectangle.stack.fill"
        }
    }

    var shortBadgeTitle: String {
        switch self {
        case .doudizhu: return "斗地主"
        case .wakeng: return "挖坑"
        case .sandai: return "三代"
        }
    }

    var isPureCounterOnly: Bool {
        self != .doudizhu
    }
}

struct GameRuleProfile: Equatable, Codable, Sendable {
    let variant: GameVariant
    let catalogGameId: String
    let totalCards: Int
    let hasJokers: Bool
    let decks: Int
    let playerCount: Int
    let initialSelfHandCount: Int
    let kittyCount: Int
    let undealtReserveCount: Int
    let maxSelfHandCount: Int
    let hasBiddingLock: Bool
    let allowsAI: Bool
    let allowsVoice: Bool
    let hasLevelCard: Bool
    let hasFengRenPei: Bool
    let hasTrumpSuit: Bool
    let extraWildcardCount: Int
    let rankCapsOverride: [String: Int]?
    let rulePills: [String]
    let displayRanks: [CardRank]

    init(
        variant: GameVariant,
        catalogGameId: String? = nil,
        totalCards: Int,
        hasJokers: Bool,
        decks: Int = 1,
        playerCount: Int = 3,
        initialSelfHandCount: Int,
        kittyCount: Int,
        undealtReserveCount: Int = 0,
        maxSelfHandCount: Int,
        hasBiddingLock: Bool,
        allowsAI: Bool,
        allowsVoice: Bool,
        hasLevelCard: Bool = false,
        hasFengRenPei: Bool = false,
        hasTrumpSuit: Bool = false,
        extraWildcardCount: Int = 0,
        rankCapsOverride: [String: Int]? = nil,
        rulePills: [String],
        displayRanks: [CardRank]
    ) {
        self.variant = variant
        self.catalogGameId = catalogGameId ?? {
            switch variant {
            case .doudizhu: return "doudizhu_classic_3p"
            case .wakeng: return "wakeng_shaanxi_3p"
            case .sandai: return "sandai_shaanxi_3p"
            }
        }()
        self.totalCards = totalCards
        self.hasJokers = hasJokers
        self.decks = decks
        self.playerCount = playerCount
        self.initialSelfHandCount = initialSelfHandCount
        self.kittyCount = kittyCount
        self.undealtReserveCount = undealtReserveCount
        self.maxSelfHandCount = maxSelfHandCount
        self.hasBiddingLock = hasBiddingLock
        self.allowsAI = allowsAI
        self.allowsVoice = allowsVoice
        self.hasLevelCard = hasLevelCard
        self.hasFengRenPei = hasFengRenPei
        self.hasTrumpSuit = hasTrumpSuit
        self.extraWildcardCount = extraWildcardCount
        self.rankCapsOverride = rankCapsOverride
        self.rulePills = rulePills
        self.displayRanks = displayRanks
    }

    /// 挖坑 & 三代统一采用头牌在左的 13 列顺序：`3 | 2 | A | K | Q | J | 10 | 9 | 8 | 7 | 6 | 5 | 4`
    static let shaanxiPureDisplayRanks: [CardRank] = [
        .three, .two, .ace, .king, .queen, .jack, .ten,
        .nine, .eight, .seven, .six, .five, .four,
    ]

    func maxCount(for rank: CardRank) -> Int {
        if let rankCapsOverride {
            return rankCapsOverride[rank.rawValue] ?? 0
        }
        switch variant {
        case .doudizhu:
            return rank.initialCount
        case .wakeng:
            if rank == .bigJoker || rank == .smallJoker { return 0 }
            return 4
        case .sandai:
            if rank == .bigJoker || rank == .smallJoker { return 0 }
            if rank == .three { return 3 }
            return 4
        }
    }

    func initialCountMap() -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            map[rank] = maxCount(for: rank)
        }
        return map
    }

    func clampCounts(_ counts: [CardRank: Int]) -> [CardRank: Int] {
        var clamped = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            let cap = maxCount(for: rank)
            if cap > 0 {
                clamped[rank] = min(cap, max(0, counts[rank] ?? 0))
            }
        }
        return clamped
    }

    static func profile(for variant: GameVariant) -> GameRuleProfile {
        switch variant {
        case .doudizhu:
            return GameRuleProfile(
                variant: .doudizhu,
                totalCards: 54,
                hasJokers: true,
                initialSelfHandCount: 17,
                kittyCount: 3,
                maxSelfHandCount: 20,
                hasBiddingLock: true,
                allowsAI: true,
                allowsVoice: true,
                rulePills: ["3人局 · 54张", "17/17/17 + 3底牌", "含大小王 · DouZero AI"],
                displayRanks: CardRank.allCases
            )
        case .wakeng:
            return GameRuleProfile(
                variant: .wakeng,
                totalCards: 52,
                hasJokers: false,
                initialSelfHandCount: 16,
                kittyCount: 4,
                maxSelfHandCount: 20,
                hasBiddingLock: true,
                allowsAI: false,
                allowsVoice: false,
                rulePills: ["3人局 · 52张", "16/16/16 + 4底牌", "无大小王 · 纯记牌"],
                displayRanks: shaanxiPureDisplayRanks
            )
        case .sandai:
            return GameRuleProfile(
                variant: .sandai,
                totalCards: 51,
                hasJokers: false,
                initialSelfHandCount: 17,
                kittyCount: 0,
                maxSelfHandCount: 17,
                hasBiddingLock: false,
                allowsAI: false,
                allowsVoice: false,
                rulePills: ["3人局 · 51张", "17/17/17 · 0底牌", "点数3限3张 · 无王 · 纯记牌"],
                displayRanks: shaanxiPureDisplayRanks
            )
        }
    }
}

enum CaptureChannelMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case replayKit = "ReplayKit 连续录屏"
    case shortcuts = "快捷指令 / 截屏"

    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .replayKit: return "ReplayKit 录屏"
        case .shortcuts: return "快捷指令/截屏"
        }
    }
}

enum AppThemeMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "跟随系统"
    case light = "浅色模式"
    case dark = "深色模式"

    var id: String { rawValue }
}

enum AppPreferencesStore {
    static let variantKey = "game.variant.v210"
    static let platformKey = "platform.preset.v210"
    static let captureChannelKey = "capture.channel.v210"
    static let themeModeKey = "app.theme.v210"
    static let newRoundHapticKey = "haptic.newround.v210"
    static let speakerMuteLockKey = "voice.earpiece.mutelock.v210"

    static func loadVariant(from defaults: UserDefaults = .standard) -> GameVariant {
        guard let raw = defaults.string(forKey: variantKey),
              let parsed = GameVariant(rawValue: raw) else {
            return .doudizhu
        }
        return parsed
    }

    @discardableResult
    static func saveVariant(_ variant: GameVariant, to defaults: UserDefaults = .standard) -> GameVariant {
        defaults.set(variant.rawValue, forKey: variantKey)
        return variant
    }

    static func loadPlatform(from defaults: UserDefaults = .standard) -> PlatformPreset {
        guard let raw = defaults.string(forKey: platformKey),
              let parsed = PlatformPreset(rawValue: raw) else {
            return .weileLegacyApp
        }
        return parsed
    }

    @discardableResult
    static func savePlatform(_ preset: PlatformPreset, to defaults: UserDefaults = .standard) -> PlatformPreset {
        defaults.set(preset.rawValue, forKey: platformKey)
        return preset
    }

    static func loadCaptureChannel(from defaults: UserDefaults = .standard) -> CaptureChannelMode {
        guard let raw = defaults.string(forKey: captureChannelKey),
              let parsed = CaptureChannelMode(rawValue: raw) else {
            return .shortcuts
        }
        return parsed
    }

    @discardableResult
    static func saveCaptureChannel(_ mode: CaptureChannelMode, to defaults: UserDefaults = .standard) -> CaptureChannelMode {
        defaults.set(mode.rawValue, forKey: captureChannelKey)
        return mode
    }

    static func loadThemeMode(from defaults: UserDefaults = .standard) -> AppThemeMode {
        guard let raw = defaults.string(forKey: themeModeKey),
              let parsed = AppThemeMode(rawValue: raw) else {
            return .system
        }
        return parsed
    }

    @discardableResult
    static func saveThemeMode(_ mode: AppThemeMode, to defaults: UserDefaults = .standard) -> AppThemeMode {
        defaults.set(mode.rawValue, forKey: themeModeKey)
        return mode
    }

    static func loadNewRoundHapticEnabled(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: newRoundHapticKey) == nil {
            return true
        }
        return defaults.bool(forKey: newRoundHapticKey)
    }

    @discardableResult
    static func saveNewRoundHapticEnabled(_ enabled: Bool, to defaults: UserDefaults = .standard) -> Bool {
        defaults.set(enabled, forKey: newRoundHapticKey)
        return enabled
    }

    static func loadSpeakerMuteLockEnabled(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: speakerMuteLockKey) == nil {
            return true
        }
        return defaults.bool(forKey: speakerMuteLockKey)
    }

    @discardableResult
    static func saveSpeakerMuteLockEnabled(_ enabled: Bool, to defaults: UserDefaults = .standard) -> Bool {
        defaults.set(enabled, forKey: speakerMuteLockKey)
        return enabled
    }
}
