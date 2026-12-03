//
// JokerEvidenceInspector.swift
// DoudizhuCounterCore (Pure Swift Vision Core - Pending macOS/Xcode build)
// 1:1 port of tools/joker_evidence.py::inspect_joker including warm-overlay occlusion recovery.
//
import Foundation

struct JokerInspectionResult: Sendable {
    let rank: CardRank?
    let status: String
}

enum JokerEvidenceInspector {
    static func inspect(roi: BGRImageBuffer, box: IntRect) -> JokerInspectionResult {
        let x = box.x
        let y = box.y
        let w = box.width
        let h = box.height
        guard x >= 0, y >= 0, w > 0, h > 0, x + w <= roi.width, y + h <= roi.height else {
            return JokerInspectionResult(rank: nil, status: "out_of_bounds")
        }

        let margin = Int((0.25 * Double(h)).rounded())
        let left = max(0, x - margin)
        let right = min(roi.width, x + w + margin)
        let bottom = min(roi.height, y + Int((6.25 * Double(h)).rounded()))
        let tileW = right - left
        let tileH = bottom - y
        guard tileW > 0 && tileH > 0 else {
            return JokerInspectionResult(rank: nil, status: "empty_tile")
        }

        var tile = [UInt8](repeating: 0, count: tileW * tileH * 3)
        var redMask = [UInt8](repeating: 0, count: tileW * tileH)
        var inkMask = [UInt8](repeating: 0, count: tileW * tileH)

        for ty in 0..<tileH {
            for tx in 0..<tileW {
                let srcIdx = ((y + ty) * roi.width + (left + tx)) * 3
                let dstIdx = (ty * tileW + tx) * 3
                let b = Int(roi.bytes[srcIdx])
                let g = Int(roi.bytes[srcIdx + 1])
                let r = Int(roi.bytes[srcIdx + 2])
                tile[dstIdx] = UInt8(b)
                tile[dstIdx + 1] = UInt8(g)
                tile[dstIdx + 2] = UInt8(r)

                let maxC = max(b, max(g, r))
                let minC = min(b, min(g, r))
                let isDark = (maxC <= 115) && (maxC - minC <= 55)
                let isRed = (r >= 60) && (r - g >= 28) && (r - b >= 22) && (g <= 135)
                if isRed { redMask[ty * tileW + tx] = 1 }
                if isDark || isRed { inkMask[ty * tileW + tx] = 1 }
            }
        }

        let cc = BGRImageBuffer.connectedComponents(mask: inkMask, width: tileW, height: tileH)
        let centerX = Double(x - left) + Double(w) / 2.0
        var bandsRedFraction: [Double] = []
        var inkHeight = Double(h)
        var inkCenterY = 0.50 * Double(h)

        for index in 0..<5 {
            let expectedY = inkCenterY + 1.18 * Double(index) * inkHeight
            var bestDist = Double.infinity
            var bestStat: ConnectedComponentStat?

            for stat in cc.stats {
                if abs(stat.centroidX - centerX) <= 0.30 * Double(h)
                    && abs(stat.centroidY - expectedY) <= 0.29 * inkHeight
                    && Double(stat.width) >= 0.55 * inkHeight
                    && Double(stat.width) <= 1.35 * inkHeight
                    && Double(stat.height) >= 0.67 * inkHeight
                    && Double(stat.height) <= 1.27 * inkHeight
                    && Double(stat.area) >= 0.14 * Double(stat.width * stat.height)
                    && stat.y + stat.height <= tileH {
                    let dist = abs(stat.centroidY - expectedY)
                    if dist < bestDist {
                        bestDist = dist
                        bestStat = stat
                    }
                }
            }

            guard let matched = bestStat else {
                if index >= 2 {
                    let occTop = Int((expectedY - 0.55 * inkHeight).rounded())
                    let occBottom = Int((expectedY + 0.55 * inkHeight).rounded())
                    if occTop >= 0 && occTop < occBottom && occBottom <= tileH && y + occBottom <= roi.height {
                        let totalPx = (occBottom - occTop) * tileW
                        var warmCnt = 0
                        var paleCnt = 0
                        for py in occTop..<occBottom {
                            for px in 0..<tileW {
                                let p = (py * tileW + px) * 3
                                let b = Int(tile[p])
                                let g = Int(tile[p + 1])
                                let r = Int(tile[p + 2])
                                if r >= 115 && (r - g) >= 12 && (g - b) >= 23 && (r - b) >= 45 {
                                    warmCnt += 1
                                }
                                let maxC = max(b, max(g, r))
                                let minC = min(b, min(g, r))
                                if minC >= 135 && (maxC - minC) <= 55 {
                                    paleCnt += 1
                                }
                            }
                        }
                        let warmFraction = Double(warmCnt) / Double(totalPx)
                        let paleFraction = Double(paleCnt) / Double(totalPx)
                        if warmFraction >= 0.15 && paleFraction <= 0.65 && !bandsRedFraction.isEmpty {
                            if (bandsRedFraction.min() ?? 0.0) >= 0.75 {
                                return JokerInspectionResult(rank: .bigJoker, status: "occluded_consistent_red")
                            }
                            if (bandsRedFraction.max() ?? 1.0) <= 0.18 {
                                return JokerInspectionResult(rank: .smallJoker, status: "occluded_consistent_dark")
                            }
                        }
                    }
                }
                return JokerInspectionResult(rank: nil, status: "incomplete_stack")
            }

            if index == 0 {
                inkHeight = Double(matched.height)
                inkCenterY = matched.centroidY
            }
            var redPixels = 0
            for py in matched.y..<(matched.y + matched.height) {
                for px in matched.x..<(matched.x + matched.width) {
                    let idx = py * tileW + px
                    if Int(cc.labels[idx]) == matched.label && redMask[idx] != 0 {
                        redPixels += 1
                    }
                }
            }
            bandsRedFraction.append(Double(redPixels) / Double(matched.area))
        }

        if (bandsRedFraction.min() ?? 0.0) >= 0.75 {
            return JokerInspectionResult(rank: .bigJoker, status: "consistent_red")
        }
        if (bandsRedFraction.max() ?? 1.0) <= 0.18 {
            return JokerInspectionResult(rank: .smallJoker, status: "consistent_dark")
        }
        return JokerInspectionResult(rank: nil, status: "mixed_ink")
    }
}
