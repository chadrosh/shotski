<p align="center">
  <img src="assets/banner.svg" alt="Shotski: free screenshots and recordings for your Mac" width="100%"/>
</p>

# Shotski

A free, open-source screenshot and screen-recording app for the Mac menu bar, with a library that can search the words inside your screenshots. Everything runs on your Mac. No account, no cloud, no tracking, and nothing is sent over the network.

Built by [Chad Rosh](https://github.com/chadrosh) as a replacement for Zapier's Zappy, which he used every day.

**Contributions welcome.** Found a way to make it better? [Open a PR](https://github.com/chadrosh/shotski/pulls). Run into a problem? [Open an issue](https://github.com/chadrosh/shotski/issues).

<p align="center"><img src="assets/demo.gif" width="860" alt="Shotski editor: boxing a stat, numbering steps, redacting emails, highlighting, and adding a styled label with an arrow"></p>

## How it works

Press **⌥⌘Z**, pick what to capture, and everything you make lands in one folder that Shotski reads and indexes on your Mac.

```
                 ┌──────────────────────────────────────┐
                 │          ⌥⌘Z  Capture                │
                 │  area · window · full screen         │
                 └──────────────────┬───────────────────┘
                                    │
       ┌──────────────┬─────────────┼──────────────┬──────────────┐
       ▼              ▼             ▼              ▼              ▼
 ┌───────────┐  ┌───────────┐ ┌───────────┐ ┌────────────┐ ┌────────────┐
 │Screenshot │  │  Video    │ │   GIF     │ │ Scrolling  │ │  Pin on    │
 │    S      │  │    V      │ │    G      │ │  page  L   │ │  screen    │
 └─────┬─────┘  └─────┬─────┘ └─────┬─────┘ └─────┬──────┘ └────────────┘
       ▼              │             │             │
 ┌───────────┐        │             │             │
 │  Editor   │        │             │             │
 │ mark up,  │        │             │             │
 │ blur, crop│        │             │             │
 └─────┬─────┘        │             │             │
       └──────────────┴──────┬──────┴─────────────┘
                             ▼
                 ┌──────────────────────────────────────┐
                 │   Your folder  +  Library  ⌥⇧⌘L      │
                 │   on-device text recognition (OCR),  │
                 │   search by any word, tags, notes    │
                 └──────────────────────────────────────┘
```

## What it does

| Feature | What you get |
|---|---|
| Capture (**⌥⌘Z**) | Drag an area, click a window, or press ↩ for the full screen. **S** screenshot, **V** video, **G** GIF, **L** scrolling capture. Esc cancels. |
| Editor | Arrows, lines, boxes, circles, highlighter, pen, text, numbered steps, blur, solid redaction, spotlight and crop. One-key tools, undo, copy the text in an image, pin it on screen. |
| Text | Any installed font and size, bold and italic, and Plain / Outline / Shadow / Box styles. |
| Video and GIF | Pick a microphone and/or computer sound for a video, then press Start. Videos keep full Retina resolution at 30 or 60 fps. GIFs have no sound and play at 15 fps. |
| Scrolling capture | Shotski scrolls the page and stitches one tall image. Sticky headers and fixed side columns appear once. Move the pointer off to pause, Done or Esc to finish, Cancel to throw it away. |
| Menu-bar dropdown | Your latest captures. Click to edit, hover to copy, pin or show in Finder, or drag into any app. |
| Library (**⌥⇧⌘L**) | Search screenshots by the words in them, and everything by file name, title, tags, notes and the app it came from. |

## Download

> The first signed release is on its way. Until it's up, [build from source](#build-from-source): it takes about two minutes.

1. Get **Shotski-x.y.z.dmg** from the [latest release](../../releases/latest).
2. Open it and drag **Shotski** into **Applications**.
3. Open Shotski. It lives in the menu bar (no Dock icon). If the menu bar is full, the icon can hide behind the notch; opening Shotski again shows the library.
4. The first time you capture, macOS asks for **Screen Recording** permission. Turn Shotski on in
   System Settings → Privacy & Security → Screen Recording, then capture again.

Requires macOS 15 or later, on Apple silicon or Intel.

Optional permissions, asked only when you use the feature:
- **Microphone**: to record your voice into videos.
- **Accessibility**: so scrolling capture can scroll the page for you. Without it, you scroll and Shotski stitches.

## Where your captures go

Captures are saved to `~/Pictures/Shotski`, and you can pick any folder in Settings (right-click the menu-bar icon).
If you pick a folder that already has pictures or videos in it, Shotski asks before adding them. Files are indexed where they
sit; nothing is moved or renamed.

The library is a file on your Mac. For each capture it keeps the file's path, date and size, the app it came from, any title,
tags or notes you add, and, for pictures, the words in them. It isn't encrypted beyond what macOS does for your disk. Window
titles are only kept if you turn that on in Settings. Moving a capture to the Trash from the library erases its entry.

**Hiding something private?** Use the solid black box. Blur is for looks: short text can sometimes be worked out from a blurred picture.

## Build from source

You need macOS 15 and Swift 6 (Xcode or just the Command Line Tools: `xcode-select --install`).

```sh
git clone https://github.com/chadrosh/shotski.git && cd shotski
./build.sh                 # builds, signs, installs ~/Applications/Shotski.app (quit Shotski first)
```

macOS ties the Screen Recording permission to the app's signature. With the default ad-hoc signature, it asks again after
every rebuild. To avoid that, create a local signing identity once:

```sh
scripts/make-signing-identity.sh
echo 'SIGN_IDENTITY="Shotski Local Signing"' >> .local.env
```

`.local.env` (not committed) can also set `BUNDLE_ID`. The README demo is generated, not recorded: `.build/release/Shotski --demo assets/demo.gif` (made-up sample data). Releases are built with `scripts/release.sh`; see [RELEASING.md](RELEASING.md).

### Layout

| File | What it does |
|---|---|
| `Capture.swift` | Selection overlay on every screen, window picking, ScreenCaptureKit grabs |
| `Editor.swift` | Markup editor, renderer, text styles |
| `Recorder.swift`, `RecordSetup.swift` | Screen recording, mic and system audio, recovery after a crash |
| `MovieWriter.swift`, `MovieExport.swift` | Writing the video file, mixing sound, making GIFs |
| `ScrollCapture.swift` | Scrolling capture and the frame stitcher |
| `DB.swift`, `Library.swift`, `LibraryWindow.swift` | SQLite + FTS5 library, OCR, search UI |
| `Recents.swift`, `main.swift`, `Settings.swift` | Menu-bar dropdown, app delegate, preferences |

The library is SQLite at `~/Library/Application Support/Shotski/library.sqlite` (`captures` plus the FTS5 index `captures_fts`).
The `ai_summary` and `embedding` columns are reserved for future, opt-in AI features.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md), and run `scripts/check.sh` before opening a PR.
Found a security problem? See [SECURITY.md](SECURITY.md) and report it privately.
The one hard rule: keep it local-first. No network calls without a clear opt-in.

## Versions

See [VERSIONS.md](VERSIONS.md).

## License

[MIT](LICENSE)
