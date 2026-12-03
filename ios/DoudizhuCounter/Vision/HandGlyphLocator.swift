//
// HandGlyphLocator.swift
// DoudizhuCounterCore (Pure Swift Vision Core - Pending macOS/Xcode build)
// 1:1 port of tools/experiment_hand_glyphs.py::locate_without_warm_overlays.
//
import Foundation

struct HandGlyphCandidate: Sendable {
    let box: IntRect
    let parts: [IntRect]
}

enum HandGlyphLocator {
    private static let bandEnd = 0.59
    private static let latestTop = 0.25
    private static let minHeight = 0.065
    private static let minWidth = 0.018
    private static let maxWidth = 0.25
    private static let backingMargin = 0.035
    private static let minBacking = 0.45
    private static let pairGap = 0.027
    private static let pairOverlap = 0.028
    private static let pairLeftWidth = 0.08

    static func locateWithoutWarmOverlays(roi: BGRImageBuffer) -> [HandGlyphCandidate] {
        guard roi.width >= 24 && roi.height >= 24 else { return [] }
        let height = roi.height
        let width = roi.width
        let bandHeight = Int((Double(height) * bandEnd).rounded())
        guard bandHeight > 0 else { return [] }

        let countPx = width * bandHeight
        var inkMask = [UInt8](repeating: 0, count: countPx)
        var backingMask = [UInt8](repeating: 0, count: countPx)
        var warmMask = [UInt8](repeating: 0, count: countPx)

        for y in 0..<bandHeight {
            let rowOff = y * width
            for x in 0..<width {
                let p = (rowOff + x) * 3
                let b = Int(roi.bytes[p])
                let g = Int(roi.bytes[p + 1])
                let r = Int(roi.bytes[p + 2])
                let lightest = max(b, max(g, r))
                let darkest = min(b, min(g, r))
                let spread = lightest - darkest

                let isDark = (lightest <= 115) && (spread <= 55)
                let isRedInk = (r >= 60) && (r - g >= 28) && (r - b >= 22) && (g <= 135)
                if isDark || isRedInk {
                    inkMask[rowOff + x] = 1
                }
                if (darkest >= 135) && (spread <= 55) {
                    backingMask[rowOff + x] = 1
                }
                if (r >= 115) && (r - g >= 12) && (g - b >= 23) && (r - b >= 45) {
                    warmMask[rowOff + x] = 1
                }
            }
        }

        let cc = BGRImageBuffer.connectedComponents(mask: inkMask, width: width, height: bandHeight)
        let margin = max(1, Int((backingMargin * Double(height)).rounded()))
        let minInkArea = 0.0008 * Double(height * height)

        var parts: [IntRect] = []
        for stat in cc.stats {
            let x = stat.x
            let y = stat.y
            let w = stat.width
            let h = stat.height
            let area = stat.area

            if y == 0 || y + h == bandHeight { continue }
            if Double(y) > latestTop * Double(height)
                || Double(h) < minHeight * Double(height)
                || Double(w) < minWidth * Double(height)
                || Double(w) > maxWidth * Double(height) {
                continue
            }
            if Double(area) < minInkArea { continue }

            let left = max(0, x - margin)
            let top = max(0, y - margin)
            let right = min(width, x + w + margin)
            let bottom = min(bandHeight, y + h + margin)
            let ringArea = (right - left) * (bottom - top) - w * h
            guard ringArea > 0 else { continue }

            var totalBright = 0
            for py in top..<bottom {
                let rowOff = py * width
                for px in left..<right {
                    if backingMask[rowOff + px] != 0 { totalBright += 1 }
                }
            }
            var innerBright = 0
            for py in y..<(y + h) {
                let rowOff = py * width
                for px in x..<(x + w) {
                    if backingMask[rowOff + px] != 0 { innerBright += 1 }
                }
            }
            let bright = totalBright - innerBright
            if Double(bright) / Double(ringArea) < minBacking { continue }

            var warmCount = 0
            for py in y..<(y + h) {
                let rowOff = py * width
                for px in x..<(x + w) {
                    if warmMask[rowOff + px] != 0 { warmCount += 1 }
                }
            }
            if Double(warmCount) / Double(w * h) >= 0.30 { continue }

            parts.append(IntRect(x: x, y: y, width: w, height: h))
        }

        // Multiline suit removal: drop parts directly below an already accepted rank glyph.
        parts.sort { ($0.y, $0.x) < ($1.y, $1.x) }
        var accepted: [IntRect] = []
        for part in parts {
            let belowRank = accepted.contains { prev in
                let dy = part.y - (prev.y + prev.height)
                let xOverlap = max(part.x, prev.x) < min(part.x + part.width, prev.x + prev.width)
                return dy >= 0 && Double(dy) <= 1.5 * Double(prev.height) && xOverlap
            }
            if !belowRank {
                accepted.append(part)
            }
        }

        // Sort horizontally to merge two-digit "10" components.
        accepted.sort { ($0.x, $0.y, $0.width, $0.height) < ($1.x, $1.y, $1.width, $1.height) }
        var candidates: [HandGlyphCandidate] = []
        var index = 0
        while index < accepted.count {
            let first = accepted[index]
            let pairLimit = max(pairLeftWidth * Double(height), 0.42 * Double(first.height))
            if index + 1 < accepted.count && Double(first.width) <= pairLimit {
                let second = accepted[index + 1]
                let gap = second.x - first.x - first.width
                let overlap = min(first.y + first.height, second.y + second.height) - max(first.y, second.y)
                if second.x > first.x
                    && Double(gap) >= -pairOverlap * Double(height)
                    && Double(gap) <= pairGap * Double(height)
                    && Double(overlap) >= 0.7 * Double(max(first.height, second.height))
                    && Double(second.x + second.width - first.x) <= maxWidth * Double(height) {
                    let top = min(first.y, second.y)
                    let bottom = max(first.y + first.height, second.y + second.height)
                    let merged = IntRect(x: first.x, y: top, width: second.x + second.width - first.x, height: bottom - top)
                    candidates.append(HandGlyphCandidate(box: merged, parts: [first, second]))
                    index += 2
                    continue
                }
            }
            candidates.append(HandGlyphCandidate(box: first, parts: [first]))
            index += 1
        }
        return candidates
    }
}
