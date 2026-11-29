# Where The GBs?

**“I lost 10 GB while I was working. Where did they go?”**

Where The GBs? is a small native macOS app that answers that question. It records a snapshot of your internal disk, then compares it with a later one to show exactly which folders grew, shrank, appeared or disappeared. It is read-only: it never deletes, moves or “cleans” anything.

![Occupied space view](docs/screenshots/occupied-light.png)

> Available in **English** and **French**. The app follows your macOS language; to choose another one, go to **System Settings → General → Language & Region → Applications**.

## Features

- **Disk Usage**: browse the whole data volume as a tree sorted by size, with a details panel (⌥⌘I).
- **Changes**: pick a reference snapshot and a later one to see what changed, with filters for increases and decreases.
- **History**: every snapshot stays on your Mac in a compact SQLite database, and you can delete any of them.
- **Accurate sizes**: hard links are counted once, APFS clones are flagged as shared space, and the scanner follows neither symbolic links nor mounted volumes.
- **Cloud-aware**: files that are only in the cloud are never downloaded. Each provider in `~/Library/CloudStorage` (iCloud Drive, Google Drive, OneDrive, Synology Drive…) can be included or excluded.
- **Private by design**: no network access, no telemetry, no AI. The contents of protected personal folders (Mail, Messages, Safari, Contacts…) are measured but never listed in the history.
- **JSON export** (⇧⌘E): export a snapshot and its reference, or the whole history, with paths, sizes, dates and interpretation notes, so you can analyse it in another tool.

![Evolution view](docs/screenshots/evolution-light.png)

## Requirements

- macOS 14 Sonoma or later, on Apple Silicon or Intel.
- **Full Disk Access**: without it, macOS hides protected folders and the snapshot would be incomplete. The app detects this, guides you to the setting and marks incomplete snapshots.

## Install

1. Download `WhereTheGBs.zip` from the [latest release](https://github.com/Axxxxpirine/Where-The-GBs/releases/latest). It is signed with a Developer ID and notarized by Apple.
2. Unzip it and move **Where The GBs?** to your Applications folder.
3. Open it, then add it under **System Settings → Privacy & Security → Full Disk Access** and relaunch it.

## How to use it

1. Click **Scan Disk** (⌘R). A full scan usually takes a few minutes.
2. This first snapshot becomes your reference.
3. When free space drops unexpectedly, scan again with the same cloud selection and open **Changes**.

Some details worth knowing:

- Only files and folders of at least 8 MB are recorded individually; smaller ones are grouped per folder, which keeps scans fast and the history small. All sizes still add up to their parent folders.
- Folder changes include their children, so the rows in Changes do not add up.
- “Appeared” and “Disappeared” mean an item is recorded in only one of the two snapshots: it may be new or deleted, or simply below the 8 MB threshold in the other one.
- Snapshots taken without Full Disk Access, with a different cloud selection or with an older version of the measurement rules are never compared with each other, to avoid false differences.
- The history lives in `~/Library/Application Support/Where The GBs/history.sqlite` and can only be read by your user account.

## Build from source

```sh
swift build
swift test
./scripts/build-app.sh            # dist/Where The GBs.app, ad hoc signature, for this Mac
```

The local bundle is signed ad hoc with the hardened runtime: the app holds Full Disk Access, so it must refuse injected libraries. macOS may ask you to grant Full Disk Access again after each rebuild.

You can also open `Package.swift` in Xcode and run the **WhereTheGBs** scheme. For a complete scan, use the bundle built by the script and grant it Full Disk Access.

`./scripts/render-ui-previews.sh` renders the screenshots in `docs/screenshots/` (English) and `docs/screenshots/fr/` (French) from synthetic data, without scanning anything or showing a window.

### Localization

The source strings are in English. Translations live in the string catalog `Support/Localizable.xcstrings`, compiled into the app bundle by the build script. After changing user-facing text, run `./scripts/update-strings.sh`: it adds the new strings to the catalog and lists the ones still missing a French translation. Other languages are welcome.

### Release

```sh
./scripts/notarize.sh             # universal build, Developer ID signature, notarization
```

The script picks the Developer ID Application certificate from your keychain (or `SIGN_IDENTITY`), notarizes the app with the Apple account signed in to Xcode, and writes `dist/WhereTheGBs.zip`.

## License

[MIT](LICENSE). Security reports: see [SECURITY.md](SECURITY.md).

A French version of this README is available in [README.fr.md](README.fr.md).
