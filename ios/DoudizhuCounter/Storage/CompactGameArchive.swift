import Foundation

/// v2.0.0 紧凑单局牌谱记录（单局序列化 JSON 严格 < 1 KB，支持 500 局环形淘汰与 JSONL 复盘导出）。
struct CompactArchivedRound: Codable, Equatable, Sendable {
    let roundId: String
    let ts: Int
    let bidMode: String
    let bidAct: String
    let ll: String
    let initHand: String
    let moves: [String]
    let delta: Int
    let outcome: String

    static func compactRankToken(_ rank: CardRank) -> String {
        switch rank {
        case .bigJoker: return "D"
        case .smallJoker: return "X"
        case .ten: return "T"
        default: return rank.rawValue
        }
    }

    static func compactCards(_ cards: [CardRank]) -> String {
        cards.sorted { $0.power > $1.power }.map(compactRankToken).joined()
    }

    static func build(
        roundId: String,
        timestamp: Date = Date(),
        biddingMode: BiddingUIMode,
        biddingAction: String?,
        landlordSeat: LandlordSeat,
        initialHand: [CardRank: Int],
        playHistory: [DouZeroPlayRecord],
        finalDelta: Int,
        outcome: String
    ) -> CompactArchivedRound {
        var handTokens: [String] = []
        for rank in CardRank.allCases.sorted(by: { $0.power > $1.power }) {
            let cnt = initialHand[rank] ?? 0
            if cnt > 0 {
                handTokens.append(contentsOf: repeatElement(compactRankToken(rank), count: cnt))
            }
        }
        let encodedMoves: [String] = playHistory.map { rec in
            let s: String = {
                switch rec.seat {
                case .selfSeat: return "S"
                case .left: return "L"
                case .top: return "T"
                case .right: return "R"
                }
            }()
            return "\(s):\(compactCards(rec.cards))"
        }
        let llStr: String = {
            switch landlordSeat {
            case .selfPlayer: return "S"
            case .leftOpponent: return "L"
            case .rightOpponent: return "R"
            case .unknown: return "U"
            }
        }()
        return CompactArchivedRound(
            roundId: String(roundId.prefix(24)),
            ts: Int(timestamp.timeIntervalSince1970),
            bidMode: biddingMode.token,
            bidAct: String((biddingAction ?? "-").prefix(12)),
            ll: llStr,
            initHand: handTokens.joined(),
            moves: encodedMoves,
            delta: finalDelta,
            outcome: String(outcome.prefix(24))
        )
    }
}

/// 异步后台串行 JSONL 紧凑牌谱仓库：最近 500 局环形淘汰，单文件总容量 <= 600 KB。
final class CompactGameArchiveStore: @unchecked Sendable {
    static let shared = CompactGameArchiveStore()
    static let defaultMaxRounds = 500
    static let defaultMaxBytes = 600 * 1024

    let fileURL: URL
    let maxRounds: Int
    let maxBytes: Int

    private let queue = DispatchQueue(label: "com.doudizhu.counter.compact-archive", qos: .utility)
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    init(
        fileURL: URL? = nil,
        maxRounds: Int = defaultMaxRounds,
        maxBytes: Int = defaultMaxBytes
    ) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("DoudizhuCounter", isDirectory: true)
                .appendingPathComponent("compact_game_archive_v2.jsonl")
        }
        self.maxRounds = max(1, maxRounds)
        self.maxBytes = max(4096, maxBytes)
    }

    func appendAsync(_ round: CompactArchivedRound) {
        queue.async { [weak self] in
            self?.performAppendLocked(round)
        }
    }

    func appendSync(_ round: CompactArchivedRound) {
        queue.sync {
            performAppendLocked(round)
        }
    }

    func flush() {
        queue.sync {}
    }

    func loadAll() -> [CompactArchivedRound] {
        queue.sync {
            readLinesLocked().compactMap { line -> CompactArchivedRound? in
                guard let data = line.data(using: .utf8) else { return nil }
                return try? decoder.decode(CompactArchivedRound.self, from: data)
            }
        }
    }

    func exportJSONLText() -> (text: String, count: Int) {
        queue.sync {
            let lines = readLinesLocked()
            return (lines.joined(separator: "\n"), lines.count)
        }
    }

    func fileSizeBytes() -> Int {
        queue.sync {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let size = attrs[.size] as? NSNumber else {
                return 0
            }
            return size.intValue
        }
    }

    func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func readLinesLocked() -> [String] {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return raw.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func performAppendLocked(_ round: CompactArchivedRound) {
        guard let encodedData = try? encoder.encode(round),
              let encodedLine = String(data: encodedData, encoding: .utf8) else {
            return
        }
        // 单条硬上限保护 (< 1 KB)，防止超长异常历史撑破限制
        let finalLine: String
        if encodedLine.utf8.count > 980 {
            let trimmed = CompactArchivedRound(
                roundId: round.roundId,
                ts: round.ts,
                bidMode: round.bidMode,
                bidAct: round.bidAct,
                ll: round.ll,
                initHand: round.initHand,
                moves: Array(round.moves.prefix(24)),
                delta: round.delta,
                outcome: round.outcome
            )
            guard let td = try? encoder.encode(trimmed),
                  let ts = String(data: td, encoding: .utf8) else {
                return
            }
            finalLine = ts
        } else {
            finalLine = encodedLine
        }

        var lines = readLinesLocked()
        lines.append(finalLine)
        if lines.count > maxRounds {
            lines.removeFirst(lines.count - maxRounds)
        }

        var payload = lines.joined(separator: "\n") + "\n"
        while payload.utf8.count > maxBytes && lines.count > 1 {
            lines.removeFirst()
            payload = lines.joined(separator: "\n") + "\n"
        }

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? payload.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
