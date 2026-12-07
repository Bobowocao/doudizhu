//
// TemplateBank.swift
// DoudizhuCounterCore (Pure Swift Vision Core - Pending macOS/Xcode build)
// Loads exported known_layout_v1.bin + known_layout_v1_meta.json and extracts 40x32 L2-normalized ink features.
//
import Foundation

struct TemplateMatchScore: Sendable {
    let bestCode: String
    let score: Double
    let secondCode: String
    let secondScore: Double
    var margin: Double { score - secondScore }
}

private struct TemplateBankMeta: Decodable {
    let rows: Int
    let dim: Int
    let ranks: [String]
}

final class TemplateBank: @unchecked Sendable {
    private let templatesByRank: [String: [[Float]]]

    init(metaURL: URL, binURL: URL) throws {
        let metaData = try Data(contentsOf: metaURL)
        let meta = try JSONDecoder().decode(TemplateBankMeta.self, from: metaData)
        guard meta.dim == 1280, meta.ranks.count == meta.rows else {
            throw NSError(domain: "TemplateBank", code: 1, userInfo: [NSLocalizedDescriptionKey: "模板元数据维度非法"])
        }
        let binData = try Data(contentsOf: binURL)
        let expectedBytes = meta.rows * meta.dim * MemoryLayout<Float>.size
        guard binData.count == expectedBytes else {
            throw NSError(domain: "TemplateBank", code: 2, userInfo: [NSLocalizedDescriptionKey: "模板二进制长度不匹配"])
        }

        var grouped: [String: [[Float]]] = [:]
        binData.withUnsafeBytes { raw in
            let floats = raw.bindMemory(to: UInt32.self)
            for row in 0..<meta.rows {
                var vec = [Float](repeating: 0, count: meta.dim)
                var normSq: Double = 0
                let base = row * meta.dim
                for i in 0..<meta.dim {
                    let bits = UInt32(littleEndian: floats[base + i])
                    let val = Float(bitPattern: bits)
                    vec[i] = val
                    normSq += Double(val) * Double(val)
                }
                if abs(sqrt(normSq) - 1.0) <= 1e-4 {
                    grouped[meta.ranks[row], default: []].append(vec)
                }
            }
        }
        self.templatesByRank = grouped
    }

    static func loadFromBundle(_ bundle: Bundle = .main) throws -> TemplateBank {
        guard let metaURL = bundle.url(forResource: "known_layout_v1_meta", withExtension: "json"),
              let binURL = bundle.url(forResource: "known_layout_v1", withExtension: "bin") else {
            throw NSError(domain: "TemplateBank", code: 3, userInfo: [NSLocalizedDescriptionKey: "Bundle 中缺少 known_layout_v1 资源"])
        }
        return try TemplateBank(metaURL: metaURL, binURL: binURL)
    }

    /// Extracts unnormalized 40x32 ink canvas (used both for full L2 features and partial top-row occlusion matching).
    static func extractFeatureCanvas(crop: BGRImageBuffer) -> [Float]? {
        let w = crop.width
        let h = crop.height
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        var ink = [Float](repeating: 0, count: w * h)

        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                let b = Int(crop.bytes[p])
                let g = Int(crop.bytes[p + 1])
                let r = Int(crop.bytes[p + 2])
                let maxC = max(b, max(g, r))
                let isInk = (maxC < 130) || ((r - g > 45) && (r - b > 35) && (g < 150))
                if isInk {
                    ink[y * w + x] = 1.0
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX && maxY >= minY else { return nil }

        let tightW = maxX - minX + 1
        let tightH = maxY - minY + 1
        let scale = min(36.0 / Double(tightH), 28.0 / Double(tightW))
        let dstW = max(1, Int((Double(tightW) * scale).rounded()))
        let dstH = max(1, Int((Double(tightH) * scale).rounded()))

        // INTER_AREA / bilinear box-averaged resize into (dstW, dstH)
        var resized = [Float](repeating: 0, count: dstW * dstH)
        let srcScaleX = Double(tightW) / Double(dstW)
        let srcScaleY = Double(tightH) / Double(dstH)

        for dy in 0..<dstH {
            let sy0 = Double(dy) * srcScaleY
            let sy1 = Double(dy + 1) * srcScaleY
            let iy0 = min(tightH - 1, max(0, Int(floor(sy0))))
            let iy1 = max(iy0, min(tightH - 1, Int(ceil(sy1)) - 1))
            for dx in 0..<dstW {
                let sx0 = Double(dx) * srcScaleX
                let sx1 = Double(dx + 1) * srcScaleX
                let ix0 = min(tightW - 1, max(0, Int(floor(sx0))))
                let ix1 = max(ix0, min(tightW - 1, Int(ceil(sx1)) - 1))

                var acc = 0.0
                var areaSum = 0.0
                for py in iy0...iy1 {
                    let wy = min(Double(py + 1), sy1) - max(Double(py), sy0)
                    guard wy > 0 else { continue }
                    for px in ix0...ix1 {
                        let wx = min(Double(px + 1), sx1) - max(Double(px), sx0)
                        guard wx > 0 else { continue }
                        let weight = wx * wy
                        acc += Double(ink[(minY + py) * w + (minX + px)]) * weight
                        areaSum += weight
                    }
                }
                resized[dy * dstW + dx] = areaSum > 0 ? Float(acc / areaSum) : 0
            }
        }

        var canvas = [Float](repeating: 0, count: 40 * 32)
        let top = (40 - dstH) / 2
        let left = (32 - dstW) / 2
        for dy in 0..<dstH {
            for dx in 0..<dstW {
                canvas[(top + dy) * 32 + (left + dx)] = resized[dy * dstW + dx]
            }
        }
        return canvas
    }

    /// 1:1 port of vision/known_layout.py::_feature (40x32 canvas, area-averaged resize, L2 normalized).
    static func extractFeature(crop: BGRImageBuffer) -> [Float]? {
        guard var canvas = extractFeatureCanvas(crop: crop) else { return nil }
        var normSq: Double = 0
        for v in canvas { normSq += Double(v) * Double(v) }
        let norm = Float(sqrt(normSq))
        guard norm > 0 else { return nil }
        for i in 0..<canvas.count { canvas[i] /= norm }
        return canvas
    }

    /// Matches only the top `topRows` rows (of 40) when bottom card rank glyphs are occluded by a floating red-envelope icon.
    func matchUpperRows(canvas: [Float], topRows: Int = 30) -> TemplateMatchScore? {
        let len = min(40, max(16, topRows)) * 32
        guard canvas.count == 1280, !templatesByRank.isEmpty else { return nil }
        var subNormSq: Double = 0
        for i in 0..<len { subNormSq += Double(canvas[i]) * Double(canvas[i]) }
        let subNorm = sqrt(subNormSq)
        guard subNorm > 1e-6 else { return nil }

        var scores: [(String, Double)] = []
        scores.reserveCapacity(templatesByRank.count)
        for (rank, refs) in templatesByRank {
            var bestForRank = -Double.infinity
            for ref in refs {
                var dot: Double = 0
                var refNormSq: Double = 0
                for i in 0..<len {
                    let f = Double(canvas[i]) / subNorm
                    let r = Double(ref[i])
                    dot += f * r
                    refNormSq += r * r
                }
                let refNorm = sqrt(refNormSq)
                if refNorm > 1e-6 {
                    let cosSim = dot / refNorm
                    if cosSim > bestForRank { bestForRank = cosSim }
                }
            }
            scores.append((rank, bestForRank))
        }
        scores.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0 < $1.0
        }
        guard scores.count >= 2 else { return nil }
        return TemplateMatchScore(
            bestCode: scores[0].0,
            score: scores[0].1,
            secondCode: scores[1].0,
            secondScore: scores[1].1
        )
    }

    func match(feature: [Float], excludingCodes: Set<String> = []) -> TemplateMatchScore? {
        guard feature.count == 1280, !templatesByRank.isEmpty else { return nil }
        var scores: [(String, Double)] = []
        scores.reserveCapacity(templatesByRank.count)
        for (rank, refs) in templatesByRank {
            if !excludingCodes.isEmpty && excludingCodes.contains(rank) {
                continue
            }
            var bestForRank = -Double.infinity
            for ref in refs {
                var dot: Double = 0
                for i in 0..<1280 {
                    dot += Double(feature[i]) * Double(ref[i])
                }
                if dot > bestForRank { bestForRank = dot }
            }
            scores.append((rank, bestForRank))
        }
        scores.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0 < $1.0
        }
        guard scores.count >= 2 else { return nil }
        return TemplateMatchScore(
            bestCode: scores[0].0,
            score: scores[0].1,
            secondCode: scores[1].0,
            secondScore: scores[1].1
        )
    }
}
