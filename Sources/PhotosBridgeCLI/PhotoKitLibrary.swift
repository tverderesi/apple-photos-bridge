import Foundation
import PhotosBridgeCore

#if os(macOS)
import Photos
import CryptoKit

struct PhotoKitLibrary: ReadOnlyLibrary {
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

    func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo] {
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
        let result = PHAsset.fetchAssets(in: matching, options: options)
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
                switch resource.type {
                case .photo, .video, .audio, .pairedVideo, .alternatePhoto:
                    return OriginalResource(index: index, kind: resource.type.rawValue, contentType: resource.uniformTypeIdentifier)
                default: return nil
                }
            }
            return Photo(id: opaqueID("asset", asset.localIdentifier), mediaType: mediaType, resources: resources)
        }
    }
}
#else
struct PhotoKitLibrary: ReadOnlyLibrary {
    func access() -> LibraryAccess { .unavailable }
    func requestAccess() async -> LibraryAccess { .unavailable }
    func albums(offset: Int, limit: Int) throws -> [Album] { throw LibraryError.unsupported }
    func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo] { throw LibraryError.unsupported }
}
#endif
