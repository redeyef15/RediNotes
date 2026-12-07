# RediNotes

> **Web app:** see [`docs/`](docs/README.md). It runs on Mac, iPad and iPhone from GitHub Pages, with no Apple developer account.

A personal organizer for Mac: shelves hold folders, and each folder is a free-form page
where you can type anywhere, drop in files (PDFs show their first page), paste pictures
and links, and move everything wherever you like. One search box finds anything,
including text inside PDFs.

## Where your data lives

Everything is stored as normal folders and files in `~/Documents/RediNotes`:

- each **shelf** is a folder,
- each **folder** on a shelf is a subfolder,
- the files you add are copied into that subfolder,
- the page layout (positions, text boxes, links) is in a hidden `.page.json` file.

With iCloud "Desktop & Documents Folders" turned on, this syncs to your other devices.
The app asks iCloud to keep local copies so it works offline. Names starting with `_` or
`.` are ignored by the app.

## Running it

Requires Xcode 16 or newer and macOS 13 or newer.

1. Double-click `RediNotes.xcodeproj`.
2. Press the ▶ Run button (or ⌘R).

To build from Terminal: `xcodebuild -project RediNotes.xcodeproj -scheme RediNotes -configuration Release -derivedDataPath build build`,
then the app is at `build/Build/Products/Release/RediNotes.app`.
