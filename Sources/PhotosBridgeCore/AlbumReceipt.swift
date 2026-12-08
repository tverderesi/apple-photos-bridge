import Foundation

public enum AlbumReceiptError: Error, Equatable {
    case missingInventoryMetadata, mismatchedInventory
}

public struct AlbumCopyReceipt: Codable, Equatable {
    public enum State: String, Codable { case verified, pending, unavailable, conflict }
    public struct Resource: Codable, Equatable {
        public let index: Int
        public let kind: Int
        public let state: State
    }
    public struct Asset: Codable, Equatable {
        public let photoID: String
        public let isLivePhoto: Bool
        public let resources: [Resource]
        public let state: State
    }
    public let assets: [Asset]

    #if canImport(CryptoKit)
    static func summarize(inventory: AlbumCopyInventory, checkpoints: [TransferCheckpoint],
                          unavailableKeys: Set<String>) throws -> AlbumCopyReceipt {
        guard let assets = inventory.assetIDs, let live = inventory.livePhotoIDs else {
            throw AlbumReceiptError.missingInventoryMetadata
        }
        let ids = Set(assets)
        let liveIDs = Set(live)
        let keys = Set(inventory.resources.map(\.objectKey))
        let stagedKeys = Set(checkpoints.map(\.objectKey))
        guard ids.count == assets.count, liveIDs.count == live.count, liveIDs.isSubset(of: ids),
              keys.count == inventory.resources.count, stagedKeys.count == checkpoints.count,
              inventory.resources.allSatisfy({ $0.albumID == inventory.albumID && ids.contains($0.photoID) }),
              stagedKeys.isSubset(of: keys), unavailableKeys.isSubset(of: keys),
              unavailableKeys.isDisjoint(with: stagedKeys) else {
            throw AlbumReceiptError.mismatchedInventory
        }

        let stages = Dictionary(uniqueKeysWithValues: checkpoints.map { ($0.objectKey, $0.state) })
        let selections = Dictionary(grouping: inventory.resources, by: \.photoID)
        return AlbumCopyReceipt(assets: assets.map { id in
            let resources = selections[id, default: []].map { selection in
                let key = selection.objectKey
                let status: State
                switch stages[key] {
                case .some(.verified): status = .verified
                case .some(.conflict): status = .conflict
                default: status = unavailableKeys.contains(key) ? .unavailable : .pending
                }
                return Resource(index: selection.resource.index, kind: selection.resource.kind, state: status)
            }
            let isLive = liveIDs.contains(id)
            // PHAssetResourceType.photo and .pairedVideo identify the original halves.
            let hasOriginalPair = resources.contains { $0.kind == 1 } && resources.contains { $0.kind == 9 }
            let state: State
            if resources.contains(where: { $0.state == .conflict }) {
                state = .conflict
            } else if resources.isEmpty || (isLive && !hasOriginalPair) || resources.contains(where: { $0.state == .unavailable }) {
                state = .unavailable
            } else if resources.allSatisfy({ $0.state == .verified }) {
                state = .verified
            } else {
                state = .pending
            }
            return Asset(photoID: id, isLivePhoto: isLive, resources: resources, state: state)
        })
    }
    #endif
}
