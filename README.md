# Apple Photos Bridge

A local macOS bridge to Apple Photos using PhotoKit. The initial vertical slice browses album and media metadata without modifying the library. One-way copying of explicitly selected albums to OneDrive and Google Drive is planned; it does not upload anything yet.

Requires macOS 13 or later and a Swift 5.9+ toolchain.

```sh
swift test
swift build -c release
app="dist/Apple Photos Bridge.app"
mkdir -p "$app/Contents/MacOS"
cp support/Info.plist "$app/Contents/"
cp "$(swift build -c release --show-bin-path)/photos-bridge" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
bridge="$app/Contents/MacOS/photos-bridge"
"$bridge" status
"$bridge" authorize
"$bridge" albums 0 20
"$bridge" photos ALBUM_ID 0 20
"$bridge" plan ALBUM_ID
```

Replace `ALBUM_ID` with an ID returned by `albums`. `authorize` is optional and the only command that can request Photos access. Use a disposable Photos library for testing. An explicit `stage --confirm-local-copy ALBUM_ID PHOTO_ID INDEX KIND CONTENT_TYPE DIRECTORY` command can copy one original locally into a new private subdirectory and record its SHA-256. It will not request iCloud downloads or overwrite a destination. This does not modify Photos; no Photos writes are implemented even though PhotoKit's OS authorization label includes both read and write privileges. There is no downloadable release or running server yet.

See [the sync design and safety invariants](docs/sync-architecture.md).
