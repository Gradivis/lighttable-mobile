//
//  Theme.swift
//  DesignKit
//
//  True neutral greys only: colour comes from the backdrop blurred through the glass, never from the chrome.
//  Medium corners for cards, panels, rows and fields; anything meant to be round is a real Circle or Capsule.
//  One sans-serif (SF Pro), no dot-matrix.
//

import SwiftUI

public enum Theme {
    /// Dark to light. `white` is the Color(white:) level, so every step is a true grey.
    public enum Grey: Int, CaseIterable, Sendable {
        case g0, g1, g2, g3, g4, g5, g6, g7, g8, g9

        public var white: Double {
            switch self {
            case .g0: 0.04
            case .g1: 0.08
            case .g2: 0.12
            case .g3: 0.18
            case .g4: 0.28
            case .g5: 0.42
            case .g6: 0.58
            case .g7: 0.74
            case .g8: 0.88
            case .g9: 0.96
            }
        }

        public var color: Color { Color(white: white) }
    }

    /// Text on glass, as white at falling opacity so it takes the tint of whatever is behind.
    public enum Ink {
        public static let primary = Color.white.opacity(0.94)
        public static let secondary = Color.white.opacity(0.72)
        public static let tertiary = Color.white.opacity(0.42)
        public static let disabled = Color.white.opacity(0.26)
    }

    public enum Radius {
        /// Editor chrome (tool strip, chips, sliders): square-ish, a serious tool.
        public static let tool: CGFloat = 4
        public static let small: CGFloat = 8
        public static let field: CGFloat = 12
        public static let row: CGFloat = 14
        public static let card: CGFloat = 18
        public static let panel: CGFloat = 24
    }

    public enum Space {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let s: CGFloat = 12
        public static let m: CGFloat = 16
        public static let l: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
    }

    /// Photo grids: a thin gutter so the pictures use the screen width.
    public enum Grid {
        public static let spacing: CGFloat = 2
        public static let inset: CGFloat = 2
    }

    public enum TypeSize {
        public static let caption: CGFloat = 12
        public static let label: CGFloat = 13
        public static let tab: CGFloat = 15
        public static let body: CGFloat = 15
        public static let headline: CGFloat = 17
        public static let title: CGFloat = 22
        public static let display: CGFloat = 34
    }

    public enum Typeface {
        public static let display = Font.system(size: TypeSize.display, weight: .semibold)
        public static let title = Font.system(size: TypeSize.title, weight: .semibold)
        public static let headline = Font.system(size: TypeSize.headline, weight: .semibold)
        public static let body = Font.system(size: TypeSize.body)
        public static let label = Font.system(size: TypeSize.label, weight: .medium)
        public static let tab = Font.system(size: TypeSize.tab, weight: .semibold)
        public static let caption = Font.system(size: TypeSize.caption)
        /// Small tracked capitals over a group; callers pass text already uppercased and add `.tracking(1.2)`.
        public static let eyebrow = Font.system(size: TypeSize.caption, weight: .semibold)
        /// Figures that should line up (times, counts), still SF Pro.
        public static let figures = Font.system(size: TypeSize.label, weight: .medium).monospacedDigit()
    }

    /// The glass edge and the scrim that keeps text readable over a bright backdrop.
    public enum Glass {
        public static let hairline = Color.white.opacity(0.16)
        public static let hairlineWidth: CGFloat = 0.5
        /// Separators inside a panel, fainter than the glass edge.
        public static let divider = Color.white.opacity(0.10)
        /// Under round buttons that sit over the photo, so they stay dark glass on a bright picture.
        public static let darkFill = Color.black.opacity(0.36)
        /// The active tool's filled highlight.
        public static let activeFill = Grey.g4.color.opacity(0.85)
        public static let opaqueFill = Grey.g2.color
        /// How far the glass is smoked towards black, so it stays neutral over a coloured backdrop.
        public static let tint = 0.18
        public static let scrim = Color.black.opacity(0.48)
        /// A user photo is usually brighter than a preset, so it gets a heavier scrim.
        public static let imageScrim = Color.black.opacity(0.62)
    }

    /// The app background when nothing is set (forced dark).
    public static let background = Grey.g0.color
}
