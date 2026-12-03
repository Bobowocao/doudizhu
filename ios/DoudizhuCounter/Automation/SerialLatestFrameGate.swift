//
// SerialLatestFrameGate.swift
// DoudizhuCounterCore (v0.9.6 - 识图入口串行防撞锁：严格单帧串行 + 积压时只保留最新一帧)
//
import Foundation

/// 任意时刻只处理一帧；处理中途到达的帧进入单槽「待处理位」，新帧覆盖旧帧（丢弃过时中间帧）。
/// 处理闭包内部可以 `await`（如后台解码），期间不会有第二帧并发进入账本 / 历史队列写入。
@MainActor
final class SerialLatestFrameGate<Frame> {
    private(set) var isProcessing = false
    private(set) var processedCount = 0
    private(set) var droppedStaleCount = 0
    private(set) var maxConcurrentObserved = 0
    private var pending: Frame?
    private var inFlight = 0

    init() {}

    var hasPendingFrame: Bool { pending != nil }

    /// - Returns: `true` 表示本次调用亲自处理了（至少）这一帧；`false` 表示已并入待处理位，由在途调用顺序处理。
    @discardableResult
    func submit(_ frame: Frame, process: (Frame) async -> Void) async -> Bool {
        if isProcessing {
            if pending != nil {
                droppedStaleCount += 1
            }
            pending = frame
            return false
        }
        isProcessing = true
        var next: Frame? = frame
        while let current = next {
            inFlight += 1
            maxConcurrentObserved = max(maxConcurrentObserved, inFlight)
            await process(current)
            inFlight -= 1
            processedCount += 1
            next = pending
            pending = nil
        }
        isProcessing = false
        return true
    }
}
