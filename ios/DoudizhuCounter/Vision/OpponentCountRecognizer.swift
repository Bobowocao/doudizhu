//
// OpponentCountRecognizer.swift
// DoudizhuCounterCore (Alpha v0.7.0 - Pure-Swift sub-millisecond calibrated WeChat opponent count recognizer)
//
import Foundation

struct OpponentCountReading: Codable, Sendable, Equatable {
    let count: Int?
    let confidence: Double
    let badgeDetected: Bool
    let rejectionReason: String?
}

struct OpponentCountsResult: Codable, Sendable, Equatable {
    let left: OpponentCountReading
    let right: OpponentCountReading
    var top: OpponentCountReading? = nil

    init(left: OpponentCountReading, right: OpponentCountReading, top: OpponentCountReading? = nil) {
        self.left = left
        self.right = right
        self.top = top
    }
}

private struct NormalizedDigitTemplate: Sendable {
    let digit: Character
    let vector: [Double] // 16 * 24 = 384 zero-mean unit-norm values
}

private struct DigitBoundingBox {
    let minX: Int
    let minY: Int
    let width: Int
    let height: Int
    let area: Int
}

enum OpponentCountRecognizer {
    // Calibrated 2556x1179 ROIs verified pixel-exact on 19 archived real iPhone 15 screenshots:
    // Left blue badge sits around (309, 263, 62, 90); Right blue badge sits around (2185, 264, 60, 85).
    static let leftBadgeROI = IntRect(x: 305, y: 258, width: 70, height: 98)
    static let rightBadgeROI = IntRect(x: 2180, y: 258, width: 70, height: 98)
    static let minValidConfidence = 0.75
    static let minValidMargin = 0.10
    static let singleDigitCenterXMin = 0.38
    static let singleDigitCenterXMax = 0.59
    static let maxSingleDigitLeftStripVFXFraction = 0.18

    private static let templateWidth = 16
    private static let templateHeight = 24
    private static let templatePixelCount = templateWidth * templateHeight

    // 16x24 uint8 templates: 0-9 all calibrated from real WeChat iPhone 15 screenshots (0 and 8 calibrated in v0.8.0).
    private static let digitTemplates: [NormalizedDigitTemplate] = decodeDigitTemplates([
        ("0", "AAAACCpSbX2EhGQ0DwEAAAAACjV5oLO2vL6wi04PAAAAATyLwsGmiIeawdGlSQQAABp+vcaWXz44TIvKyYg0BAVHttCkTRAEAwU8mdG+cBAUc9HNfyEAAAAADmbF1ZYlMprevVgKAAAAAAI1q92wPVG23qg8AgAAAAAAI5jXv1NnyNyYKwEAAAAAABiH0Mplbs/dkyUAAAAAAAAReMrPbHPU240gAAAAAAAAEG7H1HJ61dOAFwAAAAAAABFsyNt4fNbQexMAAAAAAAARb8zffHrU034TAAAAAAAAE3bS4n1ty9iHFwAAAAAAABaE19x2Xb7bkB0AAAAAAAAclN/VbEms3JwoAAAAAAAAKqrqz10xk9WpPAMAAAAAA0LB8cFKEm7DuWYQAAAAABRu1+ijMARBob6VRQsCAg9OouXPeBoAEXG4xpRXKitZnNrpp0MHAAAtfbK3ooaGn8PXsF4TAAAABDF7sMrIx8bErGEVAAAAAAAEF0Jmd3tzXj4TAQAA"),
        ("1", "CgsJBgIAAAACDi5Wbm9bMQkKBwMBAAACFDhqmbS0mV8CAQEAAAADFkR2pcve17RxAAABAwsZL1aJttfu9ee/dgEEDBwzUHKWutfq9fTju3QOHzlTbYWcsMLR4u/y4rp1QWuLpK+topaQl7XX6uO+eVmClJqPemFRVGiVxuPgvHddendlRCIPBxM6ebfb2rhzIzMvIQ8EAAAGL3Gy2Ni2cwIEAwIAAAAABi9wsNXWtXMAAAAAAAAAAAcvb63S07NxAAAAAAAAAAAHMG6r0NGzcAAAAAAAAAAABy9sqc7Rs3EAAAAAAAAAAAguaqjO0rRyAAAAAAAAAAAHLWqq0dS2dAAAAAAAAAAABi5srNPWt3QBAQAAAAAAAAYvbq3V17d0AQEAAAAAAAAGMG+u1di4dQAAAAAAAAAABzFwr9XZuXUBAQAAAAAAAAgxcK3U1rd0AwIBAAAAAAAJMW6r0NKzcQMEAgAAAAAABixmnb6+oWUDBQMBAAAAAAIcSnmUk3pK"),
        ("2", "AAAFJlqNqri7t62SZioFAAAJL2eQq7a7vsTKxKhtKgUDM4SvtaSPgoWbu9zht2kaE2eqr4dPLiAiOWes3d2cOSN/r5dTEAAAAAMje8zuvlgbZohmIwEAAAAACVWz785vCDBCIgMAAAAAAAA6m+nZggAECQIAAAAAAAAAP6br03cAAAAAAAAAAAAAA1K16cRkAAAAAAAAAAAABC6M1eCfOQAAAAAAAAAAAyVntNzBcRwAAAAAAAAAAR9npsrCgjIGAAAAAAAACSlnnrqsgDcGAAAAAAAACUCFrrWfaTEJAAAAAAAADkKGtbSTZCoHAAAAAAABFFahycKEQRIAAAAAAAAAFlOXwb2PQxEBAAAAAAAACUyl1MqQPwkBAAAAAAAABTyUzs2YTxAAAAAAAAAAABp2yOPBdjAFAAAAAQAAAABFpObsyIpXNzAtLSomIhgHes348da0nI+KhoSFgXNVKIHH6enez8O8uri3tbCkg0hkmLC0s7KurK2trKmkm31D"),
        ("3", "AAAOOWOHn62uoIZfLgkAAAMXSYCZoqerr7OyoHQ6DQEYYaLEto9zaHKQutTChjcKQpC1p3Q3HxgeOnKwz7NkHlSdqns1BQAAAAg2jNDOhC4xaGk6CwAAAAABGnLO2ZE1CyUiCgAAAAAAABJpy9mQMwACAQAAAAAAAAEbdcrLfikAAAAAAAAAAAIRSJTFrlsWAAAAAAABBg4hTYu7vos1BgAAAAAHLEZYbI26yqdgFgEAAAABH2SLoau808mQQQcAAAAAAAw3WG9+lrfDpWchAwAAAAAAAwYOJEZ7ssirXhsAAAAAAAAAAAALLXC1wpBEAAAAAAAAAAAAAApAoc+0ZwEEAQAAAAAAAAAELI3NxX0eNSQHAAAAAAAAAyqKzciCZpV6NAgAAAAAAAk6mdDCeHW5tHs2CgIBAgglbLrTql1Wqcy5fzohGxwvYavj1Ik7IGagu7KYiIB+i6fDxpdLFgMgXZe7z8zHxcbGtIxPFQEAAxQ7X36LkIyDc1k6FwIA"),
        ("4", "AAAAAAAAAAAGMYSbhDQAAAAAAAAAAAAAKW65ya1NAAAAAAAAAAAAAFqm2uG9VwAAAAAAAAAABCePzujkvFgBAAAAAAAAAB1dr9vo4bhYAQAAAAAAAABIk6y619q6WAAAAAAAAAIZesSRgL3SvlkAAAAAAAAQVpWpWUyuz7tdBAAAAAAAL4eehCslos69YQcAAAABI3Gbez8IF57VymUDAAAACk+bmFUTABSa1M1jAQAAAS59qnkqAgAXk8a/WwAAABpumpZJCQAAFY7Dv10AAAVApZxmHQAAAA6PzM1oAwAibsSaTA8AAAAdnNXXfhoCWaHUlkgjFhkmUbfg36JOFG6t0KVwXVthcJDT6+bAgUN3qsO6raqut8PT8/fr3rd9M05dZGhkZ2t2k9To3byFUQQMERgfGxobIky12c+VTB8AAAAAAgEBAAIlpdPFcxwEAAAAAAAAAAAADZbLulQAAAAAAAAAAAAAAAmEuK1SAAAAAAAAAAAAAAACYo2HPgAA"),
        ("5", "BixpjZSVk5GOjI6Ri28rBBFXo8rIv7i5ubi7vrOOPAcfes7v2b+wsre5vcGzizoHIoHM1JdoUkxLT1VbUjgQASSExbdaHg0JCAkMDgwFAAApiMKiMAIAAAAAAAAAAAAALo/AlR8BAAAAAAAAAAAAADaawZIgAQAEDAQAAAAAAAA4nMipTCk4UV9YQyQQBAAAMpTS0JqOobXAwrqfaCYDADmX0MyWfn+GkqS5x6lrIwQ7j7ekXy8aFyA+dLrOs14YFkdfTyAHAAABCziQxs+FMQEEBgQBAAAAAAAPV6vcpk8AAAAAAAAAAAAAAzSQ17ZoAAAAAAAAAAAAAAAjgNO/dwwZCQAAAAAAAAAELYjVvnM5YkAQAAAAAAAADEKX1bRnb6ySTQ0AAAAAARlkrdOfT225vpJIGAoHChpKmcbHfi5ElMbInmY6NEBgktLctlkTEESErbqrlY+WqrzCnl8fAwAINnSpxMjFxMq9jksRAAAAAAosV3F5enh0YTYPAQAA"),
        ("6", "AAAKJlB4k6Srp5l6PA4BAAAKNWWPn6GfoKWtroNIEgEGKHetwqR8XFRoksfMo0AJG16qu5hXJxEOG0eSvbdcFTeLyLZmGwMAAAEXWpenXRhaq8mWMQYAAAAAAiFEUSYGdsHDeBkBAAAAAAABCAsBAIfLuGMOAAAAAAAAAAAAAACX1rRnHRYfOkdEMxwOAwAAoN+4gmd8mrG7vKyMWyQCAKXnzqWMjZSYnqy1up5qIAKn7ujCj2RFNDZRfLXJsVcWpevntGUrDwcHEjuEvMqDOqDj2JEqBwAAAAAKQpjTrWae3b9pEgEAAAAAASR8x7h4mtevUwgAAAAAAAAVbL+8gY7PtWIPAAAAAAAAHXXDu35/xL12GgIAAAAAAiuEybV0Z7LGjioHAAAAAApEmtGmXUOOwq5eJQ4FBA0scbPLhTscY7fNrXlMLytJdKnIul0YBi13prmvnIuJnKyynG4kAwAHL2SauMXDw8W5mFwiAwAAAAYWO2B5f3xzYEEaBAAA"),
        ("7", "RmZ4fn18gIWHiIaGhHdcNV+KoKepqq+0s7S2vsS5lVtcjaWutLi+w7/Ayd/y68B1HzxNVVlaXV5ecZPE5N2pVwEGDA8QEBAQETJrrdPDhjMAAAAAAAAAAAAnb7TMolMUAAAAAAAAAAADN4jCv3ghAwAAAAAAAAAAE2OwxppACQAAAAAAAAAABTCLwrFmFQEAAAAAAAAAAA9XoraAMAUAAAAAAAAAAAEsf7CeUxEBAAAAAAAAAAANV6a1fyoEAAAAAAAAAAAAI3y4pFgNAAAAAAAAAAAABD+eu4gwAwAAAAAAAAAAABFhs7NqGwAAAAAAAAAAAAIshcKmTgwAAAAAAAAAAAAQWKXHlTkEAAAAAQEAAAAAIHm6xIMnAQAAAQUCAAAAATGUxLVpFwAAAAIGAgAAAAZGqsupUw0AAAIEBAIAAAANWrnPnkMGAAIIBwMCAAAAFWq/xYgxAwADCAoIBQAAABdpr6luJAMAAgYODQYAAAALQHFpOxACAAIIEA4H"),
        ("8", "AAADIVWAm6qso5Z4QBUBAAAHMXCjraunp6y0rYVJEwEAJIrK5rWDXVlzoMTFkD0JB0251cRsMRgVJE2NxrZpHhZx3tagLAIAAAERWcHTjzIihe3PgxgAAAAAAze03alEJ4vxynYUAAEBAAI6sOCyTRx+6dCJHQAAAAAOYMPanTwLXsjSrkgOAgEKO5PQxnojAS+Rz+KfWycjRY3J1KJJCgAOXbXrzqN9fJbF3sJ7JAIAATqa4eHTxcnS5uCrXhYAABVqsdq6moePpMPRuIA2BgJCtdjQezwbJk2FudC6dCchfNa+hjAIAAEQMGuux6JKU6rqokYKAAAAAAMqi8zEanC+34AdAAAAAAAAF2u/z36AyNtzDAAAAAAAABBZttOIgMrjghwAAAAAAAASXLbQhmW15qNOEAEAAAAEKX7BwnI4keXPlj8QAAAHKHC10qxTD1WsxcCVclpXZIivwrFyKAEdY53I0ci4uMPQza55MwgAAhQ/aIKLi4uMh3NPJgcA"),
        ("9", "AAAKNF55jZaRinpRHQQAAAAJOH2rusDBvcC9ml8iBAAGMYnE0K6Sf4CVsbyqbCEDHGe70a5pPyosQmyixqRVEDSS07ltHQcEBAkfabzChihSsdKOMQAAAAAAADSayrNWacHHZhIAAAAAAAAbdsLOfnPHv1IJAAAAAAAAC1a02oxzyMFVCgAAAAAAAAhRs+CRZsPPdR4AAAAAAAAfeMfgkU2u1JxOEQEAAAAKS6bd45QsiszCjkUeCgsWNHfD7embC0uex8KWdmFkbHKRxOfkmAEPWa7e4dfO0cenlq7V2pAAABlTg5SWk4x0UEqAxduQAAABCyM0OzwvFggUYrzajAAAAAABAwQFAwAAFnnGzXYBDRsSBAAAAAAAAC+f0rpcDkVwXi4GAAAAAA1gxdaePxdpsa58NBEJCxdGmdrEcx0SZsjgwHtPPERilcnZpEQIBTKIwNG7pJierby2lFYTAQAEL3m31NbV1tC4gDsNAAAAAAYkVXiEh4Z8YTEIAAAA"),
    ])

    private static func scaledPx(_ base: Int, scale: Double, minValue: Int = 1) -> Int {
        if abs(scale - 1.0) < 1e-6 { return base }
        return max(minValue, Int((Double(base) * scale).rounded()))
    }

    private static func scaledArea(_ base: Int, scale: Double, minValue: Int = 1) -> Int {
        if abs(scale - 1.0) < 1e-6 { return base }
        return max(minValue, Int((Double(base) * scale * scale).rounded()))
    }

    static func recognize(
        calibratedBuffer: BGRImageBuffer,
        leftROI: IntRect = leftBadgeROI,
        rightROI: IntRect = rightBadgeROI,
        topROI: IntRect? = nil,
        maxValidBadgeCount: Int = 20
    ) -> OpponentCountsResult {
        guard calibratedBuffer.isCompatibleLayout else {
            let err = OpponentCountReading(
                count: nil,
                confidence: 0,
                badgeDetected: false,
                rejectionReason: "图像比例不兼容2556×1179"
            )
            return OpponentCountsResult(left: err, right: err, top: topROI != nil ? err : nil)
        }
        let scale = Double(calibratedBuffer.width) / Double(BGRImageBuffer.calibratedWidth)
        return OpponentCountsResult(
            left: recognizeBadge(in: calibratedBuffer, roi: leftROI, scale: scale, maxValidCount: maxValidBadgeCount),
            right: recognizeBadge(in: calibratedBuffer, roi: rightROI, scale: scale, maxValidCount: maxValidBadgeCount),
            top: topROI.map { recognizeBadge(in: calibratedBuffer, roi: $0, scale: scale, maxValidCount: maxValidBadgeCount) }
        )
    }

    private static func recognizeBadge(
        in image: BGRImageBuffer,
        roi: IntRect,
        scale: Double = 1.0,
        maxValidCount: Int = 20
    ) -> OpponentCountReading {
        let crop = image.crop(x: roi.x, y: roi.y, width: roi.width, height: roi.height)
        let total = max(1, crop.width * crop.height)

        var blueCount = 0
        var warmCount = 0
        var blueMinX = crop.width
        var blueMinY = crop.height
        var blueMaxX = -1
        var blueMaxY = -1

        for y in 0..<crop.height {
            let row = y * crop.width
            for x in 0..<crop.width {
                let p = (row + x) * 3
                let b = Int(crop.bytes[p])
                let g = Int(crop.bytes[p + 1])
                let r = Int(crop.bytes[p + 2])

                if b >= 130 && (b - r) >= 35 && g >= 80 && g <= 195 {
                    blueCount += 1
                    if x < blueMinX { blueMinX = x }
                    if x > blueMaxX { blueMaxX = x }
                    if y < blueMinY { blueMinY = y }
                    if y > blueMaxY { blueMaxY = y }
                } else if r >= 130 && (r - g) >= 10 && (r - b) >= 45 {
                    warmCount += 1
                }
            }
        }

        let warmFrac = Double(warmCount) / Double(total)
        if warmFrac >= 0.20 {
            return OpponentCountReading(
                count: nil,
                confidence: 0,
                badgeDetected: false,
                rejectionReason: "暖色特效/提示遮挡角标"
            )
        }

        let minBadgeW = scaledPx(20, scale: scale)
        let minBadgeH = scaledPx(30, scale: scale)
        let blueFrac = Double(blueCount) / Double(total)
        guard blueFrac >= 0.42, blueMaxX > blueMinX + minBadgeW, blueMaxY > blueMinY + minBadgeH else {
            return OpponentCountReading(
                count: nil,
                confidence: 0,
                badgeDetected: false,
                rejectionReason: "角标缺失或被「不出」/动画遮挡"
            )
        }

        // Trim outer badge frame to isolate the clean interior digit area.
        let trimLeft = scaledPx(5, scale: scale)
        let trimTop = scaledPx(10, scale: scale)
        let trimRight = scaledPx(4, scale: scale)
        let trimBottom = scaledPx(9, scale: scale)
        let innerX = min(crop.width - 1, max(0, blueMinX + trimLeft))
        let innerY = min(crop.height - 1, max(0, blueMinY + trimTop))
        let innerEndX = max(innerX + 1, min(crop.width, blueMaxX - trimRight))
        let innerEndY = max(innerY + 1, min(crop.height, blueMaxY - trimBottom))
        let iw = innerEndX - innerX
        let ih = innerEndY - innerY
        let innerCount = iw * ih
        guard innerCount > 0 else {
            return OpponentCountReading(
                count: nil,
                confidence: 0,
                badgeDetected: true,
                rejectionReason: "角标内部裁剪为空"
            )
        }

        // Extract red channel (blue card background has low R ~87-96, crisp white digit ink has high R).
        var redPlane = [Int](repeating: 0, count: innerCount)
        var histogram = [Int](repeating: 0, count: 256)
        for y in 0..<ih {
            let srcRow = (innerY + y) * crop.width
            let dstRow = y * iw
            for x in 0..<iw {
                let p = (srcRow + innerX + x) * 3
                let r = Int(crop.bytes[p + 2])
                redPlane[dstRow + x] = r
                histogram[r] += 1
            }
        }

        var bgR = 90
        var running = 0
        let halfPixels = innerCount / 2
        for level in 0..<256 {
            running += histogram[level]
            if running >= halfPixels {
                bgR = level
                break
            }
        }

        let inkThreshold = bgR + 38
        var mask = [Bool](repeating: false, count: innerCount)
        for i in 0..<innerCount {
            if redPlane[i] >= inkThreshold {
                mask[i] = true
            }
        }

        // 8-connected components extraction in pure Swift
        var visited = [Bool](repeating: false, count: innerCount)
        var boxes: [DigitBoundingBox] = []
        var queue = [Int]()
        queue.reserveCapacity(128)

        for startY in 0..<ih {
            for startX in 0..<iw {
                let startIdx = startY * iw + startX
                if !mask[startIdx] || visited[startIdx] { continue }

                visited[startIdx] = true
                queue.removeAll(keepingCapacity: true)
                queue.append(startIdx)
                var head = 0
                var minX = startX
                var maxX = startX
                var minY = startY
                var maxY = startY
                var area = 0

                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    area += 1
                    let cx = cur % iw
                    let cy = cur / iw
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    for dy in -1...1 {
                        let ny = cy + dy
                        if ny < 0 || ny >= ih { continue }
                        for dx in -1...1 {
                            if dx == 0 && dy == 0 { continue }
                            let nx = cx + dx
                            if nx < 0 || nx >= iw { continue }
                            let nIdx = ny * iw + nx
                            if mask[nIdx] && !visited[nIdx] {
                                visited[nIdx] = true
                                queue.append(nIdx)
                            }
                        }
                    }
                }

                let bw = maxX - minX + 1
                let bh = maxY - minY + 1
                let minDigitH = scaledPx(20, scale: scale)
                let maxDigitH = scaledPx(48, scale: scale)
                let minDigitW = scaledPx(5, scale: scale)
                let maxDigitW = scaledPx(34, scale: scale)
                let minDigitArea = scaledArea(40, scale: scale)
                if bh >= minDigitH && bh <= maxDigitH && bw >= minDigitW && bw <= maxDigitW && area >= minDigitArea {
                    boxes.append(DigitBoundingBox(minX: minX, minY: minY, width: bw, height: bh, area: area))
                }
            }
        }

        boxes.sort { $0.minX < $1.minX }
        guard (1...2).contains(boxes.count) else {
            return OpponentCountReading(
                count: nil,
                confidence: 0,
                badgeDetected: true,
                rejectionReason: "数字连通域异常(\(boxes.count))"
            )
        }

        if boxes.count == 1, let singleBox = boxes.first {
            let centerXRatio = (Double(singleBox.minX) + Double(singleBox.width) * 0.5) / Double(max(1, iw))
            if centerXRatio < singleDigitCenterXMin || centerXRatio > singleDigitCenterXMax {
                return OpponentCountReading(
                    count: nil,
                    confidence: 0,
                    badgeDetected: true,
                    rejectionReason: "角标个位数水平偏心(\(String(format: "%.2f", centerXRatio)))，疑似十位遮挡"
                )
            }

            // Check left 35% strip of interior badge for high-energy VFX/non-badge color contamination
            // (e.g., Big Joker / bomb glare occluding the tens digit '1' while leaving units digit visible).
            let stripW = max(1, Int(Double(iw) * 0.35))
            var nonStdCount = 0
            let stripTotal = max(1, ih * stripW)
            for y in 0..<ih {
                let srcRow = (innerY + y) * crop.width
                for x in 0..<stripW {
                    let p = (srcRow + innerX + x) * 3
                    let b = Int(crop.bytes[p])
                    let g = Int(crop.bytes[p + 1])
                    let r = Int(crop.bytes[p + 2])
                    let isStdBlue = (b >= 130 && (b - r) >= 35 && g >= 80 && g <= 195)
                    let isWhiteInk = (b >= 160 && g >= 160 && r >= 160 && abs(r - b) <= 35)
                    if !isStdBlue && !isWhiteInk {
                        nonStdCount += 1
                    }
                }
            }
            let nonStdFrac = Double(nonStdCount) / Double(stripTotal)
            if nonStdFrac >= maxSingleDigitLeftStripVFXFraction {
                return OpponentCountReading(
                    count: nil,
                    confidence: 0,
                    badgeDetected: true,
                    rejectionReason: "角标左半侧存在特效色偏(\(Int((nonStdFrac * 100).rounded()))%)，疑似十位遮挡"
                )
            }
        }

        var text = ""
        var minScore = 1.0
        var minMargin = 1.0

        for box in boxes {
            let patch = extractNormalizedDigitPatch(
                redPlane: redPlane,
                planeWidth: iw,
                bgR: Double(bgR),
                box: box
            )
            var bestScore = -1.0
            var secondScore = -1.0
            var bestDigit: Character = "?"

            for tpl in digitTemplates {
                var score = 0.0
                for idx in 0..<templatePixelCount {
                    score += patch[idx] * tpl.vector[idx]
                }
                if score > bestScore {
                    secondScore = bestScore
                    bestScore = score
                    bestDigit = tpl.digit
                } else if score > secondScore {
                    secondScore = score
                }
            }

            text.append(bestDigit)
            minScore = min(minScore, bestScore)
            minMargin = min(minMargin, bestScore - secondScore)
        }

        guard let parsed = Int(text),
              (0...max(20, maxValidCount)).contains(parsed),
              minScore >= minValidConfidence,
              minMargin >= minValidMargin else {
            return OpponentCountReading(
                count: nil,
                confidence: max(0, minScore),
                badgeDetected: true,
                rejectionReason: "数字置信度不足(\(String(format: "%.2f", minScore)),Δ=\(String(format: "%.2f", minMargin)))或非0~\(max(20, maxValidCount))数字"
            )
        }

        return OpponentCountReading(
            count: parsed,
            confidence: minScore,
            badgeDetected: true,
            rejectionReason: nil
        )
    }

    private static func extractNormalizedDigitPatch(
        redPlane: [Int],
        planeWidth: Int,
        bgR: Double,
        box: DigitBoundingBox
    ) -> [Double] {
        var maxR = Int(bgR) + 1
        for y in 0..<box.height {
            let row = (box.minY + y) * planeWidth
            for x in 0..<box.width {
                let v = redPlane[row + box.minX + x]
                if v > maxR { maxR = v }
            }
        }
        let scale = max(1.0, Double(maxR) - bgR)

        // Normalized [0, 1] source patch
        var src = [Double](repeating: 0, count: box.width * box.height)
        for y in 0..<box.height {
            let row = (box.minY + y) * planeWidth
            let dstRow = y * box.width
            for x in 0..<box.width {
                let norm = (Double(redPlane[row + box.minX + x]) - bgR) / scale
                src[dstRow + x] = min(1.0, max(0.0, norm))
            }
        }

        // Bilinear resample onto 16x24
        var resized = [Double](repeating: 0, count: templatePixelCount)
        let srcW = box.width
        let srcH = box.height
        for ty in 0..<templateHeight {
            let fy = ((Double(ty) + 0.5) * Double(srcH) / Double(templateHeight)) - 0.5
            let clampedY = min(Double(srcH - 1), max(0.0, fy))
            let y0 = Int(clampedY)
            let y1 = min(srcH - 1, y0 + 1)
            let wy = clampedY - Double(y0)
            for tx in 0..<templateWidth {
                let fx = ((Double(tx) + 0.5) * Double(srcW) / Double(templateWidth)) - 0.5
                let clampedX = min(Double(srcW - 1), max(0.0, fx))
                let x0 = Int(clampedX)
                let x1 = min(srcW - 1, x0 + 1)
                let wx = clampedX - Double(x0)

                let v00 = src[y0 * srcW + x0]
                let v01 = src[y0 * srcW + x1]
                let v10 = src[y1 * srcW + x0]
                let v11 = src[y1 * srcW + x1]
                let top = v00 * (1.0 - wx) + v01 * wx
                let bot = v10 * (1.0 - wx) + v11 * wx
                resized[ty * templateWidth + tx] = top * (1.0 - wy) + bot * wy
            }
        }
        return zeroMeanUnitNorm(resized)
    }

    private static func zeroMeanUnitNorm(_ input: [Double]) -> [Double] {
        guard !input.isEmpty else { return [] }
        let mean = input.reduce(0, +) / Double(input.count)
        var centered = [Double](repeating: 0, count: input.count)
        var sumSq = 0.0
        for i in 0..<input.count {
            let v = input[i] - mean
            centered[i] = v
            sumSq += v * v
        }
        let norm = sqrt(sumSq)
        guard norm > 1e-9 else { return centered }
        for i in 0..<centered.count {
            centered[i] /= norm
        }
        return centered
    }

    private static func decodeDigitTemplates(_ encoded: [(String, String)]) -> [NormalizedDigitTemplate] {
        var result: [NormalizedDigitTemplate] = []
        result.reserveCapacity(encoded.count)
        for (digitStr, b64) in encoded {
            guard let ch = digitStr.first,
                  let raw = Data(base64Encoded: b64),
                  raw.count == templatePixelCount else {
                continue
            }
            let values = raw.map { Double($0) / 255.0 }
            result.append(NormalizedDigitTemplate(digit: ch, vector: zeroMeanUnitNorm(values)))
        }
        return result
    }
}
