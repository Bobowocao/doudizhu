//
// CalculatorDisguiseEngine.swift
// DoudizhuCounterCore (Alpha v0.9.5 - Native calculator disguise arithmetic, custom 4-8 digit passcode unlock & zero-interrupt relock)
//
import Combine
import Foundation

enum CalculatorBinaryOperator: String, Equatable, Codable, Sendable {
    case add = "+"
    case subtract = "−"
    case multiply = "×"
    case divide = "÷"
}

enum CalculatorDisguisePreferencesStore {
    static let passcodeKey = "calculator.disguise.passcode.v1"
    static let autoLockKey = "calculator.disguise.autolock.v1"
    static let defaultPasscode = "8888"
    static let defaultAutoLockOnBackground = true

    static func isValidPasscode(_ candidate: String) -> Bool {
        (4...8).contains(candidate.count) && candidate.allSatisfy(\.isASCII) && candidate.allSatisfy(\.isNumber)
    }

    static func loadPasscode(from defaults: UserDefaults = .standard) -> String {
        guard let stored = defaults.string(forKey: passcodeKey), isValidPasscode(stored) else {
            return defaultPasscode
        }
        return stored
    }

    @discardableResult
    static func savePasscode(_ passcode: String, to defaults: UserDefaults = .standard) -> Bool {
        guard isValidPasscode(passcode) else { return false }
        defaults.set(passcode, forKey: passcodeKey)
        return true
    }

    static func loadAutoLockOnBackground(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: autoLockKey) == nil {
            return defaultAutoLockOnBackground
        }
        return defaults.bool(forKey: autoLockKey)
    }

    @discardableResult
    static func saveAutoLockOnBackground(_ enabled: Bool, to defaults: UserDefaults = .standard) -> Bool {
        defaults.set(enabled, forKey: autoLockKey)
        return enabled
    }
}

@MainActor
final class CalculatorEngine: ObservableObject {
    @Published private(set) var displayText: String = "0"
    @Published private(set) var isUnlocked: Bool = false
    @Published private(set) var activeOperator: CalculatorBinaryOperator? = nil
    @Published private(set) var autoLockOnBackground: Bool
    @Published private(set) var currentPasscode: String

    private let defaults: UserDefaults
    private var accumulator: Double? = nil
    private var pendingOperator: CalculatorBinaryOperator? = nil
    private var isTypingNewOperand: Bool = true
    private var rawTypedBuffer: String = "0"
    private var lastOperandForRepeatEquals: Double? = nil
    private var lastOperatorForRepeatEquals: CalculatorBinaryOperator? = nil
    private var hasEnteredErrorState: Bool = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.currentPasscode = CalculatorDisguisePreferencesStore.loadPasscode(from: defaults)
        self.autoLockOnBackground = CalculatorDisguisePreferencesStore.loadAutoLockOnBackground(from: defaults)
        self.isUnlocked = false
        self.displayText = "0"
    }

    var clearButtonTitle: String {
        (displayText == "0" && accumulator == nil && pendingOperator == nil && !hasEnteredErrorState) ? "AC" : "C"
    }

    func inputDigit(_ digit: Int) {
        guard (0...9).contains(digit) else { return }
        if hasEnteredErrorState {
            clearAll()
        }
        let dStr = String(digit)
        if isTypingNewOperand {
            rawTypedBuffer = dStr
            displayText = dStr
            isTypingNewOperand = false
        } else if rawTypedBuffer == "0" {
            rawTypedBuffer = dStr
            displayText = dStr
        } else if rawTypedBuffer == "-0" {
            rawTypedBuffer = "-\(dStr)"
            displayText = rawTypedBuffer
        } else if rawTypedBuffer.count < 12 {
            rawTypedBuffer.append(dStr)
            displayText = rawTypedBuffer
        }
        activeOperator = nil
    }

    func inputDecimalPoint() {
        if hasEnteredErrorState {
            clearAll()
        }
        if isTypingNewOperand {
            rawTypedBuffer = "0."
            displayText = "0."
            isTypingNewOperand = false
        } else if !rawTypedBuffer.contains(".") {
            rawTypedBuffer.append(".")
            displayText = rawTypedBuffer
        }
        activeOperator = nil
    }

    func clearAll() {
        displayText = "0"
        rawTypedBuffer = "0"
        accumulator = nil
        pendingOperator = nil
        activeOperator = nil
        isTypingNewOperand = true
        lastOperandForRepeatEquals = nil
        lastOperatorForRepeatEquals = nil
        hasEnteredErrorState = false
    }

    func toggleSign() {
        guard !hasEnteredErrorState else { return }
        if rawTypedBuffer.hasPrefix("-") {
            rawTypedBuffer.removeFirst()
        } else if rawTypedBuffer != "0" && rawTypedBuffer != "0." {
            rawTypedBuffer = "-\(rawTypedBuffer)"
        } else if let val = Double(displayText), val != 0 {
            rawTypedBuffer = Self.formatNumber(-val)
        }
        displayText = rawTypedBuffer
    }

    func applyPercent() {
        guard !hasEnteredErrorState, let val = Double(displayText) else { return }
        let res = val / 100.0
        rawTypedBuffer = Self.formatNumber(res)
        displayText = rawTypedBuffer
        isTypingNewOperand = true
    }

    func selectOperator(_ op: CalculatorBinaryOperator) {
        guard !hasEnteredErrorState else { return }
        let currentVal = Double(displayText) ?? 0
        if !isTypingNewOperand, let acc = accumulator, let existingOp = pendingOperator {
            if let nextVal = compute(acc, existingOp, currentVal) {
                accumulator = nextVal
                rawTypedBuffer = Self.formatNumber(nextVal)
                displayText = rawTypedBuffer
            } else {
                enterErrorState()
                return
            }
        } else {
            accumulator = currentVal
        }
        pendingOperator = op
        activeOperator = op
        isTypingNewOperand = true
        lastOperandForRepeatEquals = nil
        lastOperatorForRepeatEquals = nil
    }

    /// Evaluates arithmetic OR silently unlocks if the raw typed sequence matches the configured 4-8 digit passcode.
    @discardableResult
    func pressEquals() -> Bool {
        if !hasEnteredErrorState,
           pendingOperator == nil,
           accumulator == nil,
           !isTypingNewOperand,
           !rawTypedBuffer.contains("."),
           rawTypedBuffer == currentPasscode {
            unlockAndResetCalculatorScreen()
            return true
        }

        if hasEnteredErrorState {
            clearAll()
            return false
        }

        let currentVal = Double(displayText) ?? 0
        if let op = pendingOperator, let acc = accumulator {
            guard let result = compute(acc, op, currentVal) else {
                enterErrorState()
                return false
            }
            lastOperandForRepeatEquals = currentVal
            lastOperatorForRepeatEquals = op
            accumulator = nil
            pendingOperator = nil
            activeOperator = nil
            rawTypedBuffer = Self.formatNumber(result)
            displayText = rawTypedBuffer
            isTypingNewOperand = true
            return false
        }

        if let repeatOp = lastOperatorForRepeatEquals, let repeatVal = lastOperandForRepeatEquals {
            guard let result = compute(currentVal, repeatOp, repeatVal) else {
                enterErrorState()
                return false
            }
            rawTypedBuffer = Self.formatNumber(result)
            displayText = rawTypedBuffer
            isTypingNewOperand = true
        }
        return false
    }

    func lockImmediately() {
        isUnlocked = false
        clearAll()
    }

    func setAutoLockOnBackground(_ enabled: Bool) {
        autoLockOnBackground = CalculatorDisguisePreferencesStore.saveAutoLockOnBackground(enabled, to: defaults)
    }

    func handleAppDidEnterBackground() {
        if autoLockOnBackground {
            lockImmediately()
        }
    }

    @discardableResult
    func updatePasscode(_ newPasscode: String) -> Bool {
        guard CalculatorDisguisePreferencesStore.savePasscode(newPasscode, to: defaults) else {
            return false
        }
        currentPasscode = newPasscode
        return true
    }

    private func unlockAndResetCalculatorScreen() {
        clearAll()
        isUnlocked = true
    }

    private func enterErrorState() {
        hasEnteredErrorState = true
        displayText = "错误"
        rawTypedBuffer = "0"
        accumulator = nil
        pendingOperator = nil
        activeOperator = nil
        isTypingNewOperand = true
    }

    private func compute(_ lhs: Double, _ op: CalculatorBinaryOperator, _ rhs: Double) -> Double? {
        switch op {
        case .add:
            return lhs + rhs
        case .subtract:
            return lhs - rhs
        case .multiply:
            return lhs * rhs
        case .divide:
            guard abs(rhs) > 1e-12 else { return nil }
            return lhs / rhs
        }
    }

    static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "错误" }
        let normalized = (abs(value) < 1e-12) ? 0.0 : value
        if abs(normalized - normalized.rounded()) < 1e-9 && abs(normalized) < 1e12 {
            return String(Int64(normalized.rounded()))
        }
        let formatted = String(format: "%.8f", normalized)
        var trimmed = formatted
        while trimmed.contains(".") && trimmed.hasSuffix("0") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        return trimmed
    }
}
