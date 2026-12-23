# AlphaCopy

A small, local-first clipboard history utility for macOS. AlphaCopy lives in the menu bar and keeps recently copied text and images available without cloud sync or telemetry. The app interface is currently in Russian.

## Features

- Open the history from the menu bar or press `Control + Option + V`. Select an item, then paste with `Command + V` in the destination app.
- Preview images and pin up to five frequently used entries. With the menu open, use the displayed number shortcuts for pinned entries.
- Keep up to 30 entries within a 32 MiB history budget, with manual pause, individual deletion, clear history and a configurable number of visible rows.
- Support text (up to 64 KiB) and validated single-frame PNG, JPEG, TIFF, HEIC and WebP image representations. Image previews are bounded; embedded images are restored in their original representation.
- Choose encrypted local history or a session-only, in-memory history. In memory mode, supported single image files explicitly copied from Finder can be previewed and restored as file references, provided the original file is still accessible and unchanged. Unsupported, remote, symlinked and unavailable files are skipped; this is not a general file manager.

## Privacy and limitations

- No network access, telemetry, automatic update service, cloud sync, Accessibility or keyboard-monitoring permissions. The one global shortcut uses the macOS hotkey API. macOS may independently request clipboard access.
- Encrypted history uses AES-256-GCM in the App Sandbox with a local, non-syncing 256-bit Keychain key. The encrypted mode supports images up to 8 MiB each; the memory mode supports images up to the total 32 MiB budget. Pins count toward the same limits. File references are never persisted.
- Session-only history and pins disappear when the app exits. It is not a promise of secure RAM or swap erasure. Switching to memory mode is not a guarantee of erasing a previously encrypted vault.
- History is hidden and recording suspended on sleep, display sleep, lock or inactive sessions; recovery requires active-session evidence. Manual pause remains in effect. Some lock indicators are undocumented macOS behavior, so do not rely on the app as a security boundary.
- Clipboard items marked by their source as sensitive or transient are skipped. Unmarked secrets can still appear as ordinary clipboard text; pause recording before copying anything confidential.
- Deletion affects AlphaCopy's history only, not the system clipboard, backups, another app or the original Finder file. Access to an encrypted vault after replacing an ad hoc build can depend on the signing identity and Keychain availability. If access fails, do not delete the original vault to resolve it.

## Build from source

Requirements: macOS 14 or later and Apple Command Line Tools or Xcode. No third-party dependencies.

```sh
bash ./build-local.sh
.build/manual/LocalClipboardSmoke --self-test-fixture
bash ./verify-package.sh
```

The local build is `build.noindex/AlphaClipboard.app` for the current Mac architecture and is ad hoc signed. The included checks use synthetic data, not the general clipboard. A distributable binary requires Developer ID signing, notarization and Gatekeeper verification; do not disable macOS protections.

To enable launch at login, use the app's menu or System Settings → General → Login Items & Extensions. To replace a local build, quit the app first, retain the previous build and use the same bundle identifier and signing identity. Recheck login items, Keychain access and history before removing your backup.

## License

MIT. The original source and icon are part of this project.
