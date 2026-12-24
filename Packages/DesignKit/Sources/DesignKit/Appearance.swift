//
//  Appearance.swift
//  DesignKit
//
//  The user's appearance choices, kept in UserDefaults (read with @AppStorage, so views follow a change at once).
//  Every default is exactly what the app looked like before these existed.
//

import SwiftUI

public enum Appearance {
    public static let accentKey = "design.accent"
    public static let glitchKey = "design.glitch"
    public static let greyKey = "design.grey"

    public static let steps = 0...2

    /// How much lighter the glass is: 0 is the original smoked glass.
    public static func smoke(step: Int) -> Double {
        Theme.Glass.tint * [1, 0.5, 0][min(max(step, 0), 2)]
    }

    /// The opaque panel (Reduce Transparency) one step lighter at a time; 0 is `Theme.Glass.opaqueFill`.
    public static func opaqueFill(step: Int) -> Color {
        Color(white: Theme.Grey.g2.white + 0.05 * Double(min(max(step, 0), 2)))
    }
}

/// The two edge colours of the chromatic outline; `.rgb` is the original magenta and cyan.
public enum AccentChoice: String, CaseIterable, Identifiable, Sendable {
    case rgb, ice, amber, mono

    public var id: String { rawValue }

    public init(stored: String) { self = Self(rawValue: stored) ?? .rgb }

    public var name: String {
        switch self {
        case .rgb: "RGB"
        case .ice: "Ice"
        case .amber: "Amber"
        case .mono: "Mono"
        }
    }

    public var left: Color {
        switch self {
        case .rgb: ChromaticEdge.magenta
        case .ice: Color(red: 0.36, green: 0.55, blue: 1)
        case .amber: Color(red: 1, green: 0.62, blue: 0.1)
        case .mono: Color(white: 0.9)
        }
    }

    public var right: Color {
        switch self {
        case .rgb: ChromaticEdge.cyan
        case .ice: Color(red: 0.02, green: 0.851, blue: 0.91)
        case .amber: Color(red: 1, green: 0.85, blue: 0.4)
        case .mono: Color(white: 0.6)
        }
    }
}
