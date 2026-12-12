import Foundation
import PhotosBridgeCore

/// This command reads only the stdin selected by the caller. It never opens
/// the source files, a journal, Photos, or a provider session.
enum LocalCopyPlanPreview {
    struct InvalidManifest: Error {}
    private static let maxBytes = 1024 * 1024

    static func read(from input: FileHandle) throws -> TransferPlanReview {
        do {
            var manifest = Data()
            while let chunk = try input.read(upToCount: min(64 * 1024, maxBytes + 1 - manifest.count)),
                  !chunk.isEmpty {
                manifest.append(chunk)
                guard manifest.count <= maxBytes else { throw InvalidManifest() }
            }
            let plan = try JSONDecoder().decode(TransferPlan.self, from: manifest)
            return try TransferPlanReview(plan: plan)
        } catch {
            // Do not reflect malformed input or paths from a decoding error.
            throw InvalidManifest()
        }
    }
}
