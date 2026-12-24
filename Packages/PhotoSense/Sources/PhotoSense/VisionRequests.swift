//
//  VisionRequests.swift
//  PhotoSense
//
//  One runner per Vision request the plan uses, each on an upright thumbnail (`PhotoLook.image`). All on-device. Faces are
//  found and scored, never recognised. Costs measured in V0: 4 to 8 ms each on
//  an M4 Pro, about 130 ms for accurate text.
//

import CoreGraphics
import Foundation
import Vision

public enum VisionRequests {
    /// Scene labels, likeliest first, as words: confidence 0.15 or more, the precision filter, top 12. As Analyse Finals
    /// has always read them.
    public static func labels(_ image: CGImage) async throws -> [String] {
        try await ClassifyImageRequest().perform(on: image)
            .filter { $0.confidence >= 0.15 && $0.hasMinimumPrecision(0.1, forRecall: 0.8) }
            .sorted { $0.confidence > $1.confidence }
            .prefix(12).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    public static func humans(_ image: CGImage) async throws -> [VisionRecord.Box] {
        try await DetectHumanRectanglesRequest().perform(on: image).map { box($0.boundingBox) }
    }

    /// Face boxes with Vision's capture quality score.
    public static func faces(_ image: CGImage) async throws -> [VisionRecord.Face] {
        let found = try await DetectFaceRectanglesRequest().perform(on: image)
        guard !found.isEmpty else { return [] }
        var quality = DetectFaceCaptureQualityRequest()
        quality.inputFaceObservations = found
        return try await quality.perform(on: image).map { VisionRecord.Face(box: box($0.boundingBox), quality: $0.captureQuality?.score) }
    }

    /// Face boxes with how open the eyes look (`eyeOpenness`).
    public static func eyes(_ image: CGImage) async throws -> [VisionRecord.Face] {
        try await DetectFaceLandmarksRequest().perform(on: image).map { face in
            let eyes = face.landmarks.map { (eyeOpenness($0.leftEye) + eyeOpenness($0.rightEye)) / 2 }
            return VisionRecord.Face(box: box(face.boundingBox), eyes: eyes)
        }
    }

    /// Height over width of an eye outline. Vision has no closed-eye output; low means maybe closed.
    static func eyeOpenness(_ region: FaceObservation.Landmarks2D.Region) -> Double {
        let xs = region.points.map(\.x), ys = region.points.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max(), x1 > x0 else { return 0 }
        return Double((y1 - y0) / (x1 - x0))
    }

    /// Where the eye goes (attention) and where the objects are (objectness), as boxes; the heatmaps are not kept.
    public static func saliency(_ image: CGImage) async throws -> (attention: [VisionRecord.Box], objectness: [VisionRecord.Box]) {
        let attention = try await GenerateAttentionBasedSaliencyImageRequest().perform(on: image).salientObjects.map { box($0.boundingBox) }
        let objectness = try await GenerateObjectnessBasedSaliencyImageRequest().perform(on: image).salientObjects.map { box($0.boundingBox) }
        return (attention, objectness)
    }

    public static func aesthetics(_ image: CGImage) async throws -> VisionRecord.Aesthetics {
        let scores = try await CalculateImageAestheticsScoresRequest().perform(on: image)
        return VisionRecord.Aesthetics(overallScore: scores.overallScore, isUtility: scores.isUtility)
    }

    /// Text in the frame, one line per observation, cut to `VisionRecord.textLimit`. Accurate costs about 25 times fast.
    public static func text(_ image: CGImage, accurate: Bool = false) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        let lines = try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }
        return String(lines.joined(separator: "\n").prefix(VisionRecord.textLimit))
    }

    /// 768 floats; kept in a cache, never in `analysis.json`.
    public static func featurePrint(_ image: CGImage) async throws -> FeaturePrintObservation {
        try await GenerateImageFeaturePrintRequest().perform(on: image)
    }

    /// Under 0.01 for the same picture resized, about 1.3 for unrelated ones (V0); bursts need calibrating.
    public static func distance(_ a: FeaturePrintObservation, _ b: FeaturePrintObservation) throws -> Double {
        try a.distance(to: b)
    }

    /// The horizon's tilt, or nil when Vision finds none (often: crops, mirrors, interiors).
    public static func horizon(_ image: CGImage) async throws -> VisionRecord.Horizon? {
        try await DetectHorizonRequest().perform(on: image).map {
            VisionRecord.Horizon(degrees: $0.angle.converted(to: .degrees).value, confidence: $0.confidence)
        }
    }

    static func box(_ rect: NormalizedRect) -> VisionRecord.Box {
        VisionRecord.Box(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }
}
