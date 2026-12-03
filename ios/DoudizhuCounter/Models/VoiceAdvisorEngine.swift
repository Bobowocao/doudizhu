//
// VoiceAdvisorEngine.swift
// DoudizhuCounterCore (Alpha v0.9.5 - Tri-mode output & offline earpiece-only voice advisor with speaker hard-lock)
//
import Combine
import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

enum AdvisorOutputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case visualOnly = "纯视觉"
    case earpieceOnly = "纯耳机"
    case visualAndEarpiece = "视觉+耳机"

    var id: String { rawValue }

    var allowsVoice: Bool {
        self == .earpieceOnly || self == .visualAndEarpiece
    }

    var prefersHiddenPiP: Bool {
        self == .earpieceOnly
    }
}

enum AdvisorOutputModeStore {
    static let storageKey = "advisor.output.mode.v1"
    static let defaultMode: AdvisorOutputMode = .visualOnly

    static func load(from defaults: UserDefaults = .standard) -> AdvisorOutputMode {
        guard let raw = defaults.string(forKey: storageKey),
              let parsed = AdvisorOutputMode(rawValue: raw) else {
            return defaultMode
        }
        return parsed
    }

    @discardableResult
    static func save(_ mode: AdvisorOutputMode, to defaults: UserDefaults = .standard) -> AdvisorOutputMode {
        defaults.set(mode.rawValue, forKey: storageKey)
        return mode
    }
}

enum AudioOutputPortKind: String, Equatable, Sendable {
    case bluetoothA2DP
    case bluetoothHFP
    case bluetoothLE
    case headphones
    case usbAudio
    case headsetMic
    case builtInSpeaker
    case builtInReceiver
    case airPlay
    case unknown

    var isAllowedPrivateEarpiece: Bool {
        switch self {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .usbAudio, .headsetMic:
            return true
        case .builtInSpeaker, .builtInReceiver, .airPlay, .unknown:
            return false
        }
    }

    var displayLabel: String {
        switch self {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: return "蓝牙耳机"
        case .headphones, .headsetMic: return "有线耳机"
        case .usbAudio: return "USB耳机"
        case .builtInSpeaker: return "扬声器(已禁声)"
        case .builtInReceiver: return "听筒(已禁声)"
        case .airPlay: return "隔空播放(已禁声)"
        case .unknown: return "未知音频路由(已禁声)"
        }
    }
}

enum VoiceSpeechOutcome: Equatable, Sendable {
    case spoken(String)
    case blockedNoEarpiece(AudioOutputPortKind?)
    case skippedVisualOnly
    case skippedDuplicateSameTurn

    var logSummary: String {
        switch self {
        case .spoken(let text):
            return "已读(耳机:\(text))"
        case .blockedNoEarpiece(let port):
            if let port {
                return "跳过(未连耳机:\(port.displayLabel))"
            }
            return "跳过(未连耳机)"
        case .skippedVisualOnly:
            return "跳过(纯视觉)"
        case .skippedDuplicateSameTurn:
            return "跳过(同回合防复读)"
        }
    }

    var didSpeak: Bool {
        if case .spoken = self { return true }
        return false
    }
}

@MainActor
protocol AudioRouteInspecting: AnyObject {
    var currentOutputPorts: [AudioOutputPortKind] { get }
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)? { get set }
}

@MainActor
protocol SpeechSynthesizing: AnyObject {
    var isSpeaking: Bool { get }
    func speak(text: String, rate: Float)
    func stopSpeakingImmediately()
}

#if canImport(AVFoundation) && os(iOS)
@MainActor
final class SystemAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onRouteChanged?(self.currentOutputPorts)
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var currentOutputPorts: [AudioOutputPortKind] {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.map { desc in
            switch desc.portType {
            case .bluetoothA2DP: return .bluetoothA2DP
            case .bluetoothHFP: return .bluetoothHFP
            case .bluetoothLE: return .bluetoothLE
            case .headphones: return .headphones
            case .usbAudio: return .usbAudio
            case .headsetMic: return .headsetMic
            case .builtInSpeaker: return .builtInSpeaker
            case .builtInReceiver: return .builtInReceiver
            case .airPlay: return .airPlay
            default: return .unknown
            }
        }
    }
}

@MainActor
final class SystemSpeechSynthesizer: SpeechSynthesizing {
    private let synthesizer = AVSpeechSynthesizer()

    var isSpeaking: Bool {
        synthesizer.isSpeaking
    }

    func speak(text: String, rate: Float) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playback,
            mode: .spokenAudio,
            options: [.mixWithOthers]
        )
        try? session.setActive(true)
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = rate
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }

    func stopSpeakingImmediately() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}
#endif

@MainActor
final class DefaultSafeAudioRouteInspector: AudioRouteInspecting {
    var onRouteChanged: (([AudioOutputPortKind]) -> Void)?
    var currentOutputPorts: [AudioOutputPortKind] { [.builtInSpeaker] }
}

@MainActor
final class NoOpSpeechSynthesizer: SpeechSynthesizing {
    private(set) var isSpeaking: Bool = false
    func speak(text: String, rate: Float) { isSpeaking = false }
    func stopSpeakingImmediately() { isSpeaking = false }
}

@MainActor
final class VoiceAdvisorEngine: ObservableObject {
    static let shared = VoiceAdvisorEngine()

    static let defaultSpeechRate: Float = 0.55

    @Published private(set) var isEarpieceConnected: Bool = false
    @Published private(set) var activeRouteSummary: String = "未连接耳机"
    @Published private(set) var lastVoiceStatusText: String = "待命"
    @Published private(set) var lastSpokenText: String? = nil

    private let routeInspector: any AudioRouteInspecting
    private let synthesizer: any SpeechSynthesizing
    private(set) var lastSpokenTurnToken: String? = nil
    private(set) var lastSpokenMoveKey: String? = nil

    init(
        routeInspector: (any AudioRouteInspecting)? = nil,
        synthesizer: (any SpeechSynthesizing)? = nil
    ) {
        #if canImport(AVFoundation) && os(iOS)
        self.routeInspector = routeInspector ?? SystemAudioRouteInspector()
        self.synthesizer = synthesizer ?? SystemSpeechSynthesizer()
        #else
        self.routeInspector = routeInspector ?? DefaultSafeAudioRouteInspector()
        self.synthesizer = synthesizer ?? NoOpSpeechSynthesizer()
        #endif

        self.routeInspector.onRouteChanged = { [weak self] ports in
            self?.handleRouteChange(ports: ports)
        }
        refreshRouteStatus()
    }

    static func isSafeEarpieceRoute(_ ports: [AudioOutputPortKind]) -> Bool {
        guard !ports.isEmpty else { return false }
        let hasPrivate = ports.contains { $0.isAllowedPrivateEarpiece }
        let hasPublicLeak = ports.contains { !$0.isAllowedPrivateEarpiece }
        return hasPrivate && !hasPublicLeak
    }

    func refreshRouteStatus() {
        let ports = routeInspector.currentOutputPorts
        let safe = Self.isSafeEarpieceRoute(ports)
        isEarpieceConnected = safe
        if safe, let first = ports.first(where: { $0.isAllowedPrivateEarpiece }) {
            activeRouteSummary = first.displayLabel
        } else if let first = ports.first {
            activeRouteSummary = first.displayLabel
        } else {
            activeRouteSummary = "未检测到音频输出"
        }
        if !safe {
            synthesizer.stopSpeakingImmediately()
        }
    }

    private func handleRouteChange(ports: [AudioOutputPortKind]) {
        let safe = Self.isSafeEarpieceRoute(ports)
        isEarpieceConnected = safe
        if safe, let first = ports.first(where: { $0.isAllowedPrivateEarpiece }) {
            activeRouteSummary = first.displayLabel
        } else {
            synthesizer.stopSpeakingImmediately()
            activeRouteSummary = ports.first?.displayLabel ?? "耳机已断开(静音保护)"
            lastVoiceStatusText = "耳机断开，已中断播报"
        }
    }

    func resetTurnMemory() {
        lastSpokenTurnToken = nil
        lastSpokenMoveKey = nil
        synthesizer.stopSpeakingImmediately()
    }

    func stopSpeakingImmediately() {
        synthesizer.stopSpeakingImmediately()
    }

    @discardableResult
    func handleRecommendation(
        _ recommendation: DouZeroRecommendation?,
        turnToken: String,
        mode: AdvisorOutputMode
    ) -> VoiceSpeechOutcome {
        refreshRouteStatus()

        guard mode.allowsVoice else {
            lastVoiceStatusText = "跳过(纯视觉)"
            return .skippedVisualOnly
        }
        guard let rec = recommendation, rec.kind != .waitingTurn, !rec.primaryLabel.isEmpty else {
            return .skippedVisualOnly
        }

        let ports = routeInspector.currentOutputPorts
        guard Self.isSafeEarpieceRoute(ports) else {
            synthesizer.stopSpeakingImmediately()
            let outcome = VoiceSpeechOutcome.blockedNoEarpiece(ports.first)
            lastVoiceStatusText = outcome.logSummary
            return outcome
        }

        let moveKey = Self.moveIdentityKey(for: rec)
        if lastSpokenTurnToken == turnToken && lastSpokenMoveKey == moveKey {
            lastVoiceStatusText = "同回合已播报"
            return .skippedDuplicateSameTurn
        }

        let spokenText = Self.formatSpokenText(for: rec)
        lastSpokenTurnToken = turnToken
        lastSpokenMoveKey = moveKey
        lastSpokenText = spokenText
        synthesizer.speak(text: spokenText, rate: Self.defaultSpeechRate)
        let outcome = VoiceSpeechOutcome.spoken(spokenText)
        lastVoiceStatusText = outcome.logSummary
        return outcome
    }

    static func moveIdentityKey(for rec: DouZeroRecommendation) -> String {
        let cardsKey = rec.recommendedCards.map(\.rawValue).joined(separator: ",")
        return "\(rec.kind.rawValue):\(rec.primaryLabel):\(cardsKey):\(rec.isGuaranteedWin)"
    }

    static func formatSpokenText(for rec: DouZeroRecommendation) -> String {
        let body: String = {
            if rec.kind == .bidding {
                switch rec.primaryLabel {
                case DouZeroBiddingTier.pass.rawValue: return DouZeroBiddingTier.pass.spokenText
                case DouZeroBiddingTier.callNoGrab.rawValue: return DouZeroBiddingTier.callNoGrab.spokenText
                case DouZeroBiddingTier.mustGrab.rawValue: return DouZeroBiddingTier.mustGrab.spokenText
                default: return rec.primaryLabel == "不叫" ? "不叫" : "叫地主"
                }
            }
            if rec.kind == .pass || rec.primaryLabel == "不出" {
                return "不出"
            }
            if let play = DoudizhuRules.classify(rec.recommendedCards) {
                let main = spokenRank(play.mainRank)
                switch play.handType {
                case .rocket:
                    return "王炸"
                case .bomb:
                    return "炸弹\(main)"
                case .single:
                    if play.mainRank == .bigJoker || play.mainRank == .smallJoker {
                        return main
                    }
                    return "单\(main)"
                case .pair:
                    return "对\(main)"
                case .triple:
                    return "三个\(main)"
                case .tripleWithSingle:
                    let kicker = rec.recommendedCards.first(where: { $0 != play.mainRank }) ?? play.mainRank
                    return "三\(main)带\(spokenRank(kicker))"
                case .tripleWithPair:
                    let kicker = rec.recommendedCards.first(where: { $0 != play.mainRank }) ?? play.mainRank
                    return "三\(main)带对\(spokenRank(kicker))"
                case .straight:
                    let sorted = rec.recommendedCards.sorted { $0.power < $1.power }
                    let s = spokenRank(sorted.first ?? play.mainRank)
                    let e = spokenRank(sorted.last ?? play.mainRank)
                    return "顺子\(s)到\(e)"
                case .doubleStraight:
                    let sorted = rec.recommendedCards.sorted { $0.power < $1.power }
                    let s = spokenRank(sorted.first ?? play.mainRank)
                    let e = spokenRank(sorted.last ?? play.mainRank)
                    return "连对\(s)到\(e)"
                case .airplane:
                    let sorted = rec.recommendedCards.sorted { $0.power < $1.power }
                    let s = spokenRank(sorted.first ?? play.mainRank)
                    let e = spokenRank(sorted.last ?? play.mainRank)
                    return "飞机\(s)到\(e)"
                case .airplaneWithSingles:
                    return "飞机带单"
                case .airplaneWithPairs:
                    return "飞机带对"
                case .fourWithTwoSingles, .fourWithTwoPairs:
                    return "四\(main)带二"
                }
            }
            return rec.primaryLabel
        }()

        if rec.isGuaranteedWin && rec.kind == .playMove {
            return "必胜，\(body)"
        }
        return body
    }

    static func spokenRank(_ rank: CardRank) -> String {
        switch rank {
        case .bigJoker: return "大王"
        case .smallJoker: return "小王"
        case .two: return "二"
        case .ace: return "A"
        case .king: return "K"
        case .queen: return "Q"
        case .jack: return "J"
        case .ten: return "十"
        case .nine: return "九"
        case .eight: return "八"
        case .seven: return "七"
        case .six: return "六"
        case .five: return "五"
        case .four: return "四"
        case .three: return "三"
        }
    }
}
