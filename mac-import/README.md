# Hyperfocal Import

A Mac app for the other end of Hyperfocal. It does two things:

**It files a card's photos.** Put a card in your laptop and its photos go where they belong.

- **RAW photos** are copied into your library on the server, filed by the date they were
  taken: `2026/1205` by default, and `2026/GRIII/12` for a Ricoh GR III. Both are settings.
  Their sidecars go with them: DxO PhotoLab's `IMG_0001.CR3.dop` and an XMP file
  (`IMG_0001.xmp`, `IMG_0001.CR3.xmp`), so edits made before the import aren't lost.
- **JPEG and HEIF pictures** are uploaded to Immich through its API. They are not put in
  the library. (With no Immich address set, they stay on the card.)
- **Videos and everything else** are left on the card.
- **The share is mounted for you.** If your library's share has dropped, the app mounts
  it again from the server's address before it reads or writes anything.

**It opens photos from Hyperfocal in your editor.** Hyperfocal's **Open in** (**⌘E**) opens a
photo's original in DxO PhotoLab, Photoshop, Capture One… or shows it in Finder, straight
from the library share as your Mac mounts it. This app does the opening, unseen: no
window and no Dock icon. See [Open in your editor](#open-in-your-editor). Until December
2026 a separate app, Hyperfocal Opener, did this; installing this one replaces it.

The two are independent: you can use Open in without setting up importing, and the other
way round.

macOS 13 or later, Apple Silicon or Intel.

![The preview: where every file on the card would go](../docs/screenshots/import-preview.png)

## Install

Download **[HyperfocalImport.pkg](https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.pkg)**
and open it. Or, in Terminal (downloads the same installer to ~/Downloads and opens it):

```sh
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash
```

The installer puts the app in `/Applications/Hyperfocal Import.app` and opens it when it's
done.

To update, click **Check for Updates** at the bottom right of the window, next to the
version (or Hyperfocal Import → Check for Updates…). When there's a newer build it
downloads its installer, checks that it's signed with the same Developer ID and
notarized, and installs it in place after macOS asks for your password; the app quits and
opens again as the new version. It isn't offered while photos are being imported or
delivered. Installing the package again by hand works too: Installer asks you to quit a
copy that is open (it won't quit while importing). An older copy in `~/Applications` from the previous
script installer is removed, and so is Hyperfocal Opener; your settings, saved keys and
the folders and editors you allowed carry over, and "Open when a card is inserted" is
pointed at the new copy.

Without the installer: the release's `HyperfocalImport.zip` holds the app and
`install.sh`, or from a checkout (needs the Command Line Tools: `xcode-select --install`):

```sh
git clone https://github.com/au12/Hyperfocal && Hyperfocal/mac-import/install.sh
```

The first time, macOS asks whether the app may read removable volumes (your cards) and
network volumes (the share), and connect to devices on your local network (Immich and
Hyperfocal). The app is signed with a Developer ID and notarized, so macOS remembers your answers
across updates.

## Import a card: set up

Settings opens the first time you open the app (later: **⌘,**).

1. **Library.** Connect the share in Finder once, then **Choose…** the folder that holds
   your year folders, for example `/Volumes/Photo/Library`. The share's server, name and
   user are read from it. If Finder had it connected by its Bonjour name
   (`Tower._smb._tcp.local`), the app looks up the server's address and keeps that
   instead: on one network that took writes from 7.5 MB/s to 111 MB/s. A share that is
   connected by its Bonjour name is connected again by the address when nothing is
   using it. **Test** mounts the share if needed, tries writing to it, and says how fast
   it takes writes.
   macOS asks for the share's password the first time and keeps it in your keychain; the
   app never sees it.
2. **Folders.** `{YYYY}/{MM}{DD}` for every camera, and one line per camera that has a
   folder of its own (`GR III` → `{YYYY}/GRIII/{MM}`; it also matches a GR IIIx). A camera
   matches when its name, as the photo records it, contains the text; capitals don't
   matter.
3. **Immich.** Its address and an API key (Immich → Account Settings → API Keys; it only
   needs the permission `asset.upload`). **Favorites** are here too (see
   [Favorites from the camera's stars](#favorites-from-the-cameras-stars)).
4. **Hyperfocal** (optional). Its address and password: it then checks each copy on the
   server, so RAW photos cross the network once instead of twice (see
   [How fast it goes](#how-fast-it-goes)), and looks for the new photos as soon as an
   import is done. **Test** says whether your Hyperfocal can check copies.
5. **Cards.** Whether the app opens when a card goes in, whether it starts importing
   without asking, and what happens afterwards.
6. **Holding.** What a card's import usually does, when holding is offered, and when held
   photos are sent (see [Holding photos on this Mac](#holding-photos-on-this-mac)).

![The settings: Holding](../docs/screenshots/import-settings.png)

(**Open in** lists what Hyperfocal's Open in may use; see [below](#open-in-your-editor).)

## Import a card: using it

Insert a card. The window lists where every file on it would go before anything is
copied: each library folder with its count, what goes to Immich, what is already
imported, and what stays on the card. Three buttons say what happens next:

- **Import** uploads the JPEGs to Immich first, then copies the RAW photos to the library.
- **Hold RAW** uploads the JPEGs now and keeps the RAW photos on this Mac, to send later.
- **Hold All** keeps everything on this Mac, to send later.

They are always there, whatever **Settings → Holding** says; that setting only decides
which one is highlighted (and used when a card imports by itself).

While it runs, the window shows both steps, JPEGs and RAW, with how many of each are done,
the speed and the time left. **Stop** stops at once: what is finished stays, and the files
in hand are dropped, never left half-copied. If Immich can't be reached, the RAW photos can
still be imported without it.

When it is done:

- A summary says what was copied, uploaded, already there, and what failed and why.
- You are asked whether to **delete the imported photos from the card**. The answer is No
  unless you click Delete. Only photos that were copied and checked are deleted; videos
  and anything that wasn't imported always stay.
- The card is ejected, if everything went well and that is turned on.
- Hyperfocal is asked to look for the new photos.

![After an import: the summary, and the question about the card](../docs/screenshots/import-question.png)

**Choose Folder…** imports from any folder instead of a card.

### How fast it goes

Several files move at once: **three copies to the library and four uploads to Immich**.
One at a time, the network sits idle while the card is read, while the server puts a
file on its disk, and while Immich files a picture; with a few in hand it stays busy.
What sets the pace then is the slowest of the card, the network and the server.

- **Pictures** cross the network once.
- **RAW photos** cross it once when Hyperfocal's address is set (Settings →
  Hyperfocal), and twice when it isn't. A copy only counts once it is proven to be what
  came off the card. Hyperfocal sits next to the library, so it can prove that where
  the copy lies; without it the app has to read every copy back over the network, and
  the library fills at about half of what the link can carry.

**How Hyperfocal checks a copy.** The app works out each photo's SHA-256 while it reads
the card. When the copy is written and the server has put it on its disk, the app asks
Hyperfocal for the SHA-256 of that copy; Hyperfocal reads the file from its own disk and
answers. If the two are the same, the copy gets its name. Hyperfocal can only ever say
yes: when it can't be asked, doesn't find the copy, or answers anything else, the app
reads that copy back and compares it itself, as it does without Hyperfocal. After three
in a row it stops asking for the rest of that import.

- It needs a Hyperfocal newer than v0.6.0 (the `latest` image has it). An older one is
  noticed, and the copies are read back.
- Hyperfocal has to look at the same folder the app files into, or at a folder above it.
  The app finds out at the start of each import: it leaves a small hidden file in the
  library, asks Hyperfocal whether it sees it, and takes it away again. The log says
  which way the copies are being proven, and **Test** under Hyperfocal's address says so
  beforehand.
- To have every copy read back regardless: turn off **Check copies on the server** (Settings → Hyperfocal).

When an import is done, the summary says how fast each part went, and the log (**Show
Log**) says more: how fast the card was read, how fast the server took the copies and
stored them, and how they were checked. How many files move at once is in **Settings →
Advanced** (1 to 8 each).

### When this Mac sleeps or the network drops

While photos are moving, the Mac doesn't go to sleep by itself. Closing the lid still
puts it to sleep, and then nothing moves.

- **On waking, the import picks up by itself.** Uploads that were cut off are sent
  again at once, on new connections, instead of waiting out a dead one; the server is
  tried for up to 45 seconds while the network comes back, and nobody is asked anything.
- **A connection that drops mid-import** is tried again the same way, for 15 seconds.
- **Only if the server stays away** does the question come (try again, hold on this
  Mac, or stop). It goes away by itself, and the import carries on, as soon as the
  server answers again.
- **Nothing is lost or doubled.** A copy that was cut off sits under a hidden temporary
  name, never counts, and is made again from the start. A picture Immich had already
  taken when the connection went is recognised by its checksum, not uploaded twice.

### Sidecars

Edit a folder of photos on your Mac (in DxO PhotoLab, Lightroom, Capture One…) and then
import it: the edits come along. With **Copy sidecars** on
(Settings → Folders; it is on by default):

- `IMG_0001.CR3.dop`, `IMG_0001.CR3.xmp` and `IMG_0001.xmp` beside a RAW photo go into
  the library beside its copy, checked like the photo.
- They are renamed with the photo: when `IMG_0001.CR3` becomes `IMG_0001-2.CR3`
  because the name is taken, its sidecar becomes `IMG_0001-2.CR3.dop`.
- A sidecar never replaces a file already in the library, and goes only with a photo
  that is being imported (not one that is already there).
- Held photos keep their sidecars beside them in the holding folder, including ones an
  editor adds while they wait, and deliver them with the photo.
- Deleting from the card takes the sidecars that were copied along with their photos;
  a sidecar without a photo stays.

### Favorites from the camera's stars

Rate photos in the camera, and their JPEGs arrive in Immich as favorites. Turn on **Photos
rated in the camera** (Settings → Immich; it is off by default) and choose the fewest stars that count: **1 star and up** takes every rated
picture, **3 stars and up** those with 3, 4 or 5, and **5 stars** only those with five.

- The stars are read from the photo itself, where Canon, Nikon, Sony and Panasonic
  cameras write them (`xmp:Rating`).
- A JPEG shot together with a RAW photo (`IMG_0001.JPG` beside `IMG_0001.CR3`) takes the
  RAW's stars when it has none of its own. A JPEG without a RAW photo goes by its own.
- The preview says which pictures will be favorites, and the summary how many are.
- It applies to pictures as they are uploaded. What is already in Immich isn't changed,
  so rate before you import: a picture rated after it was imported is skipped as already
  there.
- Held pictures keep their stars, and the setting at the time of delivery decides.
- The API key needs nothing more than `asset.upload`.

**By protecting them instead**: turn on **Photos protected in the camera**
(off by default) and protect the photos you want in playback. It works with any
camera, and is the way to do it with one that has no star ratings, like the Ricoh GR III.
Protecting the RAW or the JPEG counts for both. With both switches on, either makes a favorite.
Protecting marks the files on the card as locked, so it only works from the card, not from
photos sent through a phone. If you have the app delete imported files from the card, the protected
ones go too, once they are proven to have arrived.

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
  compared with what came off the card by SHA-256 (by Hyperfocal on the server when it
  can, otherwise by reading the copy back), and only then given its name. A copy that
  doesn't match is thrown away and made again. A picture counts once Immich lists the
  checksum of what came off the card (SHA-1).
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

### Holding photos on this Mac

Holding is for when the server is slow or out of reach: the photos are copied to this Mac
and checked now, so the card is free, and sent to the server later.

- **You choose it** with **Hold RAW** or **Hold All** on the import page. **Settings →
  Holding → Usual import** makes one of them the usual way.
- **It is offered** when photos reach the server at under 5 MB a second with more than five
  minutes to go (both are settings): *Hold RAW* keeps uploading the JPEGs and holds only the
  RAW photos, *Hold All* holds everything that is left. Unanswered for two minutes, the
  import carries on as it was. It is also offered when a server can't be reached, after it
  has been tried again for a while (see above).

**While photos are held**, a bar under the card picker says how many, of which kind, and when
they will be sent. **Review** opens their page: every held photo, where it will go, and

- **Send All Now**, JPEGs first, with the same progress as an import and a summary after;
- **Send JPEGs Only**, which leaves the RAW photos held;
- **Show in Finder**.

**They are also sent by themselves** when the server can be reached and the app is open;
**Settings → Holding → Send them automatically** turns that off. The app doesn't do this over a
metered network. Photos held because the server was slow, or because you asked for it that
once, wait until the Mac is on another network or the app is opened again. A card that goes in
while photos are being sent goes first, and sending carries on afterwards.

![The photos held on this Mac, and where they will go](../docs/screenshots/import-held.png)

Held photos are in `~/Pictures/Hyperfocal Import`, laid out as they will be in the library.
They can't be deleted from the card until they are on the server.

### Opening when a card goes in

**Settings → Cards → Open Hyperfocal Import** adds a small background item that macOS
starts whenever a disk is connected. It opens the app only for a camera card (a real card
or drive with a `DCIM` folder, which includes a camera that mounts as a drive) that has
just gone in and holds at least one photo not yet imported: RAW files, and JPEG/HEIF when
Immich is set up. Disk images (`.dmg` installers), shares, drives without `DCIM`, an empty
card, a card whose photos are all imported, and a card that was already in when something
else was mounted are left alone. Nothing keeps running in between. With **Start importing
without asking** on as well, a card is imported as soon as it is read.

Each decision is written to the log ("Card EOS_DIGITAL mounted: not opening the app, all
474 photos on it are imported already."), and `HyperfocalImport --inserted --dry-run`
(the program inside the app) says what it would do about each mounted volume right now.

## Open in your editor

In Hyperfocal, **Open in** opens a photo's original in your editor, or shows it in
Finder, straight from the library share as this Mac mounts it. Nothing is downloaded or
copied, so the editor's sidecars (DxO's `.dop`, for example) land next to the original.

A web page can't start an app, so Hyperfocal hands this app a `hyperfocal://` link and
the app does the rest. Started that way it shows no window and no Dock icon, and quits by
itself half a minute after the last link. If the library's share is the one set up in
this app and it has dropped, it is mounted again first.

### Set up

Nothing in this app. In Hyperfocal:

1. **Settings → Open in**.
2. **Library folder on this computer**: where this Mac mounts the library, for example
   `/Volumes/Photo/Library`. The line under it shows how a photo's path maps, so you can
   check it. It's kept per browser, since each computer can mount the share somewhere else.
3. **Test** shows that folder in Finder through this app.
4. **Editors**: app names as Finder shows them; capitals, spaces and punctuation don't
   matter, and the bundle's own file name works too (DxO installs `DXOPhotoLab10.app`, which
   Finder shows as *DxO PhotoLab 10*). A name without a version opens the newest version
   installed: `DxO PhotoLab` opens `DxO PhotoLab 10` (and 11 once you upgrade). A bundle
   identifier (`com.adobe.Photoshop`, or `com.dxo.PhotoLab` for the newest PhotoLab) or a
   full path to an `.app` also works. The first is the default.

The first time, the browser asks whether to open Hyperfocal Import (in Chrome, Edge and
Arc, tick **Always allow**; Safari may ask each time), and the app asks you to allow the
folder and each editor. After that it's one click or **⌘E**.

### Using it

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
  paths too, with a `D:\…` folder), with no app.

If nothing happens on the first try, Hyperfocal says so and links here: either the app
isn't installed, or the browser is waiting for you to allow it.

### What it allows

Any web page can fire a `hyperfocal://` link, so the app trusts nothing in the link:

- **You allow each folder and each app once.** It asks, naming the folder and the app with
  its path. **Settings → Open in** (in this app) lists what you allowed and can forget it
  all.
- **Only image files inside an allowed folder** are opened: RAW formats, JPEG, HEIC, TIFF,
  PNG, PSD and the like. Paths with `..`, absolute paths, and symlinks that lead out of
  the folder are refused, and so are scripts, apps and anything else.
- **Folders too broad to be a library** can't be allowed: `/`, `/Volumes`, `/Users`, your
  home folder, the system folders.
- It never changes, moves or deletes anything. It hands files to the app you chose or to
  Finder.

### The link

```
hyperfocal://open?v=1&root=/Volumes/Photo/Library&app=DxO%20PhotoLab&p=2019/Trip/IMG_1.CR3&p=…
hyperfocal://reveal?v=1&root=/Volumes/Photo/Library&p=2019/Trip/IMG_1.CR3
hyperfocal://reveal?v=1&root=/Volumes/Photo/Library        (the folder itself: Test)
```

Values are percent-encoded (`%20` for spaces, never `+`). `p` is a photo's path inside the
library, as Hyperfocal stores it. A link with `v` above 1 is from a newer Hyperfocal and
asks you to update the app.

## From Terminal

The app's own program is also a command-line tool; it prints JSON.

```sh
APP=/Applications/Hyperfocal\ Import.app/Contents/MacOS/HyperfocalImport
"$APP" --plan /Volumes/EOS_DIGITAL        # where everything would go; changes nothing
"$APP" --import /Volumes/EOS_DIGITAL      # import with the app's settings
"$APP" --import /Volumes/EOS_DIGITAL --copies 1 --uploads 1   # one file at a time, to compare speeds
"$APP" --import /Volumes/EOS_DIGITAL --read-back              # read every copy back, even if Hyperfocal could check it
"$APP" --import /Volumes/EOS_DIGITAL --no-sidecars            # leave .xmp and .dop sidecars behind
"$APP" --import /Volumes/EOS_DIGITAL --favorites 3            # favorites in Immich from 3 stars up (0: none)
"$APP" --import /Volumes/RICOH_GR --favorite-protected         # those protected in the camera
"$APP" --import /Volumes/EOS_DIGITAL --hold-raw                # JPEGs to Immich now, RAW held on this Mac (--hold: everything)
"$APP" --deliver                          # send what is held on this Mac
"$APP" --library-check                    # mount the library as set up, try writing to it, and how fast
"$APP" --immich-check                     # try Immich's address and API key, as the Test button does
"$APP" --hyperfocal-check                 # try Hyperfocal, and whether it can check copies in the library
"$APP" --open-on-insert on                # the background item (on, off or status)
"$APP" --check 'hyperfocal://open?v=1&root=…&app=DxO%20PhotoLab&p=…'   # what a link would do; opens nothing
"$APP" --apps /Volumes/Photo/Library/2025/IMG_1.CR3   # every app Open in finds, and the names each answers to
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
| preferences (`com.au12.hyperfocal-import`) | the folders and apps Open in was allowed |

## Uninstall

```sh
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/uninstall.sh | bash
```

It removes the app (wherever it was installed; the installer's copy in `/Applications`
belongs to the system, so it asks for your password), its background item, its settings,
its saved keys and what Open in was allowed. Photos are never touched; if some are still held on this Mac, they and the
record of them stay.

## Development

| | |
|---|---|
| `Sources/Core` | Foundation only: reading dates and cameras, filing rules, the verified copy, duplicates, holding and sending, Immich and Hyperfocal, the command line; and Open in's links, path checks and picking an app by name (`OpenIn.swift`) |
| `Sources/App` | the Mac parts: the window and its look (`Theme.swift`, after the web app's), mounting the share (NetFS), cards, the keychain, the background item, and taking links (`Links.swift`) |
| `test.sh` | unit tests of the core (`Tests/main.swift`, `Tests/OpenInTests.swift`); runs on a Mac and on Linux |
| `build.sh` | builds `build/Hyperfocal Import.app`, universal, ad-hoc signed |
| `apple-sign.sh` | in CI: signs the app with the Developer ID and the hardened runtime, and notarizes and staples the app and the installer (skips itself without the signing secrets) |
| `make_pkg.sh` | builds `build/HyperfocalImport.pkg` from the app: the installer's pages, backgrounds and scripts are in `pkg/` (`pkg/make_installer_art.py` redraws the backgrounds from the icon) |
| `check.sh` | imports end to end from the command line into a scratch library and stand-in Immich and Hyperfocal (`Tests/mock_servers.py`): several uploads at once, uploads that are cut off, an Immich that goes away and comes back, a sleep in the middle, and a Hyperfocal that checks the copies, looks elsewhere, answers wrongly or can't answer |
| `Tests/speed.sh` | measures one upload at a time against several, with the stand-in Immich behind a link of a given speed; a measurement, not a check |
| `check-open.sh` | what links would do (`--check`) against a scratch library: a symlink out, a script, a missing file, an unmounted share, too-broad folders, apps by name, bundle identifier and path |
| `check-mac.sh` | a card as macOS mounts it (a disk image), a full card several files at a time, a HEIF picture, and with `SHARE=1` a share that takes three copies at once (read back, and checked by a stand-in Hyperfocal that looks at the served folder), is dropped and mounted again, by an import and by a link, and goes away with copies under way |
| `Tests/window.sh` | opens the app, imports through its window, sends it links and takes pictures (the two above are from it, with the tests' card) |

`.github/workflows/mac-import.yml` runs all of them on every change to `mac-import/`, signs
and notarizes the app, builds and notarizes the installer, installs it on the runner the way
a user would (over an old copy in `~/Applications`), and publishes `HyperfocalImport.pkg`
and `HyperfocalImport.zip` to the rolling `import-latest` pre-release that `get.sh`
downloads from. The app's version is `1.1.<build number>`; Hyperfocal's own releases don't
change it.
