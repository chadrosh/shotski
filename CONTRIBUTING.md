# Contributing

Thanks for wanting to make Shotski better. This covers how to build it, where things live, and how to send a change.

## Quick start

1. Fork the repo.
2. Create a branch (`feat/short-name` or `fix/short-name`).
3. Make your change.
4. Run `scripts/check.sh` (it builds the app, runs the automated tests and renders the demo with the real editor).
5. Open a PR with a sentence on what changed and how you tested it. Screenshots or a short GIF help a lot.

## Building

You need macOS 15 and Swift 6 (Xcode, or just the Command Line Tools: `xcode-select --install`).

```sh
./build.sh                 # build, sign, install ~/Applications/Shotski.app (quit Shotski first)
./build.sh --no-install    # build and sign only
UNIVERSAL=1 ./build.sh     # Apple silicon + Intel in one app
```

macOS ties Screen Recording permission to the app's signature, so an ad-hoc build asks again after every rebuild.
Run `scripts/make-signing-identity.sh` once and add the line it prints to `.local.env` to stop that.

## Where things live

| File | What it does |
|---|---|
| `Capture.swift` | Selection overlay, window picking, ScreenCaptureKit grabs |
| `Editor.swift` | Markup editor, renderer, text styles |
| `Recorder.swift`, `RecordSetup.swift` | Screen recording, mic and system audio, recovery after a crash |
| `MovieWriter.swift`, `MovieExport.swift` | Writing the video file, mixing sound, making GIFs |
| `ScrollCapture.swift` | Scrolling capture and the frame stitcher |
| `DB.swift`, `Library.swift`, `LibraryWindow.swift` | SQLite + FTS5 library, OCR, search window |
| `Recents.swift`, `main.swift`, `Settings.swift` | Menu-bar dropdown, app delegate, preferences |
| `Regressions.swift` | The automated tests |
| `SelfTest.swift`, `Demo.swift` | Command-line test hooks and the editor demo |

## Test hooks

The bare binary that SwiftPM builds (`.build/release/Shotski`) has a few flags for testing without clicking around.
`build.sh` leaves them out of Shotski.app, so nothing else on your Mac can use its Screen Recording permission.

- `--regressions` runs the automated tests on made-up data in a temporary folder. If you fix a bug, add a check here that fails without your fix.
- `--demo out.gif` marks up a made-up screenshot in the real editor and saves it as a GIF. (The README's clip comes from `site/media/make.sh`.)
- `--stitch tall.png out.png` simulates a scrolling capture of a tall image (fixed header, fixed side columns, a sticky bar that appears late) and reports how many pixels differ from the original. 0 is the goal.
- `--text-styles in.png out.png` draws every text style on an image.

The full list is at the top of `SelfTest.swift`. Run without a flag, the bare binary opens as the real app, with your real library.
`--rec` saves to it too.

## Rules

- **Local-first.** Never add a network call, analytics or crash reporting without a clear opt-in setting that is off by default.
- **No personal data in the repo.** Demo images use made-up data. Never commit real screenshots, keys, `.local.env` or `.release.env`.
- **Keep the shortcuts stable.** People build muscle memory around ⌥⌘Z and the one-key tools. Changing one needs a good reason in the PR.
- **Say what you didn't test.** Screen recording, microphone and Accessibility paths need a real Mac with permissions. If you couldn't test one, say so in the PR.
