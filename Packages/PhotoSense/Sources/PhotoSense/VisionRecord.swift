//
//  VisionRecord.swift
//  PhotoSense
//
//  The `vision` object of a photo's entry in `analysis.json` (plan section 4). Every field is optional, so a pass that
//  runs only some requests writes only those. Keys this version does not know are kept and written back, so an older
//  app never drops what a newer one wrote. Feature prints are not here: they live in a rebuildable cache.
//

import CoreGraphics
import Foundation

public struct VisionRecord: Codable, Equatable, Sendable {
    /// Bumped when a request or its settings change, so a later run redoes only stale records.
    public static let currentVersion = 1
    /// Recognised text is cut to this many characters.
    public static let textLimit = 500

    public var visionVersion: Int
    public var labels: [String]?
    public var people: Int?
    public var faces: [Face]?
    /// Variance of the Laplacian of the luminance, pixels 0...1 (`Sharpness`). Higher is sharper.
    public var sharpness: Double?
    public var attention: [Box]?
    public var objectness: [Box]?
    public var aesthetics: Aesthetics?
    public var text: String?
    public var horizon: Horizon?
    /// Keys written by a newer version, kept as they were.
    public var unknown: [String: JSONValue]

    public init(visionVersion: Int = VisionRecord.currentVersion, labels: [String]? = nil, people: Int? = nil, faces: [Face]? = nil,
                sharpness: Double? = nil, attention: [Box]? = nil, objectness: [Box]? = nil, aesthetics: Aesthetics? = nil,
                text: String? = nil, horizon: Horizon? = nil, unknown: [String: JSONValue] = [:]) {
        self.visionVersion = visionVersion
        self.labels = labels
        self.people = people
        self.faces = faces
        self.sharpness = sharpness
        self.attention = attention
        self.objectness = objectness
        self.aesthetics = aesthetics
        self.text = text
        self.horizon = horizon
        self.unknown = unknown
    }

    /// A rectangle in Vision's normalised coordinates: 0...1, origin at the lower left.
    public struct Box: Codable, Equatable, Sendable {
        public var x, y, width, height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    /// A face found, never recognised: where it is, Vision's capture quality (0...1) and, from the landmarks, how open the
    /// eyes look (height over width of the eye outline, both eyes averaged; our heuristic, so a hint only).
    public struct Face: Codable, Equatable, Sendable {
        public var box: Box
        public var quality: Float?
        public var eyes: Double?

        public init(box: Box, quality: Float? = nil, eyes: Double? = nil) {
            self.box = box
            self.quality = quality
            self.eyes = eyes
        }
    }

    /// Apple's generic taste, -1...1, and whether it calls the frame "utility" (not memorable). An aid, never a pick.
    public struct Aesthetics: Codable, Equatable, Sendable {
        public var overallScore: Float
        public var isUtility: Bool

        public init(overallScore: Float, isUtility: Bool) {
            self.overallScore = overallScore
            self.isUtility = isUtility
        }
    }

    public struct Horizon: Codable, Equatable, Sendable {
        public var degrees: Double
        public var confidence: Float

        public init(degrees: Double, confidence: Float) {
            self.degrees = degrees
            self.confidence = confidence
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case visionVersion, labels, people, faces, sharpness, attention, objectness, aesthetics, text, horizon
    }

    public init(from decoder: any Decoder) throws {
        let known = try decoder.container(keyedBy: CodingKeys.self)
        visionVersion = try known.decodeIfPresent(Int.self, forKey: .visionVersion) ?? 0
        labels = try known.decodeIfPresent([String].self, forKey: .labels)
        people = try known.decodeIfPresent(Int.self, forKey: .people)
        faces = try known.decodeIfPresent([Face].self, forKey: .faces)
        sharpness = try known.decodeIfPresent(Double.self, forKey: .sharpness)
        attention = try known.decodeIfPresent([Box].self, forKey: .attention)
        objectness = try known.decodeIfPresent([Box].self, forKey: .objectness)
        aesthetics = try known.decodeIfPresent(Aesthetics.self, forKey: .aesthetics)
        text = try known.decodeIfPresent(String.self, forKey: .text)
        horizon = try known.decodeIfPresent(Horizon.self, forKey: .horizon)
        let all = try decoder.container(keyedBy: AnyKey.self)
        let knownNames = Set(CodingKeys.allCases.map(\.stringValue))
        unknown = [:]
        for key in all.allKeys where !knownNames.contains(key.stringValue) {
            unknown[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var all = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in unknown { try all.encode(value, forKey: AnyKey(key)) }
        var known = encoder.container(keyedBy: CodingKeys.self)
        try known.encode(visionVersion, forKey: .visionVersion)
        try known.encodeIfPresent(labels, forKey: .labels)
        try known.encodeIfPresent(people, forKey: .people)
        try known.encodeIfPresent(faces, forKey: .faces)
        try known.encodeIfPresent(sharpness, forKey: .sharpness)
        try known.encodeIfPresent(attention, forKey: .attention)
        try known.encodeIfPresent(objectness, forKey: .objectness)
        try known.encodeIfPresent(aesthetics, forKey: .aesthetics)
        try known.encodeIfPresent(text, forKey: .text)
        try known.encodeIfPresent(horizon, forKey: .horizon)
    }
}

private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Any JSON value, kept as it was read.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null }
        else if let value = try? single.decode(Bool.self) { self = .bool(value) }
        else if let value = try? single.decode(Double.self) { self = .number(value) }
        else if let value = try? single.decode(String.self) { self = .string(value) }
        else if let value = try? single.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try single.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .null: try single.encodeNil()
        case .bool(let value): try single.encode(value)
        case .number(let value): try single.encode(value)
        case .string(let value): try single.encode(value)
        case .array(let value): try single.encode(value)
        case .object(let value): try single.encode(value)
        }
    }
}
