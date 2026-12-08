# Apple Photos Bridge agent guide

- Use native PhotoKit on macOS. The first milestone is read-only photo and album metadata after explicit Photos permission; never read or edit the Photos database directly.
- Restrict transport to the local machine by default. Never expose file paths, originals, tokens, or photo metadata in logs or request arbitrary paths. Treat denied/restricted/revoked permission as explicit states and leave Photos untouched when authorization is unavailable.
- Put permission/PhotoKit I/O behind a narrow adapter; keep use cases, metadata contracts and tests independent of a real library. Keep any new REST/MCP contract read-only unless the owner separately approves a change in scope.
- At this baseline the repository has no checked-in build or test command. Update this section alongside the first project and CI. Use fixtures for automated tests, and verify actual PhotoKit behavior only on a real macOS host with a disposable library and explicit permission.
