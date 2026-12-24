import Foundation

/// Where the Share extension and the app meet: the extension drops copies into `Incoming/` in the App Group container,
/// then opens the app with `url`. Compiled into both targets.
enum SharedInbox {
    static let appGroup = "group.com.hyperhumans.lighttablemobile"
    static let url = URL(string: "lighttablemobile://incoming")!

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "Incoming", directoryHint: .isDirectory)
    }

    /// Names sort in share order: batch time in ms, then the photo's index in the share.
    static func name(batch: Date, index: Int, ext: String) -> String {
        String(format: "%013lld-%03d", Int64(batch.timeIntervalSince1970 * 1000), index) + "." + (ext.isEmpty ? "jpg" : ext.lowercased())
    }

    /// Copied under a hidden name, then renamed, so the app never claims a half-written file.
    static func deposit(_ file: URL, named name: String, into inbox: URL) throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let partial = inbox.appending(path: "." + name)
        try FileManager.default.copyItem(at: file, to: partial)
        try FileManager.default.moveItem(at: partial, to: inbox.appending(path: name))
    }
}
