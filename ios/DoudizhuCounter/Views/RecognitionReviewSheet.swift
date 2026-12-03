//
// RecognitionReviewSheet.swift
// DoudizhuCounter (Alpha v0.1 - Pending macOS/Xcode compilation & iPhone 15 real-device test)
// Human review sheet connecting visual recognition output -> rule hint -> GameTrackerState + PiP refresh.
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

struct RecognitionReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pip: PiPManager
    let image: UIImage?
    let report: ScreenshotRecognitionReport
    let comparison: FrameComparisonResult

    @State private var selectedSeat: PlayerSeat = .left
    @State private var turnNumber: Int = 1
    @State private var editedTableCardsText: String = ""
    @State private var verifiedChecked: Bool = false
    @State private var feedbackMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let image {
                    Section("已导入截图") {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 160)
                            .frame(maxWidth: .infinity)
                    }
                }

                Section("原生识牌结果（\(report.engineVersion)）") {
                    let handStr = report.handRanks.map { $0?.displayTitle ?? "?" }.joined(separator: " ")
                    Text("识别手牌（\(report.handRanks.count) 张）：\(handStr.isEmpty ? "未检出" : handStr)")
                        .font(.callout)
                    if report.handUnrecognizedCount > 0 {
                        Text("存在 \(report.handUnrecognizedCount) 个待核对字形，不会自动同步。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if !report.confirmedHandCards.isEmpty {
                        Button("同步识别手牌到己方持牌（不扣外界牌）") {
                            if tracker.setSelfHand(report.confirmedHandCards) {
                                try? SessionPersistence.save(tracker.makeSnapshot())
                                _ = pip.updateBoard(
                                    counts: tracker.activeDisplayCounts,
                                    roundSequence: tracker.roundSequence,
                                    viewMode: tracker.viewMode,
                                    hasSelfHand: tracker.hasSelfHand
                                )
                                feedbackMessage = "已同步己方手牌 \(report.confirmedHandCards.count) 张"
                            }
                        }
                    }

                    Text("桌面状态：\(report.tableStatus) · 相邻帧对比：\(comparison.descriptionText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("桌面出牌人工复核（确认后扣牌）") {
                    Picker("出牌座位", selection: $selectedSeat) {
                        Text("本方").tag(PlayerSeat.selfSeat)
                        Text("左侧").tag(PlayerSeat.left)
                        Text("右侧").tag(PlayerSeat.right)
                    }
                    .pickerStyle(.segmented)

                    Stepper("局内回合：第 \(turnNumber) 手", value: $turnNumber, in: 1...999)

                    TextField("桌面点数（空格分隔，如 7 7 或 大 小）", text: $editedTableCardsText)
                        .textInputAutocapitalization(.characters)

                    if let hint = ruleHintText {
                        Text("规则识别：\(hint)")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }

                    Toggle("我已核对截图原图、座位与点数无误", isOn: $verifiedChecked)

                    Button("确认扣牌并刷新画中画") {
                        submitConfirmedPlay()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!verifiedChecked || parsedCards.isEmpty)
                }

                if let feedbackMessage {
                    Section {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("识牌复核")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                editedTableCardsText = report.tableCards.map(\.displayTitle).joined(separator: " ")
                if comparison.status == .selfCandidate {
                    selectedSeat = .selfSeat
                }
            }
        }
    }

    private var parsedCards: [CardRank] {
        let tokens = editedTableCardsText
            .split { $0 == " " || $0 == "," || $0 == "，" || $0 == "、" }
            .map { String($0).uppercased() }
        return tokens.compactMap { token in
            switch token {
            case "大", "大王", "BJ": return .bigJoker
            case "小", "小王", "SJ": return .smallJoker
            default: return CardRank(rawValue: token)
            }
        }
    }

    private var ruleHintText: String? {
        let cards = parsedCards
        guard !cards.isEmpty else { return nil }
        guard let play = DoudizhuRules.classify(cards) else {
            return "未匹配经典三人斗地主标准牌型（仅提示）"
        }
        return "\(play.handType.rawValue) · 主点 \(play.mainRank.displayTitle)（\(play.length) 张）"
    }

    private func submitConfirmedPlay() {
        let cards = parsedCards
        guard !cards.isEmpty else {
            feedbackMessage = "请输入合法点数"
            return
        }
        let eid = "ios:\(tracker.roundId):\(turnNumber):\(selectedSeat.rawValue)"
        let ok = tracker.recordPlay(
            eventId: eid,
            player: selectedSeat,
            cards: cards,
            confidence: 1.0,
            enforceBeatRule: false
        )
        if ok {
            try? SessionPersistence.save(tracker.makeSnapshot())
            _ = pip.updateBoard(
                counts: tracker.activeDisplayCounts,
                roundSequence: tracker.roundSequence,
                viewMode: tracker.viewMode,
                hasSelfHand: tracker.hasSelfHand
            )
            dismiss()
        } else {
            feedbackMessage = tracker.anomalies.last?.detail ?? "扣牌被安全拦截，请检查余牌或重复事件"
        }
    }
}
#endif
