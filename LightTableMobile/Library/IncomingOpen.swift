import Foundation

/// "Open with LightTable": a file URL from Files or another app (document types), or the Share extension's URL.
enum IncomingOpen {
    static var staging: URL { URL.temporaryDirectory.appending(path: "Incoming", directoryHint: .isDirectory) }

    static func sources(for url: URL, inbox: URL?, staging: URL = staging) -> [ImportSource] {
        if url.isFileURL { return [.file(url)] }
        guard url.scheme == SharedInbox.url.scheme, let inbox else { return [] }
        return claim(inbox, to: staging)
    }

    /// Moves every waiting file out of the inbox at once, so a second trigger (the URL, then coming to the front)
    /// finds nothing and never imports a photo twice.
    static func claim(_ inbox: URL, to staging: URL = staging) -> [ImportSource] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { return [] }
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return files.compactMap { file in
            let claimed = staging.appending(path: UUID().uuidString + "." + file.pathExtension)
            guard (try? FileManager.default.moveItem(at: file, to: claimed)) != nil else { return nil }
            return ImportSource(consumesFile: true) { claimed }
        }
    }
}
