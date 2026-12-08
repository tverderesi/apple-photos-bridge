# Apple Photos Bridge product roadmap

**Goal:** make a reviewable, resumable one-way copy of selected Apple Photos albums to user-controlled cloud storage, preserving originals and their companion resources. Photos remains the source of truth. This is an export bridge, not a two-way mirror or a replacement for iCloud Photos.

## Where we are

- The [PhotoKit browse/staging draft](https://github.com/tverderesi/apple-photos-bridge/pull/1) passed [macOS build and synthetic tests](https://github.com/tverderesi/apple-photos-bridge/actions/runs/47970849300). The permission boundary and original staging are implemented in the draft; no real Photos authorization, original extraction or cloud upload is verified.
- The [stacked transfer journal draft](https://github.com/tverderesi/apple-photos-bridge/pull/3) passed [macOS CI](https://github.com/tverderesi/apple-photos-bridge/actions/runs/47971788328), including a fixture transfer that survives an ambiguous reply without a second upload. Packaged CI artifacts, when available, are test builds, not a signed or installed release.
- Provider calls run against synthetic transport fixtures so far. OneDrive upload acknowledgements are not end-to-end byte verification.

## What to build next

First make the manual preview and approval flow usable without real cloud credentials. Then add an **album receipt** that accounts for each original and companion resource as verified, pending, unavailable, or conflicted. A **Live Photo pair** must stay distinguishable as an image and its companion video: a receipt cannot mark the pair complete until both are accounted for. The journal can now produce a local album receipt from complete inventory metadata and its verified checkpoints. The preview and review UI, real Photos runtime, and live cloud verification still remain.

## Delivery order

| Milestone | What ships | Acceptance gate |
| --- | --- | --- |
| 1. Local, read-only album inventory | Explicit PhotoKit permission, album selection and paginated inventory. A dry run shows resource counts, sizes where available, and anything unavailable without downloading it. | Prove denied/limited/full permission states and original-resource reads on an isolated Mac and a disposable Photos library. Include an image, video and Live Photo pair. Exclude unavailable originals from the transfer plan without silently substituting thumbnails. |
| 2. Consent and safe export | A local staging area and checksum receipts. The user approves the exact source albums, provider account, folder, resource list and space requirements. | Original bytes and companion resources survive staging; manifest uses stable opaque identifiers. The album receipt distinguishes a complete Live Photo pair from a missing or unverified companion. Low disk, duplicate names, cancellation and permission changes fail safely. A dry run writes no remote files, and a changed destination requires fresh consent. |
| 3. OneDrive pilot | Connect a test account using least-privilege OAuth and OS-backed token storage. Copy into the selected app folder using create-only uploads and durable transfer receipts. | Live tests in a disposable account cover quota, interruption and unknown final responses. No overwrite on conflict. Confirm remote bytes with an independently trustworthy check before marking a transfer verified; an upload acknowledgement alone is insufficient. |
| 4. Google Drive pilot | Connect via the least-privilege files scope. Create only inside the approved destination; reserve file identifiers and verify receipts on retries. | A disposable account test confirms folder, size and content checksum. Resume after a dropped final response without a second upload. If provider evidence is missing or wrong, leave the result unresolved. |
| 5. Usable first release | A clear preview and review screen, continue/pause, retry and explainable receipts; macOS package with installation notes, supported versions and checksum. | Repeat both cloud journeys from clean install on a real Mac with test-only photos/accounts. Verify the release artifact and signing/notarization state. Add scheduling or more providers only after a manual copy and restart are reliable. |

## Invariants and release decisions

- No deletes, overwrites, Photos metadata edits, or direct reads or writes to the Photos database. A changed original or conflicting name requires review rather than replacing a prior copy. No extra upload on an ambiguous retry.
- Do not expose signed upload URLs, tokens, file paths or photo contents in telemetry or logs. Credentials remain OS-protected, and photo data is never used as test material.
- Ask when authorization needs the user's device or cloud account, before transferring real photos, before an iCloud download or a paid resource, and before expanding scope beyond copy-only. Continue ordinary coding, fixtures, CI and docs without asking.
