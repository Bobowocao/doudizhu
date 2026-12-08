//
// GameCatalog.swift
// DoudizhuCounterCore (多游戏规则目录与跨平台归一化 ROI 统一配置底座)
//
import Foundation

/// 扑克游戏大类分类
enum GameCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case doudizhu = "doudizhu"
    case wakeng = "wakeng"
    case sandai = "sandai"
    case paodekuai = "paodekuai"
    case guandan = "guandan"
    case shuangkou = "shuangkou"
    case pk510k = "pk_510k"
    case dagong = "dagong"
    case hongshi = "hongshi"
    case chudadi = "chudadi"
    case gandengyan = "gandengyan"
    case shengji = "shengji"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .doudizhu: return "斗地主"
        case .wakeng: return "挖坑"
        case .sandai: return "三代"
        case .paodekuai: return "跑得快"
        case .guandan: return "掼蛋"
        case .shuangkou: return "双扣"
        case .pk510k: return "五十K"
        case .dagong: return "打拱"
        case .hongshi: return "红十"
        case .chudadi: return "锄大地"
        case .gandengyan: return "干瞪眼"
        case .shengji: return "升级/拖拉机"
        case .custom: return "地方/自定义"
        }
    }
}

/// 规则条目来源标注（区分历史包提取、当前工程内置与标准扩展）
enum GameSourceOrigin: String, CaseIterable, Codable, Sendable {
    case legacyMarkerPreset = "legacy_marker_preset"
    case currentAppBuiltin = "current_app_builtin"
    case standardExtension = "standard_extension"
}

/// 玩法在新工程中的适配状态
enum GameAdaptationStatus: String, CaseIterable, Codable, Sendable {
    case shipped = "shipped"
    case readyRuleOnly = "ready_rule_only"
    case plannedROINeeded = "planned_roi_needed"
    case plannedUI4Player = "planned_ui_4player"
    case plannedCustomEngine = "planned_custom_engine"

    var displayName: String {
        switch self {
        case .shipped: return "已上线"
        case .readyRuleOnly: return "规则就绪（可复用3人UI）"
        case .plannedROINeeded: return "待补2人ROI"
        case .plannedUI4Player: return "待扩4人UI/ROI"
        case .plannedCustomEngine: return "待扩特殊赖子/摸牌引擎"
        }
    }
}

/// 后续适配优先级（P0 已上线，P1~P3 依次推进）
enum GameRolloutPriority: String, CaseIterable, Codable, Comparable, Sendable {
    case p0 = "P0"
    case p1 = "P1"
    case p2 = "P2"
    case p3 = "P3"

    private var sortOrder: Int {
        switch self {
        case .p0: return 0
        case .p1: return 1
        case .p2: return 2
        case .p3: return 3
        }
    }

    static func < (lhs: GameRolloutPriority, rhs: GameRolloutPriority) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }
}

/// 赖子模式枚举
enum GameWildcardMode: String, CaseIterable, Codable, Sendable {
    case none = "none"
    case fengRenPei = "feng_ren_pei"
    case jokerOptional = "joker_optional"
    case jokersWild = "jokers_wild"
    case rank3AndJokers = "rank3_and_jokers"
    case dedicatedExtra = "dedicated_extra"
}

/// 大小王数量配置
struct GameJokerCounts: Equatable, Codable, Sendable {
    let bigJoker: Int
    let smallJoker: Int

    var totalJokers: Int { bigJoker + smallJoker }
    var hasJokers: Bool { totalJokers > 0 }
}

/// 特殊牌与玩法能力标志
struct GameSpecialRules: Equatable, Codable, Sendable {
    let hasWildcard: Bool
    let wildcardCount: Int
    let wildcardMode: GameWildcardMode
    let wildcardDescription: String?
    let hasFengRenPei: Bool
    let hasLevelCard: Bool
    let hasTrumpSuit: Bool
    let hasScoreCards510K: Bool
    let hasRedTenTeams: Bool
    let supportsAI: Bool
}

/// 单个标准化扑克玩法规则档案
struct GameCatalogEntry: Equatable, Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let category: GameCategory
    let legacyTypeIds: [Int]
    let builtInVariantId: String?
    let decks: Int
    let totalCards: Int
    let playerCount: Int
    let handSizePerPlayer: Int?
    let kittyCount: Int
    let undealtReserveCount: Int
    let jokerCounts: GameJokerCounts
    let excludedRanks: [CardRank]
    let customRankCaps: [String: Int]
    let extraWildcardCount: Int
    let specialRules: GameSpecialRules
    let displayRankOrder: [CardRank]
    let adaptationStatus: GameAdaptationStatus
    let priority: GameRolloutPriority
    let sourceOrigin: GameSourceOrigin
    let notes: String

    var builtInVariant: GameVariant? {
        guard let builtInVariantId else { return nil }
        return GameVariant(rawValue: builtInVariantId)
    }

    func maxCount(for rank: CardRank) -> Int {
        customRankCaps[rank.rawValue] ?? 0
    }

    func initialCountMap() -> [CardRank: Int] {
        var map = CardRank.emptyCountMap()
        for rank in CardRank.allCases {
            map[rank] = maxCount(for: rank)
        }
        return map
    }

    /// 牌库总张数校对值（15 个标准点数上限之和 + 独立额外赖子数）
    var computedDeckCardCount: Int {
        initialCountMap().values.reduce(0, +) + extraWildcardCount
    }

    /// 校验与当前工程既有 `GameRuleProfile` 的 100% 规则一致性
    func matchesBuiltInProfile(_ profile: GameRuleProfile) -> Bool {
        guard builtInVariant == profile.variant else { return false }
        guard totalCards == profile.totalCards else { return false }
        guard jokerCounts.hasJokers == profile.hasJokers else { return false }
        guard kittyCount == profile.kittyCount else { return false }
        guard handSizePerPlayer == profile.initialSelfHandCount else { return false }
        guard displayRankOrder == profile.displayRanks else { return false }
        for rank in CardRank.allCases {
            if maxCount(for: rank) != profile.maxCount(for: rank) {
                return false
            }
        }
        return true
    }
}

/// 历史 `i_677.txt` 字段 1 类型 ID 映射说明
struct LegacyTypeMapping: Equatable, Codable, Identifiable, Sendable {
    let legacyTypeId: Int
    let defaultGameId: String
    let seatCount: Int
    let label: String
    let inferenceNote: String

    var id: Int { legacyTypeId }
}

/// 平台分层分级
enum PlatformTier: String, CaseIterable, Codable, Sendable {
    case tier1Major = "tier1_major"
    case tier2Regional = "tier2_regional"
    case tier3Niche = "tier3_niche"
}

/// 游戏平台归并目录条目
struct PlatformCatalogEntry: Equatable, Codable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let tier: PlatformTier
    let rawNames: [String]
    let keywords: [String]
    let legacyTypeIds: [Int]
    let supportedGameIds: [String]
    let builtInPlatformPresets: [PlatformPreset]
    let roiPresetCount: Int
    let nonZeroROICount: Int
}

/// 平台 + 玩法屏幕归一化识别框配置（坐标系：[0.0, 1.0]）
struct PlatformGameROIPreset: Equatable, Codable, Identifiable, Sendable {
    let id: String
    let legacyIndex: Int
    let platformId: String
    let platformName: String
    let legacyTypeId: Int
    let mappedGameId: String
    let seatLayoutCount: Int
    let hasCustomROI: Bool
    let topOpponentPlayArea: NormalizedROIRect?
    let leftOpponentPlayArea: NormalizedROIRect?
    let rightOpponentPlayArea: NormalizedROIRect?
    let selfPlayArea: NormalizedROIRect?
    let topAuxArea: NormalizedROIRect?
    let selfHandArea: NormalizedROIRect?
    let scaleFactor: Double
    let layoutCode: String
    let keywords: String
    let hasAspectRatioProfile: Bool

    var nonNilROIRects: [NormalizedROIRect] {
        [
            topOpponentPlayArea,
            leftOpponentPlayArea,
            rightOpponentPlayArea,
            selfPlayArea,
            topAuxArea,
            selfHandArea,
        ].compactMap { $0 }
    }

    /// 将历史 ROI 预设桥接为 `PlatformROIProfile`（支持 2/3/4 人局，禁用微乐硬编码像素直返以免误覆盖）
    func toPlatformROIProfile(preset: PlatformPreset = .weileLegacyApp) -> PlatformROIProfile? {
        guard hasCustomROI else { return nil }
        let generic = PlatformROIProfile.genericDefault(forSeatCount: seatLayoutCount, basePreset: preset)
        let left = leftOpponentPlayArea ?? generic.leftTablePlayArea
        let right = rightOpponentPlayArea ?? generic.rightTablePlayArea
        let selfPlay = selfPlayArea ?? generic.selfTablePlayArea
        let topPlay = (seatLayoutCount == 2 || seatLayoutCount == 4) ? (topOpponentPlayArea ?? generic.topTablePlayArea) : nil
        let hand = selfHandArea ?? generic.handArea

        var tableBoxes = [selfPlay]
        if seatLayoutCount != 2 {
            tableBoxes.append(left)
            tableBoxes.append(right)
        }
        if let topPlay {
            tableBoxes.append(topPlay)
        }
        let minX = tableBoxes.map(\.x).min() ?? generic.tableArea.x
        let minY = tableBoxes.map(\.y).min() ?? generic.tableArea.y
        let maxX = tableBoxes.map { $0.x + $0.width }.max() ?? (generic.tableArea.x + generic.tableArea.width)
        let maxY = tableBoxes.map { $0.y + $0.height }.max() ?? (generic.tableArea.y + generic.tableArea.height)
        let unionTable = NormalizedROIRect(
            x: minX,
            y: minY,
            width: max(0.01, min(1.0 - minX, maxX - minX)),
            height: max(0.01, min(1.0 - minY, maxY - minY))
        )
        let settlement = topAuxArea ?? generic.settlementArea
        let leftSeatMax = seatLayoutCount == 2 ? 0.22 : min(0.45, max(0.20, left.x + left.width))
        let rightSeatMin = seatLayoutCount == 2 ? 0.78 : max(0.55, min(0.80, right.x))
        let topMaxY: Double = {
            if let topPlay {
                let b = topPlay.y + topPlay.height
                return min(0.42, max(0.18, (b < selfPlay.y) ? (b + selfPlay.y) * 0.5 : b))
            }
            return generic.topSeatMaxYRatio
        }()

        return PlatformROIProfile(
            preset: preset,
            referenceWidth: generic.referenceWidth,
            referenceHeight: generic.referenceHeight,
            handArea: hand,
            tableArea: unionTable,
            settlementArea: settlement,
            leftBadgeArea: generic.leftBadgeArea,
            rightBadgeArea: generic.rightBadgeArea,
            topBadgeArea: generic.topBadgeArea,
            leftTablePlayArea: left,
            rightTablePlayArea: right,
            topTablePlayArea: topPlay,
            selfTablePlayArea: selfPlay,
            leftSeatMaxXRatio: leftSeatMax,
            rightSeatMinXRatio: rightSeatMin,
            seatLayoutCount: seatLayoutCount,
            topSeatMaxYRatio: topMaxY,
            useCalibratedLegacyPixelShortcut: false,
            sourceDescription: "\(platformName)(#\(legacyIndex),t=\(legacyTypeId),\(seatLayoutCount)人ROI)"
        )
    }
}

/// 6 大配置页玩法分类
enum GameCatalogUIGroup: String, CaseIterable, Identifiable, Sendable {
    case doudizhuFamily = "斗地主系"
    case paodekuaiFamily = "跑得快系"
    case guandanShuangkou = "掼蛋双扣"
    case pk510kShengji = "五十K升级"
    case regionalSpecial = "地方特色"
    case freeCustom = "自由自定义"

    var id: String { rawValue }
}

/// 自由自定义玩法（`free_custom`）实时参数草稿
struct CustomGameRuleDraft: Equatable, Codable, Sendable {
    var decks: Int
    var playerCount: Int
    var includeJokers: Bool
    var excludedRanks: [CardRank]
    var extraWildcardCount: Int

    init(
        decks: Int = 1,
        playerCount: Int = 3,
        includeJokers: Bool = true,
        excludedRanks: [CardRank] = [],
        extraWildcardCount: Int = 0
    ) {
        self.decks = min(2, max(1, decks))
        self.playerCount = min(4, max(2, playerCount))
        self.includeJokers = includeJokers
        self.excludedRanks = excludedRanks
        self.extraWildcardCount = min(10, max(0, extraWildcardCount))
    }

    static let `default` = CustomGameRuleDraft()

    var totalCards: Int {
        toCatalogEntry().totalCards
    }

    func toCatalogEntry() -> GameCatalogEntry {
        let safeDecks = min(2, max(1, decks))
        let safePlayers = min(4, max(2, playerCount))
        let safeExtra = min(10, max(0, extraWildcardCount))
        let excludedSet = Set(excludedRanks.filter { $0 != .bigJoker && $0 != .smallJoker })

        var rankCaps: [String: Int] = [:]
        var displayOrder: [CardRank] = []
        for rank in CardRank.allCases {
            if rank == .bigJoker || rank == .smallJoker {
                let c = includeJokers ? safeDecks : 0
                rankCaps[rank.rawValue] = c
                if c > 0 { displayOrder.append(rank) }
            } else if excludedSet.contains(rank) {
                rankCaps[rank.rawValue] = 0
            } else {
                rankCaps[rank.rawValue] = 4 * safeDecks
                displayOrder.append(rank)
            }
        }
        let total = rankCaps.values.reduce(0, +) + safeExtra
        let excludedList = CardRank.allCases.filter { $0 != .bigJoker && $0 != .smallJoker && excludedSet.contains($0) }
        let jokerDesc = includeJokers ? "含王" : "无王"
        let excludedDesc = excludedList.isEmpty ? "" : "·去" + excludedList.map(\.displayTitle).joined()
        let extraDesc = safeExtra > 0 ? "·\(safeExtra)赖" : ""

        return GameCatalogEntry(
            id: "free_custom",
            name: "自由自定义（\(safeDecks)副·\(safePlayers)人·\(total)张）",
            category: .custom,
            legacyTypeIds: [8],
            builtInVariantId: nil,
            decks: safeDecks,
            totalCards: total,
            playerCount: safePlayers,
            handSizePerPlayer: nil,
            kittyCount: 0,
            undealtReserveCount: 0,
            jokerCounts: GameJokerCounts(
                bigJoker: includeJokers ? safeDecks : 0,
                smallJoker: includeJokers ? safeDecks : 0
            ),
            excludedRanks: excludedList,
            customRankCaps: rankCaps,
            extraWildcardCount: safeExtra,
            specialRules: GameSpecialRules(
                hasWildcard: safeExtra > 0,
                wildcardCount: safeExtra,
                wildcardMode: safeExtra > 0 ? .dedicatedExtra : .none,
                wildcardDescription: safeExtra > 0 ? "自定义额外赖子 \(safeExtra) 张" : nil,
                hasFengRenPei: false,
                hasLevelCard: false,
                hasTrumpSuit: false,
                hasScoreCards510K: false,
                hasRedTenTeams: false,
                supportsAI: false
            ),
            displayRankOrder: displayOrder.isEmpty ? CardRank.allCases : displayOrder,
            adaptationStatus: .plannedCustomEngine,
            priority: .p3,
            sourceOrigin: .legacyMarkerPreset,
            notes: "自由自定义规则：\(safeDecks)副\(safePlayers)人\(jokerDesc)\(excludedDesc)\(extraDesc)，共\(total)张。"
        )
    }
}

extension GameCatalogEntry {
    /// 仅经典三人斗地主启用 DouZero AI 决策管线，其余 30 个玩法统一走纯记牌器管线
    var isClassicDouZeroDoudizhu: Bool {
        id == "doudizhu_classic_3p"
    }

    var isPureCounterMode: Bool {
        !isClassicDouZeroDoudizhu
    }

    var uiGroup: GameCatalogUIGroup {
        if id == "free_custom" { return .freeCustom }
        switch category {
        case .doudizhu:
            return id == "wildcard_3p_58" ? .regionalSpecial : .doudizhuFamily
        case .paodekuai:
            return .paodekuaiFamily
        case .guandan, .shuangkou:
            return .guandanShuangkou
        case .pk510k, .shengji:
            return .pk510kShengji
        case .wakeng, .sandai, .dagong, .hongshi, .chudadi, .gandengyan, .custom:
            return .regionalSpecial
        }
    }

    var activeOpponentSeats: [PlayerSeat] {
        PlayerSeat.activeOpponentSeats(forPlayerCount: playerCount)
    }

    /// 按点数上限筛选后的 PiP/手动网格展示列（保留陕西 13 列、斗地主 15 列及动态去牌列）
    var activeDisplayRanks: [CardRank] {
        if let variant = builtInVariant {
            return GameRuleProfile.profile(for: variant).displayRanks
        }
        let filtered = displayRankOrder.filter { maxCount(for: $0) > 0 }
        return filtered.isEmpty ? displayRankOrder : filtered
    }

    var deckVector: [Int] {
        CardRank.allCases.map { maxCount(for: $0) }
    }

    var effectiveMaxSelfHandCount: Int {
        if let variant = builtInVariant {
            return GameRuleProfile.profile(for: variant).maxSelfHandCount
        }
        if let hand = handSizePerPlayer {
            return hand + kittyCount
        }
        return max(17, (totalCards / max(1, playerCount)) + kittyCount)
    }

    var shortDisplayTitle: String {
        switch id {
        case "doudizhu_classic_3p": return "斗地主"
        case "wakeng_shaanxi_3p": return "挖坑"
        case "sandai_shaanxi_3p": return "三代"
        case "guandan_4p_2deck": return "掼蛋"
        case "shuangkou_4p_2deck": return "双扣"
        case "shengji_4p_2deck": return "升级"
        case "chudadi_4p": return "锄大地"
        case "dagong_4p_2deck": return "打拱"
        case "gandengyan_1deck": return "干瞪眼"
        case "free_custom": return "自定义"
        default:
            if let paren = name.firstIndex(of: "（") {
                return String(name[..<paren])
            }
            return name
        }
    }

    var rulePills: [String] {
        if let variant = builtInVariant {
            return GameRuleProfile.profile(for: variant).rulePills
        }
        var pills = [
            "\(playerCount)人局 · \(decks)副\(totalCards)张",
        ]
        if let hand = handSizePerPlayer {
            var dealStr = "每人\(hand)张"
            if kittyCount > 0 { dealStr += " + \(kittyCount)底牌" }
            if undealtReserveCount > 0 { dealStr += " · 留\(undealtReserveCount)" }
            pills.append(dealStr)
        } else {
            pills.append("不定手牌\(kittyCount > 0 ? " + \(kittyCount)底牌" : "")")
        }
        var specials: [String] = []
        if jokerCounts.hasJokers {
            specials.append("\(jokerCounts.totalJokers)王")
        } else {
            specials.append("无王")
        }
        if specialRules.hasFengRenPei { specials.append("逢人配×\(specialRules.wildcardCount)") }
        else if specialRules.hasWildcard { specials.append("赖子×\(specialRules.wildcardCount)") }
        if specialRules.hasLevelCard { specials.append("级牌2-A") }
        if specialRules.hasTrumpSuit { specials.append("主花色") }
        if specialRules.hasScoreCards510K { specials.append("510K分") }
        if specialRules.hasRedTenTeams { specials.append("红十定队") }
        specials.append("纯记牌")
        pills.append(specials.joined(separator: " · "))
        return pills
    }
}

extension GameRuleProfile {
    static func from(catalogEntry entry: GameCatalogEntry) -> GameRuleProfile {
        if let variant = entry.builtInVariant {
            return GameRuleProfile.profile(for: variant)
        }
        return GameRuleProfile(
            variant: .wakeng,
            catalogGameId: entry.id,
            totalCards: entry.totalCards,
            hasJokers: entry.jokerCounts.hasJokers,
            decks: entry.decks,
            playerCount: entry.playerCount,
            initialSelfHandCount: entry.handSizePerPlayer ?? max(1, entry.totalCards / max(1, entry.playerCount)),
            kittyCount: entry.kittyCount,
            undealtReserveCount: entry.undealtReserveCount,
            maxSelfHandCount: entry.effectiveMaxSelfHandCount,
            hasBiddingLock: false,
            allowsAI: entry.isClassicDouZeroDoudizhu && entry.specialRules.supportsAI,
            allowsVoice: entry.isClassicDouZeroDoudizhu,
            hasLevelCard: entry.specialRules.hasLevelCard,
            hasFengRenPei: entry.specialRules.hasFengRenPei,
            hasTrumpSuit: entry.specialRules.hasTrumpSuit,
            extraWildcardCount: entry.extraWildcardCount,
            rankCapsOverride: entry.customRankCaps,
            rulePills: entry.rulePills,
            displayRanks: entry.activeDisplayRanks
        )
    }
}

/// 平台 ROI 解析结果（包含安全回退标志与诊断说明）
struct ResolvedPlatformROI: Equatable, Sendable {
    let platformId: String
    let platformDisplayName: String
    let gameId: String
    let profile: PlatformROIProfile
    let matchedPresetId: String?
    let didFallbackToGeneric: Bool
    let fallbackReason: String?

    var diagnosticSummary: String {
        if didFallbackToGeneric {
            return fallbackReason ?? "\(platformDisplayName) 回退至通用\(profile.seatLayoutCount)人ROI"
        }
        return "\(platformDisplayName) 专属ROI(\(matchedPresetId ?? "calibrated"))"
    }
}

extension GameCatalog {
    func games(inGroup group: GameCatalogUIGroup) -> [GameCatalogEntry] {
        games.filter { $0.uiGroup == group }
    }

    /// 推荐适配当前玩法的平台（置顶当前支持该玩法或相同人数的平台）
    func recommendedPlatforms(for gameId: String) -> (recommended: [PlatformCatalogEntry], others: [PlatformCatalogEntry]) {
        guard let targetGame = game(id: gameId) else {
            return (platforms.filter { $0.tier == .tier1Major }, platforms.filter { $0.tier != .tier1Major })
        }
        let recommended = platforms.filter { platform in
            platform.supportedGameIds.contains(gameId)
                || (platform.tier == .tier1Major && !targetGame.legacyTypeIds.isEmpty && platform.legacyTypeIds.contains(where: { targetGame.legacyTypeIds.contains($0) }))
        }
        let recIds = Set(recommended.map(\.id))
        let others = platforms.filter { !recIds.contains($0.id) }
        return (recommended, others)
    }

    /// 按 `(gameId, platformId)` 动态解析 ROI；对微乐 3 人局保持标定 0 误差，对全零占位或缺失安全回退
    func resolveROI(
        gameId: String,
        platformId: String,
        legacyWeilePreset: PlatformPreset = .weileLegacyApp
    ) -> ResolvedPlatformROI {
        let entry = game(id: gameId) ?? GameCatalogStore.classicDoudizhuFallback
        let seatCount = entry.playerCount
        let platformEntry = platform(id: platformId)
        let platformDisplay = platformEntry?.displayName ?? platformId

        // 0. 微乐 3 人局优先直返已校准像素级标定 Profile（保护 24 张真实微乐截图 100% 零回归）
        if platformId == "weile" && seatCount == 3 {
            let calibrated = PlatformROIProfile.defaultProfile(for: legacyWeilePreset)
            return ResolvedPlatformROI(
                platformId: "weile",
                platformDisplayName: legacyWeilePreset.displayName,
                gameId: entry.id,
                profile: calibrated,
                matchedPresetId: legacyWeilePreset.rawValue,
                didFallbackToGeneric: false,
                fallbackReason: nil
            )
        }

        let candidates = roiPresets(forPlatformId: platformId)

        // 1. 精确匹配同平台 + 同 mappedGameId 或同 legacyTypeId 的非零 ROI（并严格校验人数一致）
        if let exact = candidates.first(where: {
            $0.hasCustomROI && $0.seatLayoutCount == seatCount && ($0.mappedGameId == entry.id || entry.legacyTypeIds.contains($0.legacyTypeId))
        }), let profile = exact.toPlatformROIProfile(preset: legacyWeilePreset) {
            return ResolvedPlatformROI(
                platformId: platformId,
                platformDisplayName: platformDisplay,
                gameId: entry.id,
                profile: profile,
                matchedPresetId: exact.id,
                didFallbackToGeneric: false,
                fallbackReason: nil
            )
        }

        // 2. 同平台 + 同人数（2人/3人/4人）非零 ROI 复用
        if let sameSeat = candidates.first(where: {
            $0.hasCustomROI && $0.seatLayoutCount == seatCount
        }), let profile = sameSeat.toPlatformROIProfile(preset: legacyWeilePreset) {
            return ResolvedPlatformROI(
                platformId: platformId,
                platformDisplayName: platformDisplay,
                gameId: entry.id,
                profile: profile,
                matchedPresetId: sameSeat.id,
                didFallbackToGeneric: false,
                fallbackReason: nil
            )
        }

        // 3. 安全回退：全零 ROI（如陕麻圈/捉老麻子等 21 条历史占位）或缺失同人数模板
        let hasZeroRecord = candidates.contains { !$0.hasCustomROI }
        let reasonPrefix = hasZeroRecord
            ? "\(platformDisplay) 历史配置为全零占位 ROI"
            : "\(platformDisplay) 暂无 \(seatCount) 人局专属 ROI"

        if seatCount == 3 {
            let fallbackProfile = PlatformROIProfile.defaultProfile(for: legacyWeilePreset)
            return ResolvedPlatformROI(
                platformId: platformId,
                platformDisplayName: platformDisplay,
                gameId: entry.id,
                profile: fallbackProfile,
                matchedPresetId: nil,
                didFallbackToGeneric: true,
                fallbackReason: "\(reasonPrefix)，已安全回退至 \(legacyWeilePreset.displayName) 通用 3 人 ROI"
            )
        }

        let reason = "\(reasonPrefix)，已安全回退至通用 \(seatCount) 人默认 ROI"
        let generic = PlatformROIProfile.genericDefault(
            forSeatCount: seatCount,
            basePreset: legacyWeilePreset,
            sourceDescription: reason
        )
        return ResolvedPlatformROI(
            platformId: platformId,
            platformDisplayName: platformDisplay,
            gameId: entry.id,
            profile: generic,
            matchedPresetId: nil,
            didFallbackToGeneric: true,
            fallbackReason: reason
        )
    }
}

enum GameCatalogPreferencesStore {
    static let gameIdKey = "game.catalog.selectedGameId.v220"
    static let platformIdKey = "game.catalog.selectedPlatformId.v220"
    static let levelRankKey = "game.catalog.currentLevelRank.v220"
    static let customDraftKey = "game.catalog.customDraft.v220"

    static func loadSelectedGameId(from defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: gameIdKey), !saved.isEmpty {
            return saved
        }
        return AppPreferencesStore.loadVariant(from: defaults).defaultCatalogGameId
    }

    @discardableResult
    static func saveSelectedGameId(_ id: String, to defaults: UserDefaults = .standard) -> String {
        defaults.set(id, forKey: gameIdKey)
        return id
    }

    static func loadSelectedPlatformId(from defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: platformIdKey) ?? "weile"
    }

    @discardableResult
    static func saveSelectedPlatformId(_ id: String, to defaults: UserDefaults = .standard) -> String {
        defaults.set(id, forKey: platformIdKey)
        return id
    }

    static func loadLevelRank(from defaults: UserDefaults = .standard) -> CardRank {
        if let raw = defaults.string(forKey: levelRankKey),
           let parsed = CardRank(rawValue: raw),
           parsed != .bigJoker && parsed != .smallJoker {
            return parsed
        }
        return .two
    }

    @discardableResult
    static func saveLevelRank(_ rank: CardRank, to defaults: UserDefaults = .standard) -> CardRank {
        let safe = (rank == .bigJoker || rank == .smallJoker) ? .two : rank
        defaults.set(safe.rawValue, forKey: levelRankKey)
        return safe
    }

    static func loadCustomDraft(from defaults: UserDefaults = .standard) -> CustomGameRuleDraft {
        guard let data = defaults.data(forKey: customDraftKey),
              let decoded = try? JSONDecoder().decode(CustomGameRuleDraft.self, from: data) else {
            return .default
        }
        return decoded
    }

    @discardableResult
    static func saveCustomDraft(_ draft: CustomGameRuleDraft, to defaults: UserDefaults = .standard) -> CustomGameRuleDraft {
        if let data = try? JSONEncoder().encode(draft) {
            defaults.set(data, forKey: customDraftKey)
        }
        return draft
    }
}

private extension GameVariant {
    var defaultCatalogGameId: String {
        switch self {
        case .doudizhu: return "doudizhu_classic_3p"
        case .wakeng: return "wakeng_shaanxi_3p"
        case .sandai: return "sandai_shaanxi_3p"
        }
    }
}

/// 多游戏配置总目录（由 `Resources/GameCatalog.json` 加载）
struct GameCatalog: Equatable, Codable, Sendable {
    let schemaVersion: String
    let generatedFrom: String
    let legacyTypeMappings: [LegacyTypeMapping]
    let games: [GameCatalogEntry]
    let platforms: [PlatformCatalogEntry]
    let roiPresets: [PlatformGameROIPreset]

    func game(id: String) -> GameCatalogEntry? {
        games.first { $0.id == id }
    }

    func game(for variant: GameVariant) -> GameCatalogEntry? {
        games.first { $0.builtInVariantId == variant.rawValue }
    }

    func games(priority: GameRolloutPriority) -> [GameCatalogEntry] {
        games.filter { $0.priority == priority }
    }

    func games(category: GameCategory) -> [GameCatalogEntry] {
        games.filter { $0.category == category }
    }

    func platform(id: String) -> PlatformCatalogEntry? {
        platforms.first { $0.id == id }
    }

    func searchPlatforms(query: String) -> [PlatformCatalogEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return platforms }
        return platforms.filter { entry in
            entry.id.localizedCaseInsensitiveContains(trimmed)
                || entry.displayName.localizedCaseInsensitiveContains(trimmed)
                || entry.rawNames.contains { $0.localizedCaseInsensitiveContains(trimmed) }
                || entry.keywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    func roiPresets(forPlatformId platformId: String, gameId: String? = nil) -> [PlatformGameROIPreset] {
        roiPresets.filter { preset in
            guard preset.platformId == platformId else { return false }
            if let gameId {
                return preset.mappedGameId == gameId
            }
            return true
        }
    }

    func roiPresets(forLegacyTypeId legacyTypeId: Int) -> [PlatformGameROIPreset] {
        roiPresets.filter { $0.legacyTypeId == legacyTypeId }
    }
}

enum GameCatalogError: Error, LocalizedError {
    case catalogFileNotFound
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .catalogFileNotFound:
            return "未在应用资源包中找到 GameCatalog.json"
        case .decodeFailed(let detail):
            return "GameCatalog.json 解析失败: \(detail)"
        }
    }
}

/// 多游戏配置目录加载器
enum GameCatalogStore {
    private final class BundleAnchor {}

    private static let cacheLock = NSLock()
    private static var cachedDefaultCatalog: GameCatalog?

    static func resolveDefaultCatalogURL() -> URL? {
        var bundles: [Bundle] = [Bundle.main, Bundle(for: BundleAnchor.self)]
        #if SWIFT_PACKAGE
        bundles.insert(Bundle.module, at: 0)
        #endif

        for bundle in bundles {
            for sub in [nil, "Resources"] as [String?] {
                if let url = bundle.url(forResource: "GameCatalog", withExtension: "json", subdirectory: sub),
                   FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
        }

        // 源码相对路径回退（便于未打 bundle 的测试环境定位）
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources")
            .appendingPathComponent("GameCatalog.json")
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            return sourceURL
        }
        return nil
    }

    static func load(from url: URL) throws -> GameCatalog {
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(GameCatalog.self, from: data)
        } catch {
            throw GameCatalogError.decodeFailed(error.localizedDescription)
        }
    }

    static let classicDoudizhuFallback = GameCatalogEntry(
        id: "doudizhu_classic_3p",
        name: "经典三人斗地主",
        category: .doudizhu,
        legacyTypeIds: [0],
        builtInVariantId: "doudizhu",
        decks: 1,
        totalCards: 54,
        playerCount: 3,
        handSizePerPlayer: 17,
        kittyCount: 3,
        undealtReserveCount: 0,
        jokerCounts: GameJokerCounts(bigJoker: 1, smallJoker: 1),
        excludedRanks: [],
        customRankCaps: Dictionary(uniqueKeysWithValues: CardRank.allCases.map { ($0.rawValue, $0.initialCount) }),
        extraWildcardCount: 0,
        specialRules: GameSpecialRules(
            hasWildcard: false,
            wildcardCount: 0,
            wildcardMode: .none,
            wildcardDescription: nil,
            hasFengRenPei: false,
            hasLevelCard: false,
            hasTrumpSuit: false,
            hasScoreCards510K: false,
            hasRedTenTeams: false,
            supportsAI: true
        ),
        displayRankOrder: CardRank.allCases,
        adaptationStatus: .shipped,
        priority: .p0,
        sourceOrigin: .legacyMarkerPreset,
        notes: "默认兜底经典三人斗地主 54 张"
    )

    static let fallbackCatalog = GameCatalog(
        schemaVersion: "game-catalog-v1-fallback",
        generatedFrom: "builtin-fallback",
        legacyTypeMappings: [],
        games: [classicDoudizhuFallback],
        platforms: [
            PlatformCatalogEntry(
                id: "weile",
                displayName: "微乐（App / 微信小程序）",
                tier: .tier1Major,
                rawNames: ["微乐"],
                keywords: ["微乐"],
                legacyTypeIds: [0, 3],
                supportedGameIds: ["doudizhu_classic_3p"],
                builtInPlatformPresets: [.weileLegacyApp, .weileMiniProgram],
                roiPresetCount: 0,
                nonZeroROICount: 0
            ),
        ],
        roiPresets: []
    )

    static func loadDefaultOrFallback(useCache: Bool = true) -> GameCatalog {
        (try? loadDefault(useCache: useCache)) ?? fallbackCatalog
    }

    static func loadDefault(useCache: Bool = true) throws -> GameCatalog {
        if useCache {
            cacheLock.lock()
            if let cachedDefaultCatalog {
                cacheLock.unlock()
                return cachedDefaultCatalog
            }
            cacheLock.unlock()
        }

        guard let url = resolveDefaultCatalogURL() else {
            throw GameCatalogError.catalogFileNotFound
        }
        let loaded = try load(from: url)

        if useCache {
            cacheLock.lock()
            cachedDefaultCatalog = loaded
            cacheLock.unlock()
        }
        return loaded
    }
}
