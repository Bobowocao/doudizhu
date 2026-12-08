import XCTest
@testable import DoudizhuCounterCore

final class GameCatalogTests: XCTestCase {
    func testCatalogLoadsAndIntegrity() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)

        XCTAssertEqual(catalog.schemaVersion, "game-catalog-v1")
        XCTAssertGreaterThanOrEqual(catalog.games.count, 30)
        XCTAssertGreaterThanOrEqual(catalog.platforms.count, 70)
        XCTAssertEqual(catalog.roiPresets.count, 148)
        XCTAssertEqual(catalog.legacyTypeMappings.count, 14)

        let gameIDs = catalog.games.map(\.id)
        XCTAssertEqual(Set(gameIDs).count, gameIDs.count, "游戏 ID 不得重复")
        let gameIDSet = Set(gameIDs)

        let platformIDs = catalog.platforms.map(\.id)
        XCTAssertEqual(Set(platformIDs).count, platformIDs.count, "平台 ID 不得重复")
        let platformIDSet = Set(platformIDs)

        let roiIDs = catalog.roiPresets.map(\.id)
        XCTAssertEqual(Set(roiIDs).count, roiIDs.count, "ROI 预设 ID 不得重复")

        for mapping in catalog.legacyTypeMappings {
            XCTAssertTrue(gameIDSet.contains(mapping.defaultGameId), "映射 \(mapping.legacyTypeId) 指向不存在的游戏 \(mapping.defaultGameId)")
        }
        for platform in catalog.platforms {
            XCTAssertFalse(platform.rawNames.isEmpty)
            for gid in platform.supportedGameIds {
                XCTAssertTrue(gameIDSet.contains(gid), "平台 \(platform.id) 关联了不存在的游戏 \(gid)")
            }
        }
        for roi in catalog.roiPresets {
            XCTAssertTrue(platformIDSet.contains(roi.platformId), "ROI \(roi.id) 关联了不存在的平台 \(roi.platformId)")
            XCTAssertTrue(gameIDSet.contains(roi.mappedGameId), "ROI \(roi.id) 关联了不存在的游戏 \(roi.mappedGameId)")
        }
    }

    func testBuiltInVariantsParity100Percent() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)

        for variant in GameVariant.allCases {
            let entry = try XCTUnwrap(catalog.game(for: variant), "缺少内建模式 \(variant.rawValue) 的目录档")
            let profile = GameRuleProfile.profile(for: variant)
            XCTAssertEqual(entry.adaptationStatus, .shipped)
            XCTAssertEqual(entry.priority, .p0)
            XCTAssertTrue(entry.matchesBuiltInProfile(profile), "\(variant.rawValue) 与 GameRuleProfile 规则必须 100% 一致")
        }

        let ddz = try XCTUnwrap(catalog.game(for: .doudizhu))
        XCTAssertEqual(ddz.totalCards, 54)
        XCTAssertEqual(ddz.maxCount(for: .bigJoker), 1)
        XCTAssertEqual(ddz.maxCount(for: .smallJoker), 1)
        XCTAssertEqual(ddz.kittyCount, 3)

        let wk = try XCTUnwrap(catalog.game(for: .wakeng))
        XCTAssertEqual(wk.totalCards, 52)
        XCTAssertEqual(wk.maxCount(for: .bigJoker), 0)
        XCTAssertEqual(wk.maxCount(for: .smallJoker), 0)
        XCTAssertEqual(wk.kittyCount, 4)

        let sd = try XCTUnwrap(catalog.game(for: .sandai))
        XCTAssertEqual(sd.totalCards, 51)
        XCTAssertEqual(sd.maxCount(for: .three), 3)
        XCTAssertEqual(sd.maxCount(for: .bigJoker), 0)
        XCTAssertEqual(sd.kittyCount, 0)
    }

    func testAllGamesDeckConservationAndKeyRules() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)

        for entry in catalog.games {
            XCTAssertEqual(
                entry.computedDeckCardCount,
                entry.totalCards,
                "玩法 \(entry.id) 点数上限加额外赖子之和(\(entry.computedDeckCardCount))与总牌数(\(entry.totalCards))不一致"
            )
            if let handSize = entry.handSizePerPlayer {
                let dealtTotal = entry.playerCount * handSize + entry.kittyCount + entry.undealtReserveCount
                XCTAssertEqual(
                    dealtTotal,
                    entry.totalCards,
                    "玩法 \(entry.id) 发牌守恒失败: \(entry.playerCount)*\(handSize)+\(entry.kittyCount)+\(entry.undealtReserveCount) != \(entry.totalCards)"
                )
            }
        }

        let pdk16 = try XCTUnwrap(catalog.game(id: "paodekuai_3p_16"))
        XCTAssertEqual(pdk16.totalCards, 48)
        XCTAssertEqual(pdk16.maxCount(for: .two), 1)
        XCTAssertEqual(pdk16.maxCount(for: .ace), 3)
        XCTAssertEqual(pdk16.jokerCounts.totalJokers, 0)

        let pdk15 = try XCTUnwrap(catalog.game(id: "paodekuai_3p_15"))
        XCTAssertEqual(pdk15.totalCards, 45)
        XCTAssertEqual(pdk15.maxCount(for: .two), 1)
        XCTAssertEqual(pdk15.maxCount(for: .ace), 1)
        XCTAssertEqual(pdk15.maxCount(for: .king), 3)

        let no345 = try XCTUnwrap(catalog.game(id: "doudizhu_3p_no345"))
        XCTAssertEqual(no345.totalCards, 42)
        XCTAssertEqual(no345.maxCount(for: .three), 0)
        XCTAssertEqual(no345.maxCount(for: .four), 0)
        XCTAssertEqual(no345.maxCount(for: .five), 0)

        let linfen = try XCTUnwrap(catalog.game(id: "doudizhu_3p_linfen"))
        XCTAssertEqual(linfen.totalCards, 52)
        XCTAssertEqual(linfen.maxCount(for: .two), 2)
        XCTAssertEqual(linfen.kittyCount, 4)

        let sixJokers = try XCTUnwrap(catalog.game(id: "doudizhu_3p_six_jokers"))
        XCTAssertEqual(sixJokers.totalCards, 60)
        XCTAssertEqual(sixJokers.maxCount(for: .bigJoker), 4)
        XCTAssertEqual(sixJokers.maxCount(for: .smallJoker), 4)

        let guandan = try XCTUnwrap(catalog.game(id: "guandan_4p_2deck"))
        XCTAssertEqual(guandan.totalCards, 108)
        XCTAssertEqual(guandan.playerCount, 4)
        XCTAssertTrue(guandan.specialRules.hasFengRenPei)
        XCTAssertTrue(guandan.specialRules.hasLevelCard)
        XCTAssertEqual(guandan.specialRules.wildcardCount, 2)

        let pk100 = try XCTUnwrap(catalog.game(id: "pk510k_4p_2deck_no34_8jokers"))
        XCTAssertEqual(pk100.totalCards, 100)
        XCTAssertEqual(pk100.maxCount(for: .three), 0)
        XCTAssertEqual(pk100.maxCount(for: .four), 0)
        XCTAssertEqual(pk100.jokerCounts.totalJokers, 12)

        let hongshi53 = try XCTUnwrap(catalog.game(id: "hongshi_4p_53_wildcard"))
        XCTAssertEqual(hongshi53.totalCards, 53)
        XCTAssertEqual(hongshi53.maxCount(for: .three), 3)
        XCTAssertEqual(hongshi53.specialRules.wildcardCount, 5)
        XCTAssertTrue(hongshi53.specialRules.hasRedTenTeams)

        let gdy = try XCTUnwrap(catalog.game(id: "gandengyan_1deck"))
        XCTAssertEqual(gdy.totalCards, 54)
        XCTAssertTrue(gdy.specialRules.hasWildcard)
        XCTAssertEqual(gdy.specialRules.wildcardCount, 2)

        let shengji = try XCTUnwrap(catalog.game(id: "shengji_4p_2deck"))
        XCTAssertEqual(shengji.totalCards, 108)
        XCTAssertEqual(shengji.sourceOrigin, .standardExtension)
        XCTAssertTrue(shengji.specialRules.hasTrumpSuit)
    }

    func testMigratedROIPresetsBoundsAndMajorPlatforms() throws {
        let catalog = try GameCatalogStore.loadDefault(useCache: false)

        let customCount = catalog.roiPresets.filter(\.hasCustomROI).count
        let zeroCount = catalog.roiPresets.filter { !$0.hasCustomROI }.count
        XCTAssertEqual(customCount, 127)
        XCTAssertEqual(zeroCount, 21)

        for roi in catalog.roiPresets {
            for rect in roi.nonNilROIRects {
                XCTAssertGreaterThanOrEqual(rect.x, 0.0)
                XCTAssertGreaterThanOrEqual(rect.y, 0.0)
                XCTAssertGreaterThan(rect.width, 0.0)
                XCTAssertGreaterThan(rect.height, 0.0)
                XCTAssertLessThanOrEqual(rect.x + rect.width, 1.0001)
                XCTAssertLessThanOrEqual(rect.y + rect.height, 1.0001)
            }
        }

        for query in ["微乐", "JJ", "欢乐", "多乐", "边锋", "哈灵", "闲逸", "陕麻圈", "捉老麻子"] {
            XCTAssertFalse(catalog.searchPlatforms(query: query).isEmpty, "平台检索 \(query) 不应为空")
        }

        let weileROIs = catalog.roiPresets(forPlatformId: "weile")
        XCTAssertEqual(weileROIs.count, 7)

        let weile3p = try XCTUnwrap(weileROIs.first { $0.legacyTypeId == 0 })
        let bridged = try XCTUnwrap(weile3p.toPlatformROIProfile(preset: .weileMiniProgram))
        XCTAssertGreaterThan(bridged.handArea.width, 0.5)
        XCTAssertLessThan(bridged.leftSeatMaxXRatio, bridged.rightSeatMinXRatio)
    }

    func testExistingPlatformROIProfilesUnchanged() {
        let legacy = PlatformROIProfile.defaultProfile(for: .weileLegacyApp)
        XCTAssertEqual(legacy.resolvedHandRect(), IntRect(x: 80, y: 622, width: 2420, height: 441))
        XCTAssertEqual(legacy.resolvedTableRect(), IntRect(x: 350, y: 195, width: 1870, height: 423))
        XCTAssertEqual(legacy.resolvedSettlementRect(), IntRect(x: 850, y: 30, width: 840, height: 145))
        XCTAssertEqual(legacy.resolvedLeftBadgeRect(), IntRect(x: 305, y: 258, width: 70, height: 98))
        XCTAssertEqual(legacy.resolvedRightBadgeRect(), IntRect(x: 2180, y: 258, width: 70, height: 98))

        let mini = PlatformROIProfile.defaultProfile(for: .weileMiniProgram)
        XCTAssertEqual(mini.handArea.x, 0.035, accuracy: 1e-6)
        XCTAssertEqual(mini.tableArea.x, 0.130, accuracy: 1e-6)
        XCTAssertEqual(mini.leftSeatMaxXRatio, 0.365, accuracy: 1e-6)
        XCTAssertEqual(mini.rightSeatMinXRatio, 0.635, accuracy: 1e-6)
    }
}
