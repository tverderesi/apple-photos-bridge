import Foundation

/// The destination supplies a persisted receipt only after it confirms a create-only upload.
/// Missing checksums or inconsistent receipts never authorize uploading over an existing object.
public struct CopyCandidate: Codable, Equatable {
    public let objectKey: String
    public let sha256: String
    public init(objectKey: String, sha256: String) { self.objectKey = objectKey; self.sha256 = sha256 }
}

public enum CopyDecision: String, Codable { case create, alreadyCopied, conflict, invalid }

public enum CopyPlanner {
    public static func decide(_ candidate: CopyCandidate, existing: CopyCandidate?) -> CopyDecision {
        guard valid(candidate.objectKey), valid(candidate.sha256) else { return .invalid }
        guard let existing else { return .create }
        guard existing.objectKey == candidate.objectKey, existing.sha256 == candidate.sha256 else { return .conflict }
        return .alreadyCopied
    }

    private static func valid(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
