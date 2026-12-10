# MenuNotes

MenuNotes is a lightweight macOS menu bar notes app built with SwiftUI and AppKit.

It keeps notes locally and optionally synchronizes them with the Apple Notes app through AppleScript.

## Features

- Menu bar launcher with no Dock icon
- Frameless, movable notes panel that works across desktop spaces
- Create, edit, search, and delete notes
- Rich text formatting, headings, lists, checklists, and monospaced text
- Automatic and manual synchronization with Apple Notes
- Local JSON storage in `~/Library/Application Support/MenuNotes`
- Conflict copies when both the local and Apple Notes versions change
- Universal macOS build for Apple Silicon and Intel

## Requirements

- macOS 13.0 or later
- Full Xcode installation (Xcode.app or Xcode-beta.app)
- Apple Notes automation permission

The first synchronization may prompt macOS to allow MenuNotes to control Apple Notes. Automation access can be reviewed under:

**System Settings > Privacy & Security > Automation**

## Build

Run:

```bash
./build.sh
```

The build script requires the full Xcode toolchain, not only the Command Line Tools. It produces:

```text
MenuNotes.app/
```

To launch the app:

```bash
open MenuNotes.app
```

## Build a DMG

Run:

```bash
./build-dmg.sh
```

This rebuilds the app and creates:

```text
dist/MenuNotes-1.0.dmg
```

To sign the app and DMG, set a codesigning identity:

```bash
SIGNING_IDENTITY="Developer ID Application: Your Name" ./build-dmg.sh
```

To notarize after signing, provide a notarization keychain profile:

```bash
SIGNING_IDENTITY="Developer ID Application: Your Name" \
NOTARY_PROFILE="Your Notary Profile" \
./build-dmg.sh
```

The `OUTPUT_DIR` and `DMG_PATH` environment variables can override the DMG output location.

## Usage

- Click the note icon in the menu bar to show or hide the panel.
- Right-click the menu bar icon for a compact menu.
- Use the search field to filter notes.
- Click the pencil button to create a new note.
- Use the format menu or toolbar for rich text styling.
- Use the sync button to synchronize immediately.

The app synchronizes periodically while running and saves notes locally as changes are made.

## Author

[Chidume Nnamdi](https://github.com/philipszdavido) is a full-stack and mobile developer with more than nine years of experience building web and iOS applications. He creates software across SwiftUI and Swift, JavaScript and TypeScript, C/C++, machine learning, cloud platforms, and developer tools.

- GitHub: [philipszdavido](https://github.com/philipszdavido)
- LinkedIn: [Chidume Nnamdi](https://www.linkedin.com/in/chidume-nnamdi/)
- YouTube: [Understanding Dev](https://www.youtube.com/channel/UCUCHv7YOQXWy2dsL-0IrlPw)
- Medium: [@kurtwanger40](https://medium.com/@kurtwanger40)
