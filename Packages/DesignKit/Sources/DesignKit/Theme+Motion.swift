//
//  Theme+Motion.swift
//  DesignKit
//
//  Touch feel and status colours. 
//

import SwiftUI

extension Theme {
    /// One spring for a change his finger made (expand, collapse, select), one fade for what changes by itself.
    public enum Motion {
        public static let snapResponse = 0.3
        public static let snapDamping = 0.85
        public static let snap = Animation.spring(response: snapResponse, dampingFraction: snapDamping)
        public static let fade = Animation.easeOut(duration: 0.2)
    }

    public enum Status {
        public static let good = Color(red: 0.35, green: 0.8, blue: 0.5)
        public static let warning = Color(red: 0.96, green: 0.68, blue: 0.28)
        public static let error = Color(red: 1, green: 0.45, blue: 0.4)
        /// A readable grey for a status with no colour.
        public static let neutral = Color(white: 0.62)
    }
}
