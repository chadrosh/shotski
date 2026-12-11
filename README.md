<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Shotski icon"></p>

# Shotski

A free, open-source screenshot and screen-recording app for the Mac menu bar, with a library that can search the words inside every capture.

Capture an area or a window, mark it up, record a video or GIF with sound, grab a whole scrolling page, and find any of it later by what it said.
Everything runs on your Mac. No account, no cloud, no tracking, and nothing is sent over the network.

<p align="center"><img src="docs/demo.gif" width="860" alt="Shotski editor: boxing a stat, numbering steps, redacting emails, highlighting, and adding a styled label with an arrow"></p>

## Download

1. Get **Shotski-x.y.z.dmg** from the [latest release](../../releases/latest).
2. Open it and drag **Shotski** into **Applications**.
3. Open Shotski. It lives in the menu bar (no Dock icon).
4. The first time you capture, macOS asks for **Screen Recording** permission. Turn Shotski on in
   System Settings → Privacy & Security → Screen Recording, then capture again.

Requires macOS 15 or later, on Apple silicon or Intel.

Optional permissions, asked only when you use the feature:
- **Microphone**: to record your voice into videos.
- **Accessibility**: so scrolling capture can scroll the page for you. Without it, you scroll and Shotski stitches.

## What it does

- **Capture** (**⌥⌘Z**): drag an area, click a window, or press ↩ for the full screen. Before you drag, press
  **V** for video, **G** for GIF, **L** for a scrolling capture, **S** for a screenshot. Esc cancels.
- **Editor**: arrows, lines, boxes, circles, highlighter, pen, text, numbered steps, blur, solid redaction, spotlight and crop.
  - Keys: V select/move · A arrow · L line · R box · O circle · H highlight · P pen · T text · N step numbers ·
    B blur · X solid black box · F spotlight · C crop.
  - Text has its own row: any installed font, any size, bold/italic, and Plain / Outline / Shadow / Box styles. ⇧↩ adds a line.
  - ⌘-click picks up a mark with any tool. Picking a color or size restyles the selected mark, and Delete removes it.
  - `[` and `]` change the size, and 1–8 pick a color. ⌘Z / ⌘⇧Z undo and redo.
  - ↩ saves and copies. ⌘C copies, ⌘⇧C copies the text in the image, and ⌘P pins the image on screen.
- **Video and GIF**: pick the area, choose a microphone and/or computer sound, then press Start. Nothing records until you do.
  Videos are full Retina resolution at 30 or 60 fps (Settings → Video quality). Click the red menu-bar icon or press ⌘⇧6 to stop.
- **Scrolling capture**: select a page and press Start. Shotski scrolls it and stitches one tall image.
  Sticky headers and fixed side columns appear once instead of repeating. Move the pointer off the area to pause, and press Esc or Done to finish.
- **Menu-bar dropdown**: click the icon for your latest captures. Click one to edit it, hover for copy, pin or Finder, or drag it into any app.
- **Library** (**⌥⇧⌘L**): every screenshot is read with on-device text recognition, so you can search by the words in it,
  plus file names, tags, notes and the app it came from. Filter by type, add notes and tags, and drag captures out.

Captures are saved to `~/Pictures/Shotski`, and you can pick any folder in Settings (right-click the menu-bar icon).
Files already in that folder are indexed where they sit; nothing is moved or renamed.

## Build from source

You need macOS 15 and Swift 6 (Xcode or just the Command Line Tools: `xcode-select --install`).

```sh
git clone https://github.com/chadrosh/shotski.git && cd shotski
./build.sh                 # builds, signs, installs ~/Applications/Shotski.app
```

macOS ties the Screen Recording permission to the app's signature. With the default ad-hoc signature, it asks again after
every rebuild. To avoid that, create a local signing identity once:

```sh
scripts/make-signing-identity.sh
echo 'SIGN_IDENTITY="Shotski Local Signing"' >> .local.env
```

`.local.env` (not committed) can also set `BUNDLE_ID`. The README demo is generated, not recorded: `.build/release/Shotski --demo docs/demo.gif` (made-up sample data). Releases are built with `scripts/release.sh`; see [RELEASING.md](RELEASING.md).

### Layout

| File | What it does |
|---|---|
| `Capture.swift` | Selection overlay on every screen, window picking, ScreenCaptureKit grabs |
| `Editor.swift` | Markup editor, renderer, text styles |
| `Recorder.swift`, `RecordSetup.swift` | Video/GIF recording (AVAssetWriter), mic and system audio |
| `ScrollCapture.swift` | Scrolling capture and the frame stitcher |
| `DB.swift`, `Library.swift`, `LibraryWindow.swift` | SQLite + FTS5 library, OCR, search UI |
| `Recents.swift`, `main.swift`, `Settings.swift` | Menu-bar dropdown, app delegate, preferences |

The library is SQLite at `~/Library/Application Support/Shotski/library.sqlite` (`captures` plus the FTS5 index `captures_fts`).
The `ai_summary` and `embedding` columns are reserved for future, opt-in AI features.

## Contributing

Issues and pull requests are welcome. Please keep it local-first: no network calls without a clear opt-in.

## License

[MIT](LICENSE)
