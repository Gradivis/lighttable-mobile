//
//  Haptics.swift
//  DesignKit
//

import SwiftUI

/// Lightweight wrapper around the system haptic feedback generators so taps and key actions get a consistent
/// tactile response. UIKit usage is confined here behind an iOS check.
public enum Haptics {
    public enum Impact {
        case light, medium, heavy, soft, rigid
    }

    public enum Notification {
        case success, warning, error
    }

    /// Plays an impact haptic. No-op on platforms without UIKit haptics.
    public static func impact(_ style: Impact = .light) {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: style.uiStyle).impactOccurred()
        #endif
    }

    /// Plays a semantic notification haptic. No-op on platforms without UIKit haptics.
    public static func notify(_ type: Notification) {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(type.uiType)
        #endif
    }
}

#if os(iOS)
private extension Haptics.Impact {
    var uiStyle: UIImpactFeedbackGenerator.FeedbackStyle {
        switch self {
        case .light: .light
        case .medium: .medium
        case .heavy: .heavy
        case .soft: .soft
        case .rigid: .rigid
        }
    }
}

private extension Haptics.Notification {
    var uiType: UINotificationFeedbackGenerator.FeedbackType {
        switch self {
        case .success: .success
        case .warning: .warning
        case .error: .error
        }
    }
}
#endif
