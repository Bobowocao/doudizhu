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

    /// 将 3 人布局的历史 ROI 预设桥接为当前 `PlatformROIProfile`（不改动既有硬编码标定默认值）
    func toPlatformROIProfile(preset: PlatformPreset = .weileLegacyApp) -> PlatformROIProfile? {
        guard seatLayoutCount == 3,
              let left = leftOpponentPlayArea,
              let right = rightOpponentPlayArea,
              let selfPlay = selfPlayArea,
              let hand = selfHandArea else {
            return nil
        }
        let tableBoxes = [left, right, selfPlay]
        let minX = tableBoxes.map(\.x).min() ?? 0.12
        let minY = tableBoxes.map(\.y).min() ?? 0.13
        let maxX = tableBoxes.map { $0.x + $0.width }.max() ?? 0.88
        let maxY = tableBoxes.map { $0.y + $0.height }.max() ?? 0.56
        let unionTable = NormalizedROIRect(
            x: minX,
            y: minY,
            width: max(0.01, min(1.0 - minX, maxX - minX)),
            height: max(0.01, min(1.0 - minY, maxY - minY))
        )
        let settlement = topAuxArea ?? NormalizedROIRect(x: 0.33, y: 0.02, width: 0.34, height: 0.13)
        let leftSeatMax = min(0.45, max(0.20, left.x + left.width))
        let rightSeatMin = max(0.55, min(0.80, right.x))
        let base = PlatformROIProfile.defaultProfile(for: preset)

        return PlatformROIProfile(
            preset: preset,
            referenceWidth: base.referenceWidth,
            referenceHeight: base.referenceHeight,
            handArea: hand,
            tableArea: unionTable,
            settlementArea: settlement,
            leftBadgeArea: base.leftBadgeArea,
            rightBadgeArea: base.rightBadgeArea,
            leftTablePlayArea: left,
            rightTablePlayArea: right,
            selfTablePlayArea: selfPlay,
            leftSeatMaxXRatio: leftSeatMax,
            rightSeatMinXRatio: rightSeatMin
        )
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
