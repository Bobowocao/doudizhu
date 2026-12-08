//
// CoreMLCardVisionEngine.swift
// DoudizhuCounterCore (v1.1.0 - Dual-Engine Anti-VFX CoreML Rescue Channel: Sliding Window + 1D NMS + Safe Memory Pool)
//
import Foundation
#if canImport(CoreML)
@preconcurrency import CoreML
#endif

// MARK: - CardRankCNN CoreML Repository

enum CardVisionCNNError: Error, LocalizedError {
    case modelNotFound(String)
    case invalidOutput(String)
    case coreMLUnavailable

    var errorDescription: String? {
        switch self {
        case .modelNotFound(let msg): return "未找到 CardRankCNN 模型: \(msg)"
        case .invalidOutput(let msg): return "CardRankCNN 输出无效: \(msg)"
        case .coreMLUnavailable: return "当前平台 CoreML 不可用"
        }
    }
}

#if canImport(CoreML)
final class CardRankCNNRepository: @unchecked Sendable {
    static let shared = CardRankCNNRepository()

    private let cacheLock = NSLock()
    private let loadLock = NSLock()
    private var cachedModel: MLModel?
    private var compiledURLCache: URL?
    private let explicitDirectoryURL: URL?

    init(directoryURL: URL? = nil) {
        self.explicitDirectoryURL = directoryURL
    }

    func loadModel() throws -> MLModel {
        cacheLock.lock()
        if let cached = cachedModel {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        loadLock.lock()
        defer { loadLock.unlock() }

        cacheLock.lock()
        if let cached = cachedModel {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let compiledURL = try resolveCompiledModelURL()
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let loaded = try MLModel(contentsOf: compiledURL, configuration: config)

        cacheLock.lock()
        cachedModel = loaded
        cacheLock.unlock()
        return loaded
    }

    func isModelAvailable() -> Bool {
        (try? loadModel()) != nil
    }

    private func resolveCompiledModelURL() throws -> URL {
        cacheLock.lock()
        if let cached = compiledURLCache, FileManager.default.fileExists(atPath: cached.path) {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let baseName = "CardRankCNN"

        if let explicitDirectoryURL {
            let compiled = explicitDirectoryURL.appendingPathComponent("\(baseName).mlmodelc", isDirectory: true)
            if FileManager.default.fileExists(atPath: compiled.path) {
                return storeCompiledURL(compiled)
            }
            for ext in ["mlpackage", "mlmodel"] {
                let raw = explicitDirectoryURL.appendingPathComponent("\(baseName).\(ext)")
                if FileManager.default.fileExists(atPath: raw.path) {
                    return try compileAndCache(rawURL: raw)
                }
            }
        }

        var searchBundles: [Bundle] = [Bundle.main, Bundle(for: CardRankCNNRepository.self)]
        #if SWIFT_PACKAGE
        searchBundles.insert(Bundle.module, at: 0)
        #endif

        let subs: [String?] = [nil, "CardVisionCNN", "Resources/CardVisionCNN"]

        // 1) Prefer precompiled .mlmodelc packaged in Xcode .app bundle
        for bundle in searchBundles {
            for sub in subs {
                if let url = bundle.url(forResource: baseName, withExtension: "mlmodelc", subdirectory: sub),
                   FileManager.default.fileExists(atPath: url.path) {
                    return storeCompiledURL(url)
                }
            }
        }

        // 2) Fallback: compile .mlmodel or .mlpackage from SwiftPM resource bundle
        for bundle in searchBundles {
            for sub in subs {
                for ext in ["mlmodel", "mlpackage"] {
                    if let url = bundle.url(forResource: baseName, withExtension: ext, subdirectory: sub),
                       FileManager.default.fileExists(atPath: url.path) {
                        return try compileAndCache(rawURL: url)
                    }
                }
            }
        }

        // 3) Source fallback for test targets
        let resDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Vision
            .deletingLastPathComponent() // DoudizhuCounter
            .appendingPathComponent("Resources")
            .appendingPathComponent("CardVisionCNN")
        for ext in ["mlmodel", "mlpackage"] {
            let url = resDir.appendingPathComponent("\(baseName).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return try compileAndCache(rawURL: url)
            }
        }

        throw CardVisionCNNError.modelNotFound("\(baseName).mlmodelc / .mlmodel")
    }

    private func compileAndCache(rawURL: URL) throws -> URL {
        cacheLock.lock()
        if let existing = compiledURLCache, FileManager.default.fileExists(atPath: existing.path) {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let tempCompiled = try MLModel.compileModel(at: rawURL)
        return storeCompiledURL(tempCompiled)
    }

    private func storeCompiledURL(_ url: URL) -> URL {
        cacheLock.lock()
        compiledURLCache = url
        cacheLock.unlock()
        return url
    }
}
#else
final class CardRankCNNRepository: @unchecked Sendable {
    static let shared = CardRankCNNRepository()
    init(directoryURL: URL? = nil) {}
    func isModelAvailable() -> Bool { false }
}
#endif

// MARK: - Sliding-Window Anti-VFX CoreML Rescue Engine

struct CoreMLRescueSeatResult: Sendable {
    let glyphs: [RawGlyphDetection]
    let cards: [CardRank]
    let elapsedMs: Double
    let minConfidence: Double
    let detectedRows: Int

    init(
        glyphs: [RawGlyphDetection],
        cards: [CardRank],
        elapsedMs: Double,
        minConfidence: Double,
        detectedRows: Int = 1
    ) {
        self.glyphs = glyphs
        self.cards = cards
        self.elapsedMs = elapsedMs
        self.minConfidence = minConfidence
        self.detectedRows = max(1, detectedRows)
    }
}

struct CoreMLRescueHandResult: Sendable {
    let detections: [RawGlyphDetection]
    let elapsedMs: Double
    let minConfidence: Double
}

final class CoreMLCardVisionEngine: @unchecked Sendable {
    static let shared = CoreMLCardVisionEngine()

    static let classes: [String] = [
        "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A", "2", "SJ", "BJ", "bg_occluded"
    ]
    static let bgClassIndex = 15
    static let imgSize = 40
    static let maxBatchSize = 256

    static let handWinW = 96
    static let handWinH = 120
    static let tblWinW = 72
    static let tblWinH = 90

    static let minTop1Confidence = 0.85
    static let minTop1Margin = 0.25
    static let expandedLowMinTop1Confidence = 0.68
    static let expandedLowMinTop1Margin = 0.12
    static let handNmsDistX = 76.0
    static let tableNmsDistX = 44.0
    static let tableDenseNmsDistX = 32.0
    static let tableNmsDistY = 48.0

    private let repository: CardRankCNNRepository

    init(repository: CardRankCNNRepository = .shared) {
        self.repository = repository
    }

    var isAvailable: Bool {
        repository.isModelAvailable()
    }

    /// Detects strong additive fire/gold/white VFX glare in a table seat zone when pale-mask contour extraction misses.
    func hasStrongVFXEnergy(in calibrated: BGRImageBuffer, seat: PlayerSeat) -> Bool {
        let roiRect: IntRect = {
            switch seat {
            case .left:
                return IntRect(x: 450, y: 265, width: 450, height: 115)
            case .top:
                return IntRect(x: 920, y: 120, width: 620, height: 150)
            case .right:
                return IntRect(x: 1420, y: 265, width: 470, height: 115)
            case .selfSeat:
                return IntRect(x: 920, y: 285, width: 560, height: 150)
            }
        }()

        let maxX = min(calibrated.width, roiRect.x + roiRect.width)
        let maxY = min(calibrated.height, roiRect.y + roiRect.height)
        let minX = max(0, roiRect.x)
        let minY = max(0, roiRect.y)
        guard minX < maxX, minY < maxY else { return false }

        var warmFirePx = 0
        var brightFlashPx = 0
        for y in stride(from: minY, to: maxY, by: 2) {
            let rowOff = y * calibrated.width
            for x in stride(from: minX, to: maxX, by: 2) {
                let p = (rowOff + x) * 3
                let b = Int(calibrated.bytes[p])
                let g = Int(calibrated.bytes[p + 1])
                let r = Int(calibrated.bytes[p + 2])
                if r >= 210 && (r - b) >= 115 && g >= 85 && r > g {
                    warmFirePx += 1
                }
                if r >= 235 && g >= 235 && b >= 225 {
                    brightFlashPx += 1
                }
            }
        }
        return warmFirePx >= 260 || (brightFlashPx >= 1200 && warmFirePx >= 110)
    }

    func rescueTableSeat(
        in calibrated: BGRImageBuffer,
        seat: PlayerSeat,
        groupBox: IntRect?,
        roiProfile: PlatformROIProfile = .defaultProfile(for: .weileLegacyApp),
        expandedLowThreshold: Bool = false,
        expectedCardCount: Int? = nil,
        requireLegalDoudizhuPattern: Bool = true
    ) -> CoreMLRescueSeatResult? {
        #if canImport(CoreML)
        guard let model = try? repository.loadModel() else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()

        let winW = Self.tblWinW
        let winH = Self.tblWinH
        let strideX = expandedLowThreshold ? 5 : 6
        let minConf = expandedLowThreshold ? Self.expandedLowMinTop1Confidence : Self.minTop1Confidence
        let minMargin = expandedLowThreshold ? Self.expandedLowMinTop1Margin : Self.minTop1Margin
        let nmsDistX = expandedLowThreshold ? Self.tableDenseNmsDistX : Self.tableNmsDistX
        let nmsDistY = Self.tableNmsDistY

        var yRows: [Int] = []
        let xStart: Int
        let xEnd: Int

        if expandedLowThreshold {
            let seatRect = roiProfile.resolvedSeatTablePlayRect(for: seat, width: calibrated.width, height: calibrated.height)
            var scanMinX = seatRect.x
            var scanMinY = seatRect.y
            var scanMaxX = seatRect.x + seatRect.width
            var scanMaxY = seatRect.y + seatRect.height
            if let gb = groupBox {
                scanMinX = min(scanMinX, gb.x - 40)
                scanMinY = min(scanMinY, gb.y - 30)
                scanMaxX = max(scanMaxX, gb.x + gb.width + 40)
                scanMaxY = max(scanMaxY, gb.y + gb.height + 30)
            }
            let safeMinX = max(300, scanMinX)
            let safeMaxX = min(calibrated.width - 140, scanMaxX)
            let safeMinY = max(185, scanMinY)
            let safeMaxY = min(min(calibrated.height, 628), scanMaxY)
            xStart = safeMinX
            xEnd = safeMaxX - winW
            let yLimit = safeMaxY - winH
            if yLimit >= safeMinY {
                for wy in stride(from: safeMinY, through: yLimit, by: 28) {
                    yRows.append(wy)
                }
                if let lastY = yRows.last, (yLimit - lastY) >= 12 {
                    yRows.append(yLimit)
                }
            }
        } else if let gb = groupBox {
            xStart = max(350, gb.x - 16)
            xEnd = min(2220 - winW, gb.x + gb.width + 16 - winW)
            let anchoredY = max(195, min(calibrated.height - winH, gb.y + 4))
            yRows.append(anchoredY)
            if (seat == .left || seat == .right), abs(anchoredY - 265) > 8 {
                yRows.append(265)
            }
            // 大牌折两排/三排时（单排牌高 225~255px）才追加扫描下方行基线
            if gb.height >= 275 {
                let secondY = max(195, min(calibrated.height - winH, gb.y + max(96, gb.height - 246)))
                if yRows.allSatisfy({ abs($0 - secondY) >= 24 }) {
                    yRows.append(secondY)
                }
            }
            if gb.height >= 390 {
                let thirdY = max(195, min(calibrated.height - winH, gb.y + gb.height - winH + 6))
                if yRows.allSatisfy({ abs($0 - thirdY) >= 24 }) {
                    yRows.append(thirdY)
                }
            }
        } else {
            switch seat {
            case .left:
                xStart = 410
                xEnd = 1040 - winW
                yRows = [265]
            case .top:
                let topRect = roiProfile.resolvedSeatTablePlayRect(for: .top, width: calibrated.width, height: calibrated.height)
                xStart = max(300, topRect.x)
                xEnd = min(calibrated.width - 140, topRect.x + topRect.width) - winW
                let baseY = max(60, min(calibrated.height - winH, topRect.y + 12))
                yRows = [baseY]
            case .right:
                xStart = 1350
                xEnd = 2000 - winW
                yRows = [265]
            case .selfSeat:
                xStart = 860
                xEnd = 1580 - winW
                yRows = [288, 370]
            }
        }

        guard xStart <= xEnd, !yRows.isEmpty else { return nil }
        var windows: [IntRect] = []
        windows.reserveCapacity(((xEnd - xStart) / strideX + 1) * yRows.count)
        for wy in yRows {
            for wx in stride(from: xStart, through: xEnd, by: strideX) {
                windows.append(IntRect(x: wx, y: wy, width: winW, height: winH))
            }
        }

        let hits = evaluateSlidingWindows(
            model: model,
            calibrated: calibrated,
            windows: windows,
            minConfidence: minConf,
            minMargin: minMargin
        )
        let kept = apply2DRowAwareNMS(hits: hits, minDistX: nmsDistX, minDistY: nmsDistY)
        let cards = kept.compactMap(\.rank)
        guard !cards.isEmpty else { return nil }
        if requireLegalDoudizhuPattern && DoudizhuRules.classify(cards) == nil {
            if let exp = expectedCardCount, exp >= 4, cards.count >= max(3, exp - 2) {
                // 允许非标准残缺/跨模式大牌通过角标强校验路径
            } else {
                return nil
            }
        }

        let rows = Self.clusterRowCount(for: kept)
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let minDetectedConf = kept.map(\.score).min() ?? minConf
        return CoreMLRescueSeatResult(
            glyphs: kept,
            cards: cards,
            elapsedMs: elapsed,
            minConfidence: minDetectedConf,
            detectedRows: rows
        )
        #else
        _ = calibrated; _ = seat; _ = groupBox; _ = roiProfile; _ = expandedLowThreshold; _ = expectedCardCount; _ = requireLegalDoudizhuPattern
        return nil
        #endif
    }

    func rescueHand(in calibrated: BGRImageBuffer) -> CoreMLRescueHandResult? {
        #if canImport(CoreML)
        guard let model = try? repository.loadModel() else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()

        let winW = Self.handWinW
        let winH = Self.handWinH
        let strideX = 6
        let xStart = 130
        let xEnd = 2370 - winW
        let yRows = [709, 647] // normal row + raised selected row

        var windows: [IntRect] = []
        windows.reserveCapacity(((xEnd - xStart) / strideX + 1) * yRows.count)
        for wy in yRows {
            for wx in stride(from: xStart, through: xEnd, by: strideX) {
                windows.append(IntRect(x: wx, y: wy, width: winW, height: winH))
            }
        }

        let hits = evaluateSlidingWindows(
            model: model,
            calibrated: calibrated,
            windows: windows,
            minConfidence: Self.minTop1Confidence,
            minMargin: Self.minTop1Margin
        )
        let kept = Self.enforceSingleDeckHandLimits(
            apply1DNMS(hits: hits, minDistX: Self.handNmsDistX)
        )
        guard !kept.isEmpty else { return nil }

        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let minConf = kept.map(\.score).min() ?? Self.minTop1Confidence
        return CoreMLRescueHandResult(detections: kept, elapsedMs: elapsed, minConfidence: minConf)
        #else
        _ = calibrated
        return nil
        #endif
    }

    /// Enforces physical single-deck card multiplicity limits per hand:
    /// BJ / SJ at most 1 copy, 3..2 at most 4 copies, keeping highest-confidence boxes.
    internal static func enforceSingleDeckHandLimits(_ detections: [RawGlyphDetection]) -> [RawGlyphDetection] {
        guard detections.count > 1 else { return detections }
        var grouped: [CardRank: [RawGlyphDetection]] = [:]
        var unrecognized: [RawGlyphDetection] = []
        for det in detections {
            if let rank = det.rank {
                grouped[rank, default: []].append(det)
            } else {
                unrecognized.append(det)
            }
        }
        var kept: [RawGlyphDetection] = []
        kept.reserveCapacity(detections.count)
        for (rank, items) in grouped {
            let cap = rank.initialCount
            if items.count <= cap {
                kept.append(contentsOf: items)
            } else {
                let top = items.sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    if lhs.margin != rhs.margin { return lhs.margin > rhs.margin }
                    return lhs.box.x < rhs.box.x
                }.prefix(cap)
                kept.append(contentsOf: top)
            }
        }
        kept.append(contentsOf: unrecognized)
        kept.sort { $0.box.x < $1.box.x }
        return kept
    }

    static func clusterRowCount(for detections: [RawGlyphDetection], rowGap: Double = 46.0) -> Int {
        guard !detections.isEmpty else { return 0 }
        let sortedByY = detections.sorted { ($0.box.y, $0.box.x) < ($1.box.y, $1.box.x) }
        var rowAnchors: [Double] = []
        for det in sortedByY {
            let cy = Double(det.box.y) + Double(det.box.height) * 0.5
            if let last = rowAnchors.last, abs(cy - last) <= rowGap {
                continue
            }
            rowAnchors.append(cy)
        }
        return max(1, rowAnchors.count)
    }

    static func orderDetectionsByRow(_ detections: [RawGlyphDetection], rowGap: Double = 46.0) -> [RawGlyphDetection] {
        guard !detections.isEmpty else { return [] }
        let sortedByY = detections.sorted {
            let cy0 = Double($0.box.y) + Double($0.box.height) * 0.5
            let cy1 = Double($1.box.y) + Double($1.box.height) * 0.5
            if abs(cy0 - cy1) > rowGap { return cy0 < cy1 }
            return $0.box.x < $1.box.x
        }
        var rows: [[RawGlyphDetection]] = []
        var rowMeanY: [Double] = []
        for det in sortedByY {
            let cy = Double(det.box.y) + Double(det.box.height) * 0.5
            if let lastY = rowMeanY.last, abs(cy - lastY) <= rowGap, !rows.isEmpty {
                let idx = rows.count - 1
                rows[idx].append(det)
                let count = Double(rows[idx].count)
                rowMeanY[idx] = (rowMeanY[idx] * (count - 1.0) + cy) / count
            } else {
                rows.append([det])
                rowMeanY.append(cy)
            }
        }
        return rows.flatMap { row in
            row.sorted { $0.box.x < $1.box.x }
        }
    }

    // MARK: - Private Batch Inference & 1D NMS

    #if canImport(CoreML)
    private struct WindowHit {
        let box: IntRect
        let centerX: Double
        let centerY: Double
        let rank: CardRank
        let code: String
        let top1: Double
        let margin: Double
    }

    private func evaluateSlidingWindows(
        model: MLModel,
        calibrated: BGRImageBuffer,
        windows: [IntRect],
        minConfidence: Double = CoreMLCardVisionEngine.minTop1Confidence,
        minMargin: Double = CoreMLCardVisionEngine.minTop1Margin
    ) -> [WindowHit] {
        guard !windows.isEmpty else { return [] }
        var hits: [WindowHit] = []
        var start = 0
        while start < windows.count {
            let count = min(Self.maxBatchSize, windows.count - start)
            let chunk = windows[start..<(start + count)]
            autoreleasepool {
                guard let batchHits = runWindowChunk(
                    model: model,
                    calibrated: calibrated,
                    windows: chunk,
                    count: count,
                    minConfidence: minConfidence,
                    minMargin: minMargin
                ) else {
                    return
                }
                hits.append(contentsOf: batchHits)
            }
            start += count
        }
        return hits
    }

    private func runWindowChunk(
        model: MLModel,
        calibrated: BGRImageBuffer,
        windows: ArraySlice<IntRect>,
        count: Int,
        minConfidence: Double,
        minMargin: Double
    ) -> [WindowHit]? {
        let s = Self.imgSize
        guard let arr = try? MLMultiArray(
            shape: [NSNumber(value: count), 3, NSNumber(value: s), NSNumber(value: s)],
            dataType: .float32
        ) else {
            return nil
        }

        let strides = arr.strides.map(\.intValue)
        let isContiguous = (arr.dataType == .float32) && (strides == [3 * s * s, s * s, s, 1])
        let imgW = calibrated.width
        let imgH = calibrated.height
        let dstSize = Double(s)

        if isContiguous {
            let dst = arr.dataPointer.assumingMemoryBound(to: Float.self)
            calibrated.bytes.withUnsafeBufferPointer { srcPtr in
                guard let src = srcPtr.baseAddress else { return }
                let planeStride = s * s
                let sampleStride = 3 * planeStride

                for (b, win) in windows.enumerated() {
                    let scaleX = Double(win.width) / dstSize
                    let scaleY = Double(win.height) / dstSize
                    let sampleBase = b * sampleStride

                    for dy in 0..<s {
                        let sy = Double(win.y) + (Double(dy) + 0.5) * scaleY - 0.5
                        let y0 = max(0, min(imgH - 1, Int(floor(sy))))
                        let y1 = min(imgH - 1, y0 + 1)
                        let wy = max(0.0, min(1.0, sy - Double(y0)))
                        let oneMinusWy = 1.0 - wy
                        let row0 = y0 * imgW
                        let row1 = y1 * imgW
                        let dstRow = dy * s

                        for dx in 0..<s {
                            let sx = Double(win.x) + (Double(dx) + 0.5) * scaleX - 0.5
                            let x0 = max(0, min(imgW - 1, Int(floor(sx))))
                            let x1 = min(imgW - 1, x0 + 1)
                            let wx = max(0.0, min(1.0, sx - Double(x0)))
                            let oneMinusWx = 1.0 - wx

                            let w00 = Float(oneMinusWx * oneMinusWy)
                            let w10 = Float(wx * oneMinusWy)
                            let w01 = Float(oneMinusWx * wy)
                            let w11 = Float(wx * wy)

                            let i00 = (row0 + x0) * 3
                            let i10 = (row0 + x1) * 3
                            let i01 = (row1 + x0) * 3
                            let i11 = (row1 + x1) * 3

                            // BGR -> RGB normalized [0, 1]
                            let bVal = (Float(src[i00]) * w00 + Float(src[i10]) * w10 + Float(src[i01]) * w01 + Float(src[i11]) * w11) * (1.0 / 255.0)
                            let gVal = (Float(src[i00 + 1]) * w00 + Float(src[i10 + 1]) * w10 + Float(src[i01 + 1]) * w01 + Float(src[i11 + 1]) * w11) * (1.0 / 255.0)
                            let rVal = (Float(src[i00 + 2]) * w00 + Float(src[i10 + 2]) * w10 + Float(src[i01 + 2]) * w01 + Float(src[i11 + 2]) * w11) * (1.0 / 255.0)

                            let pxOff = dstRow + dx
                            dst[sampleBase + pxOff] = rVal
                            dst[sampleBase + planeStride + pxOff] = gVal
                            dst[sampleBase + 2 * planeStride + pxOff] = bVal
                        }
                    }
                }
            }
        } else {
            let s0 = strides[0], s1 = strides[1], s2 = strides[2], s3 = strides[3]
            let dst = arr.dataPointer.assumingMemoryBound(to: Float.self)
            calibrated.bytes.withUnsafeBufferPointer { srcPtr in
                guard let src = srcPtr.baseAddress else { return }
                for (b, win) in windows.enumerated() {
                    let scaleX = Double(win.width) / dstSize
                    let scaleY = Double(win.height) / dstSize
                    for dy in 0..<s {
                        let sy = Double(win.y) + (Double(dy) + 0.5) * scaleY - 0.5
                        let y0 = max(0, min(imgH - 1, Int(floor(sy))))
                        let y1 = min(imgH - 1, y0 + 1)
                        let wy = max(0.0, min(1.0, sy - Double(y0)))
                        let oneMinusWy = 1.0 - wy
                        let row0 = y0 * imgW
                        let row1 = y1 * imgW
                        for dx in 0..<s {
                            let sx = Double(win.x) + (Double(dx) + 0.5) * scaleX - 0.5
                            let x0 = max(0, min(imgW - 1, Int(floor(sx))))
                            let x1 = min(imgW - 1, x0 + 1)
                            let wx = max(0.0, min(1.0, sx - Double(x0)))
                            let oneMinusWx = 1.0 - wx
                            let w00 = Float(oneMinusWx * oneMinusWy)
                            let w10 = Float(wx * oneMinusWy)
                            let w01 = Float(oneMinusWx * wy)
                            let w11 = Float(wx * wy)
                            let i00 = (row0 + x0) * 3
                            let i10 = (row0 + x1) * 3
                            let i01 = (row1 + x0) * 3
                            let i11 = (row1 + x1) * 3
                            let bVal = (Float(src[i00]) * w00 + Float(src[i10]) * w10 + Float(src[i01]) * w01 + Float(src[i11]) * w11) * (1.0 / 255.0)
                            let gVal = (Float(src[i00 + 1]) * w00 + Float(src[i10 + 1]) * w10 + Float(src[i01 + 1]) * w01 + Float(src[i11 + 1]) * w11) * (1.0 / 255.0)
                            let rVal = (Float(src[i00 + 2]) * w00 + Float(src[i10 + 2]) * w10 + Float(src[i01 + 2]) * w01 + Float(src[i11 + 2]) * w11) * (1.0 / 255.0)
                            dst[b * s0 + 0 * s1 + dy * s2 + dx * s3] = rVal
                            dst[b * s0 + 1 * s1 + dy * s2 + dx * s3] = gVal
                            dst[b * s0 + 2 * s1 + dy * s2 + dx * s3] = bVal
                        }
                    }
                }
            }
        }

        guard let inputs = try? MLDictionaryFeatureProvider(dictionary: [
            "images": MLFeatureValue(multiArray: arr),
        ]),
              let output = try? model.prediction(from: inputs),
              let probsArr = output.featureValue(for: "probs")?.multiArrayValue else {
            return nil
        }

        let pStrides = probsArr.strides.map(\.intValue)
        let rowStride = pStrides.first ?? Self.classes.count
        let colStride = pStrides.last ?? 1
        let numCls = Self.classes.count

        var out: [WindowHit] = []
        for (b, win) in windows.enumerated() {
            var top1Idx = 0
            var top1 = -1.0
            var top2 = -1.0

            if probsArr.dataType == .float32 {
                let ptr = probsArr.dataPointer.assumingMemoryBound(to: Float.self)
                let base = b * rowStride
                for c in 0..<numCls {
                    let v = Double(ptr[base + c * colStride])
                    if v > top1 {
                        top2 = top1
                        top1 = v
                        top1Idx = c
                    } else if v > top2 {
                        top2 = v
                    }
                }
            } else {
                for c in 0..<numCls {
                    let v = probsArr[[NSNumber(value: b), NSNumber(value: c)]].doubleValue
                    if v > top1 {
                        top2 = top1
                        top1 = v
                        top1Idx = c
                    } else if v > top2 {
                        top2 = v
                    }
                }
            }

            let margin = top1 - max(0.0, top2)
            guard top1Idx != Self.bgClassIndex,
                  top1 >= minConfidence,
                  margin >= minMargin else {
                continue
            }
            let code = Self.classes[top1Idx]
            guard let rank = CardRank(rawValue: code) else { continue }
            out.append(WindowHit(
                box: win,
                centerX: Double(win.x) + Double(win.width) * 0.5,
                centerY: Double(win.y) + Double(win.height) * 0.5,
                rank: rank,
                code: code,
                top1: top1,
                margin: margin
            ))
        }
        return out
    }

    private func apply1DNMS(hits: [WindowHit], minDistX: Double) -> [RawGlyphDetection] {
        guard !hits.isEmpty else { return [] }
        let sortedByScore = hits.sorted {
            if $0.top1 != $1.top1 { return $0.top1 > $1.top1 }
            return $0.margin > $1.margin
        }
        var selected: [WindowHit] = []
        for cand in sortedByScore {
            let suppressed = selected.contains { abs($0.centerX - cand.centerX) < minDistX }
            if !suppressed {
                selected.append(cand)
            }
        }
        selected.sort { $0.centerX < $1.centerX }
        return selected.map {
            RawGlyphDetection(
                box: $0.box,
                rank: $0.rank,
                bestCode: $0.code,
                score: $0.top1,
                margin: $0.margin
            )
        }
    }

    private func apply2DRowAwareNMS(hits: [WindowHit], minDistX: Double, minDistY: Double) -> [RawGlyphDetection] {
        guard !hits.isEmpty else { return [] }
        let sortedByScore = hits.sorted {
            if $0.top1 != $1.top1 { return $0.top1 > $1.top1 }
            return $0.margin > $1.margin
        }
        var selected: [WindowHit] = []
        for cand in sortedByScore {
            let suppressed = selected.contains { existing in
                abs(existing.centerX - cand.centerX) < minDistX
                    && abs(existing.centerY - cand.centerY) < minDistY
            }
            if !suppressed {
                selected.append(cand)
            }
        }
        let rawDetections = selected.map {
            RawGlyphDetection(
                box: $0.box,
                rank: $0.rank,
                bestCode: $0.code,
                score: $0.top1,
                margin: $0.margin
            )
        }
        return Self.orderDetectionsByRow(rawDetections, rowGap: minDistY)
    }
    #endif
}
