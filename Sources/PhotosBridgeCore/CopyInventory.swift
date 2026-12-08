import Foundation

public struct AlbumCopyInventory: Codable, Equatable {
    public let albumID: String
    public let resources: [StageSelection]
    public let assetIDs: [String]?
    public let livePhotoIDs: [String]?

    public init(albumID: String, resources: [StageSelection], assetIDs: [String]? = nil, livePhotoIDs: [String]? = nil) {
        self.albumID = albumID
        self.resources = resources
        self.assetIDs = assetIDs
        self.livePhotoIDs = livePhotoIDs
    }
}

public enum InventoryError: String, Error {
    case oversizedAlbum, changedDuringScan
}

public extension BrowseLibrary {
    /// Scans metadata only. A changing album must re-run this preview before staging anything.
    func inspectCopyInventory(albumID: String) throws -> AlbumCopyInventory {
        let pageSize = 100
        var count = 0
        var seen = Set<String>()
        var selection: [StageSelection] = []
        var assetIDs: [String] = []
        var livePhotoIDs: [String] = []
        var livePhotoMetadataComplete = true
        while true {
            let page = try photos(albumID: albumID, offset: count, limit: pageSize)
            guard page.count <= pageSize else { throw InventoryError.changedDuringScan }
            guard count + page.count <= 10_000 else { throw InventoryError.oversizedAlbum }
            for asset in page {
                guard seen.insert(asset.id).inserted else { throw InventoryError.changedDuringScan }
                guard Set(asset.resources.map(\.index)).count == asset.resources.count else {
                    throw InventoryError.changedDuringScan
                }
                assetIDs.append(asset.id)
                if asset.isLivePhoto == true { livePhotoIDs.append(asset.id) }
                if asset.isLivePhoto == nil { livePhotoMetadataComplete = false }
                selection += asset.resources.map { StageSelection(albumID: albumID, photoID: asset.id, resource: $0) }
            }
            if page.count < pageSize {
                return AlbumCopyInventory(albumID: albumID, resources: selection, assetIDs: assetIDs,
                    livePhotoIDs: livePhotoMetadataComplete ? livePhotoIDs : nil)
            }
            count += page.count
        }
    }
}
