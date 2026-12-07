//
// RawPixelBuffer.swift
// DoudizhuCounterCore (Pure Swift Vision Core - Pending macOS/Xcode build)
//
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(CoreVideo)
import CoreVideo
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UIKit)
import UIKit
#endif

struct IntRect: Equatable, Codable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var array: [Int] { [x, y, width, height] }
}

struct ConnectedComponentStat: Sendable {
    let label: Int
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let area: Int
    let centroidX: Double
    let centroidY: Double
}

struct ConnectedComponentsResult: Sendable {
    let width: Int
    let height: Int
    /// 0 = background, 1...stats.count = component label
    let labels: [Int32]
    let stats: [ConnectedComponentStat]
}

/// Packed BGR uint8 image matching OpenCV HxWx3 memory layout.
struct BGRImageBuffer: Sendable {
    static let calibratedWidth = 2556
    static let calibratedHeight = 1179
    static let calibratedAspect = Double(calibratedWidth) / Double(calibratedHeight)
    static let minCompatibleWidth = 800
    static let minCompatibleHeight = 360
    static let aspectTolerance = 0.025
    static let calibratedTableGuide = IntRect(x: 350, y: 195, width: 1870, height: 423)

    let width: Int
    let height: Int
    /// Length == width * height * 3, layout [B, G, R, B, G, R, ...]
    let bytes: [UInt8]

    init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(width > 0 && height > 0 && bytes.count == width * height * 3, "Invalid BGR buffer dimensions")
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    var isCompatibleLayout: Bool {
        if width == Self.calibratedWidth && height == Self.calibratedHeight {
            return true
        }
        guard width >= Self.minCompatibleWidth && height >= Self.minCompatibleHeight else {
            return false
        }
        let aspect = Double(width) / Double(height)
        return abs(aspect - Self.calibratedAspect) <= Self.aspectTolerance
    }

    func crop(x: Int, y: Int, width cw: Int, height ch: Int) -> BGRImageBuffer {
        let x0 = max(0, min(width - 1, x))
        let y0 = max(0, min(height - 1, y))
        let x1 = max(x0 + 1, min(width, x + cw))
        let y1 = max(y0 + 1, min(height, y + ch))
        let outW = x1 - x0
        let outH = y1 - y0
        var out = [UInt8](repeating: 0, count: outW * outH * 3)
        for row in 0..<outH {
            let srcStart = ((y0 + row) * width + x0) * 3
            let dstStart = row * outW * 3
            out.replaceSubrange(dstStart..<(dstStart + outW * 3), with: bytes[srcStart..<(srcStart + outW * 3)])
        }
        return BGRImageBuffer(width: outW, height: outH, bytes: out)
    }

    /// Bilinear resize matching calibrated 2556x1179 layout normalization.
    func resized(toWidth dstW: Int, height dstH: Int) -> BGRImageBuffer {
        if width == dstW && height == dstH {
            return self
        }
        var out = [UInt8](repeating: 0, count: dstW * dstH * 3)
        let scaleX = Double(width) / Double(dstW)
        let scaleY = Double(height) / Double(dstH)

        var x0Arr = [Int](repeating: 0, count: dstW)
        var x1Arr = [Int](repeating: 0, count: dstW)
        var wxArr = [Double](repeating: 0, count: dstW)
        for dx in 0..<dstW {
            let sx = (Double(dx) + 0.5) * scaleX - 0.5
            let x0 = max(0, min(width - 1, Int(floor(sx))))
            x0Arr[dx] = x0
            x1Arr[dx] = min(width - 1, x0 + 1)
            wxArr[dx] = max(0.0, min(1.0, sx - Double(x0)))
        }

        bytes.withUnsafeBufferPointer { srcPtr in
            out.withUnsafeMutableBufferPointer { dstPtr in
                for dy in 0..<dstH {
                    let sy = (Double(dy) + 0.5) * scaleY - 0.5
                    let y0 = max(0, min(height - 1, Int(floor(sy))))
                    let y1 = min(height - 1, y0 + 1)
                    let wy = max(0.0, min(1.0, sy - Double(y0)))
                    let oneMinusWy = 1.0 - wy
                    let row0 = y0 * width
                    let row1 = y1 * width
                    let dstRow = dy * dstW

                    for dx in 0..<dstW {
                        let x0 = x0Arr[dx]
                        let x1 = x1Arr[dx]
                        let wx = wxArr[dx]
                        let oneMinusWx = 1.0 - wx

                        let i00 = (row0 + x0) * 3
                        let i10 = (row0 + x1) * 3
                        let i01 = (row1 + x0) * 3
                        let i11 = (row1 + x1) * 3
                        let dstIdx = (dstRow + dx) * 3

                        let w00 = oneMinusWx * oneMinusWy
                        let w10 = wx * oneMinusWy
                        let w01 = oneMinusWx * wy
                        let w11 = wx * wy

                        for c in 0..<3 {
                            let val = Double(srcPtr[i00 + c]) * w00
                                + Double(srcPtr[i10 + c]) * w10
                                + Double(srcPtr[i01 + c]) * w01
                                + Double(srcPtr[i11 + c]) * w11
                            dstPtr[dstIdx + c] = UInt8(max(0, min(255, Int(val.rounded()))))
                        }
                    }
                }
            }
        }
        return BGRImageBuffer(width: dstW, height: dstH, bytes: out)
    }

    /// 8-connected components labeling matching cv2.connectedComponentsWithStats.
    static func connectedComponents(mask: [UInt8], width: Int, height: Int) -> ConnectedComponentsResult {
        let total = width * height
        var labels = [Int32](repeating: 0, count: total)
        var parent: [Int32] = [0] // 1-based provisional labels

        func findRoot(_ x: Int32) -> Int32 {
            var r = x
            while parent[Int(r)] != r {
                r = parent[Int(r)]
            }
            var cur = x
            while parent[Int(cur)] != r {
                let next = parent[Int(cur)]
                parent[Int(cur)] = r
                cur = next
            }
            return r
        }

        func unionLabels(_ a: Int32, _ b: Int32) -> Int32 {
            let ra = findRoot(a)
            let rb = findRoot(b)
            if ra == rb { return ra }
            if ra < rb {
                parent[Int(rb)] = ra
                return ra
            } else {
                parent[Int(ra)] = rb
                return rb
            }
        }

        var nextLabel: Int32 = 1
        for y in 0..<height {
            let rowOff = y * width
            for x in 0..<width {
                let idx = rowOff + x
                if mask[idx] == 0 { continue }

                var chosen: Int32 = 0
                if x > 0 && labels[idx - 1] != 0 {
                    chosen = labels[idx - 1]
                }
                if y > 0 {
                    let up = idx - width
                    if x > 0 && labels[up - 1] != 0 {
                        chosen = chosen == 0 ? labels[up - 1] : unionLabels(chosen, labels[up - 1])
                    }
                    if labels[up] != 0 {
                        chosen = chosen == 0 ? labels[up] : unionLabels(chosen, labels[up])
                    }
                    if x + 1 < width && labels[up + 1] != 0 {
                        chosen = chosen == 0 ? labels[up + 1] : unionLabels(chosen, labels[up + 1])
                    }
                }
                if chosen == 0 {
                    chosen = nextLabel
                    parent.append(nextLabel)
                    nextLabel += 1
                }
                labels[idx] = chosen
            }
        }

        // Flatten union-find & remap to compact 1...N using flat array lookup
        var rootToCompact = [Int32](repeating: 0, count: Int(nextLabel))
        var compactCount: Int32 = 0
        for i in 0..<total {
            let l = labels[i]
            if l == 0 { continue }
            let r = Int(findRoot(l))
            let mapped = rootToCompact[r]
            if mapped != 0 {
                labels[i] = mapped
            } else {
                compactCount += 1
                rootToCompact[r] = compactCount
                labels[i] = compactCount
            }
        }

        let count = Int(compactCount)
        if count == 0 {
            return ConnectedComponentsResult(width: width, height: height, labels: labels, stats: [])
        }

        var minX = [Int](repeating: width, count: count)
        var minY = [Int](repeating: height, count: count)
        var maxX = [Int](repeating: 0, count: count)
        var maxY = [Int](repeating: 0, count: count)
        var area = [Int](repeating: 0, count: count)
        var sumX = [Int64](repeating: 0, count: count)
        var sumY = [Int64](repeating: 0, count: count)

        for y in 0..<height {
            let rowOff = y * width
            for x in 0..<width {
                let l = Int(labels[rowOff + x])
                if l == 0 { continue }
                let k = l - 1
                if x < minX[k] { minX[k] = x }
                if x > maxX[k] { maxX[k] = x }
                if y < minY[k] { minY[k] = y }
                if y > maxY[k] { maxY[k] = y }
                area[k] += 1
                sumX[k] += Int64(x)
                sumY[k] += Int64(y)
            }
        }

        var stats: [ConnectedComponentStat] = []
        stats.reserveCapacity(count)
        for k in 0..<count {
            let a = area[k]
            stats.append(ConnectedComponentStat(
                label: k + 1,
                x: minX[k],
                y: minY[k],
                width: maxX[k] - minX[k] + 1,
                height: maxY[k] - minY[k] + 1,
                area: a,
                centroidX: Double(sumX[k]) / Double(a),
                centroidY: Double(sumY[k]) / Double(a)
            ))
        }
        return ConnectedComponentsResult(width: width, height: height, labels: labels, stats: stats)
    }

    /// Separable rectangular morphological closing matching cv2.MORPH_CLOSE with ones((kH, kW)).
    static func morphClose(mask: [UInt8], width: Int, height: Int, kernelHeight: Int, kernelWidth: Int) -> [UInt8] {
        let dil = dilateBox(mask: mask, width: width, height: height, kernelH: kernelHeight, kernelW: kernelWidth)
        return erodeBox(mask: dil, width: width, height: height, kernelH: kernelHeight, kernelW: kernelWidth)
    }

    private static func dilateBox(mask: [UInt8], width: Int, height: Int, kernelH: Int, kernelW: Int) -> [UInt8] {
        let rx = kernelW / 2
        let ry = kernelH / 2
        var horiz = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            var running = 0
            for x in 0..<min(rx + 1, width) {
                if mask[row + x] != 0 { running += 1 }
            }
            for x in 0..<width {
                if running > 0 { horiz[row + x] = 1 }
                let leave = x - rx
                if leave >= 0 && mask[row + leave] != 0 { running -= 1 }
                let enter = x + rx + 1
                if enter < width && mask[row + enter] != 0 { running += 1 }
            }
        }
        var out = [UInt8](repeating: 0, count: width * height)
        for x in 0..<width {
            var running = 0
            for y in 0..<min(ry + 1, height) {
                if horiz[y * width + x] != 0 { running += 1 }
            }
            for y in 0..<height {
                if running > 0 { out[y * width + x] = 1 }
                let leave = y - ry
                if leave >= 0 && horiz[leave * width + x] != 0 { running -= 1 }
                let enter = y + ry + 1
                if enter < height && horiz[enter * width + x] != 0 { running += 1 }
            }
        }
        return out
    }

    private static func erodeBox(mask: [UInt8], width: Int, height: Int, kernelH: Int, kernelW: Int) -> [UInt8] {
        let rx = kernelW / 2
        let ry = kernelH / 2
        var horiz = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            var zeros = 0
            for x in 0..<min(rx + 1, width) {
                if mask[row + x] == 0 { zeros += 1 }
            }
            for x in 0..<width {
                if zeros == 0 { horiz[row + x] = 1 }
                let leave = x - rx
                if leave >= 0 && mask[row + leave] == 0 { zeros -= 1 }
                let enter = x + rx + 1
                if enter < width && mask[row + enter] == 0 { zeros += 1 }
            }
        }
        var out = [UInt8](repeating: 0, count: width * height)
        for x in 0..<width {
            var zeros = 0
            for y in 0..<min(ry + 1, height) {
                if horiz[y * width + x] == 0 { zeros += 1 }
            }
            for y in 0..<height {
                if zeros == 0 { out[y * width + x] = 1 }
                let leave = y - ry
                if leave >= 0 && horiz[leave * width + x] == 0 { zeros -= 1 }
                let enter = y + ry + 1
                if enter < height && horiz[enter * width + x] == 0 { zeros += 1 }
            }
        }
        return out
    }

    #if canImport(CoreGraphics)
    static func from(cgImage: CGImage) -> BGRImageBuffer? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0 && h > 0 else { return nil }
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &bgra,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var bgr = [UInt8](repeating: 0, count: w * h * 3)
        let pixelCount = w * h
        bgra.withUnsafeBufferPointer { src in
            bgr.withUnsafeMutableBufferPointer { dst in
                for i in 0..<pixelCount {
                    let s = i * 4
                    let d = i * 3
                    dst[d] = src[s]         // B
                    dst[d + 1] = src[s + 1] // G
                    dst[d + 2] = src[s + 2] // R
                }
            }
        }
        return BGRImageBuffer(width: w, height: h, bytes: bgr)
    }
    #endif

    #if canImport(ImageIO) && canImport(CoreGraphics)
    static func load(fileURL: URL) -> BGRImageBuffer? {
        autoreleasepool {
            let opts = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(fileURL as CFURL, opts),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, opts) else {
                return nil
            }
            return from(cgImage: cg)
        }
    }

    static func load(data: Data) -> BGRImageBuffer? {
        autoreleasepool {
            let opts = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let src = CGImageSourceCreateWithData(data as CFData, opts),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, opts) else {
                return nil
            }
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any]
            let rawOrientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
            if rawOrientation == 1 {
                return from(cgImage: cg)
            }
            return fromOrientedCGImage(cg, orientation: rawOrientation)
        }
    }

    private static func fromOrientedCGImage(_ cgImage: CGImage, orientation: UInt32) -> BGRImageBuffer? {
        let origW = cgImage.width
        let origH = cgImage.height
        let swapAxes = (orientation >= 5 && orientation <= 8)
        let targetW = swapAxes ? origH : origW
        let targetH = swapAxes ? origW : origH
        guard targetW > 0 && targetH > 0 else { return nil }

        var bgra = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &bgra,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        var transform = CGAffineTransform.identity
        switch orientation {
        case 2:
            transform = transform.translatedBy(x: CGFloat(targetW), y: 0).scaledBy(x: -1, y: 1)
        case 3:
            transform = transform.translatedBy(x: CGFloat(targetW), y: CGFloat(targetH)).rotated(by: .pi)
        case 4:
            transform = transform.translatedBy(x: 0, y: CGFloat(targetH)).scaledBy(x: 1, y: -1)
        case 5:
            transform = transform.translatedBy(x: CGFloat(targetW), y: 0).rotated(by: .pi / 2).scaledBy(x: -1, y: 1)
        case 6:
            transform = transform.translatedBy(x: 0, y: CGFloat(targetH)).rotated(by: -.pi / 2)
        case 7:
            transform = transform.translatedBy(x: 0, y: CGFloat(targetH)).rotated(by: -.pi / 2).scaledBy(x: -1, y: 1)
        case 8:
            transform = transform.translatedBy(x: CGFloat(targetW), y: 0).rotated(by: .pi / 2)
        default:
            break
        }
        ctx.concatenate(transform)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: origW, height: origH))

        var bgr = [UInt8](repeating: 0, count: targetW * targetH * 3)
        let pixelCount = targetW * targetH
        bgra.withUnsafeBufferPointer { src in
            bgr.withUnsafeMutableBufferPointer { dst in
                for i in 0..<pixelCount {
                    let s = i * 4
                    let d = i * 3
                    dst[d] = src[s]
                    dst[d + 1] = src[s + 1]
                    dst[d + 2] = src[s + 2]
                }
            }
        }
        return BGRImageBuffer(width: targetW, height: targetH, bytes: bgr)
    }
    #endif

    #if canImport(UIKit)
    static func from(uiImage: UIImage) -> BGRImageBuffer? {
        let pixelWidth = Int((uiImage.size.width * uiImage.scale).rounded())
        let pixelHeight = Int((uiImage.size.height * uiImage.scale).rounded())
        guard pixelWidth > 0 && pixelHeight > 0 else { return nil }
        if uiImage.imageOrientation == .up, let cg = uiImage.cgImage,
           cg.width == pixelWidth && cg.height == pixelHeight {
            return from(cgImage: cg)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixelWidth, height: pixelHeight), format: format)
        let normalized = renderer.image { _ in
            uiImage.draw(in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        }
        guard let cg = normalized.cgImage else { return nil }
        return from(cgImage: cg)
    }
    #endif

    #if canImport(CoreVideo)
    /// Broadcast Extension 专用：直接从 ReplayKit `CVPixelBuffer` 提取低内存 `BGRImageBuffer`（支持 32BGRA 与 420v/420f）。
    static func from(pixelBuffer: CVPixelBuffer) -> BGRImageBuffer? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        if fmt == kCVPixelFormatType_32BGRA {
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let srcPtr = base.assumingMemoryBound(to: UInt8.self)
            var bgr = [UInt8](repeating: 0, count: width * height * 3)
            bgr.withUnsafeMutableBufferPointer { dstPtr in
                for y in 0..<height {
                    let rowStart = y * bytesPerRow
                    let dstRow = y * width * 3
                    for x in 0..<width {
                        let s = rowStart + x * 4
                        let d = dstRow + x * 3
                        dstPtr[d] = srcPtr[s]
                        dstPtr[d + 1] = srcPtr[s + 1]
                        dstPtr[d + 2] = srcPtr[s + 2]
                    }
                }
            }
            return BGRImageBuffer(width: width, height: height, bytes: bgr)
        }

        if (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
           CVPixelBufferGetPlaneCount(pixelBuffer) >= 2,
           let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
           let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
            let uvPtr = uvBase.assumingMemoryBound(to: UInt8.self)
            let isFullRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)

            var bgr = [UInt8](repeating: 0, count: width * height * 3)
            bgr.withUnsafeMutableBufferPointer { dstPtr in
                for y in 0..<height {
                    let yRow = y * yStride
                    let uvRow = (y >> 1) * uvStride
                    let dstRow = y * width * 3
                    for x in 0..<width {
                        let rawY = Int(yPtr[yRow + x])
                        let uvOffset = uvRow + (x & ~1)
                        let cb = Int(uvPtr[uvOffset]) - 128
                        let cr = Int(uvPtr[uvOffset + 1]) - 128

                        let rVal: Int
                        let gVal: Int
                        let bVal: Int
                        if isFullRange {
                            rVal = rawY + ((1436 * cr) >> 10)
                            gVal = rawY - ((352 * cb + 731 * cr) >> 10)
                            bVal = rawY + ((1815 * cb) >> 10)
                        } else {
                            let c = max(0, rawY - 16) * 298
                            rVal = (c + 409 * cr + 128) >> 8
                            gVal = (c - 100 * cb - 208 * cr + 128) >> 8
                            bVal = (c + 516 * cb + 128) >> 8
                        }
                        let d = dstRow + x * 3
                        dstPtr[d] = UInt8(max(0, min(255, bVal)))
                        dstPtr[d + 1] = UInt8(max(0, min(255, gVal)))
                        dstPtr[d + 2] = UInt8(max(0, min(255, rVal)))
                    }
                }
            }
            return BGRImageBuffer(width: width, height: height, bytes: bgr)
        }
        return nil
    }
    #endif
}
