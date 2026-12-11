# Hyperfocal Import

A Mac app for the other end of Hyperfocal: put a card in your laptop and its photos go
where they belong.

- **RAW photos** are copied into your library on the server, filed by the date they were
  taken: `2026/1205` by default, and `2026/GRIII/12` for a Ricoh GR III. Both are settings.
- **JPEG and HEIF pictures** are uploaded to Immich through its API. They are not put in
  the library. (With no Immich address set, they stay on the card.)
- **Videos and everything else** are left on the card.
- **The share is mounted for you.** If your library's share has dropped, the app mounts
  it again from the server's address before it reads or writes anything.

macOS 13 or later, Apple Silicon or Intel.

![The preview: where every file on the card would go](../docs/screenshots/import-preview.png)

## Install

In Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash
```

It goes to `~/Applications/Hyperfocal Import.app`. Run the same line to update. From a
checkout instead (needs the Command Line Tools: `xcode-select --install`):

```sh
git clone https://github.com/au12/Hyperfocal && Hyperfocal/mac-import/install.sh
```

The first time, macOS asks whether the app may read removable volumes (your cards) and
network volumes (the share), and connect to devices on your local network (Immich and
Hyperfocal). The app isn't notarized, so macOS asks these again after each update, and may
ask for your login keychain's password before the app reads the Immich key.

## Set up

Settings opens the first time (later: **⌘,**).

1. **Library.** Connect the share in Finder once, then **Choose…** the folder that holds
   your year folders, for example `/Volumes/Photo/Library`. The share's server, name and
   user are read from it. To always connect by address, replace the server with its
   address (`10.0.10.5`). **Test** mounts the share if needed and tries writing to it.
   macOS asks for the share's password the first time and keeps it in your keychain; the
   app never sees it.
2. **Folders.** `{YYYY}/{MM}{DD}` for every camera, and one line per camera that has a
   folder of its own (`GR III` → `{YYYY}/GRIII/{MM}`; it also matches a GR IIIx). A camera
   matches when its name, as the photo records it, contains the text; capitals don't
   matter.
3. **Immich & Hyperfocal.** Immich's address and an API key (Immich → Account Settings →
   API Keys; it only needs the permission `asset.upload`). Optionally Hyperfocal's
   address and password, so it looks for the new photos as soon as an import is done.
4. **General.** Whether the app opens when a card goes in, whether it starts importing
   without asking, and what happens afterwards.

## Using it

Insert a card. The window lists where every file on it would go before anything is
copied: each library folder with its count, what goes to Immich, what is already
imported, and what stays on the card. **Import** does it; the bar shows the file, the
speed and the time left. **Stop** stops at once: what is finished stays, and the file in
hand is dropped, never left half-copied.

When it is done:

- A summary says what was copied, uploaded, already there, and what failed and why.
- You are asked whether to **delete the imported photos from the card**. The answer is No
  unless you click Delete. Only photos that were copied and checked are deleted; videos
  and anything that wasn't imported always stay.
- The card is ejected, if everything went well and that is turned on.
- Hyperfocal is asked to look for the new photos.

![After an import: the summary, and the question about the card](../docs/screenshots/import-question.png)

**Choose Folder…** imports from any folder instead of a card.

### Which date files a photo

1. The EXIF capture time, exactly as the camera's clock wrote it. It is never shifted to
   another time zone, so a photo taken at 11 pm is filed under that day.
2. With no EXIF date: the file's creation date (its modified date when the card recorded
   no creation date).
3. With neither: the day of the import.

The preview marks every photo that isn't filed by its EXIF date.

### What it won't do

- **Replace a file.** A photo whose name is taken by a *different* photo in that folder is
  imported as `IMG_0001-2.CR3` beside it.
- **Count a copy before checking it.** Each photo is copied under a hidden temporary name,
  read back from the server and compared with what came off the card (SHA-256), and only
  then given its name. A copy that doesn't match is thrown away and made again.
- **Import a photo twice.** The app remembers every photo it imported, so a card read
  again adds nothing. Photos imported some other way (your server's own script) are
  recognised by content.
- **Bring back a reject.** A photo you rejected in Hyperfocal sits in `_Rejected` beside
  the others and counts as imported. A photo you moved or removed after importing is left
  alone too; the preview says how many there are and can import them again.
- **Write into a share that isn't there.** If the share drops during an import, the app
  notices before the next photo, mounts it again and carries on. It never creates the
  library's folder on your Mac's own disk.
- **Delete from the card unasked**, or delete anything that isn't proven to be on the
  server.

### When the server is slow or away

Off by default: **Always import to this Mac first** (Settings → General).

On by default: when the server can't be reached, or photos are reaching it at under
5 MB a second with more than five minutes to go (both numbers are settings), the app
**offers to hold the rest of that import on this Mac**. Unanswered for two minutes, it
carries on as it was. Held photos are copied and checked like any other into
`~/Pictures/Hyperfocal Import`, laid out as they will be in the library, and delivered
to the server when it can be reached again while the app is open (or with **Deliver
Now**). The app doesn't push held photos over a metered connection or right back at a
link it just found slow. Held photos can't be deleted from the card until they are on
the server.

### Opening when a card goes in

**Settings → General → Open Hyperfocal Import** adds a small background item that macOS
starts whenever a disk is connected. It looks for a camera card (a volume with a `DCIM`
folder) and opens the app on it; nothing keeps running in between. With **Start importing
without asking** on as well, a card is imported as soon as it is read.

## From Terminal

The app's own program is also a command-line tool; it prints JSON.

```sh
APP=~/Applications/Hyperfocal\ Import.app/Contents/MacOS/HyperfocalImport
"$APP" --plan /Volumes/EOS_DIGITAL        # where everything would go; changes nothing
"$APP" --import /Volumes/EOS_DIGITAL      # import with the app's settings
"$APP" --deliver                          # send what is held on this Mac
"$APP" --library-check                    # mount the library as set up and try writing to it
"$APP" --open-on-insert on                # the background item (on, off or status)
"$APP" --help
```

## Where it keeps things

| | |
|---|---|
| `~/Library/Application Support/Hyperfocal Import/settings.json` | the settings |
| `~/Library/Application Support/Hyperfocal Import/imported.jsonl` | every photo it imported or holds |
| `~/Library/Logs/Hyperfocal Import/import.log` | what each import did (**File → Show Log**) |
| `~/Pictures/Hyperfocal Import` | photos held for the server |
| login keychain, “Hyperfocal Import” | the Immich key and Hyperfocal's password |

## Uninstall

```sh
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/uninstall.sh | bash
```

It removes the app, its background item, its settings and its saved keys. Photos are
never touched; if some are still held on this Mac, they and the record of them stay.

## Development

| | |
|---|---|
| `Sources/Core` | the import itself, Foundation only: reading dates and cameras, filing rules, the verified copy, duplicates, holding and delivering, Immich and Hyperfocal, the command line |
| `Sources/App` | the Mac parts: the window, mounting the share (NetFS), cards, the keychain, the background item |
| `test.sh` | unit tests of the core (`Tests/main.swift`); runs on a Mac and on Linux |
| `build.sh` | builds `build/Hyperfocal Import.app`, universal, ad-hoc signed |
| `check.sh` | imports end to end from the command line into a scratch library and stand-in Immich and Hyperfocal (`Tests/mock_servers.py`) |
| `check-mac.sh` | a card as macOS mounts it (a disk image), a HEIF picture, and with `SHARE=1` a share that is dropped and mounted again |
| `Tests/window.sh` | opens the app, imports through its window and takes pictures of it (the two above are from it, with the tests' card) |

`.github/workflows/mac-import.yml` runs all of them on every change to `mac-import/` and
publishes `HyperfocalImport.zip` to the rolling `import-latest` pre-release that `get.sh`
installs from.
