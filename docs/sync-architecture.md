# Photos bridge and one-way copy design

The trusted boundary is Apple's [PhotoKit](https://developer.apple.com/documentation/photokit), not the library bundle or its SQLite database. This targets macOS Photos' system library, not unattended scraping of arbitrary bundles or legacy iPhoto databases. Import a legacy iPhoto library through Apple's supported UI first where supported.

## Current vertical slice

- A Swift executable with a native PhotoKit read adapter; permission requests are explicit local CLI actions. PhotoKit calls the OS permission scope "read/write" even for this read-only use; this code never submits a Photos change request.
- Album-scoped, paginated queries for user albums and photo/video resource descriptors. The executable never prints resource bytes, original names, coordinates, full local identifiers, or file paths. Identifiers are scoped to this local library; do not use them to reconcile a different library or Mac.
- Copy decisions can be tested with synthetic hashes. The explicit CLI staging command can copy a selected local original to a fresh private staging folder, streaming its checksum and recording a local receipt. The OneDrive protocol adapter is exercised with fake HTTP only; it is not connected to login, a scheduler, or the CLI. No HTTP listener, account access, or live cloud upload is active in this version.

## Copy state machine

Selected albums + chosen account/folder → inventory → draft manifest → explicit approval → fetch permitted original bytes locally → checksum → create-only upload → verify remote object → record receipt → complete.
Resume from verified receipts without uploading again. Interrupted uploads remain incomplete; keep only minimal local state and short-lived spool files. A conflict never overwrites data. No delete propagation in either direction. Cloud-only originals should require separate iCloud download opt-in; never download hidden/private items because of a broad job.

Provider adapter order: OneDrive then Google Drive. The Google identity adapter can [reserve a file ID](https://developers.google.com/workspace/drive/api/guides/create-file) with `drive.file`, and reconcile it by matching the ID, folder, size and SHA-256 after an uncertain response; the upload protocol works through synthetic HTTP only. Persist the allocated ID before any media transfer. Retrying with that ID reconciles any already-complete upload first; partial byte offsets are not yet persisted across process restarts. Initial OneDrive design uses the [personal app folder](https://learn.microsoft.com/en-us/graph/onedrive-sharepoint-appfolder) and [create-only upload sessions](https://learn.microsoft.com/en-us/graph/api/driveitem-createuploadsession?view=graph-rest-1.0). The supplied ephemeral transport vetoes redirects and never sends bearer tokens to the OneDrive upload session host. The protocol tests do not make network calls. [Graph does not support SHA-256 on its hashes object](https://learn.microsoft.com/en-us/graph/api/resources/hashes?view=graph-rest-1.0); its current upload reply is only an acknowledgement, not a verified content receipt. Before calling a OneDrive copy verified, download from the scoped item through a streaming reader and hash the returned bytes or mark the copy unverified. Isolate consent, token storage (Keychain), and remote-folder validation per account. Scope each job to explicitly selected albums and a destination folder. Never log tokens, attach metadata-derived source filenames by default, or upload during a dry run. Provider conflicts or quota errors stop or pause safely.

## Resource and idempotency invariants

- Use the verified local PhotoKit asset ID and resource representation, not the visible filename, as the source identity. A Live Photo can have separate still and motion resources, and RAW+JPEG may have separate originals. A candidate key is an opaque digest over scope + asset ID + resource role/index; revalidate each selection during staging.
- Original reads and export must respect the current Photos authorization; limited mode may return a partial library. Offset pages are only a browsing mechanism, not a resumable export cursor.
- Hash staged bytes before network transfer. The same identity and hash can resume from a verified receipt; matching key with changed content is a conflict. Do not rely on a provider's multipart/server hash as if it were SHA-256. A conditional destination create is required even after a dry-run check because another writer can race.
- No edits without a separately reviewed typed operation and preflight. Future album/edit capability should use official PhotoKit change requests; no direct edits or hidden filesystem reads.

macOS CI compiles and tests the adapter boundary but does not grant Photos permission or inspect real assets. Permission UI, limited-library behavior and Live Photo/RAW export still need a disposable real macOS Photos library.
