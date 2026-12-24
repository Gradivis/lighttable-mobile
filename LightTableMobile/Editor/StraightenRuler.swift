import DesignKit
import LightTableKit
import Observation
import SwiftUI

/// One straighten drag on the ruler: `crop.straighten` for the newest angle only (one in flight, the rest coalesced), all
/// in one command gesture, so the whole drag is one undo step. The engine keeps the crop fitted inside the turned photo.
@MainActor
@Observable
final class StraightenDriver {
    private let session: any EditSessioning
    @ObservationIgnored private var gesture: CommandGesture?
    @ObservationIgnored private var pending: Double?
    @ObservationIgnored private var pump: Task<Void, Never>?
    /// The angle under the finger while dragging (the readout shows it before the engine has answered).
    private(set) var dragged: Double?

    init(session: any EditSessioning) { self.session = session }

    func move(to angle: Double) {
        if gesture == nil { gesture = session.beginCommandGesture() }
        dragged = angle
        pending = angle
        guard pump == nil, let open = gesture else { return }
        pump = Task { [weak self] in
            while let self, let next = self.pending {
                self.pending = nil
                do { try await self.session.straighten(to: next, in: open) } catch { self.pending = nil }
            }
            self?.pump = nil
        }
    }

    /// X while dragging: the angle before the drag comes back, no undo step; an answer still on its way is dropped.
    func cancel() {
        pending = nil
        dragged = nil
        guard let open = gesture else { return }
        gesture = nil
        session.cancelCommandGesture(open)
    }

    /// Release: the last angle is sent, then the gesture ends (the final render follows from the store).
    func end() async {
        while let running = pump { await running.value }
        dragged = nil
        guard let open = gesture else { return }
        gesture = nil
        session.endCommandGesture(open)
    }
}

/// A horizontal ruler from -45 to 45 degrees under a fixed centre mark: dragging slides the scale, 0.1 degree steps,
/// a tick of the haptics on crossing 0.
struct StraightenRuler: View {
    let angle: Double
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var start: Double?
    @State private var last: Double?

    static let pointsPerDegree: CGFloat = 8
    static let range = -45.0...45.0

    /// The angle a drag of `translation` points gives, from `start` (dragging right turns the scale towards negative).
    static func angle(from start: Double, translation: CGFloat) -> Double {
        let raw = start - Double(translation / pointsPerDegree)
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        return ((clamped * 10).rounded() / 10)
    }

    var body: some View {
        VStack(spacing: Theme.Space.xxs) {
            Text(Self.readout(angle)).font(Theme.Typeface.figures).foregroundStyle(Theme.Ink.primary)
                .accessibilityHidden(true)
            Canvas { context, size in
                let centre = size.width / 2
                var minor = Path(), major = Path()
                for degree in Int(Self.range.lowerBound)...Int(Self.range.upperBound) {
                    let x = centre + CGFloat(Double(degree) - angle) * Self.pointsPerDegree
                    guard x >= -1, x <= size.width + 1 else { continue }
                    let isMajor = degree % 5 == 0
                    let height: CGFloat = isMajor ? 14 : 7
                    let tick = Path { $0.move(to: CGPoint(x: x, y: size.height - height)); $0.addLine(to: CGPoint(x: x, y: size.height)) }
                    if isMajor { major.addPath(tick) } else { minor.addPath(tick) }
                    if degree % 15 == 0 {
                        context.draw(Text("\(degree)").font(.system(size: 9)).foregroundStyle(Theme.Ink.tertiary),
                                     at: CGPoint(x: x, y: size.height - 22))
                    }
                }
                context.stroke(minor, with: .color(Theme.Ink.tertiary), lineWidth: 1)
                context.stroke(major, with: .color(Theme.Ink.secondary), lineWidth: 1)
                let mark = Path { $0.move(to: CGPoint(x: centre, y: 4)); $0.addLine(to: CGPoint(x: centre, y: size.height)) }
                context.stroke(mark.offsetBy(dx: -1, dy: 0), with: .color(.red.opacity(0.6)), lineWidth: 1)
                context.stroke(mark.offsetBy(dx: 1, dy: 0), with: .color(.cyan.opacity(0.6)), lineWidth: 1)
                context.stroke(mark, with: .color(.white), lineWidth: 2)
            }
            .frame(height: 36)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    let from = start ?? angle
                    if start == nil { start = angle }
                    let next = Self.angle(from: from, translation: value.translation.width)
                    if ChunkySlider.reachesNeutral(from: last ?? angle, to: next, neutral: 0) { Haptics.impact(.light) }
                    guard next != last else { return }
                    last = next
                    onChange(next)
                }
                .onEnded { _ in
                    start = nil
                    last = nil
                    onEnd()
                })
            .onTapGesture(count: 2) { onChange(0); onEnd() }
        }
        .accessibilityElement()
        .accessibilityLabel("Straighten")
        .accessibilityValue(Self.readout(angle))
        .accessibilityAdjustableAction { direction in
            onChange(min(max(angle + (direction == .increment ? 0.1 : -0.1), Self.range.lowerBound), Self.range.upperBound))
            onEnd()
        }
    }

    static func readout(_ angle: Double) -> String {
        let shown = abs(angle) < 0.05 ? 0 : angle
        return String(format: "%.1f°", shown)
    }
}
