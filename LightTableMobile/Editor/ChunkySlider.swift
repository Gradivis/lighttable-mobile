import DesignKit
import SwiftUI

/// One adjust row: label left, thin track with a chunky rounded-rect thumb, monospaced value right (tap it to reset;
/// a double tap on the track resets too).
/// The thumb glitches while dragged and the phone ticks as the value passes the control's neutral point.
struct ChunkySlider: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let neutral: Double
    /// A colour ramp for the track (Temperature, Tint); nil draws a fill from the neutral point.
    let gradient: [Color]?
    let valueText: String
    let onChange: (Double) -> Void
    let onRelease: () -> Void
    let onReset: () -> Void

    @State private var dragStart: Double?

    private static let thumb = CGSize(width: 22, height: 16)
    private static let trackHeight: CGFloat = 3

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text(label).font(Theme.Typeface.label).frame(width: 92, alignment: .leading)
            GeometryReader { geo in track(width: geo.size.width) }
            Button(action: onReset) {
                Text(valueText).font(Theme.Typeface.figures).foregroundStyle(Theme.Ink.secondary)
                    .frame(width: 48, alignment: .trailing).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityHint("Double tap the value to reset")
        .accessibilityAdjustableAction { direction in
            let delta = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: onChange(Self.snapped(value + delta, range: range, step: step))
            case .decrement: onChange(Self.snapped(value - delta, range: range, step: step))
            @unknown default: return
            }
            onRelease()
        }
        .accessibilityAction(named: "Reset", onReset)
    }

    private func track(width: CGFloat) -> some View {
        let usable = max(width - Self.thumb.width, 1)
        let x = Self.fraction(of: value, in: range) * usable
        let neutralX = Self.fraction(of: neutral, in: range) * usable
        let bar = RoundedRectangle(cornerRadius: Self.trackHeight / 2)
        return ZStack(alignment: .leading) {
            if let gradient {
                bar.fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(height: Self.trackHeight).padding(.horizontal, Self.thumb.width / 2)
            } else {
                bar.fill(Theme.Grey.g3.color).frame(height: Self.trackHeight).padding(.horizontal, Self.thumb.width / 2)
                bar.fill(Theme.Ink.secondary)
                    .frame(width: abs(x - neutralX), height: Self.trackHeight)
                    .offset(x: min(x, neutralX) + Self.thumb.width / 2)
            }
            RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous)
                .fill(Theme.Grey.g7.color)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tool, style: .continuous)
                    .stroke(Theme.Glass.hairline, lineWidth: Theme.Glass.hairlineWidth))
                .frame(width: Self.thumb.width, height: Self.thumb.height)
                .rgbSplit(amount: dragStart == nil ? 0 : GlitchCurve.blip)
                .offset(x: x)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onReset)
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { drag in
                let start = dragStart ?? value
                if dragStart == nil { dragStart = value }
                let span = range.upperBound - range.lowerBound
                let next = Self.snapped(start + Double(drag.translation.width / usable) * span, range: range, step: step)
                guard next != value else { return }
                if Self.reachesNeutral(from: value, to: next, neutral: neutral) { Haptics.impact(.light) }
                onChange(next)
            }
            .onEnded { _ in
                dragStart = nil
                onRelease()
            })
    }

    static func fraction(of value: Double, in range: ClosedRange<Double>) -> CGFloat {
        CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    static func snapped(_ value: Double, range: ClosedRange<Double>, step: Double) -> Double {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return (clamped / step).rounded() * step
    }

    /// True when a move lands on or passes over the neutral point (not when it leaves it).
    static func reachesNeutral(from old: Double, to new: Double, neutral: Double) -> Bool {
        guard old != neutral else { return false }
        return new == neutral || (old < neutral) != (new < neutral)
    }
}
