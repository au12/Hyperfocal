# Hyperfocal Opener

The small Mac app behind Hyperfocal's **Open in**: it opens a photo's original in your
editor (DxO PhotoLab, Photoshop, Capture One…) or shows it in Finder, straight from the
library share as your Mac mounts it. Nothing is downloaded or copied, so the editor's
sidecars (DxO's `.dop`, for example) land next to the original.

A web page can't start an app, so Hyperfocal hands the opener a `hyperfocal://` link and
the opener does the rest. It has no window and no Dock icon, runs only when Hyperfocal
asks, and quits on its own.

## Install

In Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac/get.sh | bash
```

It goes to `~/Applications/Hyperfocal Opener.app`. Run the same line to update. From a
checkout instead (needs the Command Line Tools: `xcode-select --install`):

```sh
git clone https://github.com/au12/Hyperfocal && Hyperfocal/mac/install.sh
```

macOS 12 or later, Apple Silicon or Intel.

## Set up

1. In Hyperfocal: **Settings → Open in**.
2. **Library folder on this computer**: where this Mac mounts the library, for example
   `/Volumes/Photo/Library`. The line under it shows how a photo's path maps, so you can
   check it. It's kept per browser, since each computer can mount the share somewhere else.
3. **Test** shows that folder in Finder through the opener.
4. **Editors**: app names as Finder shows them; capitals, spaces and punctuation don't
   matter, and the bundle's own file name works too (DxO installs `DXOPhotoLab10.app`, which
   Finder shows as *DxO PhotoLab 10*). A name without a version opens the newest version
   installed: `DxO PhotoLab` opens `DxO PhotoLab 10` (and 11 once you upgrade). A bundle
   identifier (`com.adobe.Photoshop`, or `com.dxo.PhotoLab` for the newest PhotoLab) or a
   full path to an `.app` also works. The first is the default.

The first time, the browser asks whether to open Hyperfocal Opener (in Chrome, Edge and
Arc, tick **Always allow**; Safari may ask each time), and the opener asks you to allow
the folder and each editor. After that it's one click or **⌘E**.

## Using it

- **⌘E** (Lightroom's Edit In key): open the photo in the single view, the compare view's
  active photo, the selection, or the photo under the grid cursor in the default editor.
  Changeable in the keyboard shortcuts (*Open in your editor*). *Show in Finder* has no
  key by default; give it one there if you like.
- **Single view**: the open button next to Send to Immich, and ▾ for the other editors,
  Show in Finder and Copy path.
- **Selection**: the ⋯ menu has the same.
- **Info panel → File**: the default editor, Finder, and Path.
- A RAW+JPEG pair opens as the RAW. Up to 200 photos open at a time.
- **Copy path** copies the path for this computer, and works on any computer (Windows
  paths too, with a `D:\…` folder), with no opener.

If nothing happens on the first try, Hyperfocal says so and links here: either the opener
isn't installed, or the browser is waiting for you to allow it.

## What it allows

Any web page can fire a `hyperfocal://` link, so the opener trusts nothing in the link:

- **You allow each folder and each app once.** It asks, naming the folder and the app with
  its path. Opening the opener by hand lists what you allowed and can forget it all.
- **Only image files inside an allowed folder** are opened: RAW formats, JPEG, HEIC, TIFF,
  PNG, PSD and the like. Paths with `..`, absolute paths, and symlinks that lead out of
  the folder are refused, and so are scripts, apps and anything else.
- **Folders too broad to be a library** can't be allowed: `/`, `/Volumes`, `/Users`, your
  home folder, the system folders.
- It never changes, moves or deletes anything. It hands files to the app you chose or to
  Finder.

The first time it looks on a share, macOS may ask whether Hyperfocal Opener may access
files on a network volume: allow it, since that's how it checks the photos are there.

## The link

```
hyperfocal://open?v=1&root=/Volumes/Photo/Library&app=DxO%20PhotoLab&p=2019/Trip/IMG_1.CR3&p=…
hyperfocal://reveal?v=1&root=/Volumes/Photo/Library&p=2019/Trip/IMG_1.CR3
hyperfocal://reveal?v=1&root=/Volumes/Photo/Library        (the folder itself: Test)
```

Values are percent-encoded (`%20` for spaces, never `+`). `p` is a photo's path inside the
library, as Hyperfocal stores it. A link with `v` above 1 is from a newer Hyperfocal and
asks you to update the opener.

To see what a link would do without opening anything:

```sh
~/Applications/Hyperfocal\ Opener.app/Contents/MacOS/HyperfocalOpener --check 'hyperfocal://open?v=1&root=…&app=DxO%20PhotoLab&p=…'
```

To see every app it finds and the names each one answers to (give a photo to include the
apps that can open it, wherever they're installed):

```sh
~/Applications/Hyperfocal\ Opener.app/Contents/MacOS/HyperfocalOpener --apps /Volumes/Photo/Library/2025/IMG_1.CR3
```

## Uninstall

```sh
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac/uninstall.sh | bash
```

It removes the app and what it remembers. From a checkout: `mac/uninstall.sh`.

## Development

| | |
|---|---|
| `Sources/Core.swift` | link parsing, path checks, picking an app by name (Foundation only) |
| `Sources/main.swift` | the app: Apple Event handler, approvals, opening, `--check` |
| `test.sh` | unit tests of `Core.swift` (`Tests/main.swift`) |
| `build.sh` | builds `build/Hyperfocal Opener.app`, universal, ad-hoc signed |
| `check.sh` | runs the built app's `--check` against a scratch library |

`.github/workflows/mac.yml` runs all three on every change to `mac/` and publishes
`HyperfocalOpener.zip` to the rolling `opener-latest` pre-release that `get.sh` installs from.
