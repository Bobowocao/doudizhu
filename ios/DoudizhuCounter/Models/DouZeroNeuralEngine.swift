//
// DouZeroNeuralEngine.swift
// DoudizhuCounterCore (Alpha v0.9.1 - Genuine kwai/DouZero WP & ADP LSTM+MLP inference via Apple Accelerate)
//
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

enum DouZeroModelRole: Int, CaseIterable, Sendable {
    case landlord = 0
    case landlordUp = 1
    case landlordDown = 2

    var fileRoleName: String {
        switch self {
        case .landlord: return "landlord"
        case .landlordUp: return "landlord_up"
        case .landlordDown: return "landlord_down"
        }
    }

    var expectedXDim: Int {
        switch self {
        case .landlord: return 373
        case .landlordUp, .landlordDown: return 484
        }
    }

    static func from(selfRole: SelfPlayerRole) -> DouZeroModelRole {
        switch selfRole {
        case .landlord: return .landlord
        case .landlordUpriver: return .landlordUp
        case .landlordDownriver, .unknown: return .landlordDown
        }
    }
}

enum DouZeroModelFamily: Int, CaseIterable, Sendable {
    case wp = 0
    case adp = 1

    var shortName: String {
        switch self {
        case .wp: return "wp"
        case .adp: return "adp"
        }
    }

    var displayFamily: String {
        switch self {
        case .wp: return "douzero_WP"
        case .adp: return "douzero_ADP"
        }
    }
}

enum DouZeroNeuralLoadError: Error, LocalizedError {
    case fileNotFound(String)
    case invalidHeader(String)
    case invalidPayload(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let msg): return "未找到 DouZero 权重文件: \(msg)"
        case .invalidHeader(let msg): return "DouZero 权重文件头无效: \(msg)"
        case .invalidPayload(let msg): return "DouZero 权重文件数据损坏: \(msg)"
        }
    }
}

/// Pure IEEE-754 binary16 -> binary32 decoder (safe across both arm64 iOS and x86_64 macOS Swift toolchains).
private func ieee754HalfToFloat(_ bits: UInt16) -> Float {
    let sign = UInt32(bits & 0x8000) << 16
    let exp = UInt32((bits >> 10) & 0x1F)
    let mant = UInt32(bits & 0x03FF)
    if exp == 0 {
        if mant == 0 {
            return Float(bitPattern: sign)
        }
        var m = mant
        var e: UInt32 = 113 // 127 - 15 + 1
        while (m & 0x0400) == 0 {
            m <<= 1
            e -= 1
        }
        m &= 0x03FF
        return Float(bitPattern: sign | (e << 23) | (m << 13))
    }
    if exp == 31 {
        return Float(bitPattern: sign | 0x7F80_0000 | (mant << 13))
    }
    return Float(bitPattern: sign | ((exp + 112) << 23) | (mant << 13))
}

private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
    let b0 = UInt32(data[offset])
    let b1 = UInt32(data[offset + 1]) << 8
    let b2 = UInt32(data[offset + 2]) << 16
    let b3 = UInt32(data[offset + 3]) << 24
    return b0 | b1 | b2 | b3
}

private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func sgemmRowMajorNT(
    m: Int,
    n: Int,
    k: Int,
    a: [Float],
    b: [Float],
    c: inout [Float]
) {
    guard m > 0, n > 0, k > 0 else { return }
    #if canImport(Accelerate)
    a.withUnsafeBufferPointer { aPtr in
        b.withUnsafeBufferPointer { bPtr in
            c.withUnsafeMutableBufferPointer { cPtr in
                guard let aBase = aPtr.baseAddress,
                      let bBase = bPtr.baseAddress,
                      let cBase = cPtr.baseAddress else { return }
                cblas_sgemm(
                    CblasRowMajor,
                    CblasNoTrans,
                    CblasTrans,
                    Int32(m),
                    Int32(n),
                    Int32(k),
                    1.0,
                    aBase,
                    Int32(k),
                    bBase,
                    Int32(k),
                    0.0,
                    cBase,
                    Int32(n)
                )
            }
        }
    }
    #else
    for row in 0..<m {
        let aOff = row * k
        let cOff = row * n
        for col in 0..<n {
            let bOff = col * k
            var acc: Float = 0
            for idx in 0..<k {
                acc += a[aOff + idx] * b[bOff + idx]
            }
            c[cOff + col] = acc
        }
    }
    #endif
}

final class DouZeroNeuralModel: @unchecked Sendable {
    let family: DouZeroModelFamily
    let role: DouZeroModelRole
    let xDim: Int
    let fileSizeBytes: Int

    private let lstmWeightIH: [Float] // (512, 162)
    private let lstmWeightHH: [Float] // (512, 128)
    private let lstmBiasSum: [Float]  // (512,) = bias_ih + bias_hh

    private struct LinearLayer {
        let outDim: Int
        let inDim: Int
        let weight: [Float] // (outDim, inDim)
        let bias: [Float]   // (outDim,)
    }

    private let denseLayers: [LinearLayer]

    init(data: Data, fileName: String) throws {
        let magic = Data("DZWT0001".utf8)
        guard data.count >= 320, data.prefix(8) == magic else {
            throw DouZeroNeuralLoadError.invalidHeader(fileName)
        }
        let version = Int(readUInt32LE(data, at: 8))
        let roleRaw = Int(readUInt32LE(data, at: 12))
        let familyRaw = Int(readUInt32LE(data, at: 16))
        let xDim = Int(readUInt32LE(data, at: 20))
        let tensorCount = Int(readUInt32LE(data, at: 24))
        guard version == 1,
              tensorCount == 16,
              let parsedRole = DouZeroModelRole(rawValue: roleRaw),
              let parsedFamily = DouZeroModelFamily(rawValue: familyRaw),
              xDim == parsedRole.expectedXDim else {
            throw DouZeroNeuralLoadError.invalidHeader("\(fileName) v=\(version) count=\(tensorCount)")
        }

        self.family = parsedFamily
        self.role = parsedRole
        self.xDim = xDim
        self.fileSizeBytes = data.count

        let payloadBase = 64 + tensorCount * 16
        struct RawTensor {
            let rows: Int
            let cols: Int
            let values: [Float]
        }

        var tensors: [RawTensor] = []
        tensors.reserveCapacity(tensorCount)
        for idx in 0..<tensorCount {
            let entryOff = 64 + idx * 16
            let rows = Int(readUInt32LE(data, at: entryOff))
            let cols = Int(readUInt32LE(data, at: entryOff + 4))
            let dtype = Int(readUInt32LE(data, at: entryOff + 8))
            let relOffset = Int(readUInt32LE(data, at: entryOff + 12))
            let elemCount = rows * cols
            let elemBytes = (dtype == 1) ? 2 : 4
            let start = payloadBase + relOffset
            let end = start + elemCount * elemBytes
            guard dtype == 0 || dtype == 1, end <= data.count else {
                throw DouZeroNeuralLoadError.invalidPayload("\(fileName) tensor#\(idx)")
            }

            var floats = [Float](repeating: 0, count: elemCount)
            if dtype == 1 {
                for j in 0..<elemCount {
                    floats[j] = ieee754HalfToFloat(readUInt16LE(data, at: start + j * 2))
                }
            } else {
                for j in 0..<elemCount {
                    floats[j] = Float(bitPattern: readUInt32LE(data, at: start + j * 4))
                }
            }
            tensors.append(RawTensor(rows: rows, cols: cols, values: floats))
        }

        guard tensors[0].rows == 512, tensors[0].cols == 162,
              tensors[1].rows == 512, tensors[1].cols == 128,
              tensors[2].rows == 512, tensors[3].rows == 512 else {
            throw DouZeroNeuralLoadError.invalidPayload("\(fileName) invalid LSTM dimensions")
        }

        self.lstmWeightIH = tensors[0].values
        self.lstmWeightHH = tensors[1].values
        var biasSum = [Float](repeating: 0, count: 512)
        for j in 0..<512 {
            biasSum[j] = tensors[2].values[j] + tensors[3].values[j]
        }
        self.lstmBiasSum = biasSum

        var layers: [LinearLayer] = []
        layers.reserveCapacity(6)
        let expectedLayerShapes: [(Int, Int)] = [
            (512, 128 + xDim),
            (512, 512),
            (512, 512),
            (512, 512),
            (512, 512),
            (1, 512),
        ]
        for layerIdx in 0..<6 {
            let wT = tensors[4 + layerIdx * 2]
            let bT = tensors[4 + layerIdx * 2 + 1]
            let (expOut, expIn) = expectedLayerShapes[layerIdx]
            guard wT.rows == expOut, wT.cols == expIn, bT.rows == expOut else {
                throw DouZeroNeuralLoadError.invalidPayload("\(fileName) dense\(layerIdx + 1) shape mismatch")
            }
            layers.append(LinearLayer(outDim: expOut, inDim: expIn, weight: wT.values, bias: bT.values))
        }
        self.denseLayers = layers
    }

    /// Evaluates Q-values for `candidateCount` legal actions sharing history `z5x162` (810 floats = 5*162).
    func evaluateBatch(z5x162: [Float], xBatch: [Float], candidateCount: Int) -> [Float] {
        guard candidateCount > 0, z5x162.count == 810, xBatch.count == candidateCount * xDim else {
            return []
        }

        // Step 1: 1-layer LSTM(162 -> 128), 5 steps, run ONCE for the shared history z.
        var h = [Float](repeating: 0, count: 128)
        var c = [Float](repeating: 0, count: 128)
        var xProj = [Float](repeating: 0, count: 512)
        var hProj = [Float](repeating: 0, count: 512)

        for step in 0..<5 {
            let zSlice = Array(z5x162[(step * 162)..<((step + 1) * 162)])
            sgemmRowMajorNT(m: 1, n: 512, k: 162, a: zSlice, b: lstmWeightIH, c: &xProj)
            sgemmRowMajorNT(m: 1, n: 512, k: 128, a: h, b: lstmWeightHH, c: &hProj)

            for idx in 0..<128 {
                let gi = xProj[idx] + hProj[idx] + lstmBiasSum[idx]
                let gf = xProj[128 + idx] + hProj[128 + idx] + lstmBiasSum[128 + idx]
                let gg = xProj[256 + idx] + hProj[256 + idx] + lstmBiasSum[256 + idx]
                let go = xProj[384 + idx] + hProj[384 + idx] + lstmBiasSum[384 + idx]

                let iGate = 1.0 / (1.0 + expf(-gi))
                let fGate = 1.0 / (1.0 + expf(-gf))
                let gGate = tanhf(gg)
                let oGate = 1.0 / (1.0 + expf(-go))

                let nextC = fGate * c[idx] + iGate * gGate
                c[idx] = nextC
                h[idx] = oGate * tanhf(nextC)
            }
        }

        // Step 2: Build batched [h_last(128), x_j(xDim)] matrix of shape (N, 128 + xDim).
        let firstInDim = 128 + xDim
        var current = [Float](repeating: 0, count: candidateCount * firstInDim)
        for row in 0..<candidateCount {
            let dstBase = row * firstInDim
            for k in 0..<128 {
                current[dstBase + k] = h[k]
            }
            let srcBase = row * xDim
            for k in 0..<xDim {
                current[dstBase + 128 + k] = xBatch[srcBase + k]
            }
        }

        // Step 3: 6-layer MLP (512 -> ... -> 1) via BLAS SGEMM.
        for (layerIdx, layer) in denseLayers.enumerated() {
            var next = [Float](repeating: 0, count: candidateCount * layer.outDim)
            sgemmRowMajorNT(
                m: candidateCount,
                n: layer.outDim,
                k: layer.inDim,
                a: current,
                b: layer.weight,
                c: &next
            )
            let applyReLU = (layerIdx < denseLayers.count - 1)
            for row in 0..<candidateCount {
                let base = row * layer.outDim
                for col in 0..<layer.outDim {
                    var v = next[base + col] + layer.bias[col]
                    if applyReLU && v < 0 {
                        v = 0
                    }
                    next[base + col] = v
                }
            }
            current = next
        }

        return current
    }
}

final class DouZeroWeightRepository: @unchecked Sendable {
    static let shared = DouZeroWeightRepository()

    private let lock = NSLock()
    private var cache: [String: DouZeroNeuralModel] = [:]
    private let explicitDirectoryURL: URL?

    init(directoryURL: URL? = nil) {
        self.explicitDirectoryURL = directoryURL
    }

    func model(family: DouZeroModelFamily, role: DouZeroModelRole) throws -> DouZeroNeuralModel {
        let key = "\(family.shortName)_\(role.fileRoleName)"
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let fileName = "douzero_\(key).bin"
        let url = try resolveWeightURL(fileName: fileName)
        let data = try Data(contentsOf: url)
        let loaded = try DouZeroNeuralModel(data: data, fileName: fileName)

        lock.lock()
        cache[key] = loaded
        lock.unlock()
        return loaded
    }

    func verifyWPThreeModelsAvailable() -> (loadedCount: Int, totalBytes: Int, errorMessage: String?) {
        var total = 0
        var count = 0
        for role in DouZeroModelRole.allCases {
            do {
                let m = try model(family: .wp, role: role)
                count += 1
                total += m.fileSizeBytes
            } catch {
                return (count, total, error.localizedDescription)
            }
        }
        return (count, total, nil)
    }

    func verifyAllSixModelsAvailable() -> (loadedCount: Int, totalBytes: Int, errorMessage: String?) {
        var total = 0
        var count = 0
        for family in DouZeroModelFamily.allCases {
            for role in DouZeroModelRole.allCases {
                do {
                    let m = try model(family: family, role: role)
                    count += 1
                    total += m.fileSizeBytes
                } catch {
                    return (count, total, error.localizedDescription)
                }
            }
        }
        return (count, total, nil)
    }

    private func resolveWeightURL(fileName: String) throws -> URL {
        let baseName = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension

        if let explicitDirectoryURL {
            let direct = explicitDirectoryURL.appendingPathComponent(fileName)
            if FileManager.default.isReadableFile(atPath: direct.path) {
                return direct
            }
        }

        var searchBundles: [Bundle] = [Bundle.main, Bundle(for: DouZeroWeightRepository.self)]
        #if SWIFT_PACKAGE
        searchBundles.insert(Bundle.module, at: 0)
        #endif

        for bundle in searchBundles {
            for sub in ["DouZeroWeights", "Resources/DouZeroWeights", nil] as [String?] {
                if let url = bundle.url(forResource: baseName, withExtension: ext, subdirectory: sub),
                   FileManager.default.isReadableFile(atPath: url.path) {
                    return url
                }
            }
        }

        let sourceFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Models
            .deletingLastPathComponent() // DoudizhuCounter
            .appendingPathComponent("Resources")
            .appendingPathComponent("DouZeroWeights")
            .appendingPathComponent(fileName)
        if FileManager.default.isReadableFile(atPath: sourceFallback.path) {
            return sourceFallback
        }

        throw DouZeroNeuralLoadError.fileNotFound(fileName)
    }
}

enum DouZeroOfficialFeatureBuilder {
    static func oneHotCardsLeft(_ count: Int, maxCards: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: maxCards)
        if count >= 1 && count <= maxCards {
            vec[count - 1] = 1.0
        }
        return vec
    }

    static func oneHotBomb(_ bombCount: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: 15)
        let idx = min(14, max(0, bombCount))
        vec[idx] = 1.0
        return vec
    }

    static func nextCounterClockwiseSeat(after seat: PlayerSeat) -> PlayerSeat {
        switch seat {
        case .selfSeat: return .right
        case .right: return .left
        case .left: return .selfSeat
        case .top: return .left
        }
    }

    private static func counterClockwiseDistance(from start: PlayerSeat, to target: PlayerSeat) -> Int {
        var cursor = start
        for d in 0..<3 {
            if cursor == target { return d }
            cursor = nextCounterClockwiseSeat(after: cursor)
        }
        return 0
    }

    /// Orders multiple plays detected in the SAME screenshot frame into valid counter-clockwise turn order
    /// (`self -> right -> left -> self`), resolving beating precedence first so caller registration cannot invert order.
    static func orderSimultaneousFramePlays(
        _ plays: [(seat: PlayerSeat, cards: [CardRank])],
        previousActor: PlayerSeat?,
        landlordSeat: LandlordSeat
    ) -> [(seat: PlayerSeat, cards: [CardRank])] {
        var deduped: [(seat: PlayerSeat, cards: [CardRank])] = []
        var seenSeats: Set<PlayerSeat> = []
        for item in plays where !item.cards.isEmpty {
            if seenSeats.insert(item.seat).inserted {
                deduped.append(item)
            }
        }
        guard deduped.count > 1 else { return deduped }

        if deduped.count == 2 {
            let a = deduped[0]
            let b = deduped[1]
            if let pa = DoudizhuRules.classify(a.cards),
               let pb = DoudizhuRules.classify(b.cards) {
                let bBeatsA = DoudizhuRules.canBeat(pb, target: pa)
                let aBeatsB = DoudizhuRules.canBeat(pa, target: pb)
                if bBeatsA && !aBeatsB {
                    return [a, b]
                }
                if aBeatsB && !bBeatsA {
                    return [b, a]
                }
            }
            let start = previousActor.map(nextCounterClockwiseSeat(after:)) ?? landlordSeat.playerSeat ?? .selfSeat
            return counterClockwiseDistance(from: start, to: a.seat) <= counterClockwiseDistance(from: start, to: b.seat)
                ? [a, b]
                : [b, a]
        }

        // 3 seats visible simultaneously: evaluate the 3 cyclic counter-clockwise rotations.
        let bySeat = Dictionary(uniqueKeysWithValues: deduped.map { ($0.seat, $0.cards) })
        let startDefault = previousActor.map(nextCounterClockwiseSeat(after:)) ?? landlordSeat.playerSeat ?? .selfSeat
        let rotations: [[PlayerSeat]] = [
            [.selfSeat, .right, .left],
            [.right, .left, .selfSeat],
            [.left, .selfSeat, .right],
        ]
        let bestOrder = rotations.max { lhs, rhs in
            func score(_ order: [PlayerSeat]) -> (Int, Int) {
                var beats = 0
                for idx in 0..<(order.count - 1) {
                    if let c1 = bySeat[order[idx]], let c2 = bySeat[order[idx + 1]],
                       let p1 = DoudizhuRules.classify(c1), let p2 = DoudizhuRules.classify(c2),
                       DoudizhuRules.canBeat(p2, target: p1) {
                        beats += 1
                    }
                }
                let anchorBonus = (order[0] == startDefault) ? 1 : 0
                return (beats, anchorBonus)
            }
            let sl = score(lhs)
            let sr = score(rhs)
            if sl.0 != sr.0 { return sl.0 < sr.0 }
            return sl.1 < sr.1
        } ?? rotations[0]

        return bestOrder.compactMap { seat in
            bySeat[seat].map { (seat: seat, cards: $0) }
        }
    }

    /// Reconstructs strict 3-player counter-clockwise round-robin turn sequence (`self -> right -> left -> self`)
    /// with exact single `[]` PASS fillers (never emitting double PASS on consecutive turns) and trailing `left:PASS`
    /// whenever returning to `.selfSeat`.
    static func normalizedTurnSequence(
        from history: [DouZeroPlayRecord],
        isFreeLead: Bool,
        isSelfTurn: Bool = true
    ) -> [(seat: PlayerSeat, cards: [CardRank])] {
        var seq: [(seat: PlayerSeat, cards: [CardRank])] = []
        seq.reserveCapacity(history.count + 6)

        for record in history {
            if record.cards.isEmpty {
                if let last = seq.last, last.seat == record.seat {
                    continue
                }
            }
            if let last = seq.last {
                if record.seat == last.seat {
                    if !record.cards.isEmpty {
                        // Same seat acted consecutively -> strictly two PASS turns occurred in counter-clockwise order.
                        let s1 = nextCounterClockwiseSeat(after: last.seat)
                        let s2 = nextCounterClockwiseSeat(after: s1)
                        seq.append((seat: s1, cards: []))
                        seq.append((seat: s2, cards: []))
                    } else {
                        continue
                    }
                } else {
                    var cursor = nextCounterClockwiseSeat(after: last.seat)
                    var guardSteps = 0
                    while cursor != record.seat && guardSteps < 2 {
                        seq.append((seat: cursor, cards: []))
                        cursor = nextCounterClockwiseSeat(after: cursor)
                        guardSteps += 1
                    }
                }
            }
            seq.append((seat: record.seat, cards: record.cards))
        }

        if (isSelfTurn || isFreeLead), let last = seq.last {
            // Advance counter-clockwise to `.selfSeat` so the previous actor in queue is always `.left`
            // (covering both double-PASS free lead AND `right plays -> left PASS -> self turn`).
            var cursor = nextCounterClockwiseSeat(after: last.seat)
            var guardSteps = 0
            while cursor != .selfSeat && guardSteps < 2 {
                seq.append((seat: cursor, cards: []))
                cursor = nextCounterClockwiseSeat(after: cursor)
                guardSteps += 1
            }
        }
        return seq
    }

    /// Constructs exact kwai/DouZero `z` (5x162 = 810 floats) and `x_batch` (N * 373 or N * 484 floats).
    static func buildBatchInputs(
        snapshot: DouZeroStateSnapshot,
        candidates: [DouZeroCandidateMove]
    ) -> (role: DouZeroModelRole, z5x162: [Float], xBatch: [Float]) {
        let modelRole = DouZeroModelRole.from(selfRole: snapshot.selfRole)
        let myHand54 = DouZeroFeatureEncoder.encode54(snapshot.selfHand)
        let otherHand54 = DouZeroFeatureEncoder.encode54(snapshot.unknownOutsideHand)

        let landlordPlayerSeat = snapshot.landlordSeat.playerSeat
        let leftCards = max(1, min(20, snapshot.leftRemainingCount ?? (landlordPlayerSeat == .left ? 20 : 17)))
        let rightCards = max(1, min(20, snapshot.rightRemainingCount ?? (landlordPlayerSeat == .right ? 20 : 17)))

        let turnSeq = normalizedTurnSequence(from: snapshot.playHistory, isFreeLead: snapshot.isFreeLead)
        var playedBySeat: [PlayerSeat: [CardRank: Int]] = [
            .selfSeat: CardRank.emptyCountMap(),
            .left: CardRank.emptyCountMap(),
            .right: CardRank.emptyCountMap(),
        ]
        var lastMoveBySeat: [PlayerSeat: [CardRank]] = [:]
        var bombNum = 0

        for step in turnSeq {
            for card in step.cards {
                playedBySeat[step.seat, default: CardRank.emptyCountMap()][card, default: 0] += 1
            }
            lastMoveBySeat[step.seat] = step.cards
            if !step.cards.isEmpty,
               let play = DoudizhuRules.classify(step.cards),
               (play.handType == .bomb || play.handType == .rocket) {
                bombNum += 1
            }
        }

        // Global last non-pass move (empty array if leading freely or on opening).
        let isLeading: Bool = {
            if snapshot.isFreeLead { return true }
            guard let last = snapshot.lastValidPlay else { return true }
            return last.seat == .selfSeat || last.cards.isEmpty
        }()
        let lastGlobalCards = isLeading ? [] : (snapshot.lastValidPlay?.cards ?? [])
        let lastMove54 = DouZeroFeatureEncoder.encode54(lastGlobalCards)
        let bomb15 = oneHotBomb(bombNum)

        // Build z (last 15 turns padded on the left -> 5x162 = 810 floats).
        let recent = Array(turnSeq.suffix(15))
        var z5x162 = [Float](repeating: 0, count: 15 * 54)
        let padOffset = 15 - recent.count
        for (i, rec) in recent.enumerated() {
            let encoded = DouZeroFeatureEncoder.encode54(rec.cards)
            let dst = (padOffset + i) * 54
            for k in 0..<54 {
                z5x162[dst + k] = encoded[k]
            }
        }

        // Base vector excluding candidate action (319 for landlord, 430 for farmers).
        var base: [Float] = []
        base.reserveCapacity(modelRole.expectedXDim - 54)
        base.append(contentsOf: myHand54)
        base.append(contentsOf: otherHand54)

        switch modelRole {
        case .landlord:
            // Turn order: self (landlord) -> right (landlord_down) -> left (landlord_up) -> self
            let upPlayed54 = DouZeroFeatureEncoder.encode54(playedBySeat[.left] ?? [:])
            let downPlayed54 = DouZeroFeatureEncoder.encode54(playedBySeat[.right] ?? [:])
            let upLeft17 = oneHotCardsLeft(min(17, leftCards), maxCards: 17)
            let downLeft17 = oneHotCardsLeft(min(17, rightCards), maxCards: 17)
            base.append(contentsOf: lastMove54)
            base.append(contentsOf: upPlayed54)
            base.append(contentsOf: downPlayed54)
            base.append(contentsOf: upLeft17)
            base.append(contentsOf: downLeft17)
            base.append(contentsOf: bomb15)

        case .landlordUp, .landlordDown:
            let llSeat: PlayerSeat = (modelRole == .landlordUp) ? .right : .left
            let tmSeat: PlayerSeat = (modelRole == .landlordUp) ? .left : .right
            let llCount = (llSeat == .left) ? leftCards : rightCards
            let tmCount = (tmSeat == .left) ? leftCards : rightCards

            let llPlayed54 = DouZeroFeatureEncoder.encode54(playedBySeat[llSeat] ?? [:])
            let tmPlayed54 = DouZeroFeatureEncoder.encode54(playedBySeat[tmSeat] ?? [:])
            let llLast54 = DouZeroFeatureEncoder.encode54(lastMoveBySeat[llSeat] ?? [])
            let tmLast54 = DouZeroFeatureEncoder.encode54(lastMoveBySeat[tmSeat] ?? [])
            let llLeft20 = oneHotCardsLeft(min(20, llCount), maxCards: 20)
            let tmLeft17 = oneHotCardsLeft(min(17, tmCount), maxCards: 17)

            base.append(contentsOf: llPlayed54)
            base.append(contentsOf: tmPlayed54)
            base.append(contentsOf: lastMove54)
            base.append(contentsOf: llLast54)
            base.append(contentsOf: tmLast54)
            base.append(contentsOf: llLeft20)
            base.append(contentsOf: tmLeft17)
            base.append(contentsOf: bomb15)
        }

        let xDim = modelRole.expectedXDim
        let baseCount = base.count
        var xBatch = [Float](repeating: 0, count: candidates.count * xDim)
        for (row, move) in candidates.enumerated() {
            let dst = row * xDim
            for k in 0..<baseCount {
                xBatch[dst + k] = base[k]
            }
            let act54 = DouZeroFeatureEncoder.encode54(move.cards)
            for k in 0..<54 {
                xBatch[dst + baseCount + k] = act54[k]
            }
        }
        return (modelRole, z5x162, xBatch)
    }
}

struct DouZeroRealNeuralPolicyProvider: DouZeroPolicyProvider {
    static let shared = DouZeroRealNeuralPolicyProvider()

    let repository: DouZeroWeightRepository
    let biddingEvaluator: DouZeroBiddingMonteCarloEvaluator
    private let fallbackBaseline = DouZeroBaselinePolicyProvider()

    init(repository: DouZeroWeightRepository = .shared) {
        self.repository = repository
        self.biddingEvaluator = (repository === DouZeroWeightRepository.shared)
            ? DouZeroBiddingMonteCarloEvaluator.shared
            : DouZeroBiddingMonteCarloEvaluator(repository: repository)
    }

    var providerName: String {
        isBaselineHeuristic ? "Fallback-Baseline(WeightsUnavailable)" : "kwai/DouZero-Accelerate"
    }

    var isBaselineHeuristic: Bool {
        repository.verifyAllSixModelsAvailable().errorMessage != nil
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
        guard !candidates.isEmpty else { return [] }

        let family: DouZeroModelFamily = (style == .aggressive) ? .adp : .wp
        let (role, z5x162, xBatch) = DouZeroOfficialFeatureBuilder.buildBatchInputs(
            snapshot: snapshot,
            candidates: candidates
        )

        do {
            let model = try repository.model(family: family, role: role)
            let rawValues = model.evaluateBatch(z5x162: z5x162, xBatch: xBatch, candidateCount: candidates.count)
            guard rawValues.count == candidates.count else {
                throw DouZeroNeuralLoadError.invalidPayload("Output count mismatch")
            }

            // Pure zero-interference kwai/DouZero WP & ADP scores (never apply artificial heuristic penalties).
            return candidates.enumerated().map { idx, move in
                let raw = Double(rawValues[idx])
                let displayProb: Double
                if family == .wp {
                    displayProb = min(0.99, max(0.01, (raw + 1.0) * 0.5))
                } else {
                    // ADP predicts expected net point difference; sigmoid maps to [1%, 99%] for UI badge only.
                    let clamped = max(-25.0, min(25.0, raw * 0.14))
                    displayProb = min(0.99, max(0.01, 1.0 / (1.0 + exp(-clamped))))
                }

                return DouZeroCandidateScore(
                    move: move,
                    rankScore: raw,
                    displayWinProbability: displayProb,
                    usedFallbackBaseline: false,
                    engineLabel: "kwai/\(family.displayFamily)-\(role.fileRoleName)"
                )
            }
        } catch {
            NSLog("[DouZeroRealNeuralPolicyProvider] 真实权重加载/推理异常，回退基线引擎: \(error.localizedDescription)")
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
                    engineLabel: "Fallback-Baseline(\(error.localizedDescription))"
                )
            }
        }
    }

    func evaluateBidding(selfHand: [CardRank: Int], style: DouZeroPlayStyle) -> DouZeroRecommendation {
        // v0.9.6: 真 WP 蒙特卡洛叫牌（25 组模拟底牌 × 官方 WP landlord 模型 Qmax），与打牌风格无关，一律使用 WP。
        do {
            let eval = try biddingEvaluator.evaluate(hand17: selfHand)
            return DouZeroRecommendation(
                kind: .bidding,
                primaryLabel: eval.tier.visualLabel,
                winProbability: eval.meanWinProbability,
                style: style,
                engineBadge: "kwai/douzero_WP-landlord·MC\(eval.sampleWinProbabilities.count)",
                candidateMovesCount: eval.sampleWinProbabilities.count,
                recommendedCards: [],
                alternativeLabel: nil,
                missingCardWarningCount: 0,
                usedFallbackBaseline: false,
                biddingSummary: DouZeroBiddingSummary(evaluation: eval)
            )
        } catch {
            NSLog("[DouZeroRealNeuralPolicyProvider] 蒙特卡洛叫牌失败，回退基线叫牌器: \(error.localizedDescription)")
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
