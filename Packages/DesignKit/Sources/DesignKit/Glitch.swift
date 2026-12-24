//
//  Glitch.swift
//  DesignKit
//
//  The RGB split accent: for transitions and brief alerts. Never on body text, and always off under Reduce Motion.
//  One amount curve (`GlitchCurve`) is shared app-wide. The shader lives in this package's bundle (`Glitch.metal`).
//

import SwiftUI

public enum GlitchCurve {
    /// The standard pulse length.
    public static let duration: Double = 0.45
    /// The standard peak smear, in points.
    public static let peak: CGFloat = 14

    /// 0 at rest, a fast attack to 1 at 12 %, then a decay with one small after-blip. `progress` is 0...1.
    public static func value(at progress: Double) -> Double {
        guard progress > 0, progress < 1 else { return 0 }
        if progress < 0.12 { return sin(progress / 0.12 * .pi / 2) }
        let decay = pow(1 - (progress - 0.12) / 0.88, 2.2)
        let blip = 0.35 * exp(-pow((progress - 0.45) / 0.04, 2))
        return min(1, decay + blip)
    }

    /// An action's pulse (a press, a tab or target switch).
    public static let action: CGFloat = 8
    /// The selected tab's occasional blip: barely there.
    public static let blip: CGFloat = 2.5
    /// Seconds between the selected tab's blips (a random point in this range each time).
    public static let blipEvery: ClosedRange<Double> = 6...11

    public static func amount(progress: Double, peak: CGFloat = peak, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : CGFloat(value(at: progress)) * peak
    }
}

extension View {
    /// A horizontal chromatic smear of `amount` points. Zero (or Reduce Motion) draws the view untouched.
    /// `still: true` keeps a split that never changes under Reduce Motion too: only for a fixed amount.
    public func rgbSplit(amount: CGFloat, still: Bool = false) -> some View {
        modifier(RGBSplit(amount: amount, still: still))
    }

    /// One glitch pulse along `GlitchCurve` each time `trigger` changes (a tab, a pane, a state, an alert).
    public func glitchPulse(trigger: some Equatable, peak: CGFloat = GlitchCurve.peak) -> some View {
        modifier(GlitchPulse(trigger: trigger, peak: peak))
    }
}

// MARK: Glitch on actions

/// A plain button whose label glitches once at `GlitchCurve.action` on each press (touch-down). Keep native glass
/// outside the label (put `.glassPanel` on the button, after the style), since glass inside a layer effect falls back
/// to the material. Off under Reduce Motion.
public struct GlitchButtonStyle: ButtonStyle {
    public var peak: CGFloat = GlitchCurve.action

    public init(peak: CGFloat = GlitchCurve.action) {
        self.peak = peak
    }

    public func makeBody(configuration: Configuration) -> some View {
        GlitchPressLabel(label: configuration.label, pressed: configuration.isPressed, peak: peak)
    }
}

extension ButtonStyle where Self == GlitchButtonStyle {
    /// `.buttonStyle(.glitch)`: plain, plus one glitch per press.
    public static var glitch: GlitchButtonStyle { GlitchButtonStyle() }
}

private struct GlitchPressLabel<Label: View>: View {
    let label: Label
    let pressed: Bool
    let peak: CGFloat
    @State private var presses = 0

    var body: some View {
        label
            .opacity(pressed ? 0.75 : 1)
            .glitchPulse(trigger: presses, peak: peak)
            .onChange(of: pressed) { _, now in if now { presses += 1 } }
            .sensoryFeedback(.impact(weight: .light), trigger: presses)
    }
}

/// A toolbar button whose icon glitches on each press. A custom ButtonStyle would drop the toolbar's own look,
/// so the pulse goes on the icon instead.
public struct GlitchToolbarButton: View {
    public let title: String
    public let systemImage: String
    public var help: String?
    public let action: () -> Void
    @State private var presses = 0

    public init(title: String, systemImage: String, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.help = help
        self.action = action
    }

    public var body: some View {
        Button {
            presses += 1
            action()
        } label: {
            Label { Text(title) } icon: { Image(systemName: systemImage).glitchPulse(trigger: presses, peak: GlitchCurve.action) }
        }
        .accessibilityHint(help ?? title)
    }
}

extension View {
    /// The selected tab's outline: a faint magenta edge one side and cyan the other (static, so it stays under Reduce
    /// Motion). Safe on glass: it's an overlay, not a layer effect.
    public func chromaticEdge(_ selected: Bool, in shape: some Shape) -> some View {
        overlay { if selected { ChromaticEdgeStroke(shape: shape, strength: ChromaticEdge.selected) } }
    }

    /// The same outline at rest, fainter than the selected tab's so selection still reads stronger.
    public func restingEdge(in shape: some Shape) -> some View {
        overlay { ChromaticEdgeStroke(shape: shape, strength: ChromaticEdge.resting) }
    }

    /// Glass that is a button: interactive glass with the resting outline. For round icon buttons (`Circle()`) and
    /// pills (`Capsule()`). Put it on the button after `.buttonStyle(.glitch)`, never inside the label.
    public func glassButton(in shape: some Shape) -> some View {
        glassPanel(in: shape, interactive: true).restingEdge(in: shape)
    }

    /// One of a row of choices (a switch, a filter chip): a glass button with the resting outline, and the selected
    /// outline once chosen. The glass stays in both states so a press's glitch isn't cut short.
    public func choiceGlass(_ selected: Bool, in shape: some Shape) -> some View {
        glassPanel(in: shape, interactive: true)
            .overlay { ChromaticEdgeStroke(shape: shape, strength: selected ? ChromaticEdge.selected : ChromaticEdge.resting) }
    }

    /// The outline flares and fades once each time `trigger` changes. Nothing at rest; nothing under Reduce Motion.
    public func chromaticFlash(trigger: some Equatable, in shape: some Shape) -> some View {
        modifier(ChromaticFlash(trigger: trigger, shape: shape))
    }

    /// While `selected`, a tiny glitch blip every 6 to 11 s (none under Reduce Motion). For the selected tab's icon,
    /// never for text or anything holding glass.
    public func selectedBlip(_ selected: Bool) -> some View {
        modifier(SelectedBlip(selected: selected))
    }
}

public enum ChromaticEdge {
    public static let magenta = Color(red: 1, green: 0.165, blue: 0.427)   // #ff2a6d
    public static let cyan = Color(red: 0.02, green: 0.851, blue: 0.91)      // #05d9e8

    public struct Strength: Equatable, Sendable {
        /// Each edge's opacity.
        public var opacity: Double
        /// How far each edge sits off centre, in points (magenta left, cyan right).
        public var offset: CGFloat
        public var lineWidth: CGFloat

        public init(opacity: Double, offset: CGFloat, lineWidth: CGFloat) {
            self.opacity = opacity
            self.offset = offset
            self.lineWidth = lineWidth
        }
    }

    /// The selected tab.
    public static let selected = Strength(opacity: 0.6, offset: 0.75, lineWidth: 1)
    /// Every glass button at rest: about half the selected tab's.
    public static let resting = Strength(opacity: 0.3, offset: 0.5, lineWidth: 0.75)
    /// A flash at its peak: brighter than selected, the edges further apart.
    public static let flash = Strength(opacity: 0.8, offset: 1.25, lineWidth: 1)
    /// How far apart the edges have drifted by the time a flash has faded.
    public static let flashDrift: CGFloat = 2.5
    /// Rise and fade of one flash, in seconds.
    public static let flashRise = 0.12
    public static let flashDuration = 0.8
}

private struct ChromaticEdgeStroke<S: Shape>: View {
    let shape: S
    let strength: ChromaticEdge.Strength
    /// The flash adds its edges so they read where they overlap; the static outlines don't.
    var additive = false
    @AppStorage(Appearance.accentKey, store: BackdropSettings.current.defaults) private var accent = AccentChoice.rgb.rawValue

    var body: some View {
        let choice = AccentChoice(stored: accent)
        ZStack {
            shape.stroke(choice.left.opacity(strength.opacity), lineWidth: strength.lineWidth).offset(x: -strength.offset)
            shape.stroke(choice.right.opacity(strength.opacity), lineWidth: strength.lineWidth).offset(x: strength.offset)
                .blendMode(additive ? .plusLighter : .normal)
        }
        .allowsHitTesting(false)
    }
}

private struct ChromaticFlash<T: Equatable, S: Shape>: ViewModifier {
    let trigger: T
    let shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Appearance.glitchKey, store: BackdropSettings.current.defaults) private var glitchOn = true

    func body(content: Content) -> some View {
        content.overlay {
            if !reduceMotion && glitchOn {
                Color.clear.keyframeAnimator(initialValue: 0.0, trigger: trigger) { _, level in
                    if level > 0.01 {
                        ChromaticEdgeStroke(shape: shape, strength: .init(
                            opacity: ChromaticEdge.flash.opacity * level,
                            offset: ChromaticEdge.flash.offset + (ChromaticEdge.flashDrift - ChromaticEdge.flash.offset) * (1 - level),
                            lineWidth: ChromaticEdge.flash.lineWidth), additive: true)
                    }
                } keyframes: { _ in
                    LinearKeyframe(1.0, duration: ChromaticEdge.flashRise)
                    CubicKeyframe(0.0, duration: ChromaticEdge.flashDuration - ChromaticEdge.flashRise)
                }
                // The drifting edges stay inside the item's own shape, never past its rounded corners.
                .clipShape(shape)
                .allowsHitTesting(false)
            }
        }
    }
}

/// Where a row sits in a rounded card or list group, so a press effect on it follows the card's corners.
public enum RowPosition: Equatable, Sendable {
    case only, first, middle, last

    public static func at(_ index: Int, of count: Int) -> RowPosition {
        if count <= 1 { return .only }
        if index == 0 { return .first }
        return index == count - 1 ? .last : .middle
    }

    public func radii(_ radius: CGFloat) -> RectangleCornerRadii {
        let top: CGFloat = self == .only || self == .first ? radius : 0
        let bottom: CGFloat = self == .only || self == .last ? radius : 0
        return RectangleCornerRadii(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top)
    }

    public func shape(cornerRadius: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(cornerRadii: radii(cornerRadius), style: .continuous)
    }
}

private struct SelectedBlip: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @State private var blips = 0

    func body(content: Content) -> some View {
        let live = selected && !reduceMotion && appearsActive
        content
            .glitchPulse(trigger: blips, peak: GlitchCurve.blip)
            .task(id: live) {
                guard live else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(Double.random(in: GlitchCurve.blipEvery))) } catch { return }
                    blips += 1
                }
            }
    }
}

private struct RGBSplit: ViewModifier {
    let amount: CGFloat
    var still = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Appearance.glitchKey, store: BackdropSettings.current.defaults) private var glitchOn = true

    func body(content: Content) -> some View {
        let shown = (reduceMotion && !still) || !glitchOn ? 0 : amount
        content
            .environment(\.insideRGBSplit, true)
            .layerEffect(ShaderLibrary.bundle(.module).rgbSplit(.float(Float(shown))),
                         maxSampleOffset: CGSize(width: abs(shown), height: 0),
                         isEnabled: abs(shown) > 0.05)
    }
}

extension EnvironmentValues {
    /// Native glass draws nothing inside a layer effect (iOS 26, even with the effect disabled),
    /// so `.glassPanel()` falls back to the material inside `.rgbSplit` / `.glitchPulse`.
    @Entry var insideRGBSplit = false
}

private struct GlitchPulse<T: Equatable>: ViewModifier {
    let trigger: T
    let peak: CGFloat

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, progress in
            view.modifier(RGBSplit(amount: CGFloat(GlitchCurve.value(at: progress)) * peak))
        } keyframes: { _ in
            MoveKeyframe(0.0)
            LinearKeyframe(1.0, duration: GlitchCurve.duration)
        }
    }
}
