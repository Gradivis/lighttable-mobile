import ComposableArchitecture
import Foundation
import os
import UIKit

/// Preset tiles already rendered, keyed by photo and the exact recipe each shows. Capped by count (oldest out first)
/// and emptied on a memory warning.
final class ThumbnailCache: Sendable {
    struct Key: Hashable, Sendable {
        let photo: UUID
        let recipe: EditRecipe
    }

    /// A 160 px tile is about 100 KB, so the cap holds roughly 12 MB.
    static let limit = 120

    private let entries = OSAllocatedUnfairLock(initialState: (frames: [Key: Frame](), order: [Key]()))

    init(observesMemoryWarnings: Bool = false) {
        guard observesMemoryWarnings else { return }
        // The centre holds the observer for the app's life; this cache is the app-wide one.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                                   queue: nil) { [weak self] _ in
            guard let self else { return }
            let dropped = count
            removeAll()
            DiagnosticsLog.liveValue.record("preset tiles dropped on memory warning: \(dropped)")
        }
    }

    var count: Int { entries.withLock { $0.frames.count } }

    subscript(key: Key) -> Frame? { entries.withLock { $0.frames[key] } }

    func insert(_ frame: Frame, for key: Key) {
        entries.withLock {
            if $0.frames.updateValue(frame, forKey: key) == nil { $0.order.append(key) }
            while $0.order.count > Self.limit { $0.frames[$0.order.removeFirst()] = nil }
        }
    }

    func removeAll() {
        entries.withLock { $0 = ([:], []) }
    }
}

extension ThumbnailCache: DependencyKey {
    static let liveValue = ThumbnailCache(observesMemoryWarnings: true)
    static var testValue: ThumbnailCache { ThumbnailCache() }
}

extension DependencyValues {
    var thumbnailCache: ThumbnailCache {
        get { self[ThumbnailCache.self] }
        set { self[ThumbnailCache.self] = newValue }
    }
}
