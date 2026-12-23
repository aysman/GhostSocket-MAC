## What's New

### Security & Stability
- **Session Log masking enabled by default:** Switched `maskSecrets` / `sessionLogMaskSecrets` to `true` by default in `AppModel`, `SessionTabViews`, and `SessionViews` to avoid accidentally writing plaintext credentials to disk.
- **Tightened Remote Clipboard permissions:** Enforced `0o600` POSIX permissions on `diag.log` and `manifest.json` in `RemoteClipboardShared.swift`.
- **Memory & state cleanup:**
  - Cleared closed session IDs from `multiExecSessionIDs` in `AppModel.closeSession(_:)`.
  - Pruned stale `SessionLogRecorder` entries from `SessionViews.recorders` when registering active views.
- **Import ordering fix:** Moved `extension Notification.Name` below all `import` statements in `App/TerminalContainer.swift`.

### MultiExec & UI
- **Clearer broadcast label:** Renamed **"Broadcast input"** to **"Send to All"** in `MultiExecGridView`.
- **Release script fix:** Updated `release.sh` to read release notes from `RELEASE_NOTES.md` via `--notes-file` instead of a hardcoded version string.
