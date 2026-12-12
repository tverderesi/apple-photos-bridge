# Apple Photos Bridge agent guide

- Use native PhotoKit on macOS. The first milestone is read-only photo and album metadata after explicit Photos permission; never read or edit the Photos database directly.
- Restrict transport to the local machine by default. Never expose file paths, originals, tokens, or photo metadata in logs or request arbitrary paths. Treat denied/restricted/revoked permission as explicit states and leave Photos untouched when authorization is unavailable.
- Put permission/PhotoKit I/O behind a narrow adapter; keep use cases, metadata contracts and tests independent of a real library. Keep any new REST/MCP contract read-only unless the owner separately approves a change in scope.
- Run `swift test` and `swift build -c release`. Drive the compiled fixture-only review command with `python3 Tests/CLI/test_review_copy_plan.py "$(swift build -c release --show-bin-path)/photos-bridge"`. Verify actual PhotoKit behavior only on a real macOS host with a disposable library and explicit permission.
