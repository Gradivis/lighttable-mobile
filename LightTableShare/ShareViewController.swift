import UIKit
import UniformTypeIdentifiers

/// "Open with LightTable" from Photos (which offers only Share extensions): copies each shared photo into the App Group
/// inbox, then opens the app, which adds them to the library and opens the editor on the first.
final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { await handOff() }
    }

    private func handOff() async {
        let providers = ((extensionContext?.inputItems as? [NSExtensionItem]) ?? []).flatMap { $0.attachments ?? [] }
        if let inbox = SharedInbox.folder {
            let batch = Date.now
            var copied = 0
            for (index, provider) in providers.enumerated() {
                if await Self.deposit(provider, index: index, batch: batch, inbox: inbox) { copied += 1 }
            }
            if copied > 0 { openApp() }
        }
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// The highest-fidelity image representation (Photos lists RAW before its JPEG), copied while the provider's file exists.
    private static func deposit(_ provider: NSItemProvider, index: Int, batch: Date, inbox: URL) async -> Bool {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return false }
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { file, _ in
                guard let file else { return continuation.resume(returning: false) }
                let ext = file.pathExtension.isEmpty ? (UTType(type)?.preferredFilenameExtension ?? "") : file.pathExtension
                let name = SharedInbox.name(batch: batch, index: index, ext: ext)
                continuation.resume(returning: (try? SharedInbox.deposit(file, named: name, into: inbox)) != nil)
            }
        }
    }

    /// Extensions may not call UIApplication.open, so it is looked up on the responder chain's application by selector.
    /// If this stops working the photos still arrive: the app claims the inbox whenever it comes to the front.
    private func openApp() {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication, let method = class_getInstanceMethod(type(of: app), selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                unsafeBitCast(method_getImplementation(method), to: Open.self)(app, selector, SharedInbox.url as NSURL, [:] as NSDictionary, nil)
                return
            }
            responder = current.next
        }
    }
}
