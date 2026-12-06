//
// DecisionTraceLogger.swift
// DoudizhuCounterCore (Alpha v0.6.0 - Lightweight JSONL & plain-text trace persistence, zero silent drops)
//
import Foundation

enum DecisionTraceLogger {
    static let maxRetainedRecords = 1000
    static let retentionWindowSeconds: TimeInterval = 10 * 60

    static var traceFileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let appDir = dir.appendingPathComponent("DoudizhuCounter", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        return appDir.appendingPathComponent("decision_trace.jsonl")
    }

    private static func encodeRecords(_ records: [FrameDiagnosticRecord], to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let lines = records.compactMap { item -> String? in
            guard let data = try? encoder.encode(item) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        let output = lines.isEmpty ? "" : (lines.joined(separator: "\n") + "\n")
        try? Data(output.utf8).write(to: url, options: .atomic)
    }

    private static func decodeRecords(from url: URL) -> [FrameDiagnosticRecord] {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return raw.split(separator: "\n").compactMap { line in
            try? decoder.decode(FrameDiagnosticRecord.self, from: Data(line.utf8))
        }
    }

    private static func filterWindow(
        _ records: [FrameDiagnosticRecord],
        windowSeconds: TimeInterval = retentionWindowSeconds,
        referenceNow: Date
    ) -> [FrameDiagnosticRecord] {
        let cutoff = referenceNow.addingTimeInterval(-windowSeconds)
        var filtered = records.filter { $0.receivedAt >= cutoff }
        filtered.sort { $0.receivedAt < $1.receivedAt }
        if filtered.count > maxRetainedRecords {
            filtered.removeFirst(filtered.count - maxRetainedRecords)
        }
        return filtered
    }

    static func append(_ record: FrameDiagnosticRecord, to customURL: URL? = nil, now: Date? = nil) {
        guard let url = customURL ?? traceFileURL else { return }
        var parsed = decodeRecords(from: url)
        parsed.append(record)
        let refNow = now ?? max(record.receivedAt, parsed.map(\.receivedAt).max() ?? record.receivedAt)
        let retained = filterWindow(parsed, referenceNow: refNow)
        encodeRecords(retained, to: url)
    }

    static func updateDouZeroAudit(
        recordId: UUID,
        audit: DouZeroDecisionAudit,
        outputModeLabel: String? = nil,
        voiceStatusSummary: String? = nil,
        to customURL: URL? = nil,
        now: Date = Date()
    ) {
        guard let url = customURL ?? traceFileURL,
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        var parsed = decodeRecords(from: url)
        guard let idx = parsed.firstIndex(where: { $0.id == recordId }) else { return }
        parsed[idx].douZeroAudit = audit
        if let outputModeLabel {
            parsed[idx].outputModeLabel = outputModeLabel
        }
        if let voiceStatusSummary {
            parsed[idx].voiceStatusSummary = voiceStatusSummary
        }
        let refNow = max(now, parsed.map(\.receivedAt).max() ?? now)
        let retained = filterWindow(parsed, referenceNow: refNow)
        encodeRecords(retained, to: url)
    }

    @discardableResult
    static func pruneAndLoadRecent(
        from customURL: URL? = nil,
        windowSeconds: TimeInterval = retentionWindowSeconds,
        now: Date = Date(),
        chronological: Bool = true
    ) -> [FrameDiagnosticRecord] {
        guard let url = customURL ?? traceFileURL,
              FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        let parsed = decodeRecords(from: url)
        let retained = filterWindow(parsed, windowSeconds: windowSeconds, referenceNow: now)
        if retained.count != parsed.count {
            encodeRecords(retained, to: url)
        }
        return chronological ? retained : Array(retained.reversed())
    }

    static func loadAll(from customURL: URL? = nil, now: Date = Date()) -> [FrameDiagnosticRecord] {
        pruneAndLoadRecent(from: customURL, windowSeconds: retentionWindowSeconds, now: now, chronological: false)
    }

    static func clear(at customURL: URL? = nil) {
        guard let url = customURL ?? traceFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func exportRecent10MinutesText(
        from customURL: URL? = nil,
        inMemoryFallback: [FrameDiagnosticRecord]? = nil,
        now: Date = Date()
    ) -> (text: String, count: Int) {
        var recent = pruneAndLoadRecent(
            from: customURL,
            windowSeconds: retentionWindowSeconds,
            now: now,
            chronological: true
        )
        if recent.isEmpty, let mem = inMemoryFallback, !mem.isEmpty {
            recent = filterWindow(mem, windowSeconds: retentionWindowSeconds, referenceNow: now)
        }
        guard !recent.isEmpty else {
            return ("最近 10 分钟内暂无诊断日志记录", 0)
        }
        let wallFmt = DateFormatter()
        wallFmt.locale = Locale(identifier: "en_US_POSIX")
        wallFmt.timeZone = .current
        wallFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let header = "=== 斗地主记牌器 & 斗零 最近10分钟取证日志（共 \(recent.count) 帧，导出时间 \(wallFmt.string(from: now))）==="
        return ("\(header)\n\(formatPlainText(records: recent))", recent.count)
    }

    static func formatJSON(records: [FrameDiagnosticRecord]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    static func formatPlainText(records: [FrameDiagnosticRecord]) -> String {
        guard !records.isEmpty else {
            return "暂无决策追踪日志"
        }
        let wallFmt = DateFormatter()
        wallFmt.locale = Locale(identifier: "en_US_POSIX")
        wallFmt.timeZone = .current
        wallFmt.dateFormat = "HH:mm:ss.S"

        return records.map { rec in
            let timeStr = wallFmt.string(from: rec.receivedAt)
            let resetDesc = rec.autoResetTriggered
                ? "触发(\(rec.autoResetRule ?? "自动重置")\(rec.autoResetReasonDetail.map { ":\($0)" } ?? ""))"
                : "否"
            let pipDesc = rec.pipRefreshed ? "成功(\(rec.pipModeLabel))" : (rec.pipStatusOverride ?? "未刷新")
            let errPart = rec.pipError.map { " | PiP错误=\($0)" } ?? ""
            let reasonPart = rec.failureOrRejectionReason.map { " | 原因=\($0)" } ?? ""
            let oppPart = rec.opponentCountsSummary.map { " | 对手角标=\($0)" } ?? ""
            let threeSeatPart = " | 三家[己/左/右]=\(rec.selfHandCountAfter.map(String.init) ?? "-")/\(rec.leftCountObserved.map(String.init) ?? "-")/\(rec.rightCountObserved.map(String.init) ?? "-")"
            let selfHandPart = " | 己方手牌=\(rec.selfHandCardsText ?? rec.recognizedHandSummary)"
            let seatTblPart = " | 桌面三家=\(rec.seatTableSummary ?? rec.recognizedTableSummary)"
            let deductPart = " | 本帧扣牌=\(rec.deductionActionsSummary ?? "无")"
            let reconStatus = rec.reconciliationStatusLabel ?? {
                if let conflict = rec.conflictReason { return "矛盾熔断(\(conflict))" }
                guard let d = rec.reconciliationDelta else { return "正常" }
                if d == 0 { return "正常" }
                return d < 0 ? "多扣\(abs(d))张" : "少扣\(d)张"
            }()
            let outerRemain = rec.bookUnknownTotal.map(String.init) ?? "\(rec.remainingTotalAfter)"
            let turnHitPart: String = {
                guard rec.isSelfActionTurn != nil || !(rec.turnStateHitFeatures?.isEmpty ?? true) else { return "" }
                let isBiddingTurn = rec.turnStateHitFeatures?.contains(where: { $0.contains("我方叫分/叫牌") }) ?? false
                let turnLabel = isBiddingTurn
                    ? "我方叫分/叫牌"
                    : ((rec.isSelfActionTurn ?? false) ? ((rec.isFreeLeadTurn ?? false) ? "自由先手" : "我方出牌") : "非出牌轮")
                let hits = (rec.turnStateHitFeatures?.isEmpty ?? true) ? "-" : rec.turnStateHitFeatures!.joined(separator: ",")
                return " | 回合(isSelfTurn=\(rec.isSelfActionTurn ?? false),isFreeLead=\(rec.isFreeLeadTurn ?? false))=\(turnLabel)[\(hits)]"
            }()
            let rolePart = " | 阵营=\(rec.landlordSeatRaw ?? "未定")->模型\(rec.modelRoleUsed ?? "未知")"
            let douZeroPart: String = {
                guard let dz = rec.douZeroAudit else { return " | 斗零=未触发" }
                let z6 = dz.zBatchRecent6.isEmpty ? "空" : dz.zBatchRecent6.joined(separator: " -> ")
                let top3 = dz.topCandidates.enumerated().map { idx, c in
                    "#\(idx + 1):\(c.label)(分=\(String(format: "%.3f", c.rawScore)),胜\(c.winPercent)%)"
                }.joined(separator: "; ")
                let elapsed = dz.elapsedMs.map { String(format: "%.1fms", $0) } ?? "-"
                let xzPart = ",xz_hash=\(dz.xzHash ?? "-"),ledger_counts=\(dz.ledgerCounts ?? "-")"
                let endgamePart: String = {
                    guard let eg = dz.endgameSummary else { return "" }
                    let enumTag: String = {
                        guard let total = eg.totalDistinctWorlds, total > 0 else { return "" }
                        if eg.isExhaustive == true {
                            return " | 穷举完成=\(eg.sampleCount)/\(total)组"
                        }
                        if eg.isPartialEnumeration == true {
                            return " | 部分枚举=\(eg.sampleCount)/\(total)组"
                        }
                        return ""
                    }()
                    return " | [大脑=\(eg.brainName) + 残局算杀, 采样=\(eg.sampleCount)组, 耗时=\(String(format: "%.1f", eg.elapsedMs))ms, 算杀胜率=\(eg.winPercent)%]\(enumTag)"
                }()
                return " | 斗零[模式=\(dz.modeLabel),地主=\(dz.landlordSeatLabel)->\(dz.modelRoleName),耗时=\(elapsed)\(xzPart)]\(endgamePart) | last_move=\(dz.lastMoveDescription) | z_batch6=[\(z6)] | Top3=[\(top3)] | 最终推荐=\(dz.chosenLabel)"
            }()
            let deltaPart = rec.reconciliationDelta.map { " | 差额=\($0)(悬案\(rec.activeMysteriesCount))" } ?? ""
            let deducedPart = rec.autoDeducedPlay.map { " | 唯一解补扣=\($0)" } ?? ""
            let rulesPart = rec.exclusionRuleHits.isEmpty ? "" : " | 排除规则=[\(rec.exclusionRuleHits.joined(separator: ","))]"
            let conflictPart = rec.conflictReason.map { " | 矛盾=\($0)" } ?? ""
            let alertStr = rec.renderedAlertText ?? "无"
            let visionPart = rec.visionSourceTag ?? "[Vision:Template]"
            let modePart = " | 输出=\(rec.outputModeLabel ?? AdvisorOutputMode.visualOnly.rawValue)"
            let voicePart = " | 播报=\(rec.voiceStatusSummary ?? "跳过")"
            return [
                "[\(timeStr)]",
                "局=\(rec.roundSequence)(\(String(rec.roundId.prefix(8))))",
                "来源=\(rec.sourceCode)",
                visionPart,
                "结果=\(rec.decision.rawValue)",
                "去重拦截=\(rec.dedupBlocked ? "是" : "否")(\(rec.dedupStatus))",
                "自动重置=\(resetDesc)\(threeSeatPart)\(selfHandPart)\(seatTblPart)\(deductPart)",
                "外边总余牌=\(outerRemain)张(对账=\(reconStatus),正式对账=\((rec.isFormalStageLatched ?? false) ? "是" : "否"),renderedAlertText=\(alertStr))\(oppPart)\(turnHitPart)\(rolePart)\(douZeroPart)\(deltaPart)\(deducedPart)\(rulesPart)\(conflictPart)",
                "PiP=\(pipDesc)\(modePart)\(voicePart)",
                "耗时=\(String(format: "%.1f", rec.recognizeMs))ms(总\(String(format: "%.1f", rec.totalMs))ms)\(errPart)\(reasonPart)"
            ].joined(separator: " | ")
        }.joined(separator: "\n")
    }

    static func exportTemporaryLogFile(records: [FrameDiagnosticRecord]) -> URL? {
        let content = """
        === 斗地主智能记牌器决策追踪日志（Alpha v0.6.0）===
        生成时间: \(ISO8601DateFormatter().string(from: Date()))
        总条数: \(records.count)

        --- 可读追踪摘要 ---
        \(formatPlainText(records: records))

        --- JSON 明细 ---
        \(formatJSON(records: records))
        """
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("doudizhu_decision_trace.txt")
        do {
            try Data(content.utf8).write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }
}
