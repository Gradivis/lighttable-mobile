//
//  Glass.swift
//  DesignKit
//
//  `.glassPanel()`: native Liquid Glass (floor is iOS 26), a material plus hairline only where native glass
//  cannot draw (ImageRenderer snapshots), and an opaque grey panel under Reduce Transparency.
//

import SwiftUI

public enum GlassRendering: Equatable, Sendable {
    case native, material, opaque

    public static func resolve(reduceTransparency: Bool, nativeGlass: Bool) -> GlassRendering {
        if reduceTransparency { return .opaque }
        return nativeGlass ? .native : .material
    }

    /// Snapshot runs only: ImageRenderer cannot draw native glass (or anything inside it), so they turn it off.
    nonisolated(unsafe) public static var nativeAllowed = true

    public static var systemHasNativeGlass: Bool {
        nativeAllowed
    }
}

extension View {
    /// A neutral glass panel with the medium card radius.
    public func glassPanel(cornerRadius: CGFloat = Theme.Radius.card, interactive: Bool = false) -> some View {
        glassPanel(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive)
    }

    /// The same glass in any shape: `Circle()` for round buttons, `Capsule()` for the selected tab pill.
    public func glassPanel(in shape: some Shape, interactive: Bool = false) -> some View {
        modifier(GlassPanel(shape: shape, interactive: interactive))
    }
}

private struct GlassPanel<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.insideRGBSplit) private var insideRGBSplit
    @AppStorage(Appearance.greyKey, store: BackdropSettings.current.defaults) private var greyStep = 0

    func body(content: Content) -> some View {
        let smoke = Appearance.smoke(step: greyStep)
        switch GlassRendering.resolve(reduceTransparency: reduceTransparency, nativeGlass: GlassRendering.systemHasNativeGlass && !insideRGBSplit) {
        case .native:
            // Tinted towards black so it stays neutral smoked glass over a coloured backdrop.
            content.glassEffect(interactive ? .regular.tint(.black.opacity(smoke)).interactive() : .regular.tint(.black.opacity(smoke)), in: shape)
        case .material:
            content
                .background(.ultraThinMaterial, in: shape)
                .background(Color.black.opacity(smoke), in: shape)
                .overlay(shape.stroke(Theme.Glass.hairline, lineWidth: Theme.Glass.hairlineWidth))
        case .opaque:
            content
                .background(Appearance.opaqueFill(step: greyStep), in: shape)
                .overlay(shape.stroke(Theme.Glass.hairline, lineWidth: Theme.Glass.hairlineWidth))
        }
    }
}
