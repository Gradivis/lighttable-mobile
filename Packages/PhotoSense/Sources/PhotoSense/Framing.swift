//
//  Framing.swift
//  PhotoSense
//
//  V6 (slice 11): a crop and a level from what Vision found, as SUGGESTIONS (rule A: shown, accepted
//  with a tick, never applied silently). Geometry only: the apps turn these into their own crop commands. Every rect here
//  is top-left origin, normalised to the upright photo (or to whatever frame the caller passes), unlike Vision's boxes.
//

import CoreGraphics
import Foundation

public enum Framing {
    /// Room left round the subject, as a share of its size on each side.
    public static let subjectMargin = 0.15
    /// A suggested crop is never smaller than this share (each way) of the largest crop of its shape.
    public static let smallestCrop = 0.5
    /// Without a lock, a crop this close to the whole frame (each way) is not worth suggesting.
    public static let wholeFrame = 0.95
    /// A tilt under this many degrees is not worth a Level suggestion.
    public static let levelThreshold = 0.5

    /// Where the eye goes: every attention box together, else every objectness box; nil when Vision found neither.
    public static func subject(of record: VisionRecord) -> CGRect? {
        let boxes = (record.attention?.isEmpty == false ? record.attention : record.objectness) ?? []
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first.topLeft) { $0.union($1.topLeft) }
    }

    /// The crop that keeps `subject` (normalised to `frame`) with some room round it, in `frame`'s shape, or in `shape`
    /// (width over height in `frame`'s units, as an aspect lock holds it) when one is given. Centred on the subject and
    /// kept inside the frame. Normalised to `frame`; nil when there is nothing to suggest (no lock and the crop would be
    /// the whole frame, or no frame).
    public static func crop(around subject: CGRect, in frame: CGSize, shape: Double? = nil) -> CGRect? {
        let (W, H) = (Double(frame.width), Double(frame.height))
        guard W > 0, H > 0, subject.width > 0, subject.height > 0 else { return nil }
        let ratio = shape.flatMap { $0 > 0 ? $0 : nil } ?? W / H
        let s = CGRect(x: subject.minX * W, y: subject.minY * H, width: subject.width * W, height: subject.height * H)
        let padded = s.insetBy(dx: -s.width * subjectMargin, dy: -s.height * subjectMargin)
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        let largest = W / H > ratio ? (w: H * ratio, h: H) : (w: W, h: W / ratio)
        let needed = max(Double(padded.width), Double(padded.height) * ratio)
        let w = min(max(needed, largest.w * smallestCrop), largest.w)
        let h = w / ratio
        let x = min(max(Double(padded.midX) - w / 2, 0), W - w)
        let y = min(max(Double(padded.midY) - h / 2, 0), H - h)
        if shape == nil, w / W > wholeFrame, h / H > wholeFrame { return nil }
        return CGRect(x: x / W, y: y / H, width: w / W, height: h / H)
    }

    /// The straighten that levels the horizon, in degrees, clockwise positive (the engines' `crop.straighten`), for the
    /// upright photo the horizon was read on. nil when Vision found none, or the tilt is under `levelThreshold` or over 45.
    /// Vision's angle is the anticlockwise turn that levels it (measured: turning a photo 5 degrees anticlockwise moved
    /// the reading from -2 to -7), so the clockwise straighten is its negative.
    public static func level(_ horizon: VisionRecord.Horizon?) -> Double? {
        guard let degrees = horizon?.degrees, abs(degrees) >= levelThreshold, abs(degrees) <= 45 else { return nil }
        return (-degrees * 100).rounded() / 100
    }
}

public extension VisionRecord.Box {
    /// This box with its origin at the top left (Vision's is at the lower left).
    var topLeft: CGRect { CGRect(x: x, y: 1 - y - height, width: width, height: height) }
}
