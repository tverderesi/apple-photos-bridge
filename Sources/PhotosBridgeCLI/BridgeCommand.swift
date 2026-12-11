import Foundation
import PhotosBridgeCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct BridgeCommand {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let library = PhotoKitLibrary()
        let browser = BrowseLibrary(library)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            func output<T: Encodable>(_ value: T) throws {
                let bytes = try encoder.encode(value)
                FileHandle.standardOutput.write(bytes + Data([10]))
            }
            switch args {
            case ["review-copy-plan"]:
                try output(LocalCopyPlanPreview.read(from: .standardInput))
            case ["status"]:
                try output(browser.status())
            case ["authorize"]:
                guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil else {
                    fail("Run the packaged Apple Photos Bridge app binary to request Photos permission.", code: 2)
                }
                try output(await browser.requestPermissionLocally())
            default:
                if args.count == 2 && args[0] == "plan" {
                    try output(browser.inspectCopyInventory(albumID: args[1]))
                } else if args.count == 3, args[0] == "albums", let offset = Int(args[1]), let limit = Int(args[2]) {
                    try output(browser.albums(offset: offset, limit: limit))
                } else if args.count == 4, args[0] == "photos", let offset = Int(args[2]), let limit = Int(args[3]) {
                    try output(browser.photos(albumID: args[1], offset: offset, limit: limit))
                } else if args.count == 8, args[0] == "stage", args[1] == "--confirm-local-copy",
                    let index = Int(args[4]), let kind = Int(args[5]), args[6].utf8.count <= 256 {
                    let selected = StageSelection(albumID: args[2], photoID: args[3],
                        resource: OriginalResource(index: index, kind: kind, contentType: args[6]))
                    try output(await library.stage(selected, in: URL(fileURLWithPath: args[7], isDirectory: true)))
                } else {
                    fail("Usage: photos-bridge status | authorize | albums OFFSET LIMIT | photos ALBUM_ID OFFSET LIMIT | plan ALBUM_ID | review-copy-plan < MANIFEST.json | stage --confirm-local-copy ALBUM_ID PHOTO_ID INDEX KIND CONTENT_TYPE DIRECTORY", code: 2)
                }
            }
        } catch is LocalCopyPlanPreview.InvalidManifest {
            fail("Invalid staged copy manifest (expected JSON, up to 1 MiB).", code: 1)
        } catch let error as LibraryError {
            fail(error.rawValue, code: 1)
        } catch let error as InventoryError {
            fail(error.rawValue, code: 1)
        } catch let error as StageError {
            fail(error.rawValue, code: 1)
        } catch {
            fail("Request failed.", code: 1)
        }
    }

    static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }
}
