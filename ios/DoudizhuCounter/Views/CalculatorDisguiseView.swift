//
// CalculatorDisguiseView.swift
// DoudizhuCounter (Alpha v0.9.5 - Native-look iOS dark calculator camouflage shell)
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

struct CalculatorDisguiseView: View {
    @ObservedObject var calculator: CalculatorEngine

    private enum KeyKind: Identifiable {
        case clear
        case toggleSign
        case percent
        case digit(Int)
        case decimal
        case op(CalculatorBinaryOperator)
        case equals

        var id: String {
            switch self {
            case .clear: return "clear"
            case .toggleSign: return "sign"
            case .percent: return "percent"
            case .digit(let n): return "d_\(n)"
            case .decimal: return "dot"
            case .op(let o): return "op_\(o.rawValue)"
            case .equals: return "eq"
            }
        }
    }

    private let functionBg = Color(red: 0.647, green: 0.647, blue: 0.647)
    private let digitBg = Color(red: 0.200, green: 0.200, blue: 0.200)
    private let operatorBg = Color(red: 1.000, green: 0.624, blue: 0.039)

    private let rows: [[KeyKind]] = [
        [.clear, .toggleSign, .percent, .op(.divide)],
        [.digit(7), .digit(8), .digit(9), .op(.multiply)],
        [.digit(4), .digit(5), .digit(6), .op(.subtract)],
        [.digit(1), .digit(2), .digit(3), .op(.add)],
        [.digit(0), .decimal, .equals],
    ]

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let spacing: CGFloat = isLandscape ? 8 : 12
            let horizontalPad: CGFloat = isLandscape ? max(24, (geo.size.width - geo.size.height * 1.15) * 0.5) : 14
            let availableWidth = max(240, geo.size.width - horizontalPad * 2)
            let maxButtonByWidth = (availableWidth - spacing * 3) / 4
            let maxButtonByHeight = isLandscape
                ? max(36, (geo.size.height - 96 - spacing * 4) / 5)
                : maxButtonByWidth
            let buttonSize = min(maxButtonByWidth, maxButtonByHeight)
            let displayFontSize = isLandscape ? min(56, buttonSize * 1.1) : min(86, buttonSize * 0.96)

            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: spacing) {
                    Spacer(minLength: 4)

                    HStack {
                        Spacer()
                        Text(calculator.displayText)
                            .font(.system(size: displayFontSize, weight: .light))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.42)
                            .padding(.horizontal, 12)
                    }
                    .padding(.bottom, isLandscape ? 2 : 8)

                    ForEach(0..<rows.count, id: \.self) { rIdx in
                        let row = rows[rIdx]
                        HStack(spacing: spacing) {
                            ForEach(row) { key in
                                keyButton(key, size: buttonSize, spacing: spacing)
                            }
                        }
                    }
                }
                .padding(.horizontal, horizontalPad)
                .padding(.bottom, isLandscape ? 12 : 24)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func keyButton(_ key: KeyKind, size: CGFloat, spacing: CGFloat) -> some View {
        let isZero = {
            if case .digit(0) = key { return true }
            return false
        }()
        let width = isZero ? (size * 2 + spacing) : size

        let isSelectedOp: Bool = {
            if case .op(let o) = key {
                return calculator.activeOperator == o
            }
            return false
        }()

        let background: Color = {
            switch key {
            case .clear, .toggleSign, .percent:
                return functionBg
            case .digit, .decimal:
                return digitBg
            case .op:
                return isSelectedOp ? .white : operatorBg
            case .equals:
                return operatorBg
            }
        }()

        let foreground: Color = {
            switch key {
            case .clear, .toggleSign, .percent:
                return .black
            case .digit, .decimal, .equals:
                return .white
            case .op:
                return isSelectedOp ? operatorBg : .white
            }
        }()

        let title: String = {
            switch key {
            case .clear: return calculator.clearButtonTitle
            case .toggleSign: return "⁺∕₋"
            case .percent: return "%"
            case .digit(let n): return "\(n)"
            case .decimal: return "."
            case .op(let o): return o.rawValue
            case .equals: return "="
            }
        }()

        let fontSize: CGFloat = {
            switch key {
            case .clear, .toggleSign, .percent: return size * 0.36
            case .op, .equals: return size * 0.44
            case .digit, .decimal: return size * 0.41
            }
        }()

        Button {
            let impact = UIImpactFeedbackGenerator(style: .light)
            impact.impactOccurred()
            switch key {
            case .clear:
                calculator.clearAll()
            case .toggleSign:
                calculator.toggleSign()
            case .percent:
                calculator.applyPercent()
            case .digit(let n):
                calculator.inputDigit(n)
            case .decimal:
                calculator.inputDecimalPoint()
            case .op(let o):
                calculator.selectOperator(o)
            case .equals:
                _ = calculator.pressEquals()
            }
        } label: {
            ZStack(alignment: isZero ? .leading : .center) {
                Capsule()
                    .fill(background)
                Text(title)
                    .font(.system(size: fontSize, weight: .regular))
                    .foregroundStyle(foreground)
                    .padding(.leading, isZero ? size * 0.36 : 0)
            }
            .frame(width: width, height: size)
        }
        .buttonStyle(.plain)
    }
}
#endif
