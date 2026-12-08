import Foundation
import PhotosBridgeCore

#if os(macOS)
import Photos
import CryptoKit

struct PhotoKitLibrary: ReadOnlyLibrary, OriginalStager {
    private func mapped(_ status: PHAuthorizationStatus) -> LibraryAccess {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        case .limited: return .limited
        @unknown default: return .unavailable
        }
    }

    func access() -> LibraryAccess { mapped(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

    func requestAccess() async -> LibraryAccess {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: mapped(status))
            }
        }
    }

    private func opaqueID(_ scope: String, _ local: String) -> String {
        SHA256.hash(data: Data(("photos-bridge/v1/" + scope + "/" + local).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func albums(offset: Int, limit: Int) throws -> [Album] {
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        return (min(result.count, offset)..<min(result.count, offset + limit)).map { index in
            let collection = result.object(at: index)
            return Album(id: opaqueID("album", collection.localIdentifier), name: collection.localizedTitle ?? "")
        }
    }

    private func assets(albumID: String) throws -> PHFetchResult<PHAsset> {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var matching: PHAssetCollection?
        collections.enumerateObjects { collection, _, stop in
            if opaqueID("album", collection.localIdentifier) == albumID {
                matching = collection
                stop.pointee = true
            }
        }
        guard let matching else { throw LibraryError.unknownAlbum }
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        return PHAsset.fetchAssets(in: matching, options: options)
    }

    func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo] {
        let result = try assets(albumID: albumID)
        return (min(result.count, offset)..<min(result.count, offset + limit)).map { index in
            let asset = result.object(at: index)
            let mediaType: String
            switch asset.mediaType {
            case .image: mediaType = "image"
            case .video: mediaType = "video"
            case .audio: mediaType = "audio"
            default: mediaType = "unknown"
            }
            let resources = PHAssetResource.assetResources(for: asset).enumerated().compactMap { index, resource -> OriginalResource? in
                original(index, resource)
            }
            return Photo(id: opaqueID("asset", asset.localIdentifier), mediaType: mediaType, resources: resources)
        }
    }

    private func original(_ index: Int, _ resource: PHAssetResource) -> OriginalResource? {
        switch resource.type {
        case .photo, .video, .audio, .pairedVideo, .alternatePhoto:
            return OriginalResource(index: index, kind: resource.type.rawValue, contentType: resource.uniformTypeIdentifier)
        default: return nil
        }
    }

    func stage(_ selection: StageSelection, in directory: URL) async throws -> StagedResource {
        guard access().canRead else { throw LibraryError.permissionRequired }
        guard (0...100).contains(selection.resource.index) else { throw StageError.invalidSelection }
        let result = try assets(albumID: selection.albumID)
        var selected: PHAsset?
        result.enumerateObjects { asset, _, stop in
            if opaqueID("asset", asset.localIdentifier) == selection.photoID {
                selected = asset
                stop.pointee = true
            }
        }
        guard let selected else { throw StageError.invalidSelection }
        let resources = PHAssetResource.assetResources(for: selected)
        let index = selection.resource.index
        guard resources.indices.contains(index), original(index, resources[index]) == selection.resource else {
            throw StageError.invalidSelection
        }

        let destination = directory.resolvingSymlinksInPath()
        let properties = try destination.resourceValues(forKeys: [.isDirectoryKey])
        guard properties.isDirectory == true else { throw StageError.invalidDirectory }
        let folderName = "photos-stage-" + UUID().uuidString.lowercased()
        let folder = destination.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let temp = folder.appendingPathComponent(".original.partial")
        var committed = false
        defer {
            if !committed { try? FileManager.default.removeItem(at: folder) }
        }

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resources[index], toFile: temp, options: options) { error in
                if error == nil { continuation.resume() }
                else { continuation.resume(throwing: StageError.resourceUnavailable) }
            }
        }
        let reader = try FileHandle(forReadingFrom: temp)
        defer { try? reader.close() }
        var hasher = SHA256()
        var byteCount = 0
        while let chunk = try reader.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
            byteCount += chunk.count
        }
        guard byteCount > 0 else { throw StageError.emptyResource }
        let final = folder.appendingPathComponent("original")
        try FileManager.default.moveItem(at: temp, to: final)
        let keyParts = [selection.photoID, String(index), String(selection.resource.kind), selection.resource.contentType]
        let resultManifest = StagedResource(
            objectKey: opaqueID("resource", keyParts.joined(separator: "/")),
            sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
            byteCount: byteCount, directoryName: folderName
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(resultManifest).write(to: folder.appendingPathComponent("receipt.json"), options: .withoutOverwriting)
        committed = true
        return resultManifest
    }
}
#else
struct PhotoKitLibrary: ReadOnlyLibrary, OriginalStager {
    func access() -> LibraryAccess { .unavailable }
    func requestAccess() async -> LibraryAccess { .unavailable }
    func albums(offset: Int, limit: Int) throws -> [Album] { throw LibraryError.unsupported }
    func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo] { throw LibraryError.unsupported }
    func stage(_ selection: StageSelection, in directory: URL) async throws -> StagedResource { throw LibraryError.unsupported }
}
#endif
