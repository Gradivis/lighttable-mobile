import ComposableArchitecture
import Foundation
import Photos
import UniformTypeIdentifiers

/// Saves an exported file to the camera roll. The PHPhotoLibrary calls sit behind closures so tests inject a fake.
struct PhotoSaver: Sendable {
    enum Access: Equatable, Sendable { case granted, denied, undetermined }

    struct Receipt: Equatable, Sendable {
        let assetID: String
        /// True/false when the asset could be fetched back; nil when the permission only allows adding (no reading).
        let verified: Bool?
    }

    enum SaveError: LocalizedError, Equatable {
        case accessDenied
        case noIdentifier
        case notFoundAfterSave
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .accessDenied: "LightTable is not allowed to add photos. Turn on Add Photos Only in Settings."
            case .noIdentifier: "Photos did not return an identifier for the new photo."
            case .notFoundAfterSave: "Photos reported success but the new photo could not be found."
            case .failed(let reason): reason
            }
        }
    }

    var access: @Sendable () -> Access
    var requestAccess: @Sendable () async -> Access
    var addFile: @Sendable (_ file: URL) async throws -> String
    /// nil = cannot check (add-only permission cannot read the library back).
    var assetExists: @Sendable (_ assetID: String) -> Bool?

    func save(_ file: URL) async throws -> Receipt {
        var current = access()
        if current == .undetermined { current = await requestAccess() }
        guard current == .granted else { throw SaveError.accessDenied }
        let id = try await addFile(file)
        let found = assetExists(id)
        if found == false { throw SaveError.notFoundAfterSave }
        return Receipt(assetID: id, verified: found)
    }
}

extension PhotoSaver: DependencyKey {
    static let liveValue = PhotoSaver(
        access: { Self.map(PHPhotoLibrary.authorizationStatus(for: .addOnly)) },
        requestAccess: { Self.map(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) },
        addFile: { file in
            let created = LockIsolated<String?>(nil)
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = file.lastPathComponent
            if let type = UTType(filenameExtension: file.pathExtension) { options.uniformTypeIdentifier = type.identifier }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: file, options: options)
                    created.setValue(request.placeholderForCreatedAsset?.localIdentifier)
                }
            } catch {
                throw SaveError.failed(error.localizedDescription)
            }
            guard let id = created.value else { throw SaveError.noIdentifier }
            return id
        },
        assetExists: { id in
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized, .limited: PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).count > 0
            default: nil
            }
        })

    static let testValue = PhotoSaver(
        access: { .granted }, requestAccess: { .granted },
        addFile: { _ in "TEST-ASSET" }, assetExists: { _ in true })

    private static func map(_ status: PHAuthorizationStatus) -> Access {
        switch status {
        case .authorized, .limited: .granted
        case .notDetermined: .undetermined
        default: .denied
        }
    }
}

extension DependencyValues {
    var photoSaver: PhotoSaver {
        get { self[PhotoSaver.self] }
        set { self[PhotoSaver.self] = newValue }
    }
}

extension DiagnosticsLog: DependencyKey {
    static let liveValue = DiagnosticsLog.make(file: DiagnosticsLog.fileURL, withMemory: true)
    static var testValue: DiagnosticsLog { .make() }
}

extension DependencyValues {
    var diagnosticsLog: DiagnosticsLog {
        get { self[DiagnosticsLog.self] }
        set { self[DiagnosticsLog.self] = newValue }
    }
}
