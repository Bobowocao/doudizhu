//
// AutoFramePipeline.swift
// DoudizhuCounterCore (Alpha v0.4.0 - Round lifecycle isolation, self-healing hand sync & full per-frame diagnostics)
//
import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum CaptureSourceKind: String, Codable, Sendable {
    case replayKitBroadcast = "ReplayKit 连续录屏"
    case appIntent = "快捷指令无痕识图"
    case backgroundPhotoObserver = "后台系统截屏自动捕获"
    case shortcutsBackTap = "快捷指令 / 背部轻点"
    case offlineMultiFrameReplay = "离线多图复盘自动链路"
    case logicSimulationOnly = "纯逻辑模拟测试（非真实识图）"
    case manualScreenshotFallback = "相册手动导入"

    var traceSourceCode: String {
        switch self {
        case .replayKitBroadcast:
            return "replaykit"
        case .appIntent, .shortcutsBackTap:
            return "app_intent"
        case .backgroundPhotoObserver:
            return "photo_observer"
        case .offlineMultiFrameReplay, .manualScreenshotFallback:
            return "picker"
        case .logicSimulationOnly:
            return "simulation"
        }
    }
}

enum AutoFrameDecision: String, Codable, Sendable {
    case acceptedAutoRegistered = "自动登记成功"
    case duplicateSkipped = "重复帧已跳过"
    case pausedSkipped = "已暂停处理（未改牌库）"
    case anomalyRejected = "异常/低置信帧已拦截（未污染牌库）"
    case manualReviewRequired = "需人工确认出牌座位"
    case externalFailure = "输入/解码失败"
    case autoResetUndone = "已撤销自动重置"
    case autoDeductionApplied = "唯一解自动补扣"
    case autoDeductionUndone = "已撤销自动推算"
}

struct AutoResetUndoSnapshot: Codable, Sendable {
    let trackerSnapshot: GameTrackerSnapshot
    let roundHistory: [RoundArchiveEntry]
    let previousReport: ScreenshotRecognitionReport?
    let activeFingerprintBySeatRaw: [String: String]
    let seqCounter: Int
    let triggeredAt: Date
    let triggerRule: AutoResetRule
    let triggerDetail: String
    let previousRoundSequence: Int
    var ledgerSnapshot: AtomicCardLedgerSnapshot? = nil
    var landlordSeat: LandlordSeat? = nil
    var landlordLockSource: LandlordLockSource? = nil
    var exclusionMysteries: [PendingMissingPlay]? = nil
    var exclusionLastLeft: Int? = nil
    var exclusionLastRight: Int? = nil
    var exclusionMinLeft: Int? = nil
    var exclusionMinRight: Int? = nil
    var exclusionRecLeft: Int? = nil
    var exclusionRecRight: Int? = nil
    var lockedPublicKitty: [CardRank]? = nil
    var publicKittyLockSource: PublicKittySource? = nil
}

struct FrameDiagnosticRecord: Identifiable, Codable, Sendable {
    let id: UUID
    let receivedAt: Date
    let roundSequence: Int
    let roundId: String
    let sourceLabel: String
    let sourceKind: CaptureSourceKind
    let sourceCode: String
    let imageSize: String
    let recognizedHandSummary: String
    let recognizedTableSummary: String
    let minConfidence: Double?
    let minMargin: Double?
    let beforeFiveViews: String
    let afterFiveViews: String
    let dedupStatus: String
    let dedupBlocked: Bool
    let autoResetTriggered: Bool
    let autoResetRule: String?
    let remainingTotalAfter: Int
    let decision: AutoFrameDecision
    let failureOrRejectionReason: String?
    let pipRefreshed: Bool
    let pipModeLabel: String
    let pipError: String?
    let opponentCountsSummary: String?
    let reconciliationDelta: Int?
    let activeMysteriesCount: Int
    let exclusionRuleHits: [String]
    let autoDeducedPlay: String?
    let conflictReason: String?
    let decodeMs: Double
    let recognizeMs: Double
    let stateUpdateMs: Double
    let pipRefreshMs: Double
    let totalMs: Double
    var landlordSeatRaw: String? = nil
    var selfRoleRaw: String? = nil
    var landlordLockSourceRaw: String? = nil
    var isFormalStageLatched: Bool? = nil
    var ledgerLocked: Bool? = nil
    var bookUnknownTotal: Int? = nil
    var screenOpponentTotal: Int? = nil
    var renderedAlertText: String? = nil
    var publicKittySummary: String? = nil
    var landlordGuaranteedKittySummary: String? = nil
    var selfHandCountAfter: Int? = nil
    var leftCountObserved: Int? = nil
    var rightCountObserved: Int? = nil
    var turnStateHitFeatures: [String]? = nil
    var isSelfActionTurn: Bool? = nil
    var isFreeLeadTurn: Bool? = nil
    var autoResetReasonDetail: String? = nil
    var selfHandCardsText: String? = nil
    var seatTableSummary: String? = nil
    var deductionActionsSummary: String? = nil
    var reconciliationStatusLabel: String? = nil
    var modelRoleUsed: String? = nil
    var douZeroAudit: DouZeroDecisionAudit? = nil
    var outputModeLabel: String? = nil
    var voiceStatusSummary: String? = nil
    var pipStatusOverride: String? = nil
    var visionSourceTag: String? = nil
}

struct AutoFrameOutcome: Sendable {
    let decision: AutoFrameDecision
    let sourceKind: CaptureSourceKind
    let summary: String
    let report: ScreenshotRecognitionReport
    let comparison: FrameComparisonResult
    let didMutateTracker: Bool
    let diagnostic: FrameDiagnosticRecord
    var shouldRefreshPiP: Bool = false
    var didTriggerVoiceEvaluation: Bool = false
}

struct SimulatedReplayFrame: Sendable {
    let label: String
    let handRanks: [CardRank?]
    let tableStatus: String
    let tableCards: [CardRank]
    let actorHint: PlayerSeat?
    let tableFingerprint: String?
    let isCorrupted: Bool
}

@MainActor
final class AutoFramePipeline: ObservableObject {
    static let platformLimitationNotice =
        "iOS 官方跨应用帧采集仅 ReplayKit 支持（Broadcast Extension 内存上限 50MB）；微信微乐斗地主公平保护机制会拦截系统录屏，本项目如实登记该平台限制，严禁绕过。实盘支持：1) 开启「后台系统截屏自动监听」（画中画保活期间捕获新系统截屏自动入牌）；2) 快捷指令/背部轻点后台入队；3) 相册单图/多图离线复盘。"

    @Published var isAutoRegistrationEnabled: Bool = true
    @Published var isPaused: Bool = false
    @Published private(set) var previousReport: ScreenshotRecognitionReport?
    @Published private(set) var lastOutcome: AutoFrameOutcome?
    @Published private(set) var diagnosticRecords: [FrameDiagnosticRecord] = []
    @Published private(set) var lastProcessingTimeMs: Double = 0
    @Published private(set) var lastDecisionText: String = "全自动管线就绪（每帧均生成诊断记录，零静默丢弃）"
    @Published private(set) var processedFrameCount: Int = 0
    @Published private(set) var autoRegisteredEventCount: Int = 0
    @Published private(set) var lastAutoResetSnapshot: AutoResetUndoSnapshot?
    @Published private(set) var reconciliationSummary: ReconciliationSummary = .empty
    @Published private(set) var lastAutoDeductionSnapshot: AutoDeductionUndoSnapshot?
    @Published private(set) var activeLedger: AtomicCardLedger?
    @Published private(set) var landlordSeat: LandlordSeat = .unknown
    @Published private(set) var landlordLockSource: LandlordLockSource = .none
    @Published private(set) var lifecyclePhase: RoundLifecyclePhase = .idleSettlement
    private var lastRoundBiddingMode: BiddingUIMode = .waitingPreview
    private var lastRoundBiddingAction: String? = nil
    @Published private(set) var lockedPublicKitty: [CardRank] = []
    @Published private(set) var publicKittyLockSource: PublicKittySource? = nil
    @Published private(set) var landlordGuaranteedKitty: [CardRank] = []
    @Published private(set) var isKittyPending: Bool = false
    @Published private(set) var isDouZeroEnabled: Bool = DouZeroPreferencesStore.defaultEnabled
    @Published private(set) var douZeroPlayStyle: DouZeroPlayStyle = DouZeroPreferencesStore.defaultStyle
    @Published private(set) var advisorOutputMode: AdvisorOutputMode = AdvisorOutputModeStore.defaultMode
    @Published private(set) var currentRecommendation: DouZeroRecommendation? = nil
    @Published private(set) var liveSelfHand: [CardRank: Int] = CardRank.emptyCountMap()
    @Published private(set) var lastInferenceMs: Double = 0
    @Published private(set) var gameVariant: GameVariant = .doudizhu
    @Published private(set) var platformPreset: PlatformPreset = .weileLegacyApp
    @Published private(set) var captureChannel: CaptureChannelMode = .shortcuts
    @Published private(set) var appThemeMode: AppThemeMode = .system
    @Published private(set) var isNewRoundHapticEnabled: Bool = true
    @Published private(set) var isSpeakerMuteLockEnabled: Bool = true

    // v2.2.0 全量 31 玩法 & 79 平台数据驱动状态
    let activeCatalog: GameCatalog = GameCatalogStore.loadDefaultOrFallback()
    @Published private(set) var activeCatalogEntry: GameCatalogEntry = GameCatalogStore.classicDoudizhuFallback
    @Published private(set) var selectedPlatformId: String = "weile"
    @Published private(set) var customGameDraft: CustomGameRuleDraft = .default
    @Published private(set) var currentLevelRank: CardRank = .two
    @Published private(set) var lastROIResolutionNote: String = "微乐老版 App 标定 ROI"

    let pureCounter = PureCardCounterEngine()
    private let broadcastBridge = SharedBroadcastBridge()
    var onBroadcastConfigChanged: ((BroadcastSessionConfig) -> Void)?

    var decisionEngine: DouZeroDecisionEngine = DouZeroDecisionEngine()
    var voiceAdvisor: VoiceAdvisorEngine = VoiceAdvisorEngine.shared
    var onRecommendationUpdated: ((DouZeroRecommendation?) -> Void)?
    var onRecommendationUpdatedWithForce: ((DouZeroRecommendation?, Bool) -> Void)?
    private let preferencesDefaults: UserDefaults
    private var asyncInferenceTask: Task<Void, Never>?
    private var inferenceEpoch: UInt64 = 0
    private var lastDecisionContext: (snapshot: DouZeroStateSnapshot, targetToBeat: HandPlay?, isBidding: Bool)? = nil
    private var lastActionTurnFlag: Bool = false
    private var lastFreeLeadFlag: Bool = false
    private var lastCannotBeatFlag: Bool = false
    private var selfTurnSequenceId: Int = 0
    private var lastPresentedRecommendationKey: String? = nil
    private var cachedOpening20Recommendation: (fingerprint: String, recommendation: DouZeroRecommendation)? = nil
    private var inFlightOpening20Fingerprint: String? = nil
    private var lastPrecomputedLeftSeq: Int? = nil
    private var pendingSelfHandHeals: [PendingSelfHandHeal] = []
    private var initialRoundSelfHand: [CardRank: Int] = [:]
    private var confirmedSelfTablePlayedMap: [CardRank: Int] = [:]
    private var pendingCliffDropProbationBySeat: [PlayerSeat: Int] = [:]
    @Published private(set) var roundBaseline: RoundBaselineState = .empty
    private var pendingSteepHandDropCount: Int? = nil
    private var pendingDeferredSelfHandDrop: (cards: [CardRank], cleanFrames: Int)? = nil
    private struct CommittedSeatPlayState: Equatable {
        let sortedCards: [CardRank]
        let expectedRemainingCount: Int?
        var stillVisibleOnTable: Bool
    }

    @Published private(set) var pipRightPlayConfirmationText: String? = nil
    private var lastCommittedTablePlayBySeat: [PlayerSeat: CommittedSeatPlayState] = [:]

    private func isStaleLingeringOpponentPlay(seat: PlayerSeat, cards: [CardRank], currentBadge: Int?) -> Bool {
        guard seat == .left || seat == .right,
              let prev = lastCommittedTablePlayBySeat[seat] else {
            return false
        }
        let sorted = cards.sorted { $0.power > $1.power }
        guard sorted == prev.sortedCards else {
            return false
        }
        if let curr = currentBadge {
            if let expected = prev.expectedRemainingCount {
                return curr >= expected
            }
            let lastValid = (seat == .left) ? exclusionEngine.lastValidLeftCount : exclusionEngine.lastValidRightCount
            guard let lv = lastValid else { return prev.stillVisibleOnTable }
            return curr >= lv
        }
        return prev.stillVisibleOnTable
    }

    var selfPlayerRole: SelfPlayerRole {
        SelfPlayerRole.derived(from: landlordSeat)
    }

    /// 严格仅经典三人斗地主允许挂载 DouZero AI 与语音，其余 30 个玩法统一走纯记牌管线
    var isDouZeroEligible: Bool {
        activeCatalogEntry.isClassicDouZeroDoudizhu
    }

    var isPureCounterActive: Bool {
        !isDouZeroEligible
    }

    /// 当前活跃模式的对手余牌角标快照（用于主 App 满血识图角标差值零漏牌强校验）
    var activeOpponentBadges: (left: Int?, right: Int?) {
        if isPureCounterActive {
            return (pureCounter.leftRemainingCount, pureCounter.rightRemainingCount)
        }
        return (exclusionEngine.lastValidLeftCount, exclusionEngine.lastValidRightCount)
    }

    var activeTopOpponentBadge: Int? {
        isPureCounterActive ? pureCounter.topRemainingCount : nil
    }

    var activeResolvedROI: ResolvedPlatformROI {
        activeCatalog.resolveROI(
            gameId: activeCatalogEntry.id,
            platformId: selectedPlatformId,
            legacyWeilePreset: platformPreset
        )
    }

    var activeROIProfile: PlatformROIProfile {
        activeResolvedROI.profile
    }

    var selectedPlatformShortName: String {
        if selectedPlatformId == "weile" {
            return platformPreset.shortLabel
        }
        let raw = activeCatalog.platform(id: selectedPlatformId)?.displayName ?? selectedPlatformId
        if let paren = raw.firstIndex(of: "（") {
            return String(raw[..<paren])
        }
        return String(raw.prefix(8))
    }

    func activePiPGameContext(tracker: GameTrackerState) -> PiPGameContext {
        let entry = activeCatalogEntry
        let isPure = isPureCounterActive
        let fengRemaining: Int = {
            guard entry.specialRules.hasFengRenPei else { return 0 }
            if isPure {
                return pureCounter.fengRenPeiRemaining
            }
            return min(2, tracker.unknownOutsideHand[currentLevelRank] ?? 0)
        }()
        return PiPGameContext(
            gameId: entry.id,
            gameShortName: entry.shortDisplayTitle,
            platformShortName: selectedPlatformShortName,
            playerCount: entry.playerCount,
            decks: entry.decks,
            totalCards: entry.totalCards,
            displayRanks: activeDisplayRanks,
            allowsAI: isDouZeroEligible,
            hasLevelCard: entry.specialRules.hasLevelCard,
            hasFengRenPei: entry.specialRules.hasFengRenPei,
            hasTrumpSuit: entry.specialRules.hasTrumpSuit,
            currentLevelRank: currentLevelRank,
            fengRenPeiRemaining: fengRemaining,
            undealtReserveCount: entry.undealtReserveCount,
            leftRemainingCount: isPure ? pureCounter.leftRemainingCount : exclusionEngine.lastValidLeftCount,
            topRemainingCount: isPure ? pureCounter.topRemainingCount : nil,
            rightRemainingCount: isPure ? pureCounter.rightRemainingCount : exclusionEngine.lastValidRightCount,
            variant: gameVariant
        )
    }

    var isHardLedgerFuseForAI: Bool {
        // v2.0.1 连根拔除一切账本矛盾熔断拦截，极端异常下自动回退 WP+ResNet 直觉主脑，斗零保持 100% 在线
        false
    }

    /// Read-only state contract reserved for DouZero inference without mutating tracker/ledger state.
    func makeDouZeroStateSnapshot(
        tracker: GameTrackerState,
        isFreeLead: Bool = false,
        fallbackOpponentLastPlay: DouZeroPlayRecord? = nil
    ) -> DouZeroStateSnapshot {
        let effectiveHand = (liveSelfHand.values.reduce(0, +) > 0) ? liveSelfHand : tracker.knownHand
        var handCards: [CardRank] = []
        for rank in CardRank.allCases {
            let c = effectiveHand[rank] ?? 0
            if c > 0 {
                handCards.append(contentsOf: repeatElement(rank, count: c))
            }
        }
        let effectiveKitty: [CardRank] = !lockedPublicKitty.isEmpty
            ? lockedPublicKitty
            : tracker.publicKitty
        let ledgerClean = (reconciliationSummary.alertLevel == .normal)
            && exclusionEngine.activeMysteries.isEmpty
            && (reconciliationSummary.conflictReason == nil)
        let hasConflict = (reconciliationSummary.conflictReason != nil)
            || (reconciliationSummary.alertLevel == .conflictAlert)
            || (reconciliationSummary.alertLevel == .overDeductWarning)
        let effectiveDelta: Int? = (reconciliationSummary.alertLevel == .normal && exclusionEngine.activeMysteries.isEmpty)
            ? nil
            : reconciliationSummary.delta

        let needsFallbackLastMove = !isFreeLead
            && (tracker.lastValidPlay == nil || tracker.lastValidPlay?.seat == .selfSeat)
        let resolvedLastValidPlay: DouZeroPlayRecord? = {
            if isFreeLead { return nil }
            if needsFallbackLastMove, let fallback = fallbackOpponentLastPlay {
                return fallback
            }
            return tracker.lastValidPlay
        }()
        var resolvedPlayHistory = tracker.playHistory
        if needsFallbackLastMove, let fallback = fallbackOpponentLastPlay {
            let alreadyLast = resolvedPlayHistory.last.map {
                $0.seat == fallback.seat && $0.cards == fallback.cards
            } ?? false
            if !alreadyLast {
                resolvedPlayHistory.append(fallback)
            }
        }

        return DouZeroStateSnapshot(
            roundSequence: tracker.roundSequence,
            roundId: tracker.roundId,
            selfHand: effectiveHand,
            selfHandCards: handCards,
            landlordSeat: landlordSeat,
            selfRole: selfPlayerRole,
            publicKittyCards: effectiveKitty,
            landlordGuaranteedKitty: landlordGuaranteedKitty,
            unknownOutsideHand: tracker.unknownOutsideHand,
            leftRemainingCount: exclusionEngine.lastValidLeftCount ?? activeLedger?.leftCount,
            rightRemainingCount: exclusionEngine.lastValidRightCount ?? activeLedger?.rightCount,
            playHistory: resolvedPlayHistory,
            lastValidPlay: resolvedLastValidPlay,
            isLedgerClean: ledgerClean,
            reconciliationDelta: effectiveDelta,
            hasLedgerConflict: hasConflict,
            ledgerAlertText: reconciliationSummary.pipAlertText,
            isFreeLead: isFreeLead
        )
    }

    static let defaultAppIntentThrottleIntervalSeconds: TimeInterval = 1.8
    static let emptySettlementConfirmIntervalSeconds: TimeInterval = 2.5

    var appIntentMinIntervalSeconds: TimeInterval
    private var lastAcceptedAppIntentTimestamp: Date? = nil
    private var pendingEmptySettlementFirstAt: Date? = nil
    private var pendingEmptySettlementCount: Int = 0

    let exclusionEngine = MissingPlayExclusionEngine()
    var pipErrorProvider: (() -> String?)?
    var pipStatusTextProvider: (() -> String?)?
    private let traceLogURL: URL?
    private let onSessionResetClear: (() -> Void)?
    private var seqCounter: Int = 0
    private var activeFingerprintBySeat: [PlayerSeat: String] = [:]

    static let legacyPauseUserDefaultsKeys = [
        "isProcessingPaused",
        "pipeline.isPaused",
        "processing.paused",
        "isPaused",
        "autoFramePipeline.isPaused",
    ]

    init(
        traceLogURL: URL? = DecisionTraceLogger.traceFileURL,
        onSessionResetClear: (() -> Void)? = nil,
        preferencesDefaults: UserDefaults = .standard,
        voiceAdvisor: VoiceAdvisorEngine? = nil,
        appIntentMinIntervalSeconds: TimeInterval = 0.0
    ) {
        self.traceLogURL = traceLogURL
        self.onSessionResetClear = onSessionResetClear ?? (traceLogURL != nil ? { SessionPersistence.clear() } : nil)
        self.preferencesDefaults = preferencesDefaults
        self.voiceAdvisor = voiceAdvisor ?? VoiceAdvisorEngine.shared
        self.appIntentMinIntervalSeconds = appIntentMinIntervalSeconds
        self.isDouZeroEnabled = DouZeroPreferencesStore.loadEnabled(from: preferencesDefaults)
        self.douZeroPlayStyle = DouZeroPreferencesStore.loadUserSelectableStyle(from: preferencesDefaults)
        self.advisorOutputMode = AdvisorOutputModeStore.load(from: preferencesDefaults)
        let savedVariant = AppPreferencesStore.loadVariant(from: preferencesDefaults)
        let savedPlatformPreset = AppPreferencesStore.loadPlatform(from: preferencesDefaults)
        let savedCustomDraft = GameCatalogPreferencesStore.loadCustomDraft(from: preferencesDefaults)
        let savedGameId = GameCatalogPreferencesStore.loadSelectedGameId(from: preferencesDefaults)
        let savedPlatformId = GameCatalogPreferencesStore.loadSelectedPlatformId(from: preferencesDefaults)
        let savedLevelRank = GameCatalogPreferencesStore.loadLevelRank(from: preferencesDefaults)

        self.customGameDraft = savedCustomDraft
        self.currentLevelRank = savedLevelRank
        self.selectedPlatformId = (activeCatalog.platform(id: savedPlatformId) != nil) ? savedPlatformId : "weile"
        self.platformPreset = savedPlatformPreset

        let resolvedEntry: GameCatalogEntry = {
            if savedGameId == "free_custom" {
                return savedCustomDraft.toCatalogEntry()
            }
            return activeCatalog.game(id: savedGameId)
                ?? activeCatalog.game(for: savedVariant)
                ?? GameCatalogStore.classicDoudizhuFallback
        }()
        self.activeCatalogEntry = resolvedEntry
        self.gameVariant = resolvedEntry.builtInVariant ?? .wakeng
        self.captureChannel = AppPreferencesStore.loadCaptureChannel(from: preferencesDefaults)
        self.appThemeMode = AppPreferencesStore.loadThemeMode(from: preferencesDefaults)
        self.isNewRoundHapticEnabled = AppPreferencesStore.loadNewRoundHapticEnabled(from: preferencesDefaults)
        let muteLock = AppPreferencesStore.loadSpeakerMuteLockEnabled(from: preferencesDefaults)
        self.isSpeakerMuteLockEnabled = muteLock
        self.voiceAdvisor.setSpeakerMuteLockEnabled(muteLock)
        self.pureCounter.setLevelRank(savedLevelRank)
        if !resolvedEntry.isClassicDouZeroDoudizhu {
            self.pureCounter.switchCatalogEntry(resolvedEntry)
        }
        self.pureCounter.onRoundDidReset = { [weak self] in
            self?.triggerNewRoundHapticIfNeeded()
        }
        self.lastROIResolutionNote = activeResolvedROI.diagnosticSummary
        clearLegacyPersistedPauseFlags()
    }

    static func recommendationIdentityKey(_ rec: DouZeroRecommendation?) -> String? {
        guard let rec, rec.kind != .waitingTurn else { return nil }
        let cards = rec.recommendedCards.map(\.rawValue).joined(separator: ",")
        return "\(rec.kind.rawValue):\(rec.primaryLabel):\(cards):\(rec.isGuaranteedWin):\(rec.winPercentInt)"
    }

    func setAdvisorOutputMode(_ mode: AdvisorOutputMode) {
        advisorOutputMode = AdvisorOutputModeStore.save(mode, to: preferencesDefaults)
        if !mode.allowsVoice {
            voiceAdvisor.stopSpeakingImmediately()
        } else {
            voiceAdvisor.refreshRouteStatus()
        }
    }

    func waitForPendingInferenceForTesting() async {
        await asyncInferenceTask?.value
    }

    func setDouZeroEnabled(_ enabled: Bool) {
        isDouZeroEnabled = DouZeroPreferencesStore.saveEnabled(enabled, to: preferencesDefaults)
        if !enabled {
            cancelPendingInferenceAndClearRecommendation()
            return
        }
        if let ctx = lastDecisionContext {
            let token = "\(ctx.snapshot.roundId):seq\(ctx.snapshot.playHistory.last?.seq ?? 0):turn\(selfTurnSequenceId)"
            launchAsyncInference(snapshot: ctx.snapshot, targetToBeat: ctx.targetToBeat, isBidding: ctx.isBidding, turnToken: token)
        }
    }

    func setDouZeroPlayStyle(_ style: DouZeroPlayStyle) {
        douZeroPlayStyle = DouZeroPreferencesStore.saveStyle(style, to: preferencesDefaults)
        cachedOpening20Recommendation = nil
        inFlightOpening20Fingerprint = nil
        lastPrecomputedLeftSeq = nil
        guard isDouZeroEnabled else { return }
        if let ctx = lastDecisionContext {
            let token = "\(ctx.snapshot.roundId):seq\(ctx.snapshot.playHistory.last?.seq ?? 0):turn\(selfTurnSequenceId)"
            launchAsyncInference(snapshot: ctx.snapshot, targetToBeat: ctx.targetToBeat, isBidding: ctx.isBidding, turnToken: token)
        }
    }

    func computeRecommendationImmediately(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        isBidding: Bool
    ) -> DouZeroRecommendation? {
        let safety = snapshot.ledgerSafetyState
        guard isDouZeroEnabled, safety.allowsRecommendation else {
            return nil
        }
        if isBidding {
            return decisionEngine.recommendBidding(
                selfHand: snapshot.selfHand,
                style: douZeroPlayStyle,
                missingWarningCount: safety.mildMissingCount
            )
        }
        return decisionEngine.recommendPlay(snapshot: snapshot, targetToBeat: targetToBeat, style: douZeroPlayStyle)
    }

    private func cancelPendingInferenceAndClearRecommendation() {
        inferenceEpoch &+= 1
        asyncInferenceTask?.cancel()
        asyncInferenceTask = nil
        inFlightOpening20Fingerprint = nil
        lastPrecomputedLeftSeq = nil
        if currentRecommendation != nil {
            currentRecommendation = nil
            lastPresentedRecommendationKey = nil
            onRecommendationUpdated?(nil)
            onRecommendationUpdatedWithForce?(nil, false)
        }
    }

    /// 只撤销在途推理（防止非我方回合迟到的推荐 / 语音播报），不清空当前画面。
    private func cancelPendingInferenceOnly() {
        guard asyncInferenceTask != nil else { return }
        inferenceEpoch &+= 1
        asyncInferenceTask?.cancel()
        asyncInferenceTask = nil
        inFlightOpening20Fingerprint = nil
    }

    private func launchAsyncInference(
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        isBidding: Bool,
        triggerRecordId: UUID? = nil,
        turnToken: String? = nil,
        forceNotify: Bool = false,
        opening20FingerprintToCache: String? = nil,
        biddingUI: BiddingUIMode = .grabMode,
        allowVoiceBroadcast: Bool = true
    ) {
        guard isDouZeroEnabled, snapshot.ledgerSafetyState.allowsRecommendation else {
            cancelPendingInferenceAndClearRecommendation()
            return
        }
        inferenceEpoch &+= 1
        let myEpoch = inferenceEpoch
        let engine = decisionEngine
        let style = douZeroPlayStyle
        let effectiveTurnToken = turnToken ?? "\(snapshot.roundId):seq\(snapshot.playHistory.last?.seq ?? 0):turn\(selfTurnSequenceId)"
        asyncInferenceTask?.cancel()
        asyncInferenceTask = Task { [weak self] in
            let (rec, elapsedMs) = await engine.recommendAsync(
                snapshot: snapshot,
                targetToBeat: targetToBeat,
                isBidding: isBidding,
                style: style,
                biddingUI: biddingUI
            )
            guard !Task.isCancelled, let self else { return }
            guard self.inferenceEpoch == myEpoch, self.isDouZeroEnabled else { return }
            self.lastInferenceMs = elapsedMs
            if let fp = opening20FingerprintToCache {
                self.inFlightOpening20Fingerprint = nil
                if let rec {
                    self.cachedOpening20Recommendation = (fp, rec)
                }
            }
            if isBidding, let rec {
                self.lastRoundBiddingAction = rec.primaryLabel
            }

            let modeLabel = self.advisorOutputMode.rawValue
            let speechOutcome: VoiceSpeechOutcome = allowVoiceBroadcast
                ? self.voiceAdvisor.handleRecommendation(
                    rec,
                    turnToken: effectiveTurnToken,
                    mode: self.advisorOutputMode
                )
                : .skippedVisualOnly
            let voiceSummary = speechOutcome.logSummary

            if var audit = rec?.decisionAudit, let fid = triggerRecordId {
                audit.elapsedMs = elapsedMs
                self.attachDouZeroAudit(
                    audit,
                    toFrameId: fid,
                    outputModeLabel: modeLabel,
                    voiceStatusSummary: voiceSummary
                )
            } else if let fid = triggerRecordId {
                if let idx = self.diagnosticRecords.firstIndex(where: { $0.id == fid }) {
                    self.diagnosticRecords[idx].outputModeLabel = modeLabel
                    self.diagnosticRecords[idx].voiceStatusSummary = voiceSummary
                }
            }

            let nextKey = Self.recommendationIdentityKey(rec)
            if rec != nil {
                self.pipRightPlayConfirmationText = nil
            }
            let shouldPushUpdate = (self.currentRecommendation != rec)
                || forceNotify
                || (nextKey != self.lastPresentedRecommendationKey)
            if shouldPushUpdate {
                self.currentRecommendation = rec
                self.lastPresentedRecommendationKey = nextKey
                self.onRecommendationUpdated?(rec)
                self.onRecommendationUpdatedWithForce?(rec, forceNotify)
            }
        }
    }

    private func attachDouZeroAudit(
        _ audit: DouZeroDecisionAudit,
        toFrameId frameId: UUID,
        outputModeLabel: String? = nil,
        voiceStatusSummary: String? = nil
    ) {
        if let idx = diagnosticRecords.firstIndex(where: { $0.id == frameId }) {
            diagnosticRecords[idx].douZeroAudit = audit
            if let outputModeLabel { diagnosticRecords[idx].outputModeLabel = outputModeLabel }
            if let voiceStatusSummary { diagnosticRecords[idx].voiceStatusSummary = voiceStatusSummary }
        }
        if let traceLogURL {
            DecisionTraceLogger.updateDouZeroAudit(
                recordId: frameId,
                audit: audit,
                outputModeLabel: outputModeLabel,
                voiceStatusSummary: voiceStatusSummary,
                to: traceLogURL
            )
        }
    }

    func clearComparisonHistoryCache() {
        previousReport = nil
        activeFingerprintBySeat.removeAll()
        lastCommittedTablePlayBySeat.removeAll()
    }

    func resetPipelineHistory() {
        clearLegacyPersistedPauseFlags()
        clearComparisonHistoryCache()
        exclusionEngine.resetForNewRound()
        activeLedger = nil
        landlordSeat = .unknown
        landlordLockSource = .none
        lifecyclePhase = .idleSettlement
        lockedPublicKitty = []
        publicKittyLockSource = nil
        landlordGuaranteedKitty = []
        isKittyPending = false
        liveSelfHand = CardRank.emptyCountMap()
        lastActionTurnFlag = false
        lastFreeLeadFlag = false
        lastCannotBeatFlag = false
        selfTurnSequenceId = 0
        lastPresentedRecommendationKey = nil
        cachedOpening20Recommendation = nil
        inFlightOpening20Fingerprint = nil
        pipRightPlayConfirmationText = nil
        lastPrecomputedLeftSeq = nil
        pendingSelfHandHeals.removeAll()
        initialRoundSelfHand.removeAll()
        confirmedSelfTablePlayedMap.removeAll()
        pendingCliffDropProbationBySeat.removeAll()
        voiceAdvisor.resetTurnMemory()
        roundBaseline = .empty
        pendingSteepHandDropCount = nil
        pendingDeferredSelfHandDrop = nil
        pendingEmptySettlementFirstAt = nil
        pendingEmptySettlementCount = 0
        pipRightPlayConfirmationText = nil
        lastDecisionContext = nil
        cancelPendingInferenceAndClearRecommendation()
        reconciliationSummary = .empty
        lastAutoDeductionSnapshot = nil
        lastOutcome = nil
        lastAutoResetSnapshot = nil
        lastProcessingTimeMs = 0
        seqCounter = 0
        lastDecisionText = "管线已重置，等待新一局输入"
    }

    func makePipelineRuntimeSnapshot() -> PipelineRuntimeSnapshot {
        PipelineRuntimeSnapshot(
            liveSelfHand: RoundBaselineState.encodeHandMap(liveSelfHand),
            landlordSeat: landlordSeat,
            landlordLockSource: landlordLockSource,
            lockedPublicKitty: lockedPublicKitty,
            publicKittyLockSource: publicKittyLockSource,
            landlordGuaranteedKitty: landlordGuaranteedKitty,
            isKittyPending: isKittyPending,
            ledgerSnapshot: activeLedger?.makeSnapshot(),
            exclusionLastValidLeft: exclusionEngine.lastValidLeftCount,
            exclusionLastValidRight: exclusionEngine.lastValidRightCount,
            exclusionMinLeft: exclusionEngine.minObservedLeftCount,
            exclusionMinRight: exclusionEngine.minObservedRightCount,
            exclusionFormalLatched: exclusionEngine.isFormalStageLatched,
            exclusionMysteries: exclusionEngine.mysteries,
            exclusionRecLeft: exclusionEngine.recordedLeftPlaysCount,
            exclusionRecRight: exclusionEngine.recordedRightPlaysCount,
            baseline: roundBaseline,
            lastRecommendation: currentRecommendation,
            pendingSelfHandHeals: pendingSelfHandHeals
        )
    }

    func makeCombinedSnapshot(tracker: GameTrackerState) -> GameTrackerSnapshot {
        var snap = tracker.makeSnapshot()
        snap.pipelineState = makePipelineRuntimeSnapshot()
        return snap
    }

    func restorePipelineRuntimeState(from runtime: PipelineRuntimeSnapshot?, tracker: GameTrackerState) {
        clearLegacyPersistedPauseFlags()
        clearComparisonHistoryCache()
        pendingSteepHandDropCount = nil
        pendingDeferredSelfHandDrop = nil
        guard let runtime else {
            // Legacy snapshot fallback: keep valid tracker counts without triggering a reset.
            landlordSeat = {
                switch tracker.landlord {
                case .selfSeat: return .selfPlayer
                case .left: return .leftOpponent
                case .right: return .rightOpponent
                case .top, nil: return .unknown
                }
            }()
            landlordLockSource = .none
            lockedPublicKitty = tracker.publicKitty
            publicKittyLockSource = nil
            landlordGuaranteedKitty = []
            isKittyPending = (tracker.phase == .kittyPending)
            liveSelfHand = tracker.knownHand
            roundBaseline = tracker.hasSelfHand
                ? RoundBaselineState(
                    validSelfHand: RoundBaselineState.encodeHandMap(tracker.knownHand),
                    validSelfCount: tracker.knownHandTotal,
                    validLeftCount: nil,
                    validRightCount: nil
                )
                : .empty
            reconciliationSummary = exclusionEngine.buildCurrentSummary(tracker: tracker)
            return
        }

        landlordSeat = runtime.landlordSeat
        landlordLockSource = runtime.landlordLockSource
        lockedPublicKitty = runtime.lockedPublicKitty
        publicKittyLockSource = runtime.publicKittyLockSource
        landlordGuaranteedKitty = runtime.landlordGuaranteedKitty
        isKittyPending = runtime.isKittyPending

        var restoredLive = CardRank.emptyCountMap()
        for (raw, c) in runtime.liveSelfHand where c > 0 {
            if let r = CardRank(rawValue: raw) {
                restoredLive[r] = c
            }
        }
        liveSelfHand = restoredLive.values.reduce(0, +) > 0 ? restoredLive : tracker.knownHand

        if let ledgerSnap = runtime.ledgerSnapshot {
            activeLedger = AtomicCardLedger(snapshot: ledgerSnap)
        } else {
            activeLedger = nil
        }

        exclusionEngine.restore(
            mysteries: runtime.exclusionMysteries,
            lastValidLeftCount: runtime.exclusionLastValidLeft,
            lastValidRightCount: runtime.exclusionLastValidRight,
            minObservedLeftCount: runtime.exclusionMinLeft,
            minObservedRightCount: runtime.exclusionMinRight,
            recordedLeftPlaysCount: runtime.exclusionRecLeft,
            recordedRightPlaysCount: runtime.exclusionRecRight,
            markUniquePendingAsOpaque: false,
            clearUndo: true
        )
        reconciliationSummary = exclusionEngine.buildCurrentSummary(tracker: tracker)
        if let savedBaseline = runtime.baseline, savedBaseline.hasAnyBaseline {
            roundBaseline = savedBaseline
        } else if tracker.hasSelfHand {
            roundBaseline = RoundBaselineState(
                validSelfHand: RoundBaselineState.encodeHandMap(tracker.knownHand),
                validSelfCount: tracker.knownHandTotal,
                validLeftCount: runtime.exclusionLastValidLeft,
                validRightCount: runtime.exclusionLastValidRight
            )
        } else {
            roundBaseline = .empty
        }
        let recHand = liveSelfHand.values.reduce(0, +) > 0 ? liveSelfHand : tracker.knownHand
        if isDouZeroEnabled,
           let rec = runtime.lastRecommendation,
           DouZeroDecisionEngine.isRecommendationStillValid(rec, forHand: recHand) {
            currentRecommendation = rec
        } else {
            currentRecommendation = nil
        }
        pendingSelfHandHeals = (runtime.pendingSelfHandHeals ?? []).filter { $0.roundId == tracker.roundId }
        confirmedSelfTablePlayedMap = CardRank.emptyCountMap()
        if let savedBaseline = runtime.baseline, !savedBaseline.validSelfHand.isEmpty {
            initialRoundSelfHand = savedBaseline.decodedSelfHandMap()
        } else if tracker.hasSelfHand {
            initialRoundSelfHand = tracker.knownHand
        } else {
            initialRoundSelfHand.removeAll()
        }
        pendingCliffDropProbationBySeat.removeAll()
    }

    private func performAtomicNewRoundReset(
        tracker: GameTrackerState,
        rule: AutoResetRule,
        detail: String
    ) {
        _ = detail
        if tracker.knownHandTotal > 0 || tracker.playedCardsTotal > 0 || !tracker.playHistory.isEmpty {
            let initialHandSnapshot = !initialRoundSelfHand.isEmpty ? initialRoundSelfHand : tracker.knownHand
            let archived = CompactArchivedRound.build(
                roundId: tracker.roundId,
                biddingMode: lastRoundBiddingMode,
                biddingAction: lastRoundBiddingAction ?? (currentRecommendation?.kind == .bidding ? currentRecommendation?.primaryLabel : nil),
                landlordSeat: landlordSeat,
                initialHand: initialHandSnapshot,
                playHistory: tracker.playHistory,
                finalDelta: reconciliationSummary.delta,
                outcome: detail.isEmpty ? rule.rawValue : detail
            )
            CompactGameArchiveStore.shared.appendAsync(archived)
        }
        tracker.startNewRound(archiveReason: "自动重置：\(rule.rawValue)")
        clearComparisonHistoryCache()
        exclusionEngine.resetForNewRound()
        activeLedger = nil
        landlordSeat = .unknown
        landlordLockSource = .none
        lifecyclePhase = .idleSettlement
        lastRoundBiddingMode = .waitingPreview
        lastRoundBiddingAction = nil
        lockedPublicKitty = []
        publicKittyLockSource = nil
        landlordGuaranteedKitty = []
        isKittyPending = false
        liveSelfHand = CardRank.emptyCountMap()
        lastActionTurnFlag = false
        lastFreeLeadFlag = false
        lastCannotBeatFlag = false
        selfTurnSequenceId = 0
        lastPresentedRecommendationKey = nil
        cachedOpening20Recommendation = nil
        inFlightOpening20Fingerprint = nil
        pipRightPlayConfirmationText = nil
        lastPrecomputedLeftSeq = nil
        pendingSelfHandHeals.removeAll()
        initialRoundSelfHand.removeAll()
        confirmedSelfTablePlayedMap.removeAll()
        pendingCliffDropProbationBySeat.removeAll()
        voiceAdvisor.resetTurnMemory()
        roundBaseline = .empty
        pendingSteepHandDropCount = nil
        pendingDeferredSelfHandDrop = nil
        pendingEmptySettlementFirstAt = nil
        pendingEmptySettlementCount = 0
        pipRightPlayConfirmationText = nil
        lastDecisionContext = nil
        cancelPendingInferenceAndClearRecommendation()
        reconciliationSummary = .empty
        lastAutoDeductionSnapshot = nil
        onSessionResetClear?()
    }

    private func syncOrInitializeLedgerIfNeeded(
        tracker: GameTrackerState,
        report: ScreenshotRecognitionReport,
        forceRelock: Bool = false
    ) {
        guard tracker.playedCardsTotal == 0 else { return }
        let myVec = CardRank.allCases.map { tracker.knownHand[$0] ?? 0 }
        if tracker.knownHandTotal == 20 {
            if activeLedger == nil || forceRelock || activeLedger?.myRole == .peasant {
                activeLedger = try? AtomicCardLedger(
                    myInitialHand: myVec,
                    myRole: .landlord,
                    leftInitCount: 17,
                    rightInitCount: 17,
                    bottom3: nil
                )
            }
        } else if tracker.knownHandTotal == 17, activeLedger == nil || forceRelock {
            if let cL = report.leftRemainingCount,
               let cR = report.rightRemainingCount,
               cL + cR == 37,
               (cL == 20 && cR == 17) || (cL == 17 && cR == 20) {
                let b3: [Int]? = tracker.publicKitty.count == 3
                    ? AtomicCardAlgebra.vecFromRanks(tracker.publicKitty)
                    : nil
                activeLedger = try? AtomicCardLedger(
                    myInitialHand: myVec,
                    myRole: .peasant,
                    leftInitCount: cL,
                    rightInitCount: cR,
                    bottom3: b3
                )
            }
        }
    }

    func clearDiagnostics() {
        diagnosticRecords.removeAll()
        if let traceLogURL {
            DecisionTraceLogger.clear(at: traceLogURL)
        }
    }

    func clearLegacyPersistedPauseFlags() {
        for key in Self.legacyPauseUserDefaultsKeys {
            preferencesDefaults.removeObject(forKey: key)
        }
        isPaused = false
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        lastDecisionText = paused ? "自动识牌记牌已暂停（已保持当前牌库）" : "自动识牌记牌已恢复"
    }

    func recordPiPHiddenBackgroundNotice(tracker: GameTrackerState, receivedAt: Date = Date()) {
        let snap = tracker.fiveViewSnapshotText
        let rec = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: receivedAt,
            roundSequence: tracker.roundSequence,
            roundId: tracker.roundId,
            sourceLabel: "画中画显隐切换",
            sourceKind: .appIntent,
            sourceCode: "pip_hide_intent",
            imageSize: "-",
            recognizedHandSummary: "\(tracker.knownHandTotal)张",
            recognizedTableSummary: "无变化",
            minConfidence: nil,
            minMargin: nil,
            beforeFiveViews: snap,
            afterFiveViews: snap,
            dedupStatus: "后台纯听保持",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: tracker.activeTotalRemaining,
            decision: .duplicateSkipped,
            failureOrRejectionReason: nil,
            pipRefreshed: false,
            pipModeLabel: tracker.viewMode.shortBadge,
            pipError: pipErrorProvider?(),
            opponentCountsSummary: nil,
            reconciliationDelta: reconciliationSummary.isFormalPlayStage ? reconciliationSummary.delta : nil,
            activeMysteriesCount: reconciliationSummary.activeMysteriesCount,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: reconciliationSummary.conflictReason,
            decodeMs: 0,
            recognizeMs: 0,
            stateUpdateMs: 0,
            pipRefreshMs: 0,
            totalMs: 0,
            landlordSeatRaw: landlordSeat.displayTitle,
            selfRoleRaw: selfPlayerRole.rawValue,
            landlordLockSourceRaw: landlordLockSource.rawValue,
            isFormalStageLatched: exclusionEngine.isFormalStageLatched,
            ledgerLocked: (activeLedger != nil),
            bookUnknownTotal: tracker.unknownOutsideHandTotal,
            screenOpponentTotal: nil,
            renderedAlertText: reconciliationSummary.pipAlertText,
            selfHandCountAfter: tracker.knownHandTotal,
            modelRoleUsed: DouZeroModelRole.from(selfRole: selfPlayerRole).fileRoleName,
            outputModeLabel: advisorOutputMode.rawValue,
            voiceStatusSummary: voiceAdvisor.lastVoiceStatusText,
            pipStatusOverride: "已彻底关闭(后台纯听模式运行中)"
        )
        appendDiagnostic(rec)
    }

    @discardableResult
    func undoLastAutoReset(
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) -> Bool {
        guard let undo = lastAutoResetSnapshot else { return false }
        let t0 = CFAbsoluteTimeGetCurrent()
        let beforeSnap = tracker.fiveViewSnapshotText

        guard tracker.restoreExactRoundState(from: undo.trackerSnapshot, roundHistory: undo.roundHistory) else {
            return false
        }
        previousReport = undo.previousReport
        activeFingerprintBySeat.removeAll()
        lastCommittedTablePlayBySeat.removeAll()
        pendingDeferredSelfHandDrop = nil
        for (rawSeat, fp) in undo.activeFingerprintBySeatRaw {
            if let seat = PlayerSeat(rawValue: rawSeat) {
                activeFingerprintBySeat[seat] = fp
            }
        }
        seqCounter = undo.seqCounter
        activeLedger = undo.ledgerSnapshot.map { AtomicCardLedger(snapshot: $0) }
        landlordSeat = undo.landlordSeat ?? LandlordSeat.from(playerSeat: tracker.landlord)
        landlordLockSource = undo.landlordLockSource ?? .none
        lockedPublicKitty = undo.lockedPublicKitty ?? tracker.publicKitty
        publicKittyLockSource = undo.publicKittyLockSource
        if let prevMysteries = undo.exclusionMysteries {
            exclusionEngine.restore(
                mysteries: prevMysteries,
                lastValidLeftCount: undo.exclusionLastLeft,
                lastValidRightCount: undo.exclusionLastRight,
                minObservedLeftCount: undo.exclusionMinLeft,
                minObservedRightCount: undo.exclusionMinRight,
                recordedLeftPlaysCount: undo.exclusionRecLeft,
                recordedRightPlaysCount: undo.exclusionRecRight,
                markUniquePendingAsOpaque: false,
                clearUndo: false
            )
            reconciliationSummary = exclusionEngine.buildCurrentSummary(tracker: tracker)
        landlordGuaranteedKitty = reconciliationSummary.landlordGuaranteedKitty
            landlordGuaranteedKitty = reconciliationSummary.landlordGuaranteedKitty
        }
        lastAutoResetSnapshot = nil

        var pipOk = false
        var pipMs = 0.0
        if let cb = onStateChanged {
            let res = cb()
            pipOk = res.0
            pipMs = res.1
        }
        let stateMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let rec = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: Date(),
            roundSequence: tracker.roundSequence,
            roundId: tracker.roundId,
            sourceLabel: "撤销自动重置",
            sourceKind: .manualScreenshotFallback,
            sourceCode: "undo_auto_reset",
            imageSize: "-",
            recognizedHandSummary: "恢复第 \(tracker.roundSequence) 局手牌 \(tracker.knownHandTotal) 张",
            recognizedTableSummary: "已恢复上一局状态",
            minConfidence: nil,
            minMargin: nil,
            beforeFiveViews: beforeSnap,
            afterFiveViews: tracker.fiveViewSnapshotText,
            dedupStatus: "状态恢复",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: "撤销:\(undo.triggerRule.rawValue)",
            remainingTotalAfter: tracker.activeTotalRemaining,
            decision: .autoResetUndone,
            failureOrRejectionReason: nil,
            pipRefreshed: pipOk,
            pipModeLabel: tracker.viewMode.shortBadge,
            pipError: pipErrorProvider?(),
            opponentCountsSummary: nil,
            reconciliationDelta: reconciliationSummary.delta,
            activeMysteriesCount: reconciliationSummary.activeMysteriesCount,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: reconciliationSummary.conflictReason,
            decodeMs: 0,
            recognizeMs: 0,
            stateUpdateMs: stateMs,
            pipRefreshMs: pipMs,
            totalMs: stateMs + pipMs
        )
        appendDiagnostic(rec)
        lastDecisionText = "已撤销自动重置，还原第 \(tracker.roundSequence) 局完整状态"
        return true
    }

    @discardableResult
    func undoLastAutoDeduction(
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) -> Bool {
        guard let undo = lastAutoDeductionSnapshot ?? exclusionEngine.lastDeductionUndoSnapshot else {
            return false
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let beforeSnap = tracker.fiveViewSnapshotText

        guard tracker.restoreExactRoundState(from: undo.trackerSnapshot, roundHistory: undo.roundHistory) else {
            return false
        }
        exclusionEngine.restore(
            mysteries: undo.mysteries,
            lastValidLeftCount: undo.lastValidLeftCount,
            lastValidRightCount: undo.lastValidRightCount,
            recordedLeftPlaysCount: undo.recordedLeftPlaysCount,
            recordedRightPlaysCount: undo.recordedRightPlaysCount,
            markUniquePendingAsOpaque: true,
            clearUndo: true
        )
        lastAutoDeductionSnapshot = nil
        if let ledgerSnap = undo.ledgerSnapshot {
            activeLedger = AtomicCardLedger(snapshot: ledgerSnap)
        }
        reconciliationSummary = exclusionEngine.buildCurrentSummary(tracker: tracker)
        landlordGuaranteedKitty = reconciliationSummary.landlordGuaranteedKitty

        var pipOk = false
        var pipMs = 0.0
        if let cb = onStateChanged {
            let res = cb()
            pipOk = res.0
            pipMs = res.1
        }
        let stateMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let seatText = seatDisplayName(undo.deducedSeat)
        let cardsText = undo.deducedCards.map(\.displayTitle).joined(separator: " ")
        let rec = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: Date(),
            roundSequence: tracker.roundSequence,
            roundId: tracker.roundId,
            sourceLabel: "撤销自动推算",
            sourceKind: .manualScreenshotFallback,
            sourceCode: "undo_auto_deduction",
            imageSize: "-",
            recognizedHandSummary: "保留第 \(tracker.roundSequence) 局手牌 \(tracker.knownHandTotal) 张",
            recognizedTableSummary: "已撤回推算：\(seatText) \(cardsText)",
            minConfidence: nil,
            minMargin: nil,
            beforeFiveViews: beforeSnap,
            afterFiveViews: tracker.fiveViewSnapshotText,
            dedupStatus: "推算已撤销",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: tracker.activeTotalRemaining,
            decision: .autoDeductionUndone,
            failureOrRejectionReason: nil,
            pipRefreshed: pipOk,
            pipModeLabel: tracker.viewMode.shortBadge,
            pipError: pipErrorProvider?(),
            opponentCountsSummary: formatOpponentSummary(left: undo.lastValidLeftCount, leftConf: nil, right: undo.lastValidRightCount, rightConf: nil),
            reconciliationDelta: reconciliationSummary.delta,
            activeMysteriesCount: reconciliationSummary.activeMysteriesCount,
            exclusionRuleHits: undo.ruleHits,
            autoDeducedPlay: "已撤销:\(seatText):\(cardsText)",
            conflictReason: reconciliationSummary.conflictReason,
            decodeMs: 0,
            recognizeMs: 0,
            stateUpdateMs: stateMs,
            pipRefreshMs: pipMs,
            totalMs: stateMs + pipMs
        )
        appendDiagnostic(rec)
        lastDecisionText = "已撤销唯一解推算（\(seatText) \(cardsText)），悬案与画中画警示已恢复"
        return true
    }

    /// Quick manual compensation: decrements 1 rank from remaining deck, recalculates reconciliation/exclusions, and refreshes PiP.
    func applyManualQuickDecrement(
        rank: CardRank,
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) {
        let before = tracker.playedCards[rank] ?? 0
        tracker.manualDecrement(rank)
        guard (tracker.playedCards[rank] ?? 0) > before else { return }
        _ = activeLedger?.applyExternalDeduction(cards: [rank])
        let res = exclusionEngine.refreshAfterManualAdjustment(tracker: tracker, roundHistory: tracker.roundHistory)
        reconciliationSummary = res.summary
        landlordGuaranteedKitty = res.summary.landlordGuaranteedKitty
        if let undo = exclusionEngine.lastDeductionUndoSnapshot, !res.deducedPlays.isEmpty {
            lastAutoDeductionSnapshot = undo
        }
        _ = onStateChanged?()
        refreshRecommendationAfterManualAdjustment(tracker: tracker)
        lastDecisionText = "快捷补记 \(rank.displayTitle) -1；\(reconciliationSummary.statusDetail)"
    }

    /// Quick manual compensation: increments 1 rank back into remaining deck, recalculates reconciliation/exclusions, and refreshes PiP.
    func applyManualQuickIncrement(
        rank: CardRank,
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) {
        let before = tracker.playedCards[rank] ?? 0
        tracker.manualIncrement(rank)
        guard (tracker.playedCards[rank] ?? 0) < before else { return }
        let res = exclusionEngine.refreshAfterManualAdjustment(tracker: tracker, roundHistory: tracker.roundHistory)
        reconciliationSummary = res.summary
        landlordGuaranteedKitty = res.summary.landlordGuaranteedKitty
        if let undo = exclusionEngine.lastDeductionUndoSnapshot, !res.deducedPlays.isEmpty {
            lastAutoDeductionSnapshot = undo
        }
        _ = onStateChanged?()
        refreshRecommendationAfterManualAdjustment(tracker: tracker)
        lastDecisionText = "快捷补回 \(rank.displayTitle) +1；\(reconciliationSummary.statusDetail)"
    }

    @discardableResult
    func undoLastAction(
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) -> Bool {
        if tracker.canUndoManualChange && tracker.undoLastManualChange() {
            let res = exclusionEngine.refreshAfterManualAdjustment(tracker: tracker, roundHistory: tracker.roundHistory)
            reconciliationSummary = res.summary
            landlordGuaranteedKitty = res.summary.landlordGuaranteedKitty
            _ = onStateChanged?()
            refreshRecommendationAfterManualAdjustment(tracker: tracker)
            lastDecisionText = "已撤销上一次手动微调"
            return true
        }
        if undoLastAutoDeduction(tracker: tracker, onStateChanged: onStateChanged) {
            refreshRecommendationAfterManualAdjustment(tracker: tracker)
            return true
        }
        let undone = undoLastAutoReset(tracker: tracker, onStateChanged: onStateChanged)
        if undone {
            refreshRecommendationAfterManualAdjustment(tracker: tracker)
        }
        return undone
    }

    private func refreshRecommendationAfterManualAdjustment(tracker: GameTrackerState) {
        let snap = makeDouZeroStateSnapshot(tracker: tracker)
        if !isDouZeroEnabled || !snap.ledgerSafetyState.allowsRecommendation || !tracker.hasSelfHand || tracker.knownHandTotal == 0 {
            cancelPendingInferenceAndClearRecommendation()
            return
        }
        if let ctx = lastDecisionContext {
            lastDecisionContext = (snap, ctx.targetToBeat, ctx.isBidding)
            launchAsyncInference(snapshot: snap, targetToBeat: ctx.targetToBeat, isBidding: ctx.isBidding)
        }
    }

    var canUndoAnyAction: Bool {
        lastAutoDeductionSnapshot != nil
            || exclusionEngine.lastDeductionUndoSnapshot != nil
            || lastAutoResetSnapshot != nil
    }

    func recordExternalFailure(
        receivedAt: Date,
        sourceLabel: String,
        sourceKind: CaptureSourceKind,
        imageSize: String,
        reason: String,
        decodeMs: Double = 0,
        recognizeMs: Double = 0,
        tracker: GameTrackerState
    ) {
        processedFrameCount += 1
        let snap = tracker.fiveViewSnapshotText
        let rec = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: receivedAt,
            roundSequence: tracker.roundSequence,
            roundId: tracker.roundId,
            sourceLabel: sourceLabel,
            sourceKind: sourceKind,
            sourceCode: sourceKind.traceSourceCode,
            imageSize: imageSize,
            recognizedHandSummary: "未识别",
            recognizedTableSummary: "未识别",
            minConfidence: nil,
            minMargin: nil,
            beforeFiveViews: snap,
            afterFiveViews: snap,
            dedupStatus: "未入库",
            dedupBlocked: false,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: tracker.activeTotalRemaining,
            decision: .externalFailure,
            failureOrRejectionReason: reason,
            pipRefreshed: false,
            pipModeLabel: tracker.viewMode.shortBadge,
            pipError: pipErrorProvider?(),
            opponentCountsSummary: nil,
            reconciliationDelta: nil,
            activeMysteriesCount: reconciliationSummary.activeMysteriesCount,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: reconciliationSummary.conflictReason,
            decodeMs: decodeMs,
            recognizeMs: recognizeMs,
            stateUpdateMs: 0,
            pipRefreshMs: 0,
            totalMs: decodeMs + recognizeMs
        )
        appendDiagnostic(rec)
        lastDecisionText = "[\(sourceLabel)] 处理失败：\(reason)"
    }

    func shouldThrottleConcurrentAppIntent(
        at receivedAt: Date,
        minIntervalOverride: TimeInterval? = nil
    ) -> Bool {
        let interval = minIntervalOverride ?? appIntentMinIntervalSeconds
        guard interval > 0, let prev = lastAcceptedAppIntentTimestamp else { return false }
        let dt = receivedAt.timeIntervalSince(prev)
        return dt >= -0.5 && dt < interval
    }

    @discardableResult
    func recordThrottledConcurrentFrame(
        receivedAt: Date,
        sourceLabel: String,
        sourceKind: CaptureSourceKind,
        tracker: GameTrackerState,
        decodeMs: Double = 0,
        imageSize: String = "并发跳过",
        elapsedMs: Double = 0
    ) -> AutoFrameOutcome {
        processedFrameCount += 1
        let snap = tracker.fiveViewSnapshotText
        let intervalUsed = max(appIntentMinIntervalSeconds, Self.defaultAppIntentThrottleIntervalSeconds)
        let dtDesc = lastAcceptedAppIntentTimestamp.map { String(format: "%.2fs", receivedAt.timeIntervalSince($0)) } ?? "-"
        let reason = "距离上一帧仅 \(dtDesc) < \(String(format: "%.1fs", intervalUsed))，并发/高频撞车帧已节流跳过"
        let rec = FrameDiagnosticRecord(
            id: UUID(),
            receivedAt: receivedAt,
            roundSequence: tracker.roundSequence,
            roundId: tracker.roundId,
            sourceLabel: sourceLabel,
            sourceKind: sourceKind,
            sourceCode: sourceKind.traceSourceCode,
            imageSize: imageSize,
            recognizedHandSummary: "并发节流未识别",
            recognizedTableSummary: "并发节流未识别",
            minConfidence: nil,
            minMargin: nil,
            beforeFiveViews: snap,
            afterFiveViews: snap,
            dedupStatus: "并发/高频撞车跳过",
            dedupBlocked: true,
            autoResetTriggered: false,
            autoResetRule: nil,
            remainingTotalAfter: tracker.activeTotalRemaining,
            decision: .duplicateSkipped,
            failureOrRejectionReason: reason,
            pipRefreshed: false,
            pipModeLabel: tracker.viewMode.shortBadge,
            pipError: pipErrorProvider?(),
            opponentCountsSummary: nil,
            reconciliationDelta: reconciliationSummary.isFormalPlayStage ? reconciliationSummary.delta : nil,
            activeMysteriesCount: reconciliationSummary.activeMysteriesCount,
            exclusionRuleHits: [],
            autoDeducedPlay: nil,
            conflictReason: reconciliationSummary.conflictReason,
            decodeMs: decodeMs,
            recognizeMs: 0,
            stateUpdateMs: elapsedMs,
            pipRefreshMs: 0,
            totalMs: decodeMs + elapsedMs,
            outputModeLabel: advisorOutputMode.rawValue,
            voiceStatusSummary: voiceAdvisor.lastVoiceStatusText,
            visionSourceTag: "[Vision:Skipped-Throttle]"
        )
        appendDiagnostic(rec)
        let emptyReport = ScreenshotRecognitionReport(
            engineVersion: "throttled",
            readings: [],
            handRanks: [],
            tableStatus: "throttled",
            tableCards: [],
            tableBox: nil,
            tableGuide: nil,
            tableFingerprint: nil,
            normalized: false,
            imageWidth: 0,
            imageHeight: 0,
            sourceLabel: sourceLabel,
            recognizedAt: receivedAt,
            processingTimeMs: 0,
            anomalyState: reason,
            visionSourceTag: "[Vision:Skipped-Throttle]"
        )
        let cmp = FrameComparisonResult(status: .repeatedCandidate, removed: [], added: [])
        let out = AutoFrameOutcome(
            decision: .duplicateSkipped,
            sourceKind: sourceKind,
            summary: "并发节流跳过（\(sourceLabel)：\(reason)）",
            report: emptyReport,
            comparison: cmp,
            didMutateTracker: false,
            diagnostic: rec,
            shouldRefreshPiP: false,
            didTriggerVoiceEvaluation: false
        )
        lastOutcome = out
        lastDecisionText = out.summary
        return out
    }

    @discardableResult
    func processRawBuffer(
        _ buffer: BGRImageBuffer,
        sourceLabel: String,
        recognizer: KnownLayoutCardRecognizer,
        tracker: GameTrackerState,
        sourceKind: CaptureSourceKind = .offlineMultiFrameReplay,
        actorHint: PlayerSeat? = nil,
        receivedAt: Date = Date(),
        decodeMs: Double = 0,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) throws -> AutoFrameOutcome {
        if sourceKind == .appIntent && shouldThrottleConcurrentAppIntent(at: receivedAt) {
            return recordThrottledConcurrentFrame(
                receivedAt: receivedAt,
                sourceLabel: sourceLabel,
                sourceKind: sourceKind,
                tracker: tracker,
                decodeMs: decodeMs,
                imageSize: "\(buffer.width)×\(buffer.height)"
            )
        }
        let skipCoreMLWhenBothMissing = exclusionEngine.isFormalStageLatched
            || tracker.playedCardsTotal > 0
            || tracker.knownHandTotal == 0
            || tracker.phase == .settlement
        let report = try recognizer.buildReport(
            from: buffer,
            sourceLabel: sourceLabel,
            skipCoreMLWhenBothBadgesMissing: skipCoreMLWhenBothMissing
        )
        return processReport(
            report,
            tracker: tracker,
            sourceKind: sourceKind,
            actorHint: actorHint,
            receivedAt: receivedAt,
            decodeMs: decodeMs,
            onStateChanged: onStateChanged
        )
    }

    @discardableResult
    func processReport(
        _ report: ScreenshotRecognitionReport,
        tracker: GameTrackerState,
        sourceKind: CaptureSourceKind,
        actorHint: PlayerSeat? = nil,
        receivedAt: Date = Date(),
        decodeMs: Double = 0,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) -> AutoFrameOutcome {
        let stateT0 = CFAbsoluteTimeGetCurrent()
        if sourceKind == .appIntent && shouldThrottleConcurrentAppIntent(at: receivedAt) {
            return recordThrottledConcurrentFrame(
                receivedAt: receivedAt,
                sourceLabel: report.sourceLabel,
                sourceKind: sourceKind,
                tracker: tracker,
                decodeMs: decodeMs,
                imageSize: "\(report.imageWidth)×\(report.imageHeight)",
                elapsedMs: (CFAbsoluteTimeGetCurrent() - stateT0) * 1000.0
            )
        }
        if sourceKind == .appIntent {
            lastAcceptedAppIntentTimestamp = receivedAt
        }
        let frameDiagnosticId = UUID()
        processedFrameCount += 1
        lastProcessingTimeMs = report.processingTimeMs

        let beforeFiveViews = tracker.fiveViewSnapshotText
        let handSummary = report.handRanks.isEmpty
            ? "未检出"
            : "\(report.handRanks.count)张[\(report.handRanks.map { $0?.displayTitle ?? "?" }.joined(separator: " "))]"
        let tableSummary: String = {
            if !report.tablePlays.isEmpty {
                return report.tablePlays.map { play in
                    let seatName = seatDisplayName(play.seat)
                    if play.status == "visible" && !play.cards.isEmpty {
                        return "\(seatName):\(play.cards.map(\.displayTitle).joined(separator: " "))"
                    }
                    return "\(seatName):\(play.status)"
                }.joined(separator: " | ")
            }
            return report.tableCards.isEmpty
                ? report.tableStatus
                : "\(report.tableStatus):\(report.tableCards.map(\.displayTitle).joined(separator: " "))"
        }()
        let validReadings = report.readings.filter { $0.rank != nil }
        let minConf = validReadings.map(\.confidence).min()
        let minMarg = validReadings.map(\.margin).min()
        let handMinConf = report.readings.filter { $0.gameRegion == .hand && $0.rank != nil }.map(\.confidence).min()
        let imgSize = "\(report.imageWidth)×\(report.imageHeight)"

        var autoResetTriggered = false
        var autoResetRuleLabel: String?
        var autoResetReasonDetail: String?
        let priorPipAlertText = reconciliationSummary.pipAlertText
        let priorLandlordSeat = landlordSeat
        let priorGuaranteedKitty = landlordGuaranteedKitty
        let priorLiveSelfHand = liveSelfHand
        let priorRecommendation = currentRecommendation
        let priorPresentedRecKey = lastPresentedRecommendationKey
        let hasRecognizedSelfHand = !report.confirmedHandCards.isEmpty
        let isIsolatedGreenHintOnlyInitial = (report.selfTurnHitFeatures.count == 1 && report.selfTurnHitFeatures[0] == "亮绿提示键")
        var effectiveIsSelfActionTurn = hasRecognizedSelfHand && report.isSelfActionTurnVisible && !isIsolatedGreenHintOnlyInitial
        var effectiveIsFreeLeadTurn = hasRecognizedSelfHand && report.isFreeLeadTurn && !isIsolatedGreenHintOnlyInitial
        let effectiveIsCannotBeatVisible = hasRecognizedSelfHand && report.isCannotBeatVisible
        var effectiveTurnHitFeatures = effectiveIsSelfActionTurn ? report.selfTurnHitFeatures : []
        let priorWasSelfTurn = lastActionTurnFlag || lastFreeLeadFlag
        var currentIsSelfTurn = effectiveIsSelfActionTurn || effectiveIsFreeLeadTurn
        var turnEnteredSelfAction = !priorWasSelfTurn && currentIsSelfTurn
        var triggeredBombOrEffectOcclusionGuard = false
        let priorRightPlayConfirmationText = pipRightPlayConfirmationText
        var pendingSelfHandHealAddedThisFrame = false
        var didTriggerVoiceEvalThisFrame = false
        let oppSummaryText = formatOpponentSummary(
            left: report.leftRemainingCount,
            leftConf: report.leftCountConfidence,
            right: report.rightRemainingCount,
            rightConf: report.rightCountConfidence
        )
        var currentExclusionHits: [String] = []
        var currentDeducedPlay: String?
        var recordedDeductions: [String] = []

        func formatHandCounts(_ counts: [CardRank: Int]) -> String {
            var parts: [String] = []
            for rank in CardRank.allCases {
                let c = counts[rank] ?? 0
                if c > 0 {
                    parts.append(contentsOf: repeatElement(rank.displayTitle, count: c))
                }
            }
            return parts.isEmpty ? "无" : parts.joined(separator: " ")
        }

        func formatThreeSeatTableSummary() -> String {
            func seatLabel(_ seat: PlayerSeat) -> String {
                if let play = report.tablePlays.first(where: { $0.seat == seat }) {
                    if play.status == "visible" && !play.cards.isEmpty {
                        return play.cards.map(\.displayTitle).joined(separator: " ")
                    }
                    return play.status
                }
                if report.tablePlays.isEmpty && report.tableStatus == "visible" && !report.tableCards.isEmpty {
                    return report.tableCards.map(\.displayTitle).joined(separator: " ")
                }
                return "PASS/空"
            }
            return "左:\(seatLabel(.left)) | 右:\(seatLabel(.right)) | 己:\(seatLabel(.selfSeat))"
        }

        func captureAutoResetUndoSnapshot(rule: AutoResetRule, detail: String) {
            lastAutoResetSnapshot = AutoResetUndoSnapshot(
                trackerSnapshot: tracker.makeSnapshot(),
                roundHistory: tracker.roundHistory,
                previousReport: previousReport,
                activeFingerprintBySeatRaw: Dictionary(uniqueKeysWithValues: activeFingerprintBySeat.map { ($0.key.rawValue, $0.value) }),
                seqCounter: seqCounter,
                triggeredAt: Date(),
                triggerRule: rule,
                triggerDetail: detail,
                previousRoundSequence: tracker.roundSequence,
                ledgerSnapshot: activeLedger?.makeSnapshot(),
                landlordSeat: landlordSeat,
                landlordLockSource: landlordLockSource,
                exclusionMysteries: exclusionEngine.mysteries,
                exclusionLastLeft: exclusionEngine.lastValidLeftCount,
                exclusionLastRight: exclusionEngine.lastValidRightCount,
                exclusionMinLeft: exclusionEngine.minObservedLeftCount,
                exclusionMinRight: exclusionEngine.minObservedRightCount,
                exclusionRecLeft: exclusionEngine.recordedLeftPlaysCount,
                exclusionRecRight: exclusionEngine.recordedRightPlaysCount,
                lockedPublicKitty: lockedPublicKitty,
                publicKittyLockSource: publicKittyLockSource
            )
        }

        func finalize(
            decision: AutoFrameDecision,
            summary: String,
            cmp: FrameComparisonResult,
            didMutate: Bool,
            dedupStatus: String,
            dedupBlocked: Bool = false,
            rejectionReason: String?
        ) -> AutoFrameOutcome {
            let stateElapsed = (CFAbsoluteTimeGetCurrent() - stateT0) * 1000.0
            let alertChanged = (reconciliationSummary.pipAlertText != priorPipAlertText)
            let landlordChanged = (landlordSeat != priorLandlordSeat)
            let kittyChanged = (landlordGuaranteedKitty != priorGuaranteedKitty)
            let confirmChanged = (pipRightPlayConfirmationText != priorRightPlayConfirmationText)
            let currentRecKey = Self.recommendationIdentityKey(currentRecommendation)
            let recChangedFromPriorPresented = (currentRecommendation != priorRecommendation) || (currentRecKey != priorPresentedRecKey)
            let liveHandOrRecChanged = (liveSelfHand != priorLiveSelfHand) || recChangedFromPriorPresented
            let shouldRefreshPiP = didMutate
                || alertChanged
                || landlordChanged
                || kittyChanged
                || confirmChanged
                || liveHandOrRecChanged
                || turnEnteredSelfAction
                || (effectiveIsFreeLeadTurn && !priorWasSelfTurn)
            var pipOk = false
            var pipMs = 0.0
            if shouldRefreshPiP, let cb = onStateChanged {
                let res = cb()
                pipOk = res.0
                pipMs = res.1
                lastPresentedRecommendationKey = currentRecKey
            } else if shouldRefreshPiP {
                lastPresentedRecommendationKey = currentRecKey
            }
            let totalMs = decodeMs + report.processingTimeMs + stateElapsed + pipMs
            let resolvedHandText: String = {
                if tracker.knownHandTotal > 0 {
                    return "\(tracker.knownHandTotal)张[\(formatHandCounts(tracker.knownHand))]"
                }
                if !report.confirmedHandCards.isEmpty {
                    return "\(report.confirmedHandCards.count)张[\(report.confirmedHandCards.map(\.displayTitle).joined(separator: " "))]"
                }
                return "0张"
            }()
            let resolvedReconcileStatus: String = {
                if let conflict = reconciliationSummary.conflictReason {
                    return "矛盾熔断(\(conflict))"
                }
                if reconciliationSummary.alertLevel == .overDeductWarning || reconciliationSummary.delta < 0 {
                    return "多扣\(abs(reconciliationSummary.delta))张"
                }
                if reconciliationSummary.delta > 0 {
                    return "少扣\(reconciliationSummary.delta)张"
                }
                return "正常"
            }()
            let resolvedModelRole = DouZeroModelRole.from(selfRole: selfPlayerRole).fileRoleName
            var existingAudit = diagnosticRecords.first(where: { $0.id == frameDiagnosticId })?.douZeroAudit
            if existingAudit == nil, let currentRecAudit = currentRecommendation?.decisionAudit {
                existingAudit = currentRecAudit
            }
            let rec = FrameDiagnosticRecord(
                id: frameDiagnosticId,
                receivedAt: receivedAt,
                roundSequence: tracker.roundSequence,
                roundId: tracker.roundId,
                sourceLabel: report.sourceLabel,
                sourceKind: sourceKind,
                sourceCode: sourceKind.traceSourceCode,
                imageSize: imgSize,
                recognizedHandSummary: handSummary,
                recognizedTableSummary: tableSummary,
                minConfidence: minConf,
                minMargin: minMarg,
                beforeFiveViews: beforeFiveViews,
                afterFiveViews: tracker.fiveViewSnapshotText,
                dedupStatus: dedupStatus,
                dedupBlocked: dedupBlocked,
                autoResetTriggered: autoResetTriggered,
                autoResetRule: autoResetRuleLabel,
                remainingTotalAfter: tracker.activeTotalRemaining,
                decision: decision,
                failureOrRejectionReason: rejectionReason,
                pipRefreshed: pipOk,
                pipModeLabel: tracker.viewMode.shortBadge,
                pipError: pipErrorProvider?(),
                opponentCountsSummary: oppSummaryText,
                reconciliationDelta: reconciliationSummary.isFormalPlayStage ? reconciliationSummary.delta : nil,
                activeMysteriesCount: reconciliationSummary.activeMysteriesCount,
                exclusionRuleHits: currentExclusionHits,
                autoDeducedPlay: currentDeducedPlay,
                conflictReason: reconciliationSummary.conflictReason,
                decodeMs: decodeMs,
                recognizeMs: report.processingTimeMs,
                stateUpdateMs: stateElapsed,
                pipRefreshMs: pipMs,
                totalMs: totalMs,
                landlordSeatRaw: landlordSeat.displayTitle,
                selfRoleRaw: selfPlayerRole.rawValue,
                landlordLockSourceRaw: landlordLockSource.rawValue,
                isFormalStageLatched: exclusionEngine.isFormalStageLatched,
                ledgerLocked: (activeLedger != nil),
                bookUnknownTotal: tracker.unknownOutsideHandTotal,
                screenOpponentTotal: (report.leftRemainingCount != nil && report.rightRemainingCount != nil)
                    ? (report.leftRemainingCount! + report.rightRemainingCount!)
                    : nil,
                renderedAlertText: reconciliationSummary.pipAlertText,
                publicKittySummary: lockedPublicKitty.isEmpty
                    ? nil
                    : "\(lockedPublicKitty.map(\.displayTitle).joined(separator: " "))(\(publicKittyLockSource?.rawValue ?? "已锁定"))",
                landlordGuaranteedKittySummary: landlordGuaranteedKitty.isEmpty
                    ? nil
                    : landlordGuaranteedKitty.map(\.displayTitle).joined(separator: " "),
                selfHandCountAfter: tracker.knownHandTotal,
                leftCountObserved: report.leftRemainingCount,
                rightCountObserved: report.rightRemainingCount,
                turnStateHitFeatures: effectiveTurnHitFeatures.isEmpty ? nil : effectiveTurnHitFeatures,
                isSelfActionTurn: effectiveIsSelfActionTurn,
                isFreeLeadTurn: effectiveIsFreeLeadTurn,
                autoResetReasonDetail: autoResetReasonDetail,
                selfHandCardsText: resolvedHandText,
                seatTableSummary: formatThreeSeatTableSummary(),
                deductionActionsSummary: recordedDeductions.isEmpty ? "无新扣牌" : recordedDeductions.joined(separator: "；"),
                reconciliationStatusLabel: resolvedReconcileStatus,
                modelRoleUsed: resolvedModelRole,
                douZeroAudit: existingAudit,
                outputModeLabel: advisorOutputMode.rawValue,
                voiceStatusSummary: voiceAdvisor.lastVoiceStatusText,
                pipStatusOverride: pipOk ? nil : pipStatusTextProvider?(),
                visionSourceTag: report.visionSourceTag
            )
            appendDiagnostic(rec)
            let out = AutoFrameOutcome(
                decision: decision,
                sourceKind: sourceKind,
                summary: summary,
                report: report,
                comparison: cmp,
                didMutateTracker: didMutate,
                diagnostic: rec,
                shouldRefreshPiP: shouldRefreshPiP,
                didTriggerVoiceEvaluation: didTriggerVoiceEvalThisFrame
            )
            lastOutcome = out
            lastDecisionText = summary
            return out
        }

        // 1. Pause gate: never mutate deck while paused.
        if isPaused {
            let cmp = FrameComparisonEngine.compare(previous: previousReport, current: report)
            return finalize(
                decision: .pausedSkipped,
                summary: "当前处于暂停处理状态，已跳过 \(report.sourceLabel)",
                cmp: cmp,
                didMutate: false,
                dedupStatus: "暂停跳过",
                rejectionReason: "用户已开启暂停处理（牌库状态保持）"
            )
        }

        // 1b. Multi-frame debounce for zero-hand zero-badge empty/flash frames (never wipe an active round on 1 frame!).
        let isRoundActivelyInProgress = (tracker.knownHandTotal > 0 || tracker.playedCardsTotal > 0 || exclusionEngine.isFormalStageLatched || activeLedger != nil)
        let isZeroEmptyFrame = report.confirmedHandCards.isEmpty
            && report.leftRemainingCount == nil
            && report.rightRemainingCount == nil

        if isRoundActivelyInProgress && isZeroEmptyFrame {
            let cmp = FrameComparisonEngine.compare(previous: previousReport, current: report)
            if let firstAt = pendingEmptySettlementFirstAt {
                pendingEmptySettlementCount += 1
                let span = receivedAt.timeIntervalSince(firstAt)
                if pendingEmptySettlementCount >= 2 && span >= Self.emptySettlementConfirmIntervalSeconds {
                    let confirmedCount = pendingEmptySettlementCount
                    pendingEmptySettlementFirstAt = nil
                    pendingEmptySettlementCount = 0
                    let detail = "连续\(confirmedCount)帧(\(String(format: "%.1f", span))s)无手牌无角标，确认终局自动重置"
                    captureAutoResetUndoSnapshot(rule: .settlementScreen, detail: detail)
                    performAtomicNewRoundReset(tracker: tracker, rule: .settlementScreen, detail: detail)
                    autoResetTriggered = true
                    autoResetRuleLabel = AutoResetRule.settlementScreen.rawValue
                    autoResetReasonDetail = detail
                    return finalize(
                        decision: .acceptedAutoRegistered,
                        summary: "命中\(AutoResetRule.settlementScreen.rawValue)（\(detail)），已重置为第 \(tracker.roundSequence) 局标准 54 张等待新局",
                        cmp: FrameComparisonResult(status: .settlement, removed: [], added: []),
                        didMutate: true,
                        dedupStatus: "终局自动重置",
                        rejectionReason: nil
                    )
                } else {
                    return finalize(
                        decision: .duplicateSkipped,
                        summary: "连续空屏防抖中（第\(pendingEmptySettlementCount)帧，间隔\(String(format: "%.1f", span))s < \(Self.emptySettlementConfirmIntervalSeconds)s），保留当前第 \(tracker.roundSequence) 局账本",
                        cmp: cmp,
                        didMutate: false,
                        dedupStatus: "单帧空屏防抖跳过(间隔不足2.5s)",
                        dedupBlocked: true,
                        rejectionReason: "空屏防抖：距首帧不足2.5秒，严禁单帧误重置"
                    )
                }
            } else {
                pendingEmptySettlementFirstAt = receivedAt
                pendingEmptySettlementCount = 1
                return finalize(
                    decision: .duplicateSkipped,
                    summary: "单帧空屏/白闪防抖跳过（已保留当前第 \(tracker.roundSequence) 局账本与外边余牌）",
                    cmp: cmp,
                    didMutate: false,
                    dedupStatus: "单帧空屏防抖跳过(第1帧)",
                    dedupBlocked: true,
                    rejectionReason: "局中单帧无手牌无角标，等待连续第2帧(>=2.5s)确认"
                )
            }
        } else {
            pendingEmptySettlementFirstAt = nil
            pendingEmptySettlementCount = 0
        }

        // 2. Priority round-end detection BEFORE hand occlusion rejection (settlement banners often cover hand glyphs).
        if report.tableStatus == "settlement" {
            let settleDecision = NewRoundDetector.evaluate(
                report: report,
                tracker: tracker,
                previousReport: previousReport,
                handMinConfidence: handMinConf
            )
            if settleDecision.shouldReset, let rule = settleDecision.rule {
                let detail = settleDecision.detail ?? rule.rawValue
                captureAutoResetUndoSnapshot(rule: rule, detail: detail)
                performAtomicNewRoundReset(tracker: tracker, rule: rule, detail: detail)
                autoResetTriggered = true
                autoResetRuleLabel = rule.rawValue
                autoResetReasonDetail = detail
                return finalize(
                    decision: .acceptedAutoRegistered,
                    summary: "命中\(rule.rawValue)，已保存撤销快照并重置为第 \(tracker.roundSequence) 局标准 54 张等待新局",
                    cmp: FrameComparisonResult(status: .settlement, removed: [], added: []),
                    didMutate: true,
                    dedupStatus: "终局自动重置",
                    rejectionReason: nil
                )
            }

            let wasAlreadySettled = (tracker.phase == .settlement)
            previousReport = report
            activeFingerprintBySeat.removeAll()
            let hasProgress = tracker.playedCardsTotal > 0 || tracker.knownHandTotal > 0 || !tracker.publicKitty.isEmpty || tracker.confirmedEventCount > 0
            if hasProgress {
                tracker.markSettlement()
                return finalize(
                    decision: wasAlreadySettled ? .duplicateSkipped : .acceptedAutoRegistered,
                    summary: wasAlreadySettled ? "重复结算画面（已处于结算态）" : "检测到第 \(tracker.roundSequence) 局结算画面，已标记本局结束",
                    cmp: FrameComparisonResult(status: .settlement, removed: [], added: []),
                    didMutate: !wasAlreadySettled,
                    dedupStatus: wasAlreadySettled ? "结算帧去重" : "局末结算标记",
                    dedupBlocked: wasAlreadySettled,
                    rejectionReason: nil
                )
            }
            return finalize(
                decision: .duplicateSkipped,
                summary: "当前尚未开始有效牌局，已跳过结算画面",
                cmp: FrameComparisonResult(status: .settlement, removed: [], added: []),
                didMutate: false,
                dedupStatus: "空局结算跳过",
                dedupBlocked: true,
                rejectionReason: nil
            )
        }

        // 2b. Unconditional high-certainty round reset on opponent opening count rebound BEFORE hand quality gates or monotonic filtering.
        let priorLeftCount = exclusionEngine.lastValidLeftCount ?? activeLedger?.leftCount ?? previousReport?.leftRemainingCount
        let priorRightCount = exclusionEngine.lastValidRightCount ?? activeLedger?.rightCount ?? previousReport?.rightRemainingCount
        let priorMinLeftCount = exclusionEngine.minObservedLeftCount
        let priorMinRightCount = exclusionEngine.minObservedRightCount
        var roundTransitionNotes: [String] = []
        var startedNewRoundHere = false

        let preReboundDecision = NewRoundDetector.evaluateOpponentOpeningRebound(
            report: report,
            tracker: tracker,
            priorLeftCount: priorLeftCount,
            priorRightCount: priorRightCount,
            minObservedLeftCount: priorMinLeftCount,
            minObservedRightCount: priorMinRightCount,
            baseline: roundBaseline,
            handMinConfidence: handMinConf,
            initialRoundSelfHand: initialRoundSelfHand.isEmpty ? nil : initialRoundSelfHand,
            maxLegalLeftCount: exclusionEngine.maxLegalRemainingCount(for: .left),
            maxLegalRightCount: exclusionEngine.maxLegalRemainingCount(for: .right)
        )
        if preReboundDecision.shouldReset, let rule = preReboundDecision.rule {
            let detail = preReboundDecision.detail ?? rule.rawValue
            captureAutoResetUndoSnapshot(rule: rule, detail: detail)
            performAtomicNewRoundReset(tracker: tracker, rule: rule, detail: detail)
            startedNewRoundHere = true
            autoResetTriggered = true
            autoResetRuleLabel = rule.rawValue
            autoResetReasonDetail = detail
            roundTransitionNotes.append("\(detail)（标准54张）")
        }

        // Identify any visible self-seat play on the table early for steep occlusion drop verification.
        let earlyVisibleSelfPlayCards: [CardRank]? = {
            if let selfPlay = report.tablePlays.first(where: { $0.seat == .selfSeat && $0.status == "visible" && !$0.cards.isEmpty }) {
                return selfPlay.cards
            }
            if report.tablePlays.isEmpty && report.tableStatus == "visible" && !report.tableCards.isEmpty {
                if actorHint == .selfSeat {
                    return report.tableCards
                }
                if let box = report.tableBox, report.imageWidth > 0 {
                    let midX = Double(box.x) + Double(box.width) / 2.0
                    let ratio = midX / Double(report.imageWidth)
                    if ratio >= 0.36 && ratio <= 0.64 {
                        return report.tableCards
                    }
                }
            }
            return nil
        }()

        // 3. Strict anomaly & low-confidence gate: never corrupt deck state or falsely trigger auto-reset.
        // Once self-hand or formal play stage is established, selection-raise noise on self-hand is bypassed
        // whenever table & opponent count signals are clean and non-obscured.
        let hasFailedReading = report.readings.contains { $0.status == .failed }
        let hasNonHandFailure = report.readings.contains { $0.gameRegion != .hand && $0.status == .failed }
        let nonHandMinConf = report.readings.filter { $0.gameRegion != .hand }.map(\.confidence).min()
        let hasActionableOpponentSignal: Bool = {
            let refL = activeLedger?.leftCount ?? exclusionEngine.lastValidLeftCount
            let refR = activeLedger?.rightCount ?? exclusionEngine.lastValidRightCount
            let leftDrop = refL.flatMap { curRef in report.leftRemainingCount.map { $0 >= 0 && $0 < curRef } } ?? false
            let rightDrop = refR.flatMap { curRef in report.rightRemainingCount.map { $0 >= 0 && $0 < curRef } } ?? false
            let visibleOpponentTable = report.tablePlays.contains {
                ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !$0.cards.isEmpty
            } || (report.tablePlays.isEmpty && report.tableStatus == "visible" && !report.tableCards.isEmpty && (actorHint == .left || actorHint == .right))
            return leftDrop || rightDrop || visibleOpponentTable
        }()
        let hasSelfHandNoise = (report.handUnrecognizedCount > 0)
            || ((handMinConf ?? 1.0) < tracker.confidenceThreshold)
        let midGameSelfNoiseBypassEligible = (activeLedger != nil)
            || (tracker.hasSelfHand && (
                exclusionEngine.isFormalStageLatched
                || (report.leftRemainingCount.map { $0 >= 0 && $0 < 17 } ?? false)
                || (report.rightRemainingCount.map { $0 >= 0 && $0 < 17 } ?? false)
            ))
        let canBypassSelfHandNoise = hasSelfHandNoise
            && midGameSelfNoiseBypassEligible
            && hasActionableOpponentSignal
            && report.tableStatus != "obscured"
            && !hasNonHandFailure
            && ((nonHandMinConf ?? 1.0) >= tracker.confidenceThreshold)

        // Single-frame bomb/airplane effect occlusion guard: sudden > 8 card drop in recognized hand without matching self play
        // and without opponent turn progression must NOT corrupt roundBaseline or trigger false round resets or self-hand over-deduction.
        var confirmedSteepDropOnSecondFrame = false
        let singleFrameRefSelfCount: Int? = (tracker.knownHandTotal > 0)
            ? tracker.knownHandTotal
            : roundBaseline.validSelfCount
        if !startedNewRoundHere,
           !hasActionableOpponentSignal,
           let baseSelfCount = singleFrameRefSelfCount,
           baseSelfCount > 0,
           !report.confirmedHandCards.isEmpty,
           (baseSelfCount - report.confirmedHandCards.count) > 8 {
            let currSelfCount = report.confirmedHandCards.count
            let dropCount = baseSelfCount - currSelfCount
            let matchesSelfPlay = (earlyVisibleSelfPlayCards?.count == dropCount)
            if !matchesSelfPlay {
                let alreadyDeferredInStep6: Bool = {
                    guard let deferred = pendingDeferredSelfHandDrop,
                          deferred.cleanFrames >= 1,
                          tracker.knownHandTotal > 0,
                          report.handUnrecognizedCount == 0,
                          (handMinConf ?? 1.0) >= tracker.confidenceThreshold else {
                        return false
                    }
                    let removedNow = diffCards(from: tracker.knownHand, minus: countMap(report.confirmedHandCards))
                        .sorted { $0.power > $1.power }
                    return removedNow == deferred.cards
                }()
                if let pending = pendingSteepHandDropCount, currSelfCount <= pending {
                    pendingSteepHandDropCount = nil
                    confirmedSteepDropOnSecondFrame = true
                } else if alreadyDeferredInStep6 {
                    pendingSteepHandDropCount = nil
                    confirmedSteepDropOnSecondFrame = true
                } else {
                    pendingSteepHandDropCount = currSelfCount
                    let cmp = FrameComparisonEngine.compare(previous: previousReport, current: report)
                    let reason = "单帧特效遮挡致手牌骤降 \(dropCount) 张（\(baseSelfCount)→\(currSelfCount)），已保守跳过并保留基准"
                    return finalize(
                        decision: .anomalyRejected,
                        summary: "遮挡保护：\(reason)",
                        cmp: cmp,
                        didMutate: false,
                        dedupStatus: "特效遮挡保护跳过",
                        rejectionReason: reason
                    )
                }
            } else {
                pendingSteepHandDropCount = nil
            }
        } else {
            pendingSteepHandDropCount = nil
        }

        if !canBypassSelfHandNoise
            && (report.handUnrecognizedCount > 0 || report.tableStatus == "obscured" || hasFailedReading || (minConf ?? 1.0) < tracker.confidenceThreshold) {
            let cmp = FrameComparisonEngine.compare(previous: previousReport, current: report)
            let reason: String
            if report.handUnrecognizedCount > 0 {
                reason = "手牌含 \(report.handUnrecognizedCount) 个低区分度待核对字形"
            } else if report.tableStatus == "obscured" {
                let obscuredDetails = report.tablePlays.filter { $0.status != "visible" }.map { play -> String in
                    let name = seatDisplayName(play.seat)
                    let marginStr = play.minMargin.map { String(format: "%.3f", $0) } ?? "-"
                    if play.seat == .right {
                        return "\(name)区疑被红包/浮窗图标或动画遮挡(minMargin=\(marginStr))"
                    }
                    return "\(name)区字形未闭合(minMargin=\(marginStr))"
                }
                let seatDesc = obscuredDetails.isEmpty ? (report.anomalyState ?? "obscured") : obscuredDetails.joined(separator: "，")
                reason = "桌面存在特效/浮窗遮挡或未闭合（\(seatDesc)）"
            } else if let mc = minConf, mc < tracker.confidenceThreshold {
                reason = "识别置信度 \(String(format: "%.2f", mc)) 低于阈值 \(tracker.confidenceThreshold)"
            } else {
                reason = report.anomalyState ?? "识别质量门控拦截"
            }
            if startedNewRoundHere {
                return finalize(
                    decision: .acceptedAutoRegistered,
                    summary: "\(roundTransitionNotes.joined(separator: "；"))（当前帧\(reason)，已进入第 \(tracker.roundSequence) 局等待完整手牌）",
                    cmp: cmp,
                    didMutate: true,
                    dedupStatus: "开局回弹重置（待补清晰手牌）",
                    rejectionReason: reason
                )
            }
            return finalize(
                decision: .anomalyRejected,
                summary: "异常拦截：\(reason)（牌库未变更）",
                cmp: cmp,
                didMutate: false,
                dedupStatus: "未入库",
                rejectionReason: reason
            )
        }

        // 3c. A4: Auto-rollback tentative self-hand healing deductions if occluded cards recover cleanly without conflict.
        if !startedNewRoundHere,
           !pendingSelfHandHeals.isEmpty,
           report.tableStatus != "settlement",
           report.handUnrecognizedCount == 0,
           !report.confirmedHandCards.isEmpty,
           (handMinConf ?? 1.0) >= tracker.confidenceThreshold {
            let currCountsForRollback = countMap(report.confirmedHandCards)
            let fitsInitialLessConfirmedSelfPlays: Bool = {
                guard !initialRoundSelfHand.isEmpty else { return true }
                let ceiling = countMap(diffCards(from: initialRoundSelfHand, minus: confirmedSelfTablePlayedMap))
                return isSuperset(ceiling, of: currCountsForRollback)
            }()
            let recoveredCards = diffCards(from: currCountsForRollback, minus: tracker.knownHand)
            if fitsInitialLessConfirmedSelfPlays, !recoveredCards.isEmpty {
                let neededRollbackMap = countMap(recoveredCards)
                var poolMap = CardRank.emptyCountMap()
                var candidateHeals: [PendingSelfHandHeal] = []
                for heal in pendingSelfHandHeals.reversed() where heal.roundId == tracker.roundId {
                    candidateHeals.append(heal)
                    for c in heal.removedCards { poolMap[c, default: 0] += 1 }
                    if isSuperset(poolMap, of: neededRollbackMap) {
                        break
                    }
                }
                if isSuperset(poolMap, of: neededRollbackMap) {
                    var rolledBackDescriptions: [String] = []
                    for heal in candidateHeals {
                        if tracker.rollbackPendingSelfHandReduction(eventId: heal.eventId, removed: heal.removedCards) {
                            pendingSelfHandHeals.removeAll { $0.eventId == heal.eventId }
                            rolledBackDescriptions.append(heal.removedCards.map(\.displayTitle).joined(separator: " "))
                        }
                    }
                    if !rolledBackDescriptions.isEmpty {
                        let rbText = rolledBackDescriptions.joined(separator: "；")
                        roundTransitionNotes.append("识别恢复，已无痛回滚遮挡误扣（\(rbText)）")
                        recordedDeductions.append("回滚短暂遮挡误扣:\(rbText)[rollbackPendingSelfHandHeal]")
                        liveSelfHand = tracker.knownHand
                    }
                }
            }
        }

        // 4. Dual-guard NewRoundDetector: save undo snapshot -> reset session & clear comparison cache -> process current frame into new round!
        if !startedNewRoundHere {
            let resetDecision = NewRoundDetector.evaluate(
                report: report,
                tracker: tracker,
                previousReport: previousReport,
                handMinConfidence: handMinConf,
                priorLeftCount: priorLeftCount,
                priorRightCount: priorRightCount,
                minObservedLeftCount: priorMinLeftCount,
                minObservedRightCount: priorMinRightCount,
                baseline: roundBaseline,
                initialRoundSelfHand: initialRoundSelfHand.isEmpty ? nil : initialRoundSelfHand,
                maxLegalLeftCount: exclusionEngine.maxLegalRemainingCount(for: .left),
                maxLegalRightCount: exclusionEngine.maxLegalRemainingCount(for: .right)
            )
            if !resetDecision.shouldReset, let midGameConflict = resetDecision.midGameConflictDetail {
                return finalize(
                    decision: .anomalyRejected,
                    summary: midGameConflict,
                    cmp: FrameComparisonEngine.compare(previous: previousReport, current: report),
                    didMutate: false,
                    dedupStatus: "局中硬锁防误重置",
                    rejectionReason: midGameConflict
                )
            }
            if resetDecision.shouldReset, let rule = resetDecision.rule {
                let detail = resetDecision.detail ?? rule.rawValue
                captureAutoResetUndoSnapshot(rule: rule, detail: detail)
                performAtomicNewRoundReset(tracker: tracker, rule: rule, detail: detail)
                startedNewRoundHere = true
                autoResetTriggered = true
                autoResetRuleLabel = rule.rawValue
                autoResetReasonDetail = detail
                roundTransitionNotes.append("\(detail)（标准54张）")
            }
        }

        let cmp = FrameComparisonEngine.compare(previous: previousReport, current: report)

        // 5. Duplicate frame suppression — NEVER skip when live self-hand, turn/free-lead flags, table emptiness,
        //    or cached recommendation validity changed!
        let currHandCounts = nonZeroHandMap(countMap(report.confirmedHandCards))
        let refHandForCheck = nonZeroHandMap((liveSelfHand.values.reduce(0, +) > 0) ? liveSelfHand : tracker.knownHand)
        let liveHandChanged = !report.confirmedHandCards.isEmpty && !canBypassSelfHandNoise && (currHandCounts != refHandForCheck)
        let turnStateChanged = (effectiveIsSelfActionTurn != lastActionTurnFlag)
            || (effectiveIsFreeLeadTurn != lastFreeLeadFlag)
            || (effectiveIsCannotBeatVisible != lastCannotBeatFlag)
        let tableCleared = (previousReport?.tableStatus == "visible" && report.tableStatus == "empty")
        let hasStaleRecommendation = !DouZeroDecisionEngine.isRecommendationStillValid(currentRecommendation, forHand: refHandForCheck)
        let recNotPresentedYet = (Self.recommendationIdentityKey(currentRecommendation) != lastPresentedRecommendationKey)
        let turnNeedsRecommendation = (effectiveIsSelfActionTurn || effectiveIsFreeLeadTurn)
            && (currentRecommendation == nil || hasStaleRecommendation || turnStateChanged || tableCleared || turnEnteredSelfAction || recNotPresentedYet)

        let opponentCountsUnchanged =
            (report.leftRemainingCount == previousReport?.leftRemainingCount)
            && (report.rightRemainingCount == previousReport?.rightRemainingCount)
        if !startedNewRoundHere
            && cmp.status == .repeatedCandidate
            && opponentCountsUnchanged
            && !liveHandChanged
            && !turnStateChanged
            && !tableCleared
            && !hasStaleRecommendation
            && !turnNeedsRecommendation
            && !turnEnteredSelfAction {
            return finalize(
                decision: .duplicateSkipped,
                summary: "重复画面已去重跳过（\(report.sourceLabel)）",
                cmp: cmp,
                didMutate: false,
                dedupStatus: "相邻帧同指纹重复跳过",
                dedupBlocked: true,
                rejectionReason: nil
            )
        }

        if report.tableStatus == "empty" {
            activeFingerprintBySeat.removeAll()
            for seat in [PlayerSeat.left, PlayerSeat.right] {
                lastCommittedTablePlayBySeat[seat]?.stillVisibleOnTable = false
            }
        }

        if !isAutoRegistrationEnabled {
            previousReport = report
            return finalize(
                decision: .manualReviewRequired,
                summary: "自动登记开关已关闭，等待人工复核（手牌 \(report.confirmedHandCards.count) 张）",
                cmp: cmp,
                didMutate: startedNewRoundHere,
                dedupStatus: "未重复",
                rejectionReason: "已关闭自动登记开关"
            )
        }

        var mutated = startedNewRoundHere
        var notes = roundTransitionNotes
        var skippedReasons: [String] = []
        var registeredPlaysThisFrame: [(seat: PlayerSeat, cards: [CardRank])] = []
        var selfHealedCountThisFrame = 0
        var selfHealedCardsThisFrame: [CardRank] = []
        let wasInitialHandSync = (tracker.knownHandTotal == 0)

        // Identify any visible self-seat play on the table before hand-reduction healing runs.
        let visibleSelfPlayCards: [CardRank]? = {
            if let selfPlay = report.tablePlays.first(where: { $0.seat == .selfSeat && $0.status == "visible" && !$0.cards.isEmpty }) {
                return selfPlay.cards
            }
            if report.tablePlays.isEmpty && report.tableStatus == "visible" && !report.tableCards.isEmpty {
                if actorHint == .selfSeat {
                    return report.tableCards
                }
                if let box = report.tableBox, report.imageWidth > 0 {
                    let midX = Double(box.x) + Double(box.width) / 2.0
                    let ratio = midX / Double(report.imageWidth)
                    if ratio >= 0.36 && ratio <= 0.64 {
                        return report.tableCards
                    }
                }
            }
            return nil
        }()

        // 6. Tracked hand synchronization (initial deal / landlord 3-card kitty / missed-frame hand reduction healing).
        var selfPlayMatchedHandDrop = false
        var shouldForceRelockLedger = false
        if tracker.knownHandTotal == 0 && !report.confirmedHandCards.isEmpty && report.confirmedHandCards.count <= 20 {
            pendingDeferredSelfHandDrop = nil
            if tracker.setSelfHand(report.confirmedHandCards) {
                mutated = true
                shouldForceRelockLedger = true
                initialRoundSelfHand = tracker.knownHand
                confirmedSelfTablePlayedMap = CardRank.emptyCountMap()
                notes.append("第 \(tracker.roundSequence) 局同步手牌 \(report.confirmedHandCards.count) 张")
                recordedDeductions.append("开局扣己手牌(\(report.confirmedHandCards.count)张):\(report.confirmedHandCards.map(\.displayTitle).joined(separator: " "))[setSelfHand]")
            } else {
                let detail = tracker.anomalies.last?.detail ?? "手牌数量与54张守恒冲突"
                return finalize(
                    decision: .anomalyRejected,
                    summary: "手牌同步拦截：\(detail)",
                    cmp: cmp,
                    didMutate: mutated,
                    dedupStatus: "异常拦截",
                    rejectionReason: detail
                )
            }
        } else if tracker.knownHandTotal > 0 && canBypassSelfHandNoise {
            notes.append("已锁死开局手牌，跳过选牌抬起噪声")
        } else if tracker.knownHandTotal > 0 && !report.confirmedHandCards.isEmpty {
            let trackedCounts = tracker.knownHand
            let currCounts = countMap(report.confirmedHandCards)
            let addedFromTracked = diffCards(from: currCounts, minus: trackedCounts)
            let removedFromTracked = diffCards(from: trackedCounts, minus: currCounts)

            if tracker.playedCardsTotal == 0
                && tracker.knownHandTotal == 17
                && report.confirmedHandCards.count == 20
                && removedFromTracked.isEmpty
                && addedFromTracked.count == 3
                && !tracker.isKittyMerged {
                if tracker.mergeLandlordKittyFromHandGrowth(addedKitty: addedFromTracked) {
                    mutated = true
                    initialRoundSelfHand = tracker.knownHand
                    notes.append("合并地主底牌 3 张（外边未知牌 37→34）")
                    recordedDeductions.append("并入底牌(3张):\(addedFromTracked.map(\.displayTitle).joined(separator: " "))[mergeLandlordKitty]")
                } else {
                    let detail = tracker.anomalies.last?.detail ?? "底牌合并与牌库冲突"
                    return finalize(
                        decision: .anomalyRejected,
                        summary: "底牌合并拦截：\(detail)",
                        cmp: cmp,
                        didMutate: mutated,
                        dedupStatus: "异常拦截",
                        rejectionReason: detail
                    )
                }
            } else if tracker.playedCardsTotal == 0
                && (15...19).contains(tracker.knownHandTotal)
                && removedFromTracked.isEmpty
                && (1...3).contains(addedFromTracked.count)
                && tracker.knownHandTotal + addedFromTracked.count <= 20 {
                if tracker.mergeOpeningHandGrowth(addedCards: addedFromTracked) {
                    mutated = true
                    initialRoundSelfHand = tracker.knownHand
                    notes.append("平滑补齐开局手牌 +\(addedFromTracked.count) 张（当前 \(tracker.knownHandTotal) 张）")
                } else {
                    let detail = tracker.anomalies.last?.detail ?? "开局手牌补齐与牌库冲突"
                    return finalize(
                        decision: .anomalyRejected,
                        summary: "开局手牌补齐拦截：\(detail)",
                        cmp: cmp,
                        didMutate: mutated,
                        dedupStatus: "异常拦截",
                        rejectionReason: detail
                    )
                }
            } else if tracker.playedCardsTotal == 0
                && tracker.knownHandTotal == 17
                && (1...3).contains(addedFromTracked.count)
                && !removedFromTracked.isEmpty
                && !tracker.isKittyMerged {
                var toHealAfterKitty = removedFromTracked
                if let selfCards = visibleSelfPlayCards, !selfCards.isEmpty {
                    let removedCounts = countMap(removedFromTracked)
                    let selfCounts = countMap(selfCards)
                    if isSuperset(removedCounts, of: selfCounts) {
                        selfPlayMatchedHandDrop = true
                        toHealAfterKitty = diffCards(from: removedCounts, minus: selfCounts)
                    }
                }
                seqCounter += 1
                let mergeEid = "kitty-sync:\(tracker.roundId):\(seqCounter)"
                if tracker.mergeKittyAndSelfHandReduction(addedKitty: addedFromTracked, removed: toHealAfterKitty, eventId: mergeEid) {
                    mutated = true
                    for c in addedFromTracked { initialRoundSelfHand[c, default: 0] += 1 }
                    selfHealedCountThisFrame += toHealAfterKitty.count
                    selfHealedCardsThisFrame = toHealAfterKitty
                    notes.append("合并地主底牌并原子转入己方已出 \(toHealAfterKitty.count) 张")
                } else {
                    let detail = tracker.anomalies.last?.detail ?? "底牌合并及手牌同步冲突"
                    return finalize(
                        decision: .anomalyRejected,
                        summary: "底牌手牌合并拦截：\(detail)",
                        cmp: cmp,
                        didMutate: mutated,
                        dedupStatus: "异常拦截",
                        rejectionReason: detail
                    )
                }
            } else if !addedFromTracked.isEmpty {
                let reason = "局中手牌异常新增 \(addedFromTracked.count) 张（未触发新局重置），已拦截以保护未知牌单调不增"
                return finalize(
                    decision: .anomalyRejected,
                    summary: reason,
                    cmp: cmp,
                    didMutate: mutated,
                    dedupStatus: "未知牌单调保护拦截",
                    rejectionReason: reason
                )
            } else if !removedFromTracked.isEmpty {
                let removedCounts = countMap(removedFromTracked)
                var toHeal = removedFromTracked
                if let selfCards = visibleSelfPlayCards, !selfCards.isEmpty {
                    let selfCounts = countMap(selfCards)
                    if isSuperset(removedCounts, of: selfCounts) {
                        selfPlayMatchedHandDrop = true
                        toHeal = diffCards(from: removedCounts, minus: selfCounts)
                    }
                }
                if toHeal.isEmpty {
                    pendingDeferredSelfHandDrop = nil
                } else {
                    let sortedToHeal = toHeal.sorted { $0.power > $1.power }
                    let healText = sortedToHeal.map(\.displayTitle).joined(separator: " ")
                    let isLegalSinglePlay = (DoudizhuRules.classify(sortedToHeal) != nil)
                    let hasOpponentBombOrRocket = report.tablePlays.contains { play in
                        guard (play.seat == .left || play.seat == .right),
                              play.status == "visible",
                              !play.cards.isEmpty,
                              let classified = DoudizhuRules.classify(play.cards) else {
                            return false
                        }
                        return classified.handType == .bomb || classified.handType == .rocket
                    }
                    let hasObscuredTableSeat = (report.tableStatus == "obscured")
                        || report.tablePlays.contains { $0.status != "visible" }
                    let isFormalPlay = exclusionEngine.isFormalStageLatched
                        || (activeLedger != nil)
                        || tracker.playedCardsTotal > 0
                    let prevScreenLeft = previousReport?.leftRemainingCount
                    let prevScreenRight = previousReport?.rightRemainingCount
                    let badgeVanished = isFormalPlay && (
                        ((prevScreenLeft ?? 0) > 0 && report.leftRemainingCount == nil)
                        || ((prevScreenRight ?? 0) > 0 && report.rightRemainingCount == nil)
                    )
                    let isBombOrEffectOccluded = hasOpponentBombOrRocket || hasObscuredTableSeat || badgeVanished
                    let enforceSingleFrameHealGate = (sourceKind != .offlineMultiFrameReplay)

                    var shouldApplyHeal = true
                    var forcePendingHeal = false
                    var isTwoFrameConfirmedDegradedHeal = false
                    var healModeTag = "syncSelfHandReduction"

                    if enforceSingleFrameHealGate {
                        if isBombOrEffectOccluded && (sortedToHeal.count > 1 || !isLegalSinglePlay) {
                            shouldApplyHeal = false
                            triggeredBombOrEffectOcclusionGuard = true
                            pendingDeferredSelfHandDrop = nil
                            let guardMsg = "炸弹/特效遮挡保护：拦截单帧异常手牌缺失(\(healText))，保留现有手牌"
                            notes.append(guardMsg)
                            skippedReasons.append(guardMsg)
                        } else if !isLegalSinglePlay {
                            let twoFrameConfirmed = (
                                pendingDeferredSelfHandDrop?.cards == sortedToHeal
                                && (pendingDeferredSelfHandDrop?.cleanFrames ?? 0) >= 1
                            ) || confirmedSteepDropOnSecondFrame
                            if twoFrameConfirmed {
                                pendingDeferredSelfHandDrop = nil
                                forcePendingHeal = true
                                isTwoFrameConfirmedDegradedHeal = true
                                healModeTag = "连续2帧稳定缺失降级自愈"
                            } else {
                                shouldApplyHeal = false
                                pendingDeferredSelfHandDrop = (cards: sortedToHeal, cleanFrames: 1)
                                let deferMsg = "单帧非法牌型自愈拦截(\(healText))，等待连续第2帧无遮挡确认"
                                notes.append(deferMsg)
                                skippedReasons.append(deferMsg)
                            }
                        } else {
                            pendingDeferredSelfHandDrop = nil
                        }
                    } else {
                        pendingDeferredSelfHandDrop = nil
                    }

                    if shouldApplyHeal {
                        // Self played between missed screenshots: heal tracked hand -> playedCards before registering visible table plays.
                        seqCounter += 1
                        let healEid = "auto-sync:\(tracker.roundId):\(seqCounter):\(toHeal.map(\.rawValue).joined(separator: "-"))"
                        if tracker.syncSelfHandReduction(removed: toHeal, eventId: healEid) {
                            mutated = true
                            selfHealedCountThisFrame += toHeal.count
                            selfHealedCardsThisFrame = toHeal
                            let isUnverifiedHeal = forcePendingHeal || (visibleSelfPlayCards == nil)
                            if isUnverifiedHeal {
                                pendingSelfHandHeals.append(
                                    PendingSelfHandHeal(
                                        eventId: healEid,
                                        removedCards: toHeal,
                                        createdAt: receivedAt,
                                        roundId: tracker.roundId
                                    )
                                )
                                if !isTwoFrameConfirmedDegradedHeal {
                                    pendingSelfHandHealAddedThisFrame = true
                                }
                                notes.append("手牌暂减待确认自愈 \(toHeal.count) 张（\(forcePendingHeal ? healModeTag : "可恢复回滚")）")
                                recordedDeductions.append("待确认手牌自愈(\(toHeal.count)张):\(toHeal.map(\.displayTitle).joined(separator: " "))[\(healModeTag)]")
                            } else {
                                notes.append("自愈同步己方已出手牌 \(toHeal.count) 张")
                                recordedDeductions.append("己方手牌自愈(\(toHeal.count)张):\(toHeal.map(\.displayTitle).joined(separator: " "))[syncSelfHandReduction]")
                            }
                        } else {
                            let detail = tracker.anomalies.last?.detail ?? "己方手牌同步扣减失败"
                            return finalize(
                                decision: .anomalyRejected,
                                summary: "手牌自愈拦截：\(detail)",
                                cmp: cmp,
                                didMutate: mutated,
                                dedupStatus: "异常拦截",
                                rejectionReason: detail
                            )
                        }
                    }
                }
            } else {
                pendingDeferredSelfHandDrop = nil
            }
        }

        if tracker.knownHandTotal == 20 && activeLedger?.myRole == .peasant && tracker.playedCardsTotal == 0 {
            shouldForceRelockLedger = true
        }
        syncOrInitializeLedgerIfNeeded(tracker: tracker, report: report, forceRelock: shouldForceRelockLedger)

        // 7. Automated per-seat table play registration with AtomicCardLedger badge-driven zero-delay commit
        //    and independent fingerprint deduplication & conservation invariant.
        var dedupParts: [String] = []
        var candidates: [TableSeatPlay] = []
        var ignoredKittyFlipAnimationThisFrame = false
        let preStep7LifecyclePhase = AnchorEventLedger.derivePhase(
            tableStatus: report.tableStatus,
            isBiddingOrDoublingStage: report.isBiddingOrDoublingStage,
            biddingUIMode: report.biddingUIMode,
            isSelfActionTurnVisible: report.isSelfActionTurnVisible,
            knownHandTotal: tracker.knownHandTotal,
            playedCardsTotal: tracker.playedCardsTotal,
            landlordSeat: landlordSeat,
            leftRemainingCount: report.leftRemainingCount,
            rightRemainingCount: report.rightRemainingCount,
            isKittyPending: isKittyPending,
            trackerPhase: tracker.phase
        )
        lifecyclePhase = preStep7LifecyclePhase
        let isSeventeenOpeningStage = tracker.playedCardsTotal == 0
            && tracker.knownHandTotal <= 17
            && !tracker.isKittyMerged
            && landlordSeat == .unknown
            && report.leftRemainingCount == 17
            && report.rightRemainingCount == 17
        let isBiddingBubbleGuarded = AnchorEventLedger.shouldBlockBiddingBubbleTableDeduction(
            phase: preStep7LifecyclePhase,
            landlordSeat: landlordSeat,
            knownHandTotal: tracker.knownHandTotal,
            leftRemainingCount: report.leftRemainingCount,
            rightRemainingCount: report.rightRemainingCount,
            playedCardsTotal: tracker.playedCardsTotal
        )
        let isPrePlayKittyFlipGuard = isSeventeenOpeningStage || isBiddingBubbleGuarded || (
            tracker.playedCardsTotal == 0
            && tracker.knownHandTotal <= 17
            && !tracker.isKittyMerged
            && !exclusionEngine.isFormalStageLatched
            && (report.leftRemainingCount == nil || report.leftRemainingCount == 17)
            && (report.rightRemainingCount == nil || report.rightRemainingCount == 17)
            && (isKittyPending || tracker.phase == .kittyPending || report.isBiddingOrDoublingStage)
            && (report.leftRemainingCount != nil || report.rightRemainingCount != nil)
        )
        let hasTableAnimationTokens = !report.tablePlays.isEmpty || (report.tableStatus == "visible" && !report.tableCards.isEmpty)

        if isPrePlayKittyFlipGuard && hasTableAnimationTokens {
            ignoredKittyFlipAnimationThisFrame = true
            dedupParts.append(isSeventeenOpeningStage ? "17/17/17翻底牌动画跳过" : "叫牌期气泡防护跳过")
            notes.append("叫分/底牌未落位（17/17/17）：忽略桌面气泡或空中翻底牌动画（不扣牌/不锁地主）")
        } else if !report.tablePlays.isEmpty {
            let order: [PlayerSeat: Int] = [.selfSeat: 0, .left: 1, .right: 2]
            candidates = report.tablePlays.sorted { (order[$0.seat] ?? 9) < (order[$1.seat] ?? 9) }
        } else if report.tableStatus == "visible" && !report.tableCards.isEmpty {
            let inferredSeat = resolvePlaySeat(
                report: report,
                comparison: cmp,
                dropMatchesTable: selfPlayMatchedHandDrop,
                tracker: tracker,
                actorHint: actorHint
            )
            if let seat = inferredSeat {
                candidates = [
                    TableSeatPlay(
                        seat: seat,
                        status: "visible",
                        cards: report.tableCards,
                        box: report.tableBox ?? IntRect(x: 0, y: 0, width: 0, height: 0),
                        fingerprint: report.tableFingerprint,
                        minConfidence: minConf,
                        minMargin: minMarg
                    )
                ]
            } else {
                previousReport = report
                let reason = "桌面识别为 \(report.tableCards.map(\.displayTitle).joined(separator: " "))，未匹配标准牌型或需人工确认座位"
                return finalize(
                    decision: .manualReviewRequired,
                    summary: (notes + [reason]).joined(separator: "；"),
                    cmp: cmp,
                    didMutate: mutated,
                    dedupStatus: "未重复",
                    rejectionReason: reason
                )
            }
        }

        // Clear seat fingerprints that disappeared from the table so a subsequent play of the same card image is not suppressed.
        let fingerprintsBeforeFrame = activeFingerprintBySeat
        let presentSeats = Set(candidates.map(\.seat))
        for seat in PlayerSeat.allCases where !presentSeats.contains(seat) {
            activeFingerprintBySeat.removeValue(forKey: seat)
            if report.tableStatus != "obscured", seat == .left || seat == .right {
                lastCommittedTablePlayBySeat[seat]?.stillVisibleOnTable = false
            }
        }

        // v1.0.2 农民开局 20 张未首出前（出牌历史为空或地主仍剩 20 张）禁止对本方/农民执行任何桌面扣牌（防亮底/动画残影误扣己:Q 等）。
        let effectivePreStep7LandlordSeat: LandlordSeat = {
            if landlordSeat != .unknown { return landlordSeat }
            if tracker.knownHandTotal == 17 {
                if report.leftRemainingCount == 20 { return .leftOpponent }
                if report.rightRemainingCount == 20 { return .rightOpponent }
            }
            return .unknown
        }()
        let preStep7LandlordCount: Int? = {
            switch effectivePreStep7LandlordSeat {
            case .leftOpponent: return report.leftRemainingCount ?? activeLedger?.leftCount ?? exclusionEngine.lastValidLeftCount
            case .rightOpponent: return report.rightRemainingCount ?? activeLedger?.rightCount ?? exclusionEngine.lastValidRightCount
            default: return nil
            }
        }()
        let isPreOpeningPeasantGhostSelfGuard = (effectivePreStep7LandlordSeat == .leftOpponent || effectivePreStep7LandlordSeat == .rightOpponent)
            && (preStep7LandlordCount == 20)
            && tracker.playHistory.isEmpty
            && (tracker.knownHandTotal == 17)
            && (report.confirmedHandCards.count == 17)
        func isBlockedByPreOpeningPeasantGuard(_ seat: PlayerSeat) -> Bool {
            guard isPreOpeningPeasantGhostSelfGuard else { return false }
            return seat == .selfSeat
        }

        var hadDuplicateSeat = false
        var hadReviewSeat = false
        var hadBlockingError = false
        var sawOpponentShowdownTable = false
        var ledgerHandledSeats: Set<PlayerSeat> = []

        // v1.2.2 防自锁闭环 2 & 4: 可见出牌十位'1'自动补全 + 无牌单帧暴跌1帧缓刑 + 合法回弹同步账本
        let prevBadgeLeft = exclusionEngine.lastValidLeftCount ?? activeLedger?.leftCount ?? previousReport?.leftRemainingCount
        let prevBadgeRight = exclusionEngine.lastValidRightCount ?? activeLedger?.rightCount ?? previousReport?.rightRemainingCount
        let isFormalForProbation = exclusionEngine.isFormalStageLatched || activeLedger != nil || tracker.playedCardsTotal > 0

        func visibleNewPlayCount(for seat: PlayerSeat, prevCount: Int?) -> Int? {
            for play in candidates where play.seat == seat && play.status == "visible" && !play.cards.isEmpty {
                let conf = play.minConfidence ?? minConf ?? 1.0
                guard conf >= tracker.confidenceThreshold, DoudizhuRules.classify(play.cards) != nil else { continue }
                if let fp = play.fingerprint, fp == fingerprintsBeforeFrame[seat] { continue }
                if isStaleLingeringOpponentPlay(seat: seat, cards: play.cards, currentBadge: prevCount) { continue }
                return play.cards.count
            }
            return nil
        }

        let visCountLeft = visibleNewPlayCount(for: .left, prevCount: prevBadgeLeft)
        let visCountRight = visibleNewPlayCount(for: .right, prevCount: prevBadgeRight)
        let rawLeftCliff = isFormalForProbation && visCountLeft == nil
            && prevBadgeLeft.map { (11...20).contains($0) } == true
            && report.leftRemainingCount.map { (0...9).contains($0) } == true
            && (prevBadgeLeft! - report.leftRemainingCount!) >= 6
        let rawRightCliff = isFormalForProbation && visCountRight == nil
            && prevBadgeRight.map { (11...20).contains($0) } == true
            && report.rightRemainingCount.map { (0...9).contains($0) } == true
            && (prevBadgeRight! - report.rightRemainingCount!) >= 6
        let bothSidesCliffDropped = rawLeftCliff && rawRightCliff

        func resolveEffectiveCount(
            seat: PlayerSeat,
            raw: Int?,
            prev: Int?,
            visibleK: Int?,
            isSingleSideCliff: Bool
        ) -> Int? {
            let sName = seatDisplayName(seat)
            guard let rawVal = raw else {
                return nil
            }
            if let p = prev, (11...20).contains(p),
               let k = visibleK, (1...6).contains(k),
               (0...9).contains(rawVal),
               (p - k) == (rawVal + 10) {
                pendingCliffDropProbationBySeat[seat] = nil
                notes.append("角标十位遮挡自动补全(\(sName):误读\(rawVal)→\(p - k))")
                return p - k
            }
            if isSingleSideCliff, !bothSidesCliffDropped, let p = prev {
                if pendingCliffDropProbationBySeat[seat] == nil {
                    pendingCliffDropProbationBySeat[seat] = rawVal
                    notes.append("无桌面牌断崖掉牌1帧缓刑(\(sName):\(p)→疑\(rawVal)，暂维持\(p))")
                    return p
                } else {
                    pendingCliffDropProbationBySeat[seat] = nil
                    notes.append("无桌面牌连续第2帧确认(\(sName):\(p)→\(rawVal))")
                    return rawVal
                }
            }
            pendingCliffDropProbationBySeat[seat] = nil
            return rawVal
        }

        let effectiveLeftCount = resolveEffectiveCount(
            seat: .left,
            raw: report.leftRemainingCount,
            prev: prevBadgeLeft,
            visibleK: visCountLeft,
            isSingleSideCliff: rawLeftCliff
        )
        let effectiveRightCount = resolveEffectiveCount(
            seat: .right,
            raw: report.rightRemainingCount,
            prev: prevBadgeRight,
            visibleK: visCountRight,
            isSingleSideCliff: rawRightCliff
        )

        if let ledger = activeLedger {
            if let effL = effectiveLeftCount,
               effL > ledger.leftCount,
               let maxL = exclusionEngine.maxLegalRemainingCount(for: .left),
               effL <= maxL {
                ledger.healReboundCount(seat: .left, to: effL)
            }
            if let effR = effectiveRightCount,
               effR > ledger.rightCount,
               let maxR = exclusionEngine.maxLegalRemainingCount(for: .right),
               effR <= maxR {
                ledger.healReboundCount(seat: .right, to: effR)
            }
        }

        struct PendingCommitPlay {
            let seat: PlayerSeat
            let cards: [CardRank]
            let eventId: String
            let confidence: Double
            let deductFromSelfHand: Bool
            let fingerprint: String?
            let ledgerKey: AtomicCommittedKey?
            let isMysteryReclaim: Bool
        }
        var pendingCommitPlays: [PendingCommitPlay] = []

        if let ledger = activeLedger,
           effectiveLeftCount != nil || effectiveRightCount != nil || !selfHealedCardsThisFrame.isEmpty || candidates.contains(where: { $0.seat == .selfSeat && $0.status == "visible" && !$0.cards.isEmpty }) {
            var leftVec: [Int]? = nil
            var rightVec: [Int]? = nil
            var leftConf = minConf ?? 1.0
            var rightConf = minConf ?? 1.0
            var mySig: MoveSignature? = nil

            for play in candidates where play.status == "visible" && !play.cards.isEmpty {
                let effConf = play.minConfidence ?? minConf ?? 1.0
                guard effConf >= tracker.confidenceThreshold else { continue }
                if isBlockedByPreOpeningPeasantGuard(play.seat) {
                    continue
                }
                if play.seat == .left || play.seat == .right {
                    let seatBadge = (play.seat == .left) ? effectiveLeftCount : effectiveRightCount
                    if isStaleLingeringOpponentPlay(seat: play.seat, cards: play.cards, currentBadge: seatBadge) {
                        continue
                    }
                    if let fp = play.fingerprint, fp == fingerprintsBeforeFrame[play.seat] {
                        continue
                    }
                }
                switch play.seat {
                case .left:
                    leftVec = AtomicCardAlgebra.vecFromRanks(play.cards)
                    leftConf = effConf
                case .right:
                    rightVec = AtomicCardAlgebra.vecFromRanks(play.cards)
                    rightConf = effConf
                case .selfSeat:
                    mySig = AtomicCardAlgebra.classifyMove(AtomicCardAlgebra.vecFromRanks(play.cards))
                case .top:
                    break
                }
            }
            if mySig == nil && !selfHealedCardsThisFrame.isEmpty {
                mySig = AtomicCardAlgebra.classifyMove(AtomicCardAlgebra.vecFromRanks(selfHealedCardsThisFrame))
            }

            let ledgerOutcome = ledger.observeFrame(
                ts: report.recognizedAt.timeIntervalSince1970,
                cLeft: effectiveLeftCount,
                cRight: effectiveRightCount,
                tableLeft: leftVec,
                tableRight: rightVec,
                myPlayedSig: mySig,
                autoSolveHidden: false
            )
            for committed in ledgerOutcome.committedPlays {
                let eid = "ledger:\(tracker.roundId):\(committed.key.player.rawValue):\(committed.key.cBefore)->\(committed.key.cAfter)"
                let effConf = (committed.seat == .left ? leftConf : rightConf)
                let matchingFp = candidates.first(where: { $0.seat == committed.seat })?.fingerprint
                pendingCommitPlays.append(
                    PendingCommitPlay(
                        seat: committed.seat,
                        cards: committed.cards,
                        eventId: eid,
                        confidence: effConf,
                        deductFromSelfHand: false,
                        fingerprint: matchingFp,
                        ledgerKey: committed.key,
                        isMysteryReclaim: false
                    )
                )
                ledgerHandledSeats.insert(committed.seat)
            }
        }

        for play in candidates {
            if ledgerHandledSeats.contains(play.seat) {
                continue
            }
            let sName = seatDisplayName(play.seat)
            let cardsText = play.cards.map(\.displayTitle).joined(separator: " ")
            guard play.status == "visible" && !play.cards.isEmpty else {
                skippedReasons.append("\(sName)桌面字形遮挡或未闭合，已跳过")
                hadReviewSeat = true
                continue
            }

            if isBlockedByPreOpeningPeasantGuard(play.seat) {
                hadDuplicateSeat = true
                dedupParts.append("地主20张未首出，拦截农民/本方残影牌(\(sName):\(cardsText))")
                continue
            }

            if play.seat == .left || play.seat == .right {
                let seatBadge = (play.seat == .left) ? effectiveLeftCount : effectiveRightCount
                if isStaleLingeringOpponentPlay(seat: play.seat, cards: play.cards, currentBadge: seatBadge) {
                    lastCommittedTablePlayBySeat[play.seat]?.stillVisibleOnTable = true
                    if let fp = play.fingerprint {
                        activeFingerprintBySeat[play.seat] = fp
                    }
                    hadDuplicateSeat = true
                    dedupParts.append("\(sName)同事务去重(滞留跳过)")
                    continue
                }
            }

            // v0.9.6：上一帧已登记的同一手牌仍停在桌上且角标未再下降 -> 同事务去重（不重复扣牌），
            // 优先于悬案/待定事务拦截，杜绝「同牌滞留」被误判为需人工确认座位。
            if (play.seat == .left || play.seat == .right),
               let fp = play.fingerprint,
               fp == fingerprintsBeforeFrame[play.seat] {
                let seatCount = (play.seat == .left) ? effectiveLeftCount : effectiveRightCount
                let lastCount = (play.seat == .left) ? exclusionEngine.lastValidLeftCount : exclusionEngine.lastValidRightCount
                let countNotDropped: Bool = {
                    guard let curr = seatCount, let prev = lastCount else { return true }
                    return curr >= prev
                }()
                if countNotDropped {
                    activeFingerprintBySeat[play.seat] = fp
                    hadDuplicateSeat = true
                    dedupParts.append("\(sName)同事务去重(同牌滞留·角标未降)")
                    continue
                }
            }

            var isMysteryReclaimForPlay = false
            if let ledger = activeLedger,
               (play.seat == .left || play.seat == .right),
               let seatCount = (play.seat == .left ? effectiveLeftCount : effectiveRightCount) {
                if let tx = ledger.hasActivePendingTx(for: play.seat) {
                    let isMultiHandJumpWithValidTable = play.cards.count < tx.size
                        && (play.minConfidence ?? minConf ?? 1.0) >= tracker.confidenceThreshold
                        && DoudizhuRules.classify(play.cards) != nil
                        && play.fingerprint != activeFingerprintBySeat[play.seat]
                    if !isMultiHandJumpWithValidTable {
                        skippedReasons.append("\(sName)(\(cardsText))与角标降幅/牌型或外边余量不匹配，已拦截")
                        hadReviewSeat = true
                        continue
                    }
                } else {
                    // v0.9.6.1 悬案次帧补认领：若该座位存在未核销悬案且本帧首次看清合法桌面牌，严禁被「角标未降」误杀。
                    let seatPendingGap = max(
                        exclusionEngine.pendingMissingCount(for: play.seat),
                        ledger.unresolvedMissingCount(for: play.seat)
                    )
                    let globalPendingDelta: Int = {
                        if let l = effectiveLeftCount, let r = effectiveRightCount {
                            return max(0, tracker.unknownOutsideHandTotal - (l + r))
                        }
                        return max(0, ledger.audit().missingDelta)
                    }()
                    let sortedPlayCards = play.cards.sorted { $0.power > $1.power }
                    let lastCommitted = lastCommittedTablePlayBySeat[play.seat]
                    let sameAsLastCommitted: Bool = {
                        guard let prev = lastCommitted, prev.sortedCards == sortedPlayCards else { return false }
                        return prev.expectedRemainingCount == nil || prev.expectedRemainingCount == seatCount
                    }()
                    let fpRepeated = (play.fingerprint != nil && play.fingerprint == fingerprintsBeforeFrame[play.seat])
                    let effConfForReclaim = play.minConfidence ?? minConf ?? 1.0
                    let playVec = AtomicCardAlgebra.vecFromRanks(play.cards)
                    let canReclaimMystery = seatPendingGap > 0
                        && play.cards.count <= seatPendingGap
                        && play.cards.count <= globalPendingDelta
                        && !ledger.hasCommittedBadgeCount(seatCount, for: play.seat)
                        && !sameAsLastCommitted
                        && !fpRepeated
                        && effConfForReclaim >= tracker.confidenceThreshold
                        && DoudizhuRules.classify(play.cards) != nil
                        && isSuperset(tracker.unknownOutsideHand, of: countMap(play.cards))
                        && AtomicCardAlgebra.vecLe(playVec, ledger.wPool)

                    if canReclaimMystery {
                        isMysteryReclaimForPlay = true
                    } else {
                        hadDuplicateSeat = true
                        dedupParts.append("\(sName)同事务/角标未降跳过")
                        continue
                    }
                }
            }

            let isCurrentSelfDrop = (play.seat == .selfSeat && selfPlayMatchedHandDrop)
            if let fp = play.fingerprint, fp == activeFingerprintBySeat[play.seat], !isCurrentSelfDrop {
                hadDuplicateSeat = true
                dedupParts.append("\(sName)同指纹跳过")
                continue
            }

            let effectiveConf = play.minConfidence ?? minConf ?? 1.0
            if effectiveConf < tracker.confidenceThreshold {
                skippedReasons.append("\(sName)(\(cardsText))置信度 \(String(format: "%.2f", effectiveConf)) 低于阈值")
                hadBlockingError = true
                continue
            }

            guard DoudizhuRules.classify(play.cards) != nil else {
                skippedReasons.append("\(sName)(\(cardsText))非合法牌型（疑为终局摊牌或残缺牌面），已安全跳过")
                hadReviewSeat = true
                if play.seat == .left || play.seat == .right {
                    sawOpponentShowdownTable = true
                }
                continue
            }

            // Layer 3 safety arbitration for CoreML-rescued plays: verify badge drop count matches rescued card count when valid.
            if play.isCoreMLRescued && (play.seat == .left || play.seat == .right) {
                let currBadge = (play.seat == .left) ? effectiveLeftCount : effectiveRightCount
                let prevBadge = (play.seat == .left)
                    ? (activeLedger?.leftCount ?? exclusionEngine.lastValidLeftCount)
                    : (activeLedger?.rightCount ?? exclusionEngine.lastValidRightCount)
                if let curr = currBadge, let prev = prevBadge, curr < prev {
                    let drop = prev - curr
                    let seatGap = max(
                        exclusionEngine.pendingMissingCount(for: play.seat),
                        activeLedger?.unresolvedMissingCount(for: play.seat) ?? 0
                    )
                    if play.cards.count != drop && (seatGap == 0 || play.cards.count > seatGap) {
                        skippedReasons.append("\(sName)(\(cardsText))CoreML救场张数(\(play.cards.count))与角标降幅(\(drop))不一致，已安全拦截")
                        hadReviewSeat = true
                        continue
                    }
                }
            }

            var deductSelf = true
            if play.seat == .selfSeat && tracker.knownHandTotal > 0 {
                let neededCounts = countMap(play.cards)
                if isSuperset(tracker.knownHand, of: neededCounts) {
                    deductSelf = true
                } else {
                    let isMidGameColdStart = wasInitialHandSync
                        && tracker.knownHandTotal < 17
                        && ((report.leftRemainingCount ?? 17) < 17 || (report.rightRemainingCount ?? 17) < 17)
                    if isMidGameColdStart {
                        // Mid-game first screenshot: centered cards belong to self's already-played hand and are not in current hand row.
                        deductSelf = false
                    } else {
                        // Guard against ghost/overlay cards on table (or self play already synced from hand reduction) — NEVER deduct unknown pool!
                        if play.cards.count <= 2 && tracker.playedCardsTotal == 0 {
                            dedupParts.append("\(sName)非当前己方手牌子集(\(cardsText))，判定残影跳过")
                        } else {
                            dedupParts.append("\(sName)非当前己方手牌子集或已由前序手牌同步覆盖")
                        }
                        activeFingerprintBySeat[play.seat] = play.fingerprint
                        hadDuplicateSeat = true
                        continue
                    }
                }
            }

            seqCounter += 1
            let fp = play.fingerprint ?? "nofp-\(seqCounter)"
            let eid: String = isMysteryReclaimForPlay
                ? "reclaim:\(tracker.roundId):\(play.seat.rawValue):\(fp):\(seqCounter)"
                : "auto:\(tracker.roundId):\(play.seat.rawValue):\(fp)"
            pendingCommitPlays.append(
                PendingCommitPlay(
                    seat: play.seat,
                    cards: play.cards,
                    eventId: eid,
                    confidence: effectiveConf,
                    deductFromSelfHand: deductSelf,
                    fingerprint: play.fingerprint,
                    ledgerKey: nil,
                    isMysteryReclaim: isMysteryReclaimForPlay
                )
            )
        }

        // A2: Sort simultaneous frame plays into strict counter-clockwise / beat precedence BEFORE appending to playHistory.
        let orderedPairs = DouZeroOfficialFeatureBuilder.orderSimultaneousFramePlays(
            pendingCommitPlays.map { (seat: $0.seat, cards: $0.cards) },
            previousActor: tracker.playHistory.last?.seat,
            landlordSeat: landlordSeat
        )
        let orderedCommits: [PendingCommitPlay] = orderedPairs.compactMap { pair in
            pendingCommitPlays.first { $0.seat == pair.seat }
        }

        let historyCountBeforeFrameCommits = tracker.playHistory.count
        for item in orderedCommits {
            let sName = seatDisplayName(item.seat)
            let cardsText = item.cards.map(\.displayTitle).joined(separator: " ")
            let ok = tracker.recordPlay(
                eventId: item.eventId,
                player: item.seat,
                cards: item.cards,
                confidence: item.confidence,
                enforceBeatRule: false,
                deductFromSelfHand: item.deductFromSelfHand
            )
            if ok && tracker.verifyFiveViewConservation() {
                mutated = true
                autoRegisteredEventCount += 1
                if item.seat == .selfSeat {
                    for c in item.cards {
                        confirmedSelfTablePlayedMap[c, default: 0] += 1
                    }
                }
                let committedBadgeCount: Int? = {
                    switch item.seat {
                    case .left:
                        if let c = effectiveLeftCount { return c }
                        if let base = activeLedger?.leftCount ?? exclusionEngine.lastValidLeftCount {
                            return max(0, base - item.cards.count)
                        }
                        return nil
                    case .right:
                        if let c = effectiveRightCount { return c }
                        if let base = activeLedger?.rightCount ?? exclusionEngine.lastValidRightCount {
                            return max(0, base - item.cards.count)
                        }
                        return nil
                    case .selfSeat:
                        return tracker.knownHandTotal
                    case .top:
                        return activeLedger?.topCount
                    }
                }()
                lastCommittedTablePlayBySeat[item.seat] = CommittedSeatPlayState(
                    sortedCards: item.cards.sorted { $0.power > $1.power },
                    expectedRemainingCount: committedBadgeCount,
                    stillVisibleOnTable: true
                )
                if item.isMysteryReclaim && (item.seat == .left || item.seat == .right) {
                    _ = activeLedger?.reclaimUnresolvedPlay(seat: item.seat, cards: item.cards)
                    exclusionEngine.reclaimMysteryCards(seat: item.seat, cards: item.cards)
                    if tracker.playHistory.count >= 2 {
                        let prevRec = tracker.playHistory[tracker.playHistory.count - 2]
                        let currRec = tracker.playHistory[tracker.playHistory.count - 1]
                        if currRec.seat == item.seat,
                           prevRec.seat != item.seat,
                           let prevPlay = DoudizhuRules.classify(prevRec.cards),
                           let currPlay = DoudizhuRules.classify(currRec.cards),
                           DoudizhuRules.canBeat(prevPlay, target: currPlay),
                           !DoudizhuRules.canBeat(currPlay, target: prevPlay) {
                            tracker.reorderLastTwoPlaysIfNeeded(firstSeat: item.seat, secondSeat: prevRec.seat)
                        }
                    }
                    notes.append("悬案补认领(\(sName)): \(cardsText)")
                    recordedDeductions.append("悬案补认领(\(sName)):\(cardsText)[MysteryReclaim]")
                } else {
                    if item.ledgerKey == nil && (item.seat == .left || item.seat == .right) {
                        let seatBadgeWasNil = (item.seat == .left ? effectiveLeftCount : effectiveRightCount) == nil
                        if seatBadgeWasNil {
                            _ = activeLedger?.recordExternalTablePlay(seat: item.seat, cards: item.cards)
                        } else {
                            _ = activeLedger?.applyExternalDeduction(cards: item.cards)
                        }
                    }
                    notes.append("自动记牌(\(sName)): \(cardsText)")
                    let tag = item.ledgerKey != nil ? "账本零延迟扣牌(\(sName)):\(cardsText)[AtomicCardLedger]" : "常规桌面扣牌(\(sName)):\(cardsText)[recordPlay]"
                    recordedDeductions.append(tag)
                }
                if let fp = item.fingerprint {
                    activeFingerprintBySeat[item.seat] = fp
                }
                registeredPlaysThisFrame.append((seat: item.seat, cards: item.cards))
            } else {
                let detail = tracker.anomalies.last?.detail ?? "规则/余牌守恒校验拦截"
                skippedReasons.append("\(sName)(\(cardsText))被守恒拦截：\(detail)")
                hadBlockingError = true
            }
        }

        // If self hand healing happened on the same frame as a visible beaten opponent play, ensure playHistory order matches beat rule.
        if !selfHealedCardsThisFrame.isEmpty,
           let oppPlay = orderedCommits.first(where: { $0.seat == .left || $0.seat == .right }),
           let healSig = DoudizhuRules.classify(selfHealedCardsThisFrame),
           let oppSig = DoudizhuRules.classify(oppPlay.cards),
           DoudizhuRules.canBeat(oppSig, target: healSig),
           !DoudizhuRules.canBeat(healSig, target: oppSig) {
            tracker.reorderLastTwoPlaysIfNeeded(firstSeat: .selfSeat, secondSeat: oppPlay.seat)
        }
        let historyCountAfterFrameCommits = tracker.playHistory.count

        // 7b. Lock round landlord identity (20-card physical conservation + 3-seat golden hat dual insurance) BEFORE Rule 5 runs.
        let leftTblCnt = report.tablePlays.first(where: { $0.seat == .left && $0.status == "visible" })?.cards.count ?? 0
        let rightTblCnt = report.tablePlays.first(where: { $0.seat == .right && $0.status == "visible" })?.cards.count ?? 0
        let landlordEval: LandlordIdentityEvaluation = LandlordIdentityRecognizer.evaluateDualInsurance(
            existingLocked: landlordSeat,
            existingSource: landlordLockSource,
            selfHandCount: tracker.knownHandTotal,
            hasOpeningSelfHand: tracker.hasSelfHand,
            playedTotal: tracker.playedCardsTotal,
            leftCount: effectiveLeftCount,
            rightCount: effectiveRightCount,
            leftTableCount: leftTblCnt,
            rightTableCount: rightTblCnt,
            publicKittyVisible: !report.publicKittyDetected.isEmpty,
            hatResult: report.landlordHatResult
        )
        if landlordEval.seat != .unknown {
            let changed = (landlordSeat != landlordEval.seat)
            landlordSeat = landlordEval.seat
            landlordLockSource = landlordEval.source
            if let playerSeat = landlordEval.seat.playerSeat {
                tracker.setLockedLandlordIfNeeded(playerSeat)
            }
            if changed {
                notes.append("锁定地主：\(landlordEval.seat.displayTitle)(\(landlordEval.source.rawValue))")
            }
        }
        if let conflictNote = landlordEval.conflictNote {
            notes.append(conflictNote)
        }

        // 7c. Lock 3-card public kitty once read cleanly from top-center mini cards or doubling enlarged display.
        if lockedPublicKitty.isEmpty && report.publicKittyDetected.count == 3 {
            lockedPublicKitty = report.publicKittyDetected
            publicKittyLockSource = report.publicKittySource ?? .topCenterMini
            tracker.setLockedPublicKittyMetadata(lockedPublicKitty)
            notes.append("锁定明底牌(\(publicKittyLockSource?.rawValue ?? "底牌")): \(lockedPublicKitty.map(\.displayTitle).joined(separator: " "))")
        }

        // 8. Opening kitty-pending protection (17/17/17 deal or bidding stage: never misreport 漏3张!),
        //    otherwise run opponent card count reconciliation & unique-solution dynamic exclusion propagation.
        let hasVisibleOpponentPlay = !ignoredKittyFlipAnimationThisFrame && report.tablePlays.contains {
            ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !$0.cards.isEmpty
        }
        let isThreeSeventeenDeal = (tracker.knownHandTotal == 17)
            && (effectiveLeftCount == 17)
            && (effectiveRightCount == 17)
        let isBiddingZeroPlay = (report.isBiddingOrDoublingStage || preStep7LifecyclePhase == .bidding)
            && tracker.knownHandTotal == 17
            && effectiveLeftCount != 20
            && effectiveRightCount != 20
        let shouldEnterKittyPending = tracker.playedCardsTotal == 0
            && !hasVisibleOpponentPlay
            && (isThreeSeventeenDeal || isBiddingZeroPlay)

        if shouldEnterKittyPending {
            isKittyPending = true
            lifecyclePhase = .bidding
            tracker.markKittyPending()
            let screenOpp = (effectiveLeftCount != nil && effectiveRightCount != nil)
                ? (effectiveLeftCount! + effectiveRightCount!)
                : nil
            reconciliationSummary = ReconciliationSummary(
                isFormalPlayStage: false,
                bookUnknownTotal: tracker.unknownOutsideHandTotal,
                screenOpponentTotal: screenOpp,
                leftCount: effectiveLeftCount,
                rightCount: effectiveRightCount,
                delta: 0,
                activeMysteriesCount: 0,
                alertLevel: .normal,
                pipAlertText: nil,
                statusDetail: "三家17张待落底牌（余37含3张底牌，禁止误报漏3张）",
                exclusionRuleHits: ["底牌未落位保护(.kittyPending)"],
                autoDeducedPlays: [],
                highlightedCandidateRanks: [],
                conflictReason: nil,
                skippedReconciliationReason: nil,
                landlordGuaranteedKitty: [],
                landlordEndgameKittyLocked: false
            )
            landlordGuaranteedKitty = []
            currentExclusionHits = reconciliationSummary.exclusionRuleHits
            notes.append("待落底牌状态（余37，免报漏3张）")
        } else if !hadBlockingError || (effectiveLeftCount != nil && effectiveRightCount != nil) {
            if isKittyPending {
                isKittyPending = false
                syncOrInitializeLedgerIfNeeded(tracker: tracker, report: report, forceRelock: true)
            }
            lifecyclePhase = .playing
            let preStep8LedgerSnap = activeLedger?.makeSnapshot()
            let preStep8TrackerSnap = tracker.makeSnapshot()
            let preStep8History = tracker.roundHistory
            let preStep8Mysteries = exclusionEngine.mysteries
            let preStep8Left = exclusionEngine.lastValidLeftCount
            let preStep8Right = exclusionEngine.lastValidRightCount
            let preStep8RecLeft = exclusionEngine.recordedLeftPlaysCount
            let preStep8RecRight = exclusionEngine.recordedRightPlaysCount

            let inferredSelfPlay: HandPlay? = (!selfHealedCardsThisFrame.isEmpty ? DoudizhuRules.classify(selfHealedCardsThisFrame) : nil)
            let tableKittyPendingNotice = (report.publicKittySource == .topCenterMini) ? [] : report.publicKittyDetected
            let reconResult = exclusionEngine.reconcileAndResolve(
                tracker: tracker,
                roundHistory: tracker.roundHistory,
                screenLeftCount: effectiveLeftCount,
                screenRightCount: effectiveRightCount,
                leftRejectionReason: report.leftCountRejectionReason,
                rightRejectionReason: report.rightCountRejectionReason,
                registeredPlaysThisFrame: registeredPlaysThisFrame,
                selfHealedCountThisFrame: selfHealedCountThisFrame,
                selfInferredPlay: inferredSelfPlay,
                publicKittyOnTable: tableKittyPendingNotice,
                lockedPublicKitty: lockedPublicKitty
            )
            reconciliationSummary = reconResult.summary
            landlordGuaranteedKitty = reconResult.summary.landlordGuaranteedKitty
            currentExclusionHits = reconResult.summary.exclusionRuleHits
            if !reconResult.deducedPlays.isEmpty {
                mutated = true
                for play in reconResult.deducedPlays {
                    _ = activeLedger?.applyExternalDeduction(cards: play.cards)
                }
                if var undoSnap = exclusionEngine.lastDeductionUndoSnapshot {
                    undoSnap.ledgerSnapshot = preStep8LedgerSnap
                    lastAutoDeductionSnapshot = undoSnap
                }
                let desc = reconResult.deducedPlays.map { "\(seatDisplayName($0.seat)):\($0.cards.map(\.displayTitle).joined(separator: " "))" }.joined(separator: "；")
                currentDeducedPlay = desc
                notes.append("唯一解自动补扣(\(desc))")
                recordedDeductions.append("排除法补扣:\(desc)[MissingPlayExclusion]")
            } else if let ledger = activeLedger {
                let cOut = ledger.leftCount + ledger.rightCount
                let nonzeroCount = ledger.wPool.filter { $0 > 0 }.count
                let ledgerDelta = AtomicCardAlgebra.vecSum(ledger.wPool) - cOut
                if ledgerDelta > 0 && (cOut == 0 || nonzeroCount == 1) {
                    let extraDeduced = ledger.resolveUniqueHiddenPlays()
                    if !extraDeduced.isEmpty {
                        var appliedDescriptions: [String] = []
                        var appliedHits: [String] = []
                        var undoSeat: PlayerSeat? = nil
                        var undoCards: [CardRank] = []
                        for item in extraDeduced {
                            seqCounter += 1
                            let eid = "ledger-unique:\(tracker.roundId):\(seqCounter):\(item.seat.rawValue)"
                            if tracker.recordPlay(
                                eventId: eid,
                                player: item.seat,
                                cards: item.cards,
                                confidence: 1.0,
                                enforceBeatRule: false,
                                deductFromSelfHand: false
                            ) {
                                mutated = true
                                exclusionEngine.registerExternalConfirmedPlay(seat: item.seat, cards: item.cards)
                                undoSeat = undoSeat ?? item.seat
                                undoCards.append(contentsOf: item.cards)
                                appliedHits.append(item.theorem)
                                appliedDescriptions.append("\(seatDisplayName(item.seat)):\(item.cards.map(\.displayTitle).joined(separator: " "))")
                            }
                        }
                        if let uSeat = undoSeat, !undoCards.isEmpty {
                            lastAutoDeductionSnapshot = AutoDeductionUndoSnapshot(
                                trackerSnapshot: preStep8TrackerSnap,
                                roundHistory: preStep8History,
                                mysteries: preStep8Mysteries,
                                lastValidLeftCount: preStep8Left,
                                lastValidRightCount: preStep8Right,
                                deducedSeat: uSeat,
                                deducedCards: undoCards,
                                ruleHits: appliedHits,
                                triggeredAt: Date(),
                                recordedLeftPlaysCount: preStep8RecLeft,
                                recordedRightPlaysCount: preStep8RecRight,
                                ledgerSnapshot: preStep8LedgerSnap
                            )
                            let refreshed = exclusionEngine.refreshAfterManualAdjustment(tracker: tracker, roundHistory: tracker.roundHistory)
                            reconciliationSummary = refreshed.summary
                            landlordGuaranteedKitty = refreshed.summary.landlordGuaranteedKitty
                            currentExclusionHits = appliedHits + refreshed.summary.exclusionRuleHits
                            let desc = appliedDescriptions.joined(separator: "；")
                            currentDeducedPlay = desc
                            notes.append("唯一解自动补扣(\(desc))")
                            recordedDeductions.append("账本唯一解补扣:\(desc)[resolveUniqueHiddenPlays]")
                        }
                    }
                }
            }
            if currentDeducedPlay == nil, let alert = reconciliationSummary.pipAlertText {
                notes.append(alert)
            }
            if let conflict = reconciliationSummary.conflictReason {
                skippedReasons.append(conflict)
            } else if let skipNote = reconciliationSummary.skippedReconciliationReason {
                skippedReasons.append(skipNote)
            }
        }

        // v0.9.6 时序校正：排除法/账本唯一解补扣的「前序漏拍」在时间线上必然早于本帧桌面新出牌，
        // 必须前插到本帧登记的出牌之前，保证 last_move 永远指向最新一手有效牌。
        let deducedTrailingCount = tracker.playHistory.count - historyCountAfterFrameCommits
        let currentFrameCommitCount = historyCountAfterFrameCommits - historyCountBeforeFrameCommits
        if deducedTrailingCount > 0 && currentFrameCommitCount > 0 {
            tracker.moveTrailingPlays(count: deducedTrailingCount, beforePrecedingCount: currentFrameCommitCount)
            recordedDeductions.append("补扣时序前插(\(deducedTrailingCount)手置于本帧\(currentFrameCommitCount)手之前)[时序校正]")
        }

        // v0.9.6 终局检测：对手本帧出完最后一张（上帧余牌 <= 本帧出牌张数）或桌面出现终局摊牌非法牌面。
        let opponentFinishedThisFrame: Bool = {
            if sawOpponentShowdownTable { return true }
            for play in report.tablePlays where (play.seat == .left || play.seat == .right) && play.status == "visible" && !play.cards.isEmpty {
                let prior = (play.seat == .left) ? priorLeftCount : priorRightCount
                let curr = (play.seat == .left) ? effectiveLeftCount : effectiveRightCount
                let isNewPlay = (play.fingerprint == nil) || (play.fingerprint != fingerprintsBeforeFrame[play.seat])
                let countConsistentWithFinish = (curr == nil) || (curr == 0) || (prior.map { curr! < $0 } ?? false)
                if isNewPlay, countConsistentWithFinish, let p = prior, p > 0, p <= play.cards.count {
                    return true
                }
            }
            for play in registeredPlaysThisFrame where play.seat == .left || play.seat == .right {
                let prior = (play.seat == .left) ? priorLeftCount : priorRightCount
                if let p = prior, p > 0, p <= play.cards.count {
                    return true
                }
            }
            return false
        }()
        if opponentFinishedThisFrame {
            notes.append("检测到对手出完/终局摊牌，斗零与语音已拦截")
        }

        previousReport = report
        if tracker.knownHandTotal > 0 {
            liveSelfHand = tracker.knownHand
        } else if !report.confirmedHandCards.isEmpty {
            liveSelfHand = countMap(report.confirmedHandCards)
        } else {
            liveSelfHand = CardRank.emptyCountMap()
        }

        // Update anti-occlusion roundBaseline only from verified non-occluded frame signals (never lower baseline on tentative heals).
        if !canBypassSelfHandNoise && !pendingSelfHandHealAddedThisFrame && tracker.knownHandTotal > 0 {
            if report.handUnrecognizedCount == 0
                && !report.confirmedHandCards.isEmpty
                && (handMinConf ?? 1.0) >= tracker.confidenceThreshold
                && nonZeroHandMap(countMap(report.confirmedHandCards)) == nonZeroHandMap(tracker.knownHand) {
                roundBaseline.validSelfHand = RoundBaselineState.encodeHandMap(tracker.knownHand)
                roundBaseline.validSelfCount = tracker.knownHandTotal
            } else if roundBaseline.validSelfHand.isEmpty {
                roundBaseline.validSelfHand = RoundBaselineState.encodeHandMap(tracker.knownHand)
                roundBaseline.validSelfCount = tracker.knownHandTotal
            }
        }
        if let safeLeft = exclusionEngine.lastValidLeftCount ?? activeLedger?.leftCount {
            roundBaseline.validLeftCount = safeLeft
        } else if let obsL = effectiveLeftCount, (report.leftCountConfidence ?? 1.0) >= 0.80, !hadBlockingError {
            roundBaseline.validLeftCount = obsL
        }
        if let safeRight = exclusionEngine.lastValidRightCount ?? activeLedger?.rightCount {
            roundBaseline.validRightCount = safeRight
        } else if let obsR = effectiveRightCount, (report.rightCountConfidence ?? 1.0) >= 0.80, !hadBlockingError {
            roundBaseline.validRightCount = obsR
        }

        // v1.0.2 硬护栏 1（农民等待地主首出）：阵营已锁为农民且当前局历史为空或地主仍剩 20 张时，
        // 严禁加倍按钮误检触发 isSelfTurn / isFreeLead 或出牌推理。
        let isLockedPeasant = (landlordSeat == .leftOpponent || landlordSeat == .rightOpponent)
        let landlordKnownCount: Int? = {
            switch landlordSeat {
            case .leftOpponent:
                return effectiveLeftCount ?? activeLedger?.leftCount ?? exclusionEngine.lastValidLeftCount
            case .rightOpponent:
                return effectiveRightCount ?? activeLedger?.rightCount ?? exclusionEngine.lastValidRightCount
            default:
                return nil
            }
        }()
        let isPeasantAwaitingLandlordFirstPlay = isLockedPeasant
            && (tracker.playHistory.isEmpty || landlordKnownCount == 20)
        if isPeasantAwaitingLandlordFirstPlay || isIsolatedGreenHintOnlyInitial {
            effectiveIsSelfActionTurn = false
            effectiveIsFreeLeadTurn = false
            effectiveTurnHitFeatures = []
        }

        // v1.0.2 硬护栏 2（禁止误判自由先手）：桌面存在对手可见牌面 / 本帧刚登记对手出牌 / 命中炸弹特效遮挡保护 / 孤立单一黄橙或绿提示键。
        let hasVisibleOppPlayForTurn = !ignoredKittyFlipAnimationThisFrame && report.tablePlays.contains {
            ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !$0.cards.isEmpty
        }
        let registeredOppPlayThisFrame = registeredPlaysThisFrame.contains {
            ($0.seat == .left || $0.seat == .right) && !$0.cards.isEmpty
        }
        let isIsolatedSingleWeakTurnFeature: Bool = {
            let feats = report.selfTurnHitFeatures
            guard feats.count == 1 else { return false }
            return feats[0] == "亮黄橙出牌键" || feats[0] == "暗橙出牌键" || feats[0] == "亮绿提示键"
        }()
        let forbidFreeLeadThisFrame = hasVisibleOppPlayForTurn
            || registeredOppPlayThisFrame
            || triggeredBombOrEffectOcclusionGuard
            || isIsolatedSingleWeakTurnFeature
        if forbidFreeLeadThisFrame {
            effectiveIsFreeLeadTurn = false
        }

        // v2.0.1 叫牌阶段激活按钮联动：检出四键叫分制或双键抢地主制（非等待态）时，置 isSelfTurn = true 触发语音播报
        let isActiveBiddingDecisionTurn = (landlordSeat == .unknown)
            && (tracker.playedCardsTotal == 0)
            && (tracker.knownHandTotal == 17)
            && (report.biddingUIMode != .waitingPreview)
        if isActiveBiddingDecisionTurn {
            effectiveIsSelfActionTurn = true
            effectiveIsFreeLeadTurn = false
            let bidTag = "我方叫分/叫牌[\(report.biddingUIMode.logDescription)]"
            if !effectiveTurnHitFeatures.contains(bidTag) {
                effectiveTurnHitFeatures.append(bidTag)
            }
        }

        currentIsSelfTurn = effectiveIsSelfActionTurn || effectiveIsFreeLeadTurn
        turnEnteredSelfAction = !priorWasSelfTurn && currentIsSelfTurn
        if turnEnteredSelfAction {
            selfTurnSequenceId += 1
        }

        lastActionTurnFlag = effectiveIsSelfActionTurn
        lastFreeLeadFlag = effectiveIsFreeLeadTurn
        lastCannotBeatFlag = effectiveIsCannotBeatVisible

        didTriggerVoiceEvalThisFrame = scheduleDouZeroInferenceIfNeeded(
            tracker: tracker,
            report: report,
            registeredPlaysThisFrame: registeredPlaysThisFrame,
            triggerRecordId: frameDiagnosticId,
            forceNotifyOnTurnTransition: turnEnteredSelfAction || (effectiveIsFreeLeadTurn && !priorWasSelfTurn),
            opponentFinishedThisFrame: opponentFinishedThisFrame,
            forbidFreeLeadThisFrame: forbidFreeLeadThisFrame,
            isPeasantAwaitingLandlordFirstPlay: isPeasantAwaitingLandlordFirstPlay
        )
        let dedupLabel = dedupParts.isEmpty ? "未重复" : dedupParts.joined(separator: "；")
        let combinedRejection = skippedReasons.isEmpty ? nil : skippedReasons.joined(separator: "；")

        if !mutated {
            if hadBlockingError {
                let reason = combinedRejection ?? "安全守恒校验拦截（牌库未污染）"
                return finalize(
                    decision: .anomalyRejected,
                    summary: "安全守恒拦截：\(reason)",
                    cmp: cmp,
                    didMutate: false,
                    dedupStatus: dedupLabel,
                    rejectionReason: reason
                )
            }
            if hadReviewSeat {
                let reason = combinedRejection ?? "桌面识别结果未匹配标准牌型，待人工确认"
                return finalize(
                    decision: .manualReviewRequired,
                    summary: reason,
                    cmp: cmp,
                    didMutate: false,
                    dedupStatus: dedupLabel,
                    rejectionReason: reason
                )
            }
            if hadDuplicateSeat || report.tableStatus == "visible" {
                let hasAlert = (reconciliationSummary.pipAlertText != nil)
                return finalize(
                    decision: .duplicateSkipped,
                    summary: hasAlert ? (notes + skippedReasons).joined(separator: "；") : "桌面出牌未变化（\(dedupLabel)）",
                    cmp: cmp,
                    didMutate: false,
                    dedupStatus: dedupLabel,
                    dedupBlocked: hadDuplicateSeat || !skippedReasons.isEmpty || !hasAlert,
                    rejectionReason: combinedRejection
                )
            }
        }

        let finalDecision: AutoFrameDecision = {
            if currentDeducedPlay != nil { return .autoDeductionApplied }
            if mutated { return .acceptedAutoRegistered }
            return .duplicateSkipped
        }()
        let allParts = notes + skippedReasons
        let summaryText = allParts.isEmpty
            ? "第 \(tracker.roundSequence) 局空桌/手牌无变化（\(String(format: "%.1f", report.processingTimeMs)) ms）"
            : "\(allParts.joined(separator: "；"))（\(String(format: "%.1f", report.processingTimeMs)) ms）"
        return finalize(
            decision: finalDecision,
            summary: summaryText,
            cmp: cmp,
            didMutate: mutated,
            dedupStatus: dedupLabel,
            rejectionReason: combinedRejection
        )
    }

    private func visibleOpponentTablePlayFallback(
        from report: ScreenshotRecognitionReport
    ) -> (seat: PlayerSeat, cards: [CardRank], handPlay: HandPlay)? {
        let validOppPlays: [(seat: PlayerSeat, cards: [CardRank], handPlay: HandPlay)] = report.tablePlays.compactMap { play in
            guard (play.seat == .left || play.seat == .right),
                  play.status == "visible",
                  !play.cards.isEmpty,
                  let handPlay = DoudizhuRules.classify(play.cards) else {
                return nil
            }
            return (seat: play.seat, cards: play.cards.sorted { $0.power > $1.power }, handPlay: handPlay)
        }
        guard !validOppPlays.isEmpty else { return nil }
        if validOppPlays.count == 1 {
            return validOppPlays[0]
        }
        let a = validOppPlays[0]
        let b = validOppPlays[1]
        if DoudizhuRules.canBeat(b.handPlay, target: a.handPlay) && !DoudizhuRules.canBeat(a.handPlay, target: b.handPlay) {
            return b
        }
        if DoudizhuRules.canBeat(a.handPlay, target: b.handPlay) && !DoudizhuRules.canBeat(b.handPlay, target: a.handPlay) {
            return a
        }
        return validOppPlays.first(where: { $0.seat == .left }) ?? a
    }

    @discardableResult
    private func scheduleDouZeroInferenceIfNeeded(
        tracker: GameTrackerState,
        report: ScreenshotRecognitionReport,
        registeredPlaysThisFrame: [(seat: PlayerSeat, cards: [CardRank])],
        triggerRecordId: UUID? = nil,
        forceNotifyOnTurnTransition: Bool = false,
        opponentFinishedThisFrame: Bool = false,
        forbidFreeLeadThisFrame: Bool = false,
        isPeasantAwaitingLandlordFirstPlay: Bool = false
    ) -> Bool {
        guard isDouZeroEnabled else {
            cancelPendingInferenceAndClearRecommendation()
            return false
        }
        guard !report.confirmedHandCards.isEmpty else {
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }
        if isPeasantAwaitingLandlordFirstPlay {
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }
        let activeHand = tracker.knownHandTotal > 0 ? tracker.knownHand : liveSelfHand
        self.liveSelfHand = activeHand

        // Hard zero-stale guard: never leave an outdated card recommendation containing already-played cards.
        if !DouZeroDecisionEngine.isRecommendationStillValid(currentRecommendation, forHand: activeHand) {
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
        }

        let isIsolatedGreenHintOnly = (report.selfTurnHitFeatures.count == 1 && report.selfTurnHitFeatures[0] == "亮绿提示键")
        let effectiveIsSelfActionTurn = !isIsolatedGreenHintOnly && (report.isSelfActionTurnVisible || report.isFreeLeadTurn)
        let effectiveIsFreeLeadTurn = !isIsolatedGreenHintOnly && !forbidFreeLeadThisFrame && report.isFreeLeadTurn
        let effectiveIsCannotBeatVisible = report.isCannotBeatVisible
        let hasSelfAlarmClock = report.selfTurnHitFeatures.contains("己方倒计时闹钟")

        let hasVisibleOppPlay = report.tablePlays.contains {
            ($0.seat == .left || $0.seat == .right) && $0.status == "visible" && !$0.cards.isEmpty
        }
        let isAllTableEmpty = (report.tableStatus == "empty") && report.tableCards.isEmpty && !report.tablePlays.contains {
            $0.status == "visible" && !$0.cards.isEmpty
        }
        // 需求2.1：我方地主 20 张起手（20/17/17、历史为空、桌面全空），不等加倍结束/出牌按钮亮起直接零等待抢算首出。
        let isLandlordOpening20Precompute = (landlordSeat == .selfPlayer)
            && (tracker.knownHandTotal == 20)
            && (report.leftRemainingCount == 17)
            && (report.rightRemainingCount == 17)
            && tracker.playHistory.isEmpty
            && (tracker.playedCardsTotal == 0)
            && isAllTableEmpty

        let isFreeLead = !isIsolatedGreenHintOnly && !forbidFreeLeadThisFrame && (
            effectiveIsFreeLeadTurn
            || isLandlordOpening20Precompute
            || (effectiveIsSelfActionTurn && report.tableStatus == "empty" && !hasVisibleOppPlay)
        )
        let visibleOppFallback: (seat: PlayerSeat, cards: [CardRank], handPlay: HandPlay)? =
            ((effectiveIsSelfActionTurn || effectiveIsCannotBeatVisible || hasSelfAlarmClock) && !isFreeLead)
            ? visibleOpponentTablePlayFallback(from: report)
            : nil
        let needsHistoryOpponentFallback = !isFreeLead
            && (tracker.lastValidPlay == nil || tracker.lastValidPlay?.seat == .selfSeat)
        let fallbackRecord: DouZeroPlayRecord? = {
            guard needsHistoryOpponentFallback, let opp = visibleOppFallback else { return nil }
            return DouZeroPlayRecord(
                seq: (tracker.playHistory.last?.seq ?? 0) + 1,
                seat: opp.seat,
                cards: opp.cards,
                timestamp: report.recognizedAt
            )
        }()
        let snap = makeDouZeroStateSnapshot(
            tracker: tracker,
            isFreeLead: isFreeLead,
            fallbackOpponentLastPlay: fallbackRecord
        )

        // Hard-fuse (delta >= 3, over-deduction, or conflict) or lobby/settlement state: cancel and hide any recommendation.
        guard snap.ledgerSafetyState.allowsRecommendation,
              tracker.hasSelfHand,
              tracker.knownHandTotal > 0,
              tracker.phase != .settlement,
              report.leftRemainingCount != 0,
              report.rightRemainingCount != 0 else {
            pipRightPlayConfirmationText = nil
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        // Doubling phase with 20 cards (when NOT eligible for 20-card empty-table precompute) or after play started -> clear residual "可叫"/"必抢".
        if !isLandlordOpening20Precompute && report.isBiddingOrDoublingStage && (tracker.knownHandTotal == 20 || tracker.playedCardsTotal > 0) {
            pipRightPlayConfirmationText = nil
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        let latestSeq = tracker.playHistory.last?.seq ?? 0

        // Bidding / doubling phase before play starts (17 cards, 0 played, landlord not locked yet).
        if landlordSeat == .unknown
            && (isKittyPending || report.isBiddingOrDoublingStage)
            && tracker.playedCardsTotal == 0
            && tracker.knownHandTotal == 17 {
            pipRightPlayConfirmationText = nil
            let resolvedBiddingUI = report.biddingUIMode
            lastRoundBiddingMode = resolvedBiddingUI
            let turnToken = "\(tracker.roundId):bidding:\(resolvedBiddingUI.token)"
            let allowBiddingVoice = (resolvedBiddingUI != .waitingPreview)
            lastDecisionContext = (snap, nil, true)
            launchAsyncInference(
                snapshot: snap,
                targetToBeat: nil,
                isBidding: true,
                triggerRecordId: triggerRecordId,
                turnToken: turnToken,
                forceNotify: forceNotifyOnTurnTransition,
                biddingUI: resolvedBiddingUI,
                allowVoiceBroadcast: allowBiddingVoice
            )
            return true
        }

        let selfActedOnly = registeredPlaysThisFrame.contains(where: { $0.seat == .selfSeat })
            && !effectiveIsSelfActionTurn
            && !isFreeLead
            && !effectiveIsCannotBeatVisible
        if selfActedOnly {
            pipRightPlayConfirmationText = nil
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        // v0.9.6 打牌阶段硬前置：牌局已终局（对手出完最后一张 / 终局摊牌）立即拦截并清空推荐，杜绝必胜短路误播报。
        if opponentFinishedThisFrame {
            pipRightPlayConfirmationText = nil
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        if isLandlordOpening20Precompute {
            pipRightPlayConfirmationText = nil
            lastPrecomputedLeftSeq = nil
            let canonicalHand20 = CardRank.allCases
                .compactMap { rank -> String? in
                    let count = tracker.knownHand[rank] ?? 0
                    return count > 0 ? "\(rank.rawValue):\(count)" : nil
                }
                .joined(separator: ",")
            let opening20Fp = "\(tracker.roundId):open20:\(canonicalHand20)"
            if let cached = cachedOpening20Recommendation, cached.fingerprint == opening20Fp {
                lastDecisionContext = (snap, nil, false)
                if var audit = cached.recommendation.decisionAudit, let fid = triggerRecordId {
                    audit.elapsedMs = 0
                    attachDouZeroAudit(
                        audit,
                        toFrameId: fid,
                        outputModeLabel: advisorOutputMode.rawValue,
                        voiceStatusSummary: "跳过(20张起手缓存不复读)"
                    )
                }
                if currentRecommendation != cached.recommendation {
                    currentRecommendation = cached.recommendation
                    lastPresentedRecommendationKey = Self.recommendationIdentityKey(cached.recommendation)
                    onRecommendationUpdated?(cached.recommendation)
                    onRecommendationUpdatedWithForce?(cached.recommendation, false)
                }
                return false
            }
            if inFlightOpening20Fingerprint == opening20Fp {
                return false
            }
            inFlightOpening20Fingerprint = opening20Fp
            lastDecisionContext = (snap, nil, false)
            launchAsyncInference(
                snapshot: snap,
                targetToBeat: nil,
                isBidding: false,
                triggerRecordId: triggerRecordId,
                turnToken: opening20Fp,
                forceNotify: true,
                opening20FingerprintToCache: opening20Fp
            )
            return true
        }

        // 需求2.2：左家（上家）本帧刚登记一手合法牌且牌局未结束（双方余牌 >= 1）时，立即抢算跟牌并刷新画中画；
        // 右家出牌但左家未表态时严禁抢算。
        let leftJustPlayedNewLegalThisFrame = registeredPlaysThisFrame.contains {
            $0.seat == .left && !$0.cards.isEmpty && DoudizhuRules.classify($0.cards) != nil
        }
        let rightJustPlayedNewLegalPlay: HandPlay? = registeredPlaysThisFrame.reversed().compactMap { item -> HandPlay? in
            guard item.seat == .right, !item.cards.isEmpty else { return nil }
            return DoudizhuRules.classify(item.cards)
        }.first
        let leftKnownAlive = (report.leftRemainingCount ?? activeLedger?.leftCount ?? exclusionEngine.lastValidLeftCount ?? 0) >= 1
        let rightKnownAlive = (report.rightRemainingCount ?? activeLedger?.rightCount ?? exclusionEngine.lastValidRightCount ?? 0) >= 1
        let isLeftLeadPrecompute = leftJustPlayedNewLegalThisFrame
            && !opponentFinishedThisFrame
            && leftKnownAlive
            && rightKnownAlive
            && tracker.knownHandTotal > 0
            && !report.isBiddingOrDoublingStage
            && tracker.lastValidPlay?.seat == .left
        let isLeftTableEmpty = !report.tablePlays.contains {
            $0.seat == .left && $0.status == "visible" && !$0.cards.isEmpty
        }

        // v1.0.2 Item 4：0ms「要不起」即时短路（早于异步 DouZero 推理，直接检验合法管牌数 == 0）
        if !isFreeLead && !report.isBiddingOrDoublingStage && tracker.knownHandTotal > 0 {
            let timingATarget: (play: HandPlay, seat: PlayerSeat, seq: Int)? = {
                guard let last = tracker.lastValidPlay,
                      last.seat == .left,
                      let play = DoudizhuRules.classify(last.cards) else {
                    return nil
                }
                let triggered = isLeftLeadPrecompute
                    || effectiveIsSelfActionTurn
                    || effectiveIsCannotBeatVisible
                    || hasSelfAlarmClock
                    || (lastPrecomputedLeftSeq == latestSeq)
                return triggered ? (play, .left, last.seq) : nil
            }()

            let timingBTarget: (play: HandPlay, seat: PlayerSeat, seq: Int)? = {
                guard isLeftTableEmpty else { return nil }
                let triggered = effectiveIsCannotBeatVisible
                    || hasSelfAlarmClock
                    || (effectiveIsSelfActionTurn && rightJustPlayedNewLegalPlay == nil)
                guard triggered else { return nil }
                if let last = tracker.lastValidPlay, last.seat == .right, let play = DoudizhuRules.classify(last.cards) {
                    return (play, .right, last.seq)
                }
                if let opp = visibleOppFallback, opp.seat == .right {
                    return (opp.handPlay, .right, latestSeq)
                }
                return nil
            }()

            if let target = timingATarget ?? timingBTarget {
                let legalBeatingMoves = LegalMoveGenerator.generate(
                    handCounts: activeHand,
                    targetToBeat: target.play
                ).filter {
                    !$0.isPass && LegalMoveGenerator.isStrictlyLegal(move: $0, handCounts: activeHand, targetToBeat: target.play)
                }

                if legalBeatingMoves.isEmpty {
                    cancelPendingInferenceOnly()
                    pipRightPlayConfirmationText = nil
                    lastInferenceMs = 0.0
                    if isLeftLeadPrecompute {
                        lastPrecomputedLeftSeq = latestSeq
                    }
                    let targetVisual = DoudizhuMoveFormatter.visualLabel(for: target.play)
                    let primary = "要不起·已记\(targetVisual)"
                    let role = DouZeroModelRole.from(selfRole: selfPlayerRole)
                    let seatPrefix = (target.seat == .left) ? "左" : "右"
                    let targetCardsStr = target.play.cards.sorted { $0.power > $1.power }.map(\.displayTitle).joined(separator: " ")
                    let recent6: [String] = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(
                        from: tracker.playHistory,
                        isFreeLead: false
                    ).suffix(6).map { step in
                        let sTag: String = (step.seat == .selfSeat) ? "己" : ((step.seat == .left) ? "左" : "右")
                        return step.cards.isEmpty ? "\(sTag):PASS" : "\(sTag):\(step.cards.map(\.displayTitle).joined(separator: " "))"
                    }
                    let outCount = snap.unknownOutsideHand.values.reduce(0, +)
                    let lStr = snap.leftRemainingCount.map(String.init) ?? "-"
                    let rStr = snap.rightRemainingCount.map(String.init) ?? "-"
                    let audit = DouZeroDecisionAudit(
                        modeLabel: "0ms要不起短路",
                        landlordSeatLabel: landlordSeat.shortPiPBadge ?? "身份待定",
                        modelRoleName: role.fileRoleName,
                        lastMoveDescription: "\(seatPrefix):\(targetCardsStr)",
                        zBatchRecent6: recent6,
                        topCandidates: [DouZeroCandidateAudit(label: "要不起", rawScore: 0.0, winPercent: 20, isPass: true)],
                        chosenLabel: primary,
                        elapsedMs: 0.0,
                        xzHash: "要不起短路",
                        ledgerCounts: "[\(tracker.knownHandTotal)/\(lStr)/\(rStr)/\(outCount)]"
                    )
                    let rec = DouZeroRecommendation(
                        kind: .pass,
                        primaryLabel: primary,
                        winProbability: 0.20,
                        style: douZeroPlayStyle,
                        engineBadge: "CannotBeatShortCircuit",
                        candidateMovesCount: 1,
                        recommendedCards: [],
                        alternativeLabel: targetVisual,
                        missingCardWarningCount: snap.ledgerSafetyState.mildMissingCount,
                        usedFallbackBaseline: false,
                        isGuaranteedWin: false,
                        isCannotBeatShortCircuit: true,
                        decisionAudit: audit
                    )
                    let turnToken = "\(tracker.roundId):cannotBeat:seq\(target.seq)"
                    let speechOutcome = voiceAdvisor.handleRecommendation(rec, turnToken: turnToken, mode: advisorOutputMode)
                    if let fid = triggerRecordId {
                        attachDouZeroAudit(
                            audit,
                            toFrameId: fid,
                            outputModeLabel: advisorOutputMode.rawValue,
                            voiceStatusSummary: speechOutcome.logSummary
                        )
                    }
                    let nextKey = Self.recommendationIdentityKey(rec)
                    let shouldNotify = (currentRecommendation != rec)
                        || (nextKey != lastPresentedRecommendationKey)
                        || forceNotifyOnTurnTransition
                        || isLeftLeadPrecompute
                    currentRecommendation = rec
                    lastDecisionContext = (snap, target.play, false)
                    if shouldNotify {
                        lastPresentedRecommendationKey = nextKey
                        onRecommendationUpdated?(rec)
                        onRecommendationUpdatedWithForce?(rec, forceNotifyOnTurnTransition || isLeftLeadPrecompute)
                    }
                    return speechOutcome.didSpeak || shouldNotify
                }
            }
        }

        // Explicit "要不起" state fallback when no valid opponent target existed -> clear immediately to standby.
        if effectiveIsCannotBeatVisible {
            pipRightPlayConfirmationText = nil
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        // v1.0.2 Item 4.3：右家刚成功登记合法新牌但未轮到我方且左家未表态 -> 画中画回显「已记右[牌简写]」，不触发斗零与语音。
        if !isFreeLead, !effectiveIsSelfActionTurn, !leftJustPlayedNewLegalThisFrame, let rightPlay = rightJustPlayedNewLegalPlay {
            pipRightPlayConfirmationText = "已记右\(DoudizhuMoveFormatter.visualLabel(for: rightPlay))"
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        // 需求2.3：未轮到我方且非左家新落牌抢算时：仅保留同手刚抢算好的左家建议，其余状态切换一律即时清屏为中性等待。
        guard isFreeLead || effectiveIsSelfActionTurn || isLeftLeadPrecompute else {
            let preserveFreshLeftPrecompute = (lastPrecomputedLeftSeq != nil)
                && (lastPrecomputedLeftSeq == latestSeq)
                && registeredPlaysThisFrame.isEmpty
                && (tracker.lastValidPlay?.seat == .left)
                && (currentRecommendation?.kind != .bidding)
            if preserveFreshLeftPrecompute {
                return false
            }
            pipRightPlayConfirmationText = nil
            lastDecisionContext = nil
            cancelPendingInferenceAndClearRecommendation()
            return false
        }

        pipRightPlayConfirmationText = nil

        if isLeftLeadPrecompute {
            lastPrecomputedLeftSeq = latestSeq
        } else if isFreeLead || tracker.lastValidPlay?.seat != .left {
            lastPrecomputedLeftSeq = nil
        }

        let targetToBeat: HandPlay? = {
            if isFreeLead {
                return nil
            }
            if let last = tracker.lastValidPlay, last.seat != .selfSeat,
               let classified = DoudizhuRules.classify(last.cards) {
                return classified
            }
            if effectiveIsSelfActionTurn, let opp = visibleOppFallback {
                return opp.handPlay
            }
            return nil
        }()

        let useSharedLeftToken = isLeftLeadPrecompute
            || (lastPrecomputedLeftSeq == latestSeq && tracker.lastValidPlay?.seat == .left && !isFreeLead)
        let turnToken = useSharedLeftToken
            ? "\(tracker.roundId):seq\(latestSeq):afterLeft"
            : "\(tracker.roundId):seq\(latestSeq):turn\(selfTurnSequenceId)"

        lastDecisionContext = (snap, targetToBeat, false)
        launchAsyncInference(
            snapshot: snap,
            targetToBeat: targetToBeat,
            isBidding: false,
            triggerRecordId: triggerRecordId,
            turnToken: turnToken,
            forceNotify: forceNotifyOnTurnTransition || isFreeLead || isLeftLeadPrecompute
        )
        return true
    }

    private func resolvePlaySeat(
        report: ScreenshotRecognitionReport,
        comparison: FrameComparisonResult,
        dropMatchesTable: Bool,
        tracker: GameTrackerState,
        actorHint: PlayerSeat?
    ) -> PlayerSeat? {
        if let actorHint {
            return actorHint
        }
        if dropMatchesTable || comparison.status == .selfCandidate {
            return .selfSeat
        }
        guard DoudizhuRules.classify(report.tableCards) != nil else {
            return nil
        }
        if tracker.knownHandTotal > 0 {
            if let box = report.tableBox {
                let midX = box.x + box.width / 2
                let halfW = Double(max(1, report.imageWidth)) / 2.0
                if comparison.status == .unavailable {
                    if Double(midX) < halfW * 0.88 { return .left }
                    if Double(midX) > halfW * 1.12 { return .right }
                    return .left
                }
                return Double(midX) >= halfW ? .right : .left
            }
            return .left
        }
        return nil
    }

    private func seatDisplayName(_ seat: PlayerSeat) -> String {
        switch seat {
        case .selfSeat: return "本方"
        case .left: return "对手/左侧"
        case .top: return "对手/顶家"
        case .right: return "对手/右侧"
        }
    }

    private func formatOpponentSummary(left: Int?, leftConf: Double?, right: Int?, rightConf: Double?) -> String? {
        guard left != nil || right != nil else { return nil }
        let lStr = left.map { v in leftConf.map { "左:\(v)(\(String(format: "%.2f", $0)))" } ?? "左:\(v)" } ?? "左:nil"
        let rStr = right.map { v in rightConf.map { "右:\(v)(\(String(format: "%.2f", $0)))" } ?? "右:\(v)" } ?? "右:nil"
        return "\(lStr) | \(rStr)"
    }

    private func isSuperset(_ lhs: [CardRank: Int], of rhs: [CardRank: Int]) -> Bool {
        for (rank, need) in rhs where need > 0 {
            if (lhs[rank] ?? 0) < need { return false }
        }
        return true
    }

    private func appendDiagnostic(_ rec: FrameDiagnosticRecord) {
        diagnosticRecords.insert(rec, at: 0)
        if diagnosticRecords.count > 120 {
            diagnosticRecords.removeLast(diagnosticRecords.count - 120)
        }
        if let traceLogURL {
            DecisionTraceLogger.append(rec, to: traceLogURL)
        }
    }

    private func countMap(_ cards: [CardRank]) -> [CardRank: Int] {
        var map: [CardRank: Int] = [:]
        for c in cards { map[c, default: 0] += 1 }
        return map
    }

    private func nonZeroHandMap(_ map: [CardRank: Int]) -> [CardRank: Int] {
        map.filter { $0.value > 0 }
    }

    private func diffCards(from lhs: [CardRank: Int], minus rhs: [CardRank: Int]) -> [CardRank] {
        var result: [CardRank] = []
        for rank in CardRank.allCases {
            let delta = (lhs[rank] ?? 0) - (rhs[rank] ?? 0)
            if delta > 0 {
                result.append(contentsOf: repeatElement(rank, count: delta))
            }
        }
        return result
    }

    static func builtInOfflineSimulationSequence() -> [SimulatedReplayFrame] {
        let initialHand: [CardRank] = [.two, .ace, .king, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .three, .three, .bigJoker, .smallJoker]
        let afterSelfPair3: [CardRank] = [.two, .ace, .king, .king, .queen, .jack, .ten, .nine, .eight, .seven, .six, .five, .four, .bigJoker, .smallJoker]
        return [
            SimulatedReplayFrame(
                label: "sim_01_deal_17",
                handRanks: initialHand.map { Optional($0) },
                tableStatus: "empty",
                tableCards: [],
                actorHint: nil,
                tableFingerprint: nil,
                isCorrupted: false
            ),
            SimulatedReplayFrame(
                label: "sim_02_self_play_pair3",
                handRanks: afterSelfPair3.map { Optional($0) },
                tableStatus: "visible",
                tableCards: [.three, .three],
                actorHint: .selfSeat,
                tableFingerprint: "fp-self-33",
                isCorrupted: false
            ),
            SimulatedReplayFrame(
                label: "sim_03_duplicate_frame",
                handRanks: afterSelfPair3.map { Optional($0) },
                tableStatus: "visible",
                tableCards: [.three, .three],
                actorHint: .selfSeat,
                tableFingerprint: "fp-self-33",
                isCorrupted: false
            ),
            SimulatedReplayFrame(
                label: "sim_04_obscured_anomaly_frame",
                handRanks: [nil, .ace],
                tableStatus: "obscured",
                tableCards: [.jack],
                actorHint: .left,
                tableFingerprint: "fp-bad",
                isCorrupted: true
            ),
            SimulatedReplayFrame(
                label: "sim_05_left_play_pair4",
                handRanks: afterSelfPair3.map { Optional($0) },
                tableStatus: "visible",
                tableCards: [.four, .four],
                actorHint: nil,
                tableFingerprint: "fp-left-44",
                isCorrupted: false
            ),
        ]
    }

    func runBuiltInOfflineSimulation(
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) -> [AutoFrameOutcome] {
        resetPipelineHistory()
        tracker.startNewRound(archiveReason: "启动纯逻辑模拟验证", newRoundId: "offline-sim-\(Int(Date().timeIntervalSince1970))")
        var outcomes: [AutoFrameOutcome] = []
        for step in Self.builtInOfflineSimulationSequence() {
            let readings = step.handRanks.enumerated().map { idx, rank in
                RecognizedCardReading(
                    id: UUID(),
                    rank: rank,
                    count: 1,
                    box: IntRect(x: 100 + idx * 90, y: 700, width: 60, height: 90),
                    confidence: step.isCorrupted ? 0.35 : 0.96,
                    margin: step.isCorrupted ? 0.02 : 0.28,
                    gameRegion: .hand,
                    sourceLabel: step.label,
                    recognizedAt: Date(),
                    status: (step.isCorrupted || rank == nil) ? .failed : .confirmed,
                    anomalyNote: step.isCorrupted ? "模拟模糊遮挡帧" : nil
                )
            }
            let report = ScreenshotRecognitionReport(
                engineVersion: "offline-sim-v1",
                readings: readings,
                handRanks: step.handRanks,
                tableStatus: step.tableStatus,
                tableCards: step.tableCards,
                tableBox: step.tableStatus == "visible" ? IntRect(x: 700, y: 300, width: 200, height: 150) : nil,
                tableGuide: nil,
                tableFingerprint: step.tableFingerprint,
                normalized: false,
                imageWidth: 2556,
                imageHeight: 1179,
                sourceLabel: step.label,
                recognizedAt: Date(),
                processingTimeMs: 42.0,
                anomalyState: step.isCorrupted ? "模拟残缺与遮挡帧" : nil
            )
            let out = processReport(
                report,
                tracker: tracker,
                sourceKind: .logicSimulationOnly,
                actorHint: step.actorHint,
                onStateChanged: onStateChanged
            )
            outcomes.append(out)
        }
        return outcomes
    }

    // MARK: - v2.1.0 & v2.2.0 Multi-Game & Dual-Channel Support

    var activeRuleProfile: GameRuleProfile {
        GameRuleProfile.from(catalogEntry: activeCatalogEntry)
    }

    var activeDisplayRanks: [CardRank] {
        activeCatalogEntry.activeDisplayRanks
    }

    var activeAlertBanner: String? {
        isPureCounterActive ? pureCounter.alertBanner : reconciliationSummary.pipAlertText
    }

    func activeDisplayCounts(tracker: GameTrackerState) -> [CardRank: Int] {
        isPureCounterActive ? pureCounter.unknownOutsideHand : tracker.activeDisplayCounts
    }

    func activeDisplayRoundSequence(tracker: GameTrackerState) -> Int {
        isPureCounterActive ? pureCounter.roundSequence : tracker.roundSequence
    }

    func activeDisplayHasSelfHand(tracker: GameTrackerState) -> Bool {
        isPureCounterActive ? pureCounter.hasSelfHand : tracker.hasSelfHand
    }

    func setGameVariant(_ variant: GameVariant, tracker: GameTrackerState) {
        let targetId: String = {
            switch variant {
            case .doudizhu: return "doudizhu_classic_3p"
            case .wakeng: return "wakeng_shaanxi_3p"
            case .sandai: return "sandai_shaanxi_3p"
            }
        }()
        setActiveGame(id: targetId, tracker: tracker)
    }

    func setActiveGame(id gameId: String, tracker: GameTrackerState) {
        let nextEntry: GameCatalogEntry = {
            if gameId == "free_custom" {
                return customGameDraft.toCatalogEntry()
            }
            return activeCatalog.game(id: gameId) ?? GameCatalogStore.classicDoudizhuFallback
        }()
        let changed = (activeCatalogEntry.id != nextEntry.id) || (nextEntry.id == "free_custom" && activeCatalogEntry != nextEntry)
        let mappedVariant = nextEntry.builtInVariant ?? .wakeng
        AppPreferencesStore.saveVariant(mappedVariant, to: preferencesDefaults)
        GameCatalogPreferencesStore.saveSelectedGameId(nextEntry.id, to: preferencesDefaults)

        activeCatalogEntry = nextEntry
        gameVariant = mappedVariant
        lastROIResolutionNote = activeResolvedROI.diagnosticSummary

        if changed {
            tracker.configure(catalogEntry: nextEntry, archiveReason: "切换玩法 \(nextEntry.name)")
            tracker.setLevelRank(currentLevelRank)
            resetPipelineHistory()
            cancelPendingInferenceAndClearRecommendation()
            pureCounter.setLevelRank(currentLevelRank)
            if nextEntry.isClassicDouZeroDoudizhu {
                pureCounter.resetRound(reason: "切换至斗地主待命", triggerHaptic: false)
            } else {
                pureCounter.switchCatalogEntry(nextEntry)
            }
            let desc = nextEntry.rulePills.joined(separator: " · ")
            lastDecisionText = "已切换至 \(nextEntry.name)（\(desc)）"
        }
        syncBroadcastConfig(isActive: false)
    }

    func setPlatformPreset(_ preset: PlatformPreset) {
        platformPreset = AppPreferencesStore.savePlatform(preset, to: preferencesDefaults)
        selectedPlatformId = GameCatalogPreferencesStore.saveSelectedPlatformId("weile", to: preferencesDefaults)
        lastROIResolutionNote = activeResolvedROI.diagnosticSummary
        syncBroadcastConfig(isActive: false)
    }

    func setSelectedPlatform(id platformId: String) {
        let safeId = (activeCatalog.platform(id: platformId) != nil) ? platformId : "weile"
        selectedPlatformId = GameCatalogPreferencesStore.saveSelectedPlatformId(safeId, to: preferencesDefaults)
        lastROIResolutionNote = activeResolvedROI.diagnosticSummary
        syncBroadcastConfig(isActive: false)
    }

    func updateCustomGameDraft(_ draft: CustomGameRuleDraft, tracker: GameTrackerState) {
        customGameDraft = GameCatalogPreferencesStore.saveCustomDraft(draft, to: preferencesDefaults)
        setActiveGame(id: "free_custom", tracker: tracker)
    }

    func setCurrentLevelRank(_ rank: CardRank, tracker: GameTrackerState) {
        let saved = GameCatalogPreferencesStore.saveLevelRank(rank, to: preferencesDefaults)
        currentLevelRank = saved
        tracker.setLevelRank(saved)
        pureCounter.setLevelRank(saved)
    }

    func setCaptureChannel(_ mode: CaptureChannelMode) {
        captureChannel = AppPreferencesStore.saveCaptureChannel(mode, to: preferencesDefaults)
        syncBroadcastConfig(isActive: false)
    }

    func setAppThemeMode(_ mode: AppThemeMode) {
        appThemeMode = AppPreferencesStore.saveThemeMode(mode, to: preferencesDefaults)
    }

    func setNewRoundHapticEnabled(_ enabled: Bool) {
        isNewRoundHapticEnabled = AppPreferencesStore.saveNewRoundHapticEnabled(enabled, to: preferencesDefaults)
    }

    func setSpeakerMuteLockEnabled(_ enabled: Bool) {
        isSpeakerMuteLockEnabled = AppPreferencesStore.saveSpeakerMuteLockEnabled(enabled, to: preferencesDefaults)
        voiceAdvisor.setSpeakerMuteLockEnabled(enabled)
    }

    func currentBroadcastSessionConfig(isActive: Bool = false, targetFPS: Double = 2.0) -> BroadcastSessionConfig {
        BroadcastSessionConfig(
            variant: gameVariant,
            platform: platformPreset,
            isActive: isActive,
            targetFPS: targetFPS
        )
    }

    func syncBroadcastConfig(isActive: Bool, targetFPS: Double = 2.0) {
        let cfg = currentBroadcastSessionConfig(isActive: isActive, targetFPS: targetFPS)
        broadcastBridge.writeConfig(cfg)
        onBroadcastConfigChanged?(cfg)
    }

    func triggerNewRoundHapticIfNeeded() {
        guard isNewRoundHapticEnabled else { return }
        #if canImport(UIKit) && os(iOS)
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()
        #endif
    }

    func applyUnifiedManualDecrement(
        rank: CardRank,
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) {
        if isPureCounterActive {
            if pureCounter.applyManualDecrement(rank: rank) {
                lastDecisionText = pureCounter.lastStatusSummary
                _ = onStateChanged?()
            }
            return
        }
        applyManualQuickDecrement(rank: rank, tracker: tracker, onStateChanged: onStateChanged)
    }

    func applyUnifiedManualIncrement(
        rank: CardRank,
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) {
        if isPureCounterActive {
            if pureCounter.applyManualIncrement(rank: rank) {
                lastDecisionText = pureCounter.lastStatusSummary
                _ = onStateChanged?()
            }
            return
        }
        applyManualQuickIncrement(rank: rank, tracker: tracker, onStateChanged: onStateChanged)
    }

    @discardableResult
    func undoUnifiedLastAction(
        tracker: GameTrackerState,
        onStateChanged: (() -> (Bool, Double))? = nil
    ) -> Bool {
        if isPureCounterActive {
            let undone = pureCounter.undoLastManualChange()
            if undone {
                lastDecisionText = pureCounter.lastStatusSummary
                _ = onStateChanged?()
            }
            return undone
        }
        return undoLastAction(tracker: tracker, onStateChanged: onStateChanged)
    }

    func resetUnifiedRound(tracker: GameTrackerState, reason: String = "手动重置") {
        if isPureCounterActive {
            pureCounter.resetRound(reason: reason, triggerHaptic: true)
            lastDecisionText = pureCounter.lastStatusSummary
        } else {
            tracker.startNewRound(archiveReason: reason)
            resetPipelineHistory()
            triggerNewRoundHapticIfNeeded()
        }
    }
}
