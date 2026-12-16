<p align="center">
  <img src="assets/banner.svg" alt="Shotski. Take the shot. Keep your $$." width="100%"/>
</p>

# Shotski

Screenshots, screen recordings, GIFs, markup and a library that actually finds your stuff.

Free. Open source. Runs on your Mac. No account, no subscription, no tracking, and no network code in the app.

I've spent most of my adult life in SaaS and somehow ended up with a subscription for just about everything. I've also used Zapier's Zappy pretty much every day for years. I wanted something like it that could do more, so I started building it. Then I kept adding things I wanted, and it turned into something pretty damn useful. So here it is.

[Chad Rosh](https://github.com/chadrosh)

**Contributions welcome.** Found a way to make it better? [Open a PR](https://github.com/chadrosh/shotski/pulls). Run into a problem? [Open an issue](https://github.com/chadrosh/shotski/issues).

<p align="center"><img src="assets/demo.gif" width="860" alt="Shotski capturing a card statement, blacking out the name and card number, highlighting a $12.99 screenshot app, and adding a note: $156 a year for screenshots?"></p>

## How it works

Press **⌥⌘Z** and pick what to capture. Everything you save lands in one folder that Shotski reads and indexes on your Mac.

A screenshot opens in the editor first. **⌘S** saves it, **⌘C** copies it and **⌘P** pins it on top of your other windows. Copying or pinning doesn't save a file, so press **⌘S** if you'll want it later. Videos, GIFs and scrolling captures save when you finish.

```
                 ┌──────────────────────────────────────┐
                 │          ⌥⌘Z  Capture                │
                 │  area · window · full screen         │
                 └──────────────────┬───────────────────┘
                                    │
       ┌──────────────┬─────────────┼──────────────┐
       ▼              ▼             ▼              ▼
 ┌───────────┐  ┌───────────┐ ┌───────────┐ ┌────────────┐
 │Screenshot │  │  Video    │ │   GIF     │ │ Scrolling  │
 │    S      │  │    V      │ │    G      │ │  page  L   │
 └─────┬─────┘  └─────┬─────┘ └─────┬─────┘ └─────┬──────┘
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

## Using it with AI chats

Shotski has no chatbot in it and isn't connected to one. (Your Mac's own text recognition reads the words in your pictures, and that happens on your Mac.) It's handy there anyway: capture the thing, draw an arrow, black out anything private, press **⌘C** and paste the picture into any chat that takes images. Once it's pasted, that company's privacy rules apply.

## What it does

| Feature | What you get |
|---|---|
| Capture (**⌥⌘Z**) | Drag an area, click a window, or press ↩ for the full screen. **S** screenshot, **V** video, **G** GIF, **L** scrolling capture. Esc cancels. |
| Editor | Arrows, lines, boxes, circles, highlighter, pen, text, numbered steps, blur, solid redaction, spotlight and crop. One-key tools, undo, copy the text in an image, pin it on screen. |
| Text | Any installed font from 6 to 400 pt, bold and italic, and Plain / Outline / Shadow / Box styles. |
| Video and GIF | Pick a microphone and/or computer sound for a video, then press Start. Videos keep full Retina resolution, record at up to 30 or 60 fps and are normally saved as MP4. GIFs have no sound and play at up to 15 fps. If a GIF can't be made you get a video instead, and if a video can't be converted the original recording is kept. |
| Scrolling capture | Shotski scrolls the page, or you do, and it stitches one tall image. It keeps sticky headers and fixed side columns to one copy where it can. While it's scrolling for you, move the pointer off to pause. Done or Esc finishes, Cancel throws it away. It stops at about 25,000 pixels, or sooner if the area is more than 3,000 pixels wide. Pages that move can trip it up, so check the bottom of the picture. |
| Menu-bar dropdown | Your latest captures. Click a picture to edit it, or a video or GIF to open it. Hover to copy, show in Finder or pin a picture, or drag one into another app. |
| Library (**⌥⇧⌘L**) | Search screenshots by the words in them, and everything by file name, title, tags, notes and the app it came from, if Shotski captured it. |

## Download

1. Get **Shotski-x.y.z.dmg** from the [latest release](../../releases/latest).
2. Open it and drag **Shotski** into **Applications**.
3. Open Shotski. It lives in the menu bar (no Dock icon). If the menu bar is full, the icon can hide behind the notch; opening Shotski again shows the library.
4. The first time you capture, macOS asks for **Screen Recording** permission. Turn Shotski on in
   System Settings → Privacy & Security → Screen Recording, then capture again.

Requires macOS 15 or later. The app is built for Apple silicon and Intel, and has only been tested on Apple silicon so far.

Optional permissions, asked only when you use the feature:
- **Microphone**: to record your voice into videos.
- **Accessibility**: so scrolling capture can scroll the page for you. Without it, you scroll and Shotski stitches.

## Where your captures go

Captures are saved to `~/Pictures/Shotski`, and you can pick any folder in Settings (right-click the menu-bar icon).
If you pick a folder that already has pictures or videos in it, Shotski asks before adding them. After that, it adds new ones it
finds there each time it opens, unless you chose **Only New Captures**. It looks at PNG, JPEG, GIF, MP4 and MOV files, not
subfolders. Files are indexed where they sit; nothing is moved or renamed.

The library is a file on your Mac. For each capture it keeps the file's path, date and size, the app it came from, any title,
tags or notes you add, and, for pictures, the words in them. It isn't encrypted beyond what macOS does for your disk. Window
titles are only kept if you turn that on in Settings, and turning it off again doesn't remove the ones already kept. Moving a capture to the Trash from the library erases its entry.

**Hiding something private?** Use the solid black box. Blur is for looks: short text can sometimes be worked out from a blurred picture. Marking up a picture you saved earlier makes a new file, and the old one
stays as it was, secrets and all.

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

`.local.env` (not committed) can also set `BUNDLE_ID`. The clip above and the pictures on the site are drawn by the app's own windows on made-up screens, not recorded from anyone's Mac: `site/media/make.sh`. Releases are built with `scripts/release.sh`; see [RELEASING.md](RELEASING.md).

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

## Coming from Zappy?

Shotski was built as an open-source alternative to it. If your old captures are in a folder on your Mac, choose that folder in Settings and Shotski offers to add them, so you can search them with the rest. Shotski isn't made by Zapier or connected to it.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md), and run `scripts/check.sh` before opening a PR.
Found a security problem? See [SECURITY.md](SECURITY.md) and report it privately.
The one hard rule: keep it local-first. No network calls without a clear opt-in.

## Versions

See [VERSIONS.md](VERSIONS.md).

## License

[MIT](LICENSE)
