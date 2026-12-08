//
// DouZeroResNetEngine.swift
// DoudizhuCounterCore (v1.0.0 - DouZero ResNet CoreML fp16 engine, _get_obs_resnet encoder & 1000-game isotonic calibration)
//
import Foundation
#if canImport(CoreML)
@preconcurrency import CoreML
#endif

// MARK: - 1,000-Game Empirical Isotonic Calibration

enum DouZeroResNetCalibration {
    static let landlordOpeningKnots: [(Double, Double)] = [
        (-0.138349, 0.010000),
        (-0.124849, 0.042373),
        (-0.112266, 0.084746),
        (-0.100926, 0.152542),
        (-0.080949, 0.154542),
        (-0.049724, 0.271186),
        (-0.026005, 0.389831),
        (-0.009936, 0.474576),
        (0.011141, 0.491525),
        (0.033843, 0.542373),
        (0.059056, 0.745763),
        (0.100360, 0.844828),
        (0.158000, 0.982759),
    ]

    static let landlordPlayKnots: [(Double, Double)] = [
        (-0.153716, 0.010000),
        (-0.136595, 0.025316),
        (-0.123830, 0.027848),
        (-0.114932, 0.050633),
        (-0.106433, 0.063291),
        (-0.094120, 0.141772),
        (-0.080597, 0.207595),
        (-0.065930, 0.215190),
        (-0.048861, 0.296203),
        (-0.030006, 0.369620),
        (-0.010118, 0.448101),
        (0.010704, 0.498734),
        (0.033728, 0.605063),
        (0.057840, 0.718987),
        (0.082591, 0.759494),
        (0.104832, 0.827848),
        (0.126263, 0.961977),
        (0.157342, 0.989848),
        (0.181784, 0.990000),
    ]

    static let farmerPlayKnots: [(Double, Double)] = [
        (-0.142412, 0.077612),
        (-0.081933, 0.234328),
        (-0.043374, 0.392537),
        (-0.017220, 0.452239),
        (-0.000957, 0.541791),
        (0.011395, 0.555224),
        (0.025801, 0.602985),
        (0.038706, 0.653731),
        (0.050191, 0.685075),
        (0.061689, 0.768657),
        (0.072373, 0.805970),
        (0.083431, 0.820896),
        (0.093702, 0.846269),
        (0.103656, 0.899851),
        (0.112542, 0.920777),
        (0.130714, 0.961510),
        (0.173122, 0.967862),
    ]

    static func interpolate(_ rawQ: Double, knots: [(Double, Double)]) -> Double {
        guard !knots.isEmpty else { return 0.5 }
        if rawQ <= knots[0].0 {
            return min(0.99, max(0.01, knots[0].1))
        }
        if rawQ >= knots[knots.count - 1].0 {
            return min(0.99, max(0.01, knots[knots.count - 1].1))
        }
        for i in 0..<(knots.count - 1) {
            let (q0, p0) = knots[i]
            let (q1, p1) = knots[i + 1]
            if rawQ >= q0 && rawQ <= q1 {
                let span = q1 - q0
                guard span > 1e-12 else { return min(0.99, max(0.01, p0)) }
                let t = (rawQ - q0) / span
                let p = p0 + t * (p1 - p0)
                return min(0.99, max(0.01, p))
            }
        }
        return 0.5
    }

    static func landlordOpeningWinProbability(rawScore: Double) -> Double {
        interpolate(rawScore, knots: landlordOpeningKnots)
    }

    static func playWinProbability(rawScore: Double, role: DouZeroModelRole) -> Double {
        switch role {
        case .landlord:
            return interpolate(rawScore, knots: landlordPlayKnots)
        case .landlordUp, .landlordDown:
            return interpolate(rawScore, knots: farmerPlayKnots)
        }
    }
}

// MARK: - ResNet Exact Observation Builder

enum DouZeroResNetFeatureBuilder {
    static let zRows = 40
    static let zCols = 54
    static let zPerSample = zRows * zCols // 2,160
    static let xDim = 15

    /// Official GameEnv default `bid_info(12) + multiply_info(3)` validated in Stage 1 ablation.
    static let gameEnvDefaultX: [Float] = [
        1, 0.5, 1,
        1, 1, 1,
        1, 1, -4,
        1, 1, 1,
        1, 1, 1,
    ]

    static func roleOfSeat(_ seat: PlayerSeat, selfRole: SelfPlayerRole) -> DouZeroModelRole {
        switch selfRole {
        case .landlord:
            switch seat {
            case .selfSeat: return .landlord
            case .right: return .landlordDown
            case .left, .top: return .landlordUp
            }
        case .landlordUpriver:
            switch seat {
            case .selfSeat: return .landlordUp
            case .right: return .landlord
            case .left, .top: return .landlordDown
            }
        case .landlordDownriver, .unknown:
            switch seat {
            case .selfSeat: return .landlordDown
            case .left, .top: return .landlord
            case .right: return .landlordUp
            }
        }
    }

    /// Builds z_base (rows 1..39 = 39x54 floats) and x_row (15 floats) excluding candidate action row 0.
    static func buildStateBase(snapshot: DouZeroStateSnapshot) -> (role: DouZeroModelRole, zBase39x54: [Float], xRow15: [Float]) {
        let modelRole = DouZeroModelRole.from(selfRole: snapshot.selfRole)
        let turnSeq = DouZeroOfficialFeatureBuilder.normalizedTurnSequence(
            from: snapshot.playHistory,
            isFreeLead: snapshot.isFreeLead
        )

        var playedByRole: [DouZeroModelRole: [CardRank: Int]] = [
            .landlord: CardRank.emptyCountMap(),
            .landlordUp: CardRank.emptyCountMap(),
            .landlordDown: CardRank.emptyCountMap(),
        ]
        for step in turnSeq where !step.cards.isEmpty {
            let r = roleOfSeat(step.seat, selfRole: snapshot.selfRole)
            for card in step.cards {
                playedByRole[r, default: CardRank.emptyCountMap()][card, default: 0] += 1
            }
        }

        let selfCount = max(1, snapshot.selfHand.values.reduce(0, +))
        let leftDefault = (roleOfSeat(.left, selfRole: snapshot.selfRole) == .landlord) ? 20 : 17
        let rightDefault = (roleOfSeat(.right, selfRole: snapshot.selfRole) == .landlord) ? 20 : 17
        let leftCount = snapshot.leftRemainingCount ?? leftDefault
        let rightCount = snapshot.rightRemainingCount ?? rightDefault

        var leftByRole: [DouZeroModelRole: Int] = [:]
        leftByRole[roleOfSeat(.selfSeat, selfRole: snapshot.selfRole)] = selfCount
        leftByRole[roleOfSeat(.left, selfRole: snapshot.selfRole)] = leftCount
        leftByRole[roleOfSeat(.right, selfRole: snapshot.selfRole)] = rightCount

        let llLeft = max(1, min(20, leftByRole[.landlord] ?? 20))
        let upLeft = max(1, min(17, leftByRole[.landlordUp] ?? 17))
        let downLeft = max(1, min(17, leftByRole[.landlordDown] ?? 17))

        // Row 1: num_cards_left = [landlord(20), landlord_up(17), landlord_down(17)] = 54
        var numCardsLeft54: [Float] = []
        numCardsLeft54.reserveCapacity(54)
        numCardsLeft54.append(contentsOf: DouZeroOfficialFeatureBuilder.oneHotCardsLeft(llLeft, maxCards: 20))
        numCardsLeft54.append(contentsOf: DouZeroOfficialFeatureBuilder.oneHotCardsLeft(upLeft, maxCards: 17))
        numCardsLeft54.append(contentsOf: DouZeroOfficialFeatureBuilder.oneHotCardsLeft(downLeft, maxCards: 17))

        let myHand54 = DouZeroFeatureEncoder.encode54(snapshot.selfHand)
        let otherHand54 = DouZeroFeatureEncoder.encode54(snapshot.unknownOutsideHand)

        // Row 4: three_landlord_cards = remaining unplayed public kitty cards (matches official GameEnv.three_landlord_cards)
        var unplayedKittyMap = LegalMoveGenerator.countMap(from: snapshot.publicKittyCards)
        if !unplayedKittyMap.isEmpty {
            let landlordPlayed = playedByRole[.landlord] ?? [:]
            for (rank, kCount) in unplayedKittyMap where kCount > 0 {
                unplayedKittyMap[rank] = max(0, kCount - (landlordPlayed[rank] ?? 0))
            }
        }
        let threeCards54 = DouZeroFeatureEncoder.encode54(unplayedKittyMap)

        let llPlayed54 = DouZeroFeatureEncoder.encode54(playedByRole[.landlord] ?? [:])
        let upPlayed54 = DouZeroFeatureEncoder.encode54(playedByRole[.landlordUp] ?? [:])
        let downPlayed54 = DouZeroFeatureEncoder.encode54(playedByRole[.landlordDown] ?? [:])

        // Rows 8..39 (32 rows): default -1.0; last 32 actions in REVERSED chronological order at bottom, PASS = 0.0
        var history32x54 = [Float](repeating: -1.0, count: 32 * 54)
        let recent = Array(turnSeq.suffix(32))
        let k = recent.count
        let emptyPrefix = 32 - k
        for i in 0..<k {
            let step = recent[k - 1 - i] // reversed: most recent first at row (emptyPrefix + 0)
            let encoded = DouZeroFeatureEncoder.encode54(step.cards) // PASS ([]) => all zeros
            let dst = (emptyPrefix + i) * 54
            for col in 0..<54 {
                history32x54[dst + col] = encoded[col]
            }
        }

        var zBase: [Float] = []
        zBase.reserveCapacity(39 * 54)
        zBase.append(contentsOf: numCardsLeft54)
        zBase.append(contentsOf: myHand54)
        zBase.append(contentsOf: otherHand54)
        zBase.append(contentsOf: threeCards54)
        zBase.append(contentsOf: llPlayed54)
        zBase.append(contentsOf: upPlayed54)
        zBase.append(contentsOf: downPlayed54)
        zBase.append(contentsOf: history32x54)

        return (modelRole, zBase, gameEnvDefaultX)
    }

    static func buildBatchInputs(
        snapshot: DouZeroStateSnapshot,
        candidates: [DouZeroCandidateMove]
    ) -> (role: DouZeroModelRole, zBatch: [Float], xBatch: [Float]) {
        let (role, zBase, xRow) = buildStateBase(snapshot: snapshot)
        var zBatch = [Float](repeating: 0.0, count: candidates.count * zPerSample)
        var xBatch = [Float](repeating: 0.0, count: candidates.count * xDim)

        for (i, move) in candidates.enumerated() {
            let act54 = DouZeroFeatureEncoder.encode54(move.cards)
            let zDst = i * zPerSample
            for col in 0..<54 {
                zBatch[zDst + col] = act54[col]
            }
            for j in 0..<(39 * 54) {
                zBatch[zDst + 54 + j] = zBase[j]
            }
            let xDst = i * xDim
            for k in 0..<xDim {
                xBatch[xDst + k] = xRow[k]
            }
        }
        return (role, zBatch, xBatch)
    }

    /// 行序无关：每行拼合 `(zRow[2160] || xRow[15])` 字节并按字典序排序后 SHA-256 取前 8 位，与官方 Python 对拍一致。
    static func xzHash(zBatch: [Float], xBatch: [Float], candidateCount: Int) -> String {
        guard candidateCount > 0,
              zBatch.count == candidateCount * zPerSample,
              xBatch.count == candidateCount * xDim else {
            return "-"
        }
        func appendLEBytes(_ slice: ArraySlice<Float>, into out: inout [UInt8]) {
            for v in slice {
                let b = v.bitPattern.littleEndian
                out.append(UInt8(truncatingIfNeeded: b))
                out.append(UInt8(truncatingIfNeeded: b >> 8))
                out.append(UInt8(truncatingIfNeeded: b >> 16))
                out.append(UInt8(truncatingIfNeeded: b >> 24))
            }
        }
        var rows: [[UInt8]] = []
        rows.reserveCapacity(candidateCount)
        for i in 0..<candidateCount {
            var row: [UInt8] = []
            row.reserveCapacity((zPerSample + xDim) * 4)
            appendLEBytes(zBatch[(i * zPerSample)..<((i + 1) * zPerSample)], into: &row)
            appendLEBytes(xBatch[(i * xDim)..<((i + 1) * xDim)], into: &row)
            rows.append(row)
        }
        rows.sort { $0.lexicographicallyPrecedes($1) }
        var payload: [UInt8] = []
        payload.reserveCapacity(candidateCount * (zPerSample + xDim) * 4)
        for row in rows {
            payload.append(contentsOf: row)
        }
        return String(DouZeroSHA256.hexDigest(payload).prefix(8))
    }
}

// MARK: - CoreML ResNet Runner

#if canImport(CoreML)
final class DouZeroResNetModel: @unchecked Sendable {
    let role: DouZeroModelRole
    let modelURL: URL
    private let mlModel: MLModel

    init(compiledURL: URL, role: DouZeroModelRole) throws {
        self.role = role
        self.modelURL = compiledURL
        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.mlModel = try MLModel(contentsOf: compiledURL, configuration: config)
    }

    func evaluateBatch(zBatch: [Float], xBatch: [Float], candidateCount: Int) throws -> [Float] {
        guard candidateCount > 0 else { return [] }
        guard zBatch.count == candidateCount * DouZeroResNetFeatureBuilder.zPerSample,
              xBatch.count == candidateCount * DouZeroResNetFeatureBuilder.xDim else {
            throw DouZeroNeuralLoadError.invalidPayload("ResNet batch shape mismatch")
        }

        let maxChunk = 2048
        if candidateCount <= maxChunk {
            return try runChunk(
                zSlice: zBatch[...],
                xSlice: xBatch[...],
                count: candidateCount
            )
        }

        var results: [Float] = []
        results.reserveCapacity(candidateCount)
        var start = 0
        while start < candidateCount {
            let cnt = min(maxChunk, candidateCount - start)
            let zStart = start * DouZeroResNetFeatureBuilder.zPerSample
            let zEnd = (start + cnt) * DouZeroResNetFeatureBuilder.zPerSample
            let xStart = start * DouZeroResNetFeatureBuilder.xDim
            let xEnd = (start + cnt) * DouZeroResNetFeatureBuilder.xDim
            let chunkOut = try runChunk(zSlice: zBatch[zStart..<zEnd], xSlice: xBatch[xStart..<xEnd], count: cnt)
            results.append(contentsOf: chunkOut)
            start += cnt
        }
        return results
    }

    private func runChunk(zSlice: ArraySlice<Float>, xSlice: ArraySlice<Float>, count: Int) throws -> [Float] {
        let zArray = try MLMultiArray(
            shape: [NSNumber(value: count), 40, 54],
            dataType: .float32
        )
        let xArray = try MLMultiArray(
            shape: [NSNumber(value: count), 15],
            dataType: .float32
        )
        copyFloats(zSlice, into: zArray, expectedCount: count * DouZeroResNetFeatureBuilder.zPerSample)
        copyFloats(xSlice, into: xArray, expectedCount: count * DouZeroResNetFeatureBuilder.xDim)

        let inputs = try MLDictionaryFeatureProvider(dictionary: [
            "z": MLFeatureValue(multiArray: zArray),
            "x": MLFeatureValue(multiArray: xArray),
        ])
        let output = try mlModel.prediction(from: inputs)
        guard let valuesArr = output.featureValue(for: "values")?.multiArrayValue else {
            throw DouZeroNeuralLoadError.invalidPayload("CoreML output missing 'values'")
        }
        return extractFloats(from: valuesArr, count: count)
    }

    private func copyFloats(_ source: ArraySlice<Float>, into array: MLMultiArray, expectedCount: Int) {
        let strides = array.strides.map(\.intValue)
        let shape = array.shape.map(\.intValue)
        let isContiguous: Bool = {
            if shape.count == 3 {
                return strides == [shape[1] * shape[2], shape[2], 1]
            }
            if shape.count == 2 {
                return strides == [shape[1], 1]
            }
            return false
        }()
        if isContiguous && array.dataType == .float32 {
            let dst = array.dataPointer.assumingMemoryBound(to: Float.self)
            source.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                dst.update(from: base, count: expectedCount)
            }
            return
        }
        var idx = source.startIndex
        if shape.count == 3 {
            let s0 = strides[0], s1 = strides[1], s2 = strides[2]
            if array.dataType == .float32 {
                let dst = array.dataPointer.assumingMemoryBound(to: Float.self)
                for b in 0..<shape[0] {
                    for r in 0..<shape[1] {
                        for c in 0..<shape[2] {
                            dst[b * s0 + r * s1 + c * s2] = source[idx]
                            idx = source.index(after: idx)
                        }
                    }
                }
            } else {
                for b in 0..<shape[0] {
                    for r in 0..<shape[1] {
                        for c in 0..<shape[2] {
                            array[[NSNumber(value: b), NSNumber(value: r), NSNumber(value: c)]] = NSNumber(value: source[idx])
                            idx = source.index(after: idx)
                        }
                    }
                }
            }
        } else if shape.count == 2 {
            for b in 0..<shape[0] {
                for c in 0..<shape[1] {
                    array[[NSNumber(value: b), NSNumber(value: c)]] = NSNumber(value: source[idx])
                    idx = source.index(after: idx)
                }
            }
        }
    }

    private func extractFloats(from array: MLMultiArray, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        let rowStride = array.strides.first?.intValue ?? 1
        if array.dataType == .float32 {
            let src = array.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<count {
                out[i] = src[i * rowStride]
            }
            return out
        }
        if array.dataType == .double {
            let src = array.dataPointer.assumingMemoryBound(to: Double.self)
            for i in 0..<count {
                out[i] = Float(src[i * rowStride])
            }
            return out
        }
        for i in 0..<count {
            out[i] = array[i].floatValue
        }
        return out
    }
}

final class DouZeroResNetRepository: @unchecked Sendable {
    static let shared = DouZeroResNetRepository()

    private let cacheLock = NSLock()
    private let loadLock = NSLock()
    private var modelCache: [DouZeroModelRole: DouZeroResNetModel] = [:]
    private var compiledURLCache: [DouZeroModelRole: URL] = [:]
    private let explicitDirectoryURL: URL?

    init(directoryURL: URL? = nil) {
        self.explicitDirectoryURL = directoryURL
    }

    func model(role: DouZeroModelRole) throws -> DouZeroResNetModel {
        cacheLock.lock()
        if let cached = modelCache[role] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        loadLock.lock()
        defer { loadLock.unlock() }

        cacheLock.lock()
        if let cached = modelCache[role] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let compiledURL = try resolveCompiledModelURL(role: role)
        let loaded = try DouZeroResNetModel(compiledURL: compiledURL, role: role)

        cacheLock.lock()
        modelCache[role] = loaded
        cacheLock.unlock()
        return loaded
    }

    func verifyAllThreeModelsAvailable() -> (loadedCount: Int, errorMessage: String?) {
        var count = 0
        for role in DouZeroModelRole.allCases {
            do {
                _ = try model(role: role)
                count += 1
            } catch {
                return (count, error.localizedDescription)
            }
        }
        return (count, nil)
    }

    private func resolveCompiledModelURL(role: DouZeroModelRole) throws -> URL {
        cacheLock.lock()
        if let cached = compiledURLCache[role], FileManager.default.fileExists(atPath: cached.path) {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let baseName = "DouZeroResNet_\(role.fileRoleName)"

        if let explicitDirectoryURL {
            let compiled = explicitDirectoryURL.appendingPathComponent("\(baseName).mlmodelc", isDirectory: true)
            if FileManager.default.fileExists(atPath: compiled.path) {
                return storeCompiledURL(compiled, for: role)
            }
            for ext in ["mlpackage", "mlmodel"] {
                let raw = explicitDirectoryURL.appendingPathComponent("\(baseName).\(ext)")
                if FileManager.default.fileExists(atPath: raw.path) {
                    return try compileAndCache(rawURL: raw, role: role)
                }
            }
        }

        var searchBundles: [Bundle] = [Bundle.main, Bundle(for: DouZeroResNetRepository.self)]
        #if SWIFT_PACKAGE
        searchBundles.insert(Bundle.module, at: 0)
        #endif

        let subs: [String?] = [nil, "DouZeroResNet", "Resources/DouZeroResNet"]
        // 1) Prefer precompiled .mlmodelc packaged in Xcode .app
        for bundle in searchBundles {
            for sub in subs {
                if let url = bundle.url(forResource: baseName, withExtension: "mlmodelc", subdirectory: sub),
                   FileManager.default.fileExists(atPath: url.path) {
                    return storeCompiledURL(url, for: role)
                }
            }
        }

        // 2) Fallback: compile .mlmodel or .mlpackage from SwiftPM resource bundle
        for bundle in searchBundles {
            for sub in subs {
                for ext in ["mlmodel", "mlpackage"] {
                    if let url = bundle.url(forResource: baseName, withExtension: ext, subdirectory: sub),
                       FileManager.default.fileExists(atPath: url.path) {
                        return try compileAndCache(rawURL: url, role: role)
                    }
                }
            }
        }

        // 3) Source fallback for test targets
        let resDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Models
            .deletingLastPathComponent() // DoudizhuCounter
            .appendingPathComponent("Resources")
            .appendingPathComponent("DouZeroResNet")
        for ext in ["mlmodel", "mlpackage"] {
            let url = resDir.appendingPathComponent("\(baseName).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return try compileAndCache(rawURL: url, role: role)
            }
        }

        throw DouZeroNeuralLoadError.fileNotFound("\(baseName).mlmodelc / .mlmodel")
    }

    private func compileAndCache(rawURL: URL, role: DouZeroModelRole) throws -> URL {
        cacheLock.lock()
        if let existing = compiledURLCache[role], FileManager.default.fileExists(atPath: existing.path) {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        // Cache the unique temp compiled .mlmodelc directory directly to prevent shared-path deletion races.
        let tempCompiled = try MLModel.compileModel(at: rawURL)
        return storeCompiledURL(tempCompiled, for: role)
    }

    private func storeCompiledURL(_ url: URL, for role: DouZeroModelRole) -> URL {
        cacheLock.lock()
        compiledURLCache[role] = url
        cacheLock.unlock()
        return url
    }
}
#else
final class DouZeroResNetRepository: @unchecked Sendable {
    static let shared = DouZeroResNetRepository()
    init(directoryURL: URL? = nil) {}
    func verifyAllThreeModelsAvailable() -> (loadedCount: Int, errorMessage: String?) {
        (0, "CoreML 不可用")
    }
}
#endif

// MARK: - ResNet 25-Sample Batched Monte Carlo Bidding Evaluator

final class DouZeroResNetBiddingMonteCarloEvaluator: @unchecked Sendable {
    static let shared = DouZeroResNetBiddingMonteCarloEvaluator()
    static let sampleCount = DouZeroBiddingMonteCarloEvaluator.sampleCount
    private static let cacheLimit = 64

    private let repository: DouZeroResNetRepository
    private let lock = NSLock()
    private var cache: [String: DouZeroBiddingEvaluation] = [:]
    private var cacheOrder: [String] = []

    init(repository: DouZeroResNetRepository = .shared) {
        self.repository = repository
    }

    func cachedEvaluation(hand17: [CardRank: Int]) -> DouZeroBiddingEvaluation? {
        let key = DouZeroBiddingMonteCarloEvaluator.fingerprint(hand17: hand17)
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    func clearCache() {
        lock.lock()
        cache.removeAll()
        cacheOrder.removeAll()
        lock.unlock()
    }

    func evaluate(hand17: [CardRank: Int]) throws -> DouZeroBiddingEvaluation {
        let total = hand17.values.reduce(0, +)
        guard total == 17 else {
            throw DouZeroNeuralLoadError.invalidPayload("叫牌评估需要 17 张起手牌（当前 \(total) 张）")
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let key = DouZeroBiddingMonteCarloEvaluator.fingerprint(hand17: hand17)
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            return DouZeroBiddingEvaluation(
                fingerprint: hit.fingerprint,
                seed: hit.seed,
                kitties: hit.kitties,
                sampleWinProbabilities: hit.sampleWinProbabilities,
                meanWinProbability: hit.meanWinProbability,
                tier: hit.tier,
                elapsedMs: elapsed,
                fromCache: true
            )
        }
        lock.unlock()

        #if canImport(CoreML)
        let model = try repository.model(role: .landlord)
        let seed = DouZeroBiddingMonteCarloEvaluator.fnv1a64(key)
        let pool = DouZeroBiddingMonteCarloEvaluator.unknownPool(excluding: hand17)
        let kitties = DouZeroBiddingMonteCarloEvaluator.sampleKitties(pool: pool, seed: seed, count: Self.sampleCount)
        let poolCounts = LegalMoveGenerator.countMap(from: pool)
        let handCards = CardRank.allCases.flatMap { repeatElement($0, count: hand17[$0] ?? 0) }

        var allZ: [Float] = []
        var allX: [Float] = []
        var slices: [(start: Int, end: Int)] = []
        slices.reserveCapacity(kitties.count)
        var cursor = 0

        for kitty in kitties {
            var hand20 = hand17
            var outside = poolCounts
            for c in kitty {
                hand20[c, default: 0] += 1
                outside[c, default: 0] -= 1
            }
            let snapshot = DouZeroStateSnapshot(
                roundSequence: 0,
                roundId: "resnet-bidding-mc",
                selfHand: hand20,
                selfHandCards: handCards + kitty,
                landlordSeat: .selfPlayer,
                selfRole: .landlord,
                publicKittyCards: kitty,
                landlordGuaranteedKitty: [],
                unknownOutsideHand: outside,
                leftRemainingCount: 17,
                rightRemainingCount: 17,
                playHistory: [],
                lastValidPlay: nil,
                isLedgerClean: true,
                isFreeLead: true
            )
            let legal = LegalMoveGenerator.generate(handCounts: hand20, targetToBeat: nil).filter { !$0.isPass }
            guard !legal.isEmpty else {
                slices.append((cursor, cursor))
                continue
            }
            let built = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: legal)
            allZ.append(contentsOf: built.zBatch)
            allX.append(contentsOf: built.xBatch)
            slices.append((cursor, cursor + legal.count))
            cursor += legal.count
        }

        let allValues = try model.evaluateBatch(zBatch: allZ, xBatch: allX, candidateCount: cursor)
        var samples: [Double] = []
        samples.reserveCapacity(slices.count)
        for slice in slices {
            if slice.end <= slice.start {
                samples.append(0.5)
                continue
            }
            var qMax = -Double.greatestFiniteMagnitude
            for idx in slice.start..<slice.end {
                let v = Double(allValues[idx])
                if v > qMax { qMax = v }
            }
            samples.append(DouZeroResNetCalibration.landlordOpeningWinProbability(rawScore: qMax))
        }

        let meanP = samples.reduce(0.0, +) / Double(max(1, samples.count))
        let tier = DouZeroBiddingTier.from(winProbability: meanP)
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let evaluation = DouZeroBiddingEvaluation(
            fingerprint: key,
            seed: seed,
            kitties: kitties,
            sampleWinProbabilities: samples,
            meanWinProbability: meanP,
            tier: tier,
            elapsedMs: elapsed,
            fromCache: false
        )

        lock.lock()
        cache[key] = evaluation
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.cacheLimit {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
        lock.unlock()

        return evaluation
        #else
        throw DouZeroNeuralLoadError.invalidPayload("CoreML 不可用")
        #endif
    }
}

// MARK: - DouZeroResNetPolicyProvider

struct DouZeroResNetPolicyProvider: DouZeroPolicyProvider {
    static let shared = DouZeroResNetPolicyProvider()

    let repository: DouZeroResNetRepository
    let biddingEvaluator: DouZeroResNetBiddingMonteCarloEvaluator
    private let fallbackBaseline = DouZeroBaselinePolicyProvider()

    init(repository: DouZeroResNetRepository = .shared) {
        self.repository = repository
        self.biddingEvaluator = (repository === DouZeroResNetRepository.shared)
            ? DouZeroResNetBiddingMonteCarloEvaluator.shared
            : DouZeroResNetBiddingMonteCarloEvaluator(repository: repository)
    }

    var providerName: String {
        isBaselineHeuristic ? "Fallback-Baseline(ResNetUnavailable)" : "DouZero-ResNet(v5.7)-CoreML"
    }

    var isBaselineHeuristic: Bool {
        repository.verifyAllThreeModelsAvailable().errorMessage != nil
    }

    func evaluateWinProbability(
        move: DouZeroCandidateMove,
        snapshot: DouZeroStateSnapshot,
        encoded: DouZeroEncodedInput,
        style: DouZeroPlayStyle
    ) -> Double {
        let scored = evaluateCandidates([move], snapshot: snapshot, targetToBeat: nil, style: style)
        return scored.first?.displayWinProbability
            ?? fallbackBaseline.evaluateWinProbability(move: move, snapshot: snapshot, encoded: encoded, style: style)
    }

    func evaluateCandidates(
        _ candidates: [DouZeroCandidateMove],
        snapshot: DouZeroStateSnapshot,
        targetToBeat: HandPlay?,
        style: DouZeroPlayStyle
    ) -> [DouZeroCandidateScore] {
        _ = targetToBeat
        _ = style
        guard !candidates.isEmpty else { return [] }

        #if canImport(CoreML)
        let built = DouZeroResNetFeatureBuilder.buildBatchInputs(snapshot: snapshot, candidates: candidates)
        do {
            let model = try repository.model(role: built.role)
            let rawValues = try model.evaluateBatch(
                zBatch: built.zBatch,
                xBatch: built.xBatch,
                candidateCount: candidates.count
            )
            guard rawValues.count == candidates.count else {
                throw DouZeroNeuralLoadError.invalidPayload("ResNet output count mismatch")
            }

            return candidates.enumerated().map { idx, move in
                let raw = Double(rawValues[idx])
                let prob = DouZeroResNetCalibration.playWinProbability(rawScore: raw, role: built.role)
                return DouZeroCandidateScore(
                    move: move,
                    rankScore: raw,
                    displayWinProbability: prob,
                    usedFallbackBaseline: false,
                    engineLabel: "DouZero-ResNet(v5.7)-\(built.role.fileRoleName)"
                )
            }
        } catch {
            NSLog("[DouZeroResNetPolicyProvider] ResNet CoreML 加载/推理失败，回退基线: \(error.localizedDescription)")
        }
        #endif

        return candidates.map { move in
            let encoded = DouZeroFeatureEncoder.encode(snapshot: snapshot, candidateMove: move)
            let wp = fallbackBaseline.evaluateWinProbability(
                move: move,
                snapshot: snapshot,
                encoded: encoded,
                style: style
            )
            return DouZeroCandidateScore(
                move: move,
                rankScore: wp,
                displayWinProbability: wp,
                usedFallbackBaseline: true,
                engineLabel: "Fallback-Baseline"
            )
        }
    }

    func evaluateBidding(selfHand: [CardRank: Int], style: DouZeroPlayStyle) -> DouZeroRecommendation {
        do {
            let eval = try biddingEvaluator.evaluate(hand17: selfHand)
            return DouZeroRecommendation(
                kind: .bidding,
                primaryLabel: eval.tier.visualLabel,
                winProbability: eval.meanWinProbability,
                style: style,
                engineBadge: "DouZero-ResNet(v5.7)-landlord·MC\(eval.sampleWinProbabilities.count)",
                candidateMovesCount: eval.sampleWinProbabilities.count,
                recommendedCards: [],
                alternativeLabel: nil,
                missingCardWarningCount: 0,
                usedFallbackBaseline: false,
                biddingSummary: DouZeroBiddingSummary(evaluation: eval)
            )
        } catch {
            NSLog("[DouZeroResNetPolicyProvider] ResNet 蒙特卡洛叫牌失败，回退基线: \(error.localizedDescription)")
            let base = fallbackBaseline.evaluateBidding(selfHand: selfHand, style: style)
            let tier = DouZeroBiddingTier.from(winProbability: base.winProbability)
            return DouZeroRecommendation(
                kind: .bidding,
                primaryLabel: tier.visualLabel,
                winProbability: base.winProbability,
                style: base.style,
                engineBadge: "Fallback-BiddingBaseline",
                candidateMovesCount: base.candidateMovesCount,
                recommendedCards: [],
                alternativeLabel: nil,
                missingCardWarningCount: 0,
                usedFallbackBaseline: true
            )
        }
    }
}
