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
        let browser = BrowseLibrary(PhotoKitLibrary())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            func output<T: Encodable>(_ value: T) throws {
                let bytes = try encoder.encode(value)
                FileHandle.standardOutput.write(bytes + Data([10]))
            }
            switch args {
            case ["status"]:
                try output(browser.status())
            case ["authorize"]:
                guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil else {
                    fail("Run the packaged Apple Photos Bridge app binary to request Photos permission.", code: 2)
                }
                try output(await browser.requestPermissionLocally())
            default:
                if args.count == 3, args[0] == "albums", let offset = Int(args[1]), let limit = Int(args[2]) {
                    try output(browser.albums(offset: offset, limit: limit))
                } else if args.count == 4, args[0] == "photos", let offset = Int(args[2]), let limit = Int(args[3]) {
                    try output(browser.photos(albumID: args[1], offset: offset, limit: limit))
                } else {
                    fail("Usage: photos-bridge status | authorize | albums OFFSET LIMIT | photos ALBUM_ID OFFSET LIMIT", code: 2)
                }
            }
        } catch let error as LibraryError {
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
