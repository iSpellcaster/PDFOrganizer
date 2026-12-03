# PDF Organizer

Native macOS app (SwiftUI + PDFKit + SQLite) to organize and search the PDFs on your Mac.

## Run it

Requirements: macOS 13 or newer, Xcode 15 or newer (or the Command Line Tools with Swift 5.9+).

**In Xcode:** open `Package.swift` (double-click it, or `open Package.swift`), pick the *PDFOrganizer* scheme and *My Mac*, press ⌘R.

**As an app:** in Terminal, inside this folder:

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open "build/PDF Organizer.app"
```

Drag `build/PDF Organizer.app` into `/Applications` to keep it. The first time it scans a folder in Documents, Desktop or Downloads, macOS asks for permission.

## Features

- **Libraries**: each library has one or more managed folders (scanned with subfolders). Switch libraries from the toolbar.
- **Covers**: page 1 by default; *Change Cover…* in the inspector or the context menu lets you pick any page.
- **Tags**: stored as **Finder tags** on the files, so they show up in Finder and Spotlight and stay with the file.
- **ISBN and DOI** are detected automatically during background indexing (offline): from the PDF's embedded metadata, the first pages (copyright page / article header) and, for ISBNs, the last pages (back cover). ISBNs are validated by their check digit and stored as ISBN-13; with several editions listed, the eBook/PDF one is preferred. Both fields are editable in the detail view; your edits are never overwritten. *Detect Again* re-runs detection for one PDF; the ↗ buttons open Open Library or doi.org.
- **Edit Info** (pen button next to the title): edit title, author(s) and publication year. Title and author are written into the PDF file (safely: temp copy, check, replace); the year is stored in the library, since PDFs have no standard field for it. If the PDF has a DOI or ISBN, **Autofill** looks it up online and fills in the fields (DOI: doi.org; ISBN: Open Library, with the Deutsche Nationalbibliothek filling gaps). Nothing is saved until you click OK.
- **Rename files** with the *Rename…* button next to the file name in the detail view, the thumbnail context menu or the Document menu. The extension is kept; tags, rating, cover and ISBN/DOI stay.
- **Managing tags in the sidebar**: **+** in the Tags header creates a tag (optionally adding it to the selected PDFs). Tags created this way stay in the list even while no PDF has them. Right-click a tag to rename or delete it (deleting removes it from all PDFs and smart views, never the PDFs themselves).
- **Tags from subfolders** (per library, in *Edit Library*): PDFs get a tag for each subfolder they are in below the managed folder, e.g. `Studies/Math/Linear Algebra/paper.pdf` → `Math`, `Linear Algebra`. You can limit it to the first 1–3 levels. Applied to new PDFs as they're found, and once to existing PDFs when you switch it on. It only adds tags, never removes them.
- **Drop PDFs from Finder onto the grid** to add them to the library: they're moved into the folder that holds most of the PDFs currently shown (or the library's first folder if the view is empty) and get the tags that all shown PDFs share, plus the tag(s) of the current tag or smart view. Hold ⌥ to copy instead of move. Name clashes get " 2", " 3"… A banner shows the destination and tags before you drop.
- **Smart views**: choose required tags; results are grouped by each of their other tags. A PDF with two extra tags appears in both groups; PDFs without extra tags are under *Other*. Click a group header to collapse it.
- **Rating**: 0–5 stars.
- **Full-text search**: titles, authors, file names, tags and the text inside the PDFs (SQLite FTS5). Results are ranked by relevance and show the matching passage.
- **PDF viewer**: set the default app in *Settings* (⌘,), override it per library in *Edit Library*, or use *Open With* in the context menu.
- Folders are watched; new, changed, moved and deleted files (and tags changed in Finder) are picked up automatically.

## Keyboard

| Key | Action |
|---|---|
| Click / ⌘-click / ⇧-click | Select / toggle / range |
| Double-click, Return, ⌘O | Open in the viewer |
| Space, ⌘Y | Quick Look |
| T, ⌘T | Tag editor for the selection |
| 0–5, ⌘0–⌘5 | Set rating |
| ⌘⌫ | Move to Trash (asks first; restore from the Trash in Finder) |
| ⇧⌘A | Select all |
| ⇧⌘R | Show in Finder |
| ⌘R | Rescan |
| ⇧⌘N / ⌥⌘N | New library / new smart view |

You can also drag PDFs from the grid onto a tag in the sidebar.

## Where data lives

- `~/Library/Application Support/PDFOrganizer/libraries.json`: the list of libraries
- `~/Library/Application Support/PDFOrganizer/<id>.sqlite`: per-library index (ratings, cover choice, smart views, full-text index)
- `~/Library/Caches/PDFOrganizer/Covers`: cached cover images (safe to delete)

Ratings and cover choices are keyed by a fingerprint of the file's content, so they survive renaming or moving a file within the library's folders.

## Signing and notarization

`scripts/build-app.sh` signs the app with the first **Developer ID Application** certificate in your keychain (hardened runtime, secure timestamp). Without such a certificate it signs ad hoc, which is fine on your own Mac. A Developer ID signature also lets macOS remember folder permissions across rebuilds.

To give the app to others without Gatekeeper warnings, notarize it:

1. One-time: create an app-specific password at appleid.apple.com (Sign-In and Security → App-Specific Passwords), then store the credentials in your keychain:
   ```bash
   xcrun notarytool store-credentials "notary" --apple-id you@example.com --team-id YOURTEAMID
   ```
   (Paste the app-specific password when asked. Your team ID is the code in parentheses in the certificate name.)
2. Build, sign, notarize and staple:
   ```bash
   ./scripts/build-app.sh --notarize
   ```
   This notarizes and staples the app, then puts it into a signed and notarized disk image with an "Applications" shortcut (drag to install). Results, ready to share:
   - `build/PDF Organizer.dmg`: recommended; arrives intact however it's sent
   - `build/PDF Organizer.zip`: zip without macOS metadata, so any unzip tool extracts it correctly

   Two notarization rounds (app, then disk image) take a few minutes each.

Override the certificate with `SIGN_IDENTITY="…"` or the credential profile name with `NOTARY_PROFILE=…`.

## App icon

`Resources/AppIcon.svg` is the source; `AppIcon.icns` and `AppIcon.png` (1024 px) are rendered from it. `scripts/build-app.sh` puts the icon into the app. If the Dock still shows an old icon, run `killall Dock`.

## Code layout

```
Sources/PDFOrganizer/
  App/        app entry point, menu commands
  Model/      data types, AppModel (state + actions)
  Storage/    SQLite wrapper, per-library database, library registry
  Services/   folder scanner + text indexer, Finder tags, cover cache, viewer, folder watcher
  Views/      sidebar, grid, inspector, tag editor, editors, settings
```

## Ideas for later

OCR for scanned PDFs (Vision framework), tag colors, nested tags, list view with columns, reading progress, duplicate detection via the content fingerprint.
