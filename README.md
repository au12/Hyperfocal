<p align="center">
  <img src="assets/icon-512.png" width="112" alt="Hyperfocal icon" />
</p>

<h1 align="center">Hyperfocal</h1>

<p align="center">
  Fast, self-hosted RAW photo culling and library management for Unraid and Docker.<br />
  Fastest viewing and culling, library management, and XMP that the other apps can read.
</p>

![Hyperfocal library view](docs/screenshots/desktop-library.jpg)

Point Hyperfocal at a plain `Year/Event` folder library of RAW files (CR2, CR3, DNG, NEF, ARW, RAF, RW2, PEF and more), JPEG and HEIC/HEIF, then browse, check and cull it from any browser on your network, phone included.

- **It never changes or deletes an original.** Ratings, labels, picks, keywords, captions, locations and names go into standard XMP sidecars, and rejects are moved into a `_Rejected` sub-folder. Every change can be undone.
- **Culling help runs on the RAW data.** Bursts become stacks topped by their best frame, and blur, closed eyes and clipping are flagged.
- **The AI runs on your server.** Search by what a photo shows, and find the people, dogs and cats in your photos. It runs on the CPU or an NVIDIA GPU, and no photo leaves your network.
- **A Mac app** imports camera cards into the library and opens photos in your editor.

## What it does

**View and cull** ([details](docs/features.md#viewing-and-culling-fastrawviewer-style))
- Press `J` to switch between the camera's embedded JPEG (instant) and the real RAW, developed from the sensor data. At 75% zoom and above you get full sensor resolution.
- Clipping is measured on the raw data per channel, calibrated against FastRawViewer. You also get exposure overlays, focus peaking, shadow boost, highlight inspection, linear mode and exposure correction. These tools only change what you see.
- Compare view puts 2–4 photos side by side with synced zoom. Zoom stays put from photo to photo, and holding an arrow key scrubs through photos.
- Rate 0–5, add colour labels, pick and reject. Use FastRawViewer or Lightroom/Excire shortcuts, and change any of them.

**Culling help** ([details](docs/features.md#culling-help-excire-style)). Turn it on with **Cull** (`Shift+C`). Nothing is ever rejected for you.
- Bursts and runs of attempts become one stack showing the best frame. **Keep best** (`Shift+K`) rejects the rest in one undoable step.
- Possible rejects are marked: *Blurry* (the subject's sharpness, measured on the RAW), *Eyes closed*, *Clipped* and *Too dark*.
- `V` lines up every face across a series, to find the frame where nobody blinked.

**Library** ([details](docs/features.md#library-management-excire-style))
- See your folders exactly as they are on disk, plus a timeline, saved collections and hand-ordered albums.
- Full-text search and filters (rating, label, camera, lens, keyword, date, GPS, people…). With the ✦ AI switch, describe what is in a photo ("dog on the beach") to search by content, or use *Find similar*.
- Edit XMP/IPTC for one photo or many, manage keywords across the library, place photos on a map or geotag them from a GPS track.
- **Duplicates report:** exact copies, near-duplicates, look-alikes and series.
- **Archive integrity monitor:** every original is hashed and checked again over time. Changes, missing files and unreadable files are reported (optionally via ntfy, Gotify or a webhook). Nothing is ever repaired or deleted.

**People & pets** ([details](docs/people-and-pets.md))
- Faces, dogs and cats are found and grouped by who they are. Name a group once, and new photos of that person or pet are suggested for a yes or no.
- Names go to the sidecars as `People|Name` / `Pets|Name` keywords and MWG face regions, so Lightroom, digiKam and Excire can read them. Names those apps already wrote come in.

**Everywhere**
- Dark and light themes, and a mobile layout built for one-handed culling. It can be added to the home screen and keeps offline copies over HTTPS.
- Optional password, and it works under a sub-path.

## Screenshots

**Culling:** series as stacks with the best frame marked, and the faces of a series side by side (`V`).

![Culling](docs/screenshots/desktop-culling.jpg)

| RAW view, exposure overlays and the RAW histogram | Faces side by side across a series |
| --- | --- |
| ![RAW view](docs/screenshots/desktop-raw.jpg) | ![Faces side by side](docs/screenshots/desktop-faces.jpg) |
| **Search by content:** “a cat sleeping on a bed” | **An album, on its way to Immich** |
| ![Search by content](docs/screenshots/desktop-search.jpg) | ![An album and Send to Immich](docs/screenshots/desktop-albums.jpg) |
| **People & pets** | **A dog named in the single view** |
| ![People & pets](docs/screenshots/desktop-people.jpg) | ![A dog named](docs/screenshots/desktop-pets.jpg) |
| **Locations** | **Duplicates** |
| ![Locations](docs/screenshots/desktop-map.jpg) | ![Duplicates report](docs/screenshots/desktop-duplicates.jpg) |

On a phone: the grid, culling, and people & pets.

| | | |
| --- | --- | --- |
| ![Mobile layout](docs/screenshots/mobile.jpg) | ![Culling on a phone](docs/screenshots/mobile-culling.jpg) | ![People & pets on a phone](docs/screenshots/mobile-people.jpg) |

<sub>Demo photos: the author's own landscapes and animals, CC0 photos of people by [freestocks.org](https://www.flickr.com/photos/135396164@N05/), CC0 RAW samples from [raw.pixls.us](https://raw.pixls.us/), and CC0 pet photos from Flickr via [Openverse](https://openverse.org/). None is AI-generated or altered; the closed eyes are as shot. The names are invented.</sub>

## Install on Unraid

1. In the server's terminal (the `>_` icon), save the template:
   ```bash
   wget -O /boot/config/plugins/dockerMan/templates-user/my-Hyperfocal.xml \
     https://raw.githubusercontent.com/au12/Hyperfocal/main/unraid/hyperfocal.xml
   ```
   Or copy [`unraid/hyperfocal.xml`](unraid/hyperfocal.xml) there by hand.
2. In **Docker**, click **Add Container** and pick **Hyperfocal** from the **Template** list.
3. Set **Photo library** to the share with your Year folders, for example `/mnt/user/Photos`.
4. Keep **AppData** on the cache pool (`/mnt/cache/appdata/hyperfocal` is best). The index and thumbnails live there. The `cache` folder can be left out of backups because it rebuilds itself.
5. Click **Apply** and open the web UI.

The first scan reads only metadata. Thumbnails are built in the background, newest years first, and any folder you open jumps the queue. The AI features are on by default. Their models (about 1.7 GB) download into AppData on first start. **NVIDIA GPU:** install the *Nvidia Driver* plugin (driver 580+), add `--runtime=nvidia` under **Extra Parameters**, and set **NVIDIA_VISIBLE_DEVICES** to the GPU's UUID. See [setting it up](docs/people-and-pets.md#setting-it-up).

The image is `ghcr.io/au12/hyperfocal:latest` (amd64). It is rebuilt on every change and weekly for security fixes. Releases are also published as `:X.Y.Z` and `:X.Y`, after the full test suite (including a 300,000-photo library) passes.

## Docker Compose

```yaml
services:
  hyperfocal:
    image: ghcr.io/au12/hyperfocal:latest
    container_name: hyperfocal
    ports:
      - "8080:8080"
    volumes:
      - /mnt/user/Photos:/photos             # add :ro for a pure viewer
      - /mnt/user/appdata/hyperfocal:/config
    environment:
      PUID: "99"
      PGID: "100"
      UMASK: "000"
      # HYPERFOCAL_PASSWORD: "change-me"
      # AI features (on by default; models download into /config/ml on first use):
      # HYPERFOCAL_ML: "false"            # turn them all off
      # HYPERFOCAL_ML_DEVICE: "auto"      # cpu, cuda or auto
      # Send to Immich (optional, see below):
      # HYPERFOCAL_IMMICH_URL: "http://immich-server:2283"
      # HYPERFOCAL_IMMICH_API_KEY: "..."
      # HYPERFOCAL_IMMICH_LIBRARY_PATH: "/mnt/media/photos"   # if Immich reads this library
    restart: unless-stopped
    # An NVIDIA GPU for the AI features (NVIDIA Container Toolkit, driver 580 or newer):
    # deploy:
    #   resources:
    #     reservations:
    #       devices:
    #         - driver: nvidia
    #           count: 1
    #           capabilities: [gpu]
```

## Behind Nginx Proxy Manager

Add a proxy host pointing at `http://<server-ip>:8080`. Nothing else is needed.

To keep it LAN-only:
- Attach an NPM **Access List** that allows only your LAN subnet. Check from a phone on mobile data that you get *403 Forbidden*. A DNS name that only resolves inside your network is not enough on its own.
- Unless Cloudflare or CloudFront sits in front of NPM, set `IP_RANGES_FETCH_ENABLED=false` on the NPM container. Otherwise a request relayed through them can claim a LAN address.
- Set `HYPERFOCAL_PASSWORD` if other people share the network, or as a second lock.

Only map tiles and place search leave your network: the browser fetches them from OpenStreetMap.

## Hyperfocal Import (Mac)

**[⬇ Download HyperfocalImport.pkg](https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.pkg)**: the latest build, signed and notarized. Open it to install, or run this in Terminal (it downloads and opens the installer):

```bash
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash
```

One Mac app with two jobs. The full guide is in [mac-import/README.md](mac-import/README.md).

### Import a card (Mac)

Put a card in. RAW photos are filed in the library by the date they were taken (`2026/1205`, or per camera, such as `2026/GRIII/12`). JPEGs go to Immich, and videos stay on the card.

- It shows where every file will go first, proves each copy against the card, never replaces a file, and never brings back a photo you rejected.
- It can mark JPEGs as favorites in Immich by the stars you gave them in the camera, from as many stars as you choose, or by protecting them, for cameras without stars like the GR III.
- It remounts the library's share if it has dropped. JPEGs go first. If the server is slow or away, it can hold the RAW photos, or everything, on the laptop and send them later.
- Afterwards it asks whether to clear the imported photos off the card (default No), and tells Hyperfocal to look for them.

![Hyperfocal Import: the preview of a card](docs/screenshots/import-preview.png)

### Open in your editor (Mac)

Press **⌘E** on a photo to open the original in DxO PhotoLab, Photoshop, Capture One or any Mac app, or show it in Finder. It opens straight from the share, with nothing copied. Set it up in **Settings → Open in** (the library folder as your Mac mounts it, and your editors). If your editor writes XMP, check that it keeps Hyperfocal's fields (picks, faces, people) before turning that on. [More](docs/integrations.md#open-in-your-editor-mac).

## Send to Immich

Set `HYPERFOCAL_IMMICH_URL` and `HYPERFOCAL_IMMICH_API_KEY`. The key needs `asset.read`, `asset.upload`, `album.read`, `album.create` and `albumAsset.create`. Then select photos or an album and choose *Send to Immich*, into a new or existing album.

- Photos Immich already has are reused, never uploaded twice. If Immich reads this library as an external library, set `HYPERFOCAL_IMMICH_LIBRARY_PATH` to the path Immich sees it at.
- RAW files go as a full-size JPEG with their metadata (or as the original, if you choose). Nothing in the library changes, and nothing in Immich is changed or deleted. [More](docs/integrations.md#send-to-immich).

## Send to Lenticular

[Lenticular](https://github.com/au12/lenticular) merges a handheld burst (8+ frames) into one image with up to twice the resolution and less noise. Run it next to Hyperfocal, map the same photo share into both containers (read-only is fine), and set `HYPERFOCAL_LENTICULAR_URL` to its address as your browser reaches it. *Send to Lenticular* then appears for selected frames and for a series. The merged images come back through the share. [More](docs/integrations.md#send-to-lenticular).

## Working alongside Excire Foto, Lightroom and Bridge

Hyperfocal reads EXIF, embedded XMP and sidecar XMP (sidecars win), and writes standard fields to `IMG_1234.xmp`:

| What | XMP field | Read by |
| --- | --- | --- |
| Rating | `xmp:Rating` | Excire, Lightroom, Bridge, Capture One, darktable |
| Colour label | `xmp:Label` | Excire, Lightroom, Bridge |
| Pick flag | `xmpDM:pick` (Lightroom Classic 13.2+) | Lightroom |
| Reject rating (`Alt+Delete`) | `xmp:Rating` = −1 | Bridge |
| Keywords | `dc:subject`, `lr:hierarchicalSubject` | all of the above |
| Title, caption, creator, copyright | `dc:title`, `dc:description`, `dc:creator`, `dc:rights` | all of the above |
| Location | `exif:GPS*`, `photoshop:City/State/Country`, `Iptc4xmpCore:Location/CountryCode` | all of the above |
| People and pets | `People\|Name` / `Pets\|Name` keywords, MWG regions, `Iptc4xmpExt:PersonInImage` | keywords: all; regions: Lightroom Classic, digiKam |

**Excire Foto, for two-way sync:**
- Turn on **Always use sidecar files** and, on the Metadata tab, **Load keywords from analyzed photos**.
- Use **Save Metadata** to write Excire's edits to the sidecars (Hyperfocal picks them up on its next rescan), and **Load Metadata** to pull in Hyperfocal's.

In Lightroom, use *Metadata → Save Metadata to File* and *Read Metadata from File*.

A RAW and its same-name JPEG/HEIF are one photo and share one sidecar. darktable/digiKam-style `IMG_1234.CR3.xmp` sidecars are renamed to `IMG_1234.xmp` (set `HYPERFOCAL_RENAME_SIDECARS=false` if you still edit in darktable). [Sidecar rules in detail](docs/excire-lightroom.md).

## Safety

Hyperfocal was written for an archive that must not be damaged. These rules are enforced in code:

1. **Originals are never opened for writing and never deleted.** The app and the API have no delete function at all.
2. **Only two kinds of change exist:** writing XMP sidecars, and moving a photo (with its sidecar and twins) into or out of `_Rejected`.
3. **Moves are rename-only.** They never overwrite, roll back as a group on any error, and are refused across file systems. They are never turned into copy-then-delete.
4. **Sidecars are backed up before every change and every change is journaled**, so each one can be undone. Writes change only the fields you edited, so edits made in Excire or Lightroom meanwhile are kept.
5. **The library is never chowned or chmodded.**
6. **Risky decoders are kept at arm's length.** LibRaw and libheif run in a short-lived helper process, so a damaged file can only fail its own request. The AI engine gets JPEG copies, never your files.
7. **Read-only mode** turns every write off. It starts automatically when the library is mounted read-only, or force it with `HYPERFOCAL_READONLY=true`.

Every push runs an end-to-end test of every write path that compares each original byte for byte. The file parsers are fuzzed weekly. [Safety in detail](docs/safety.md).

## Configuration

The settings you're most likely to need. The [full list](docs/configuration.md) covers caching, threads, the integrity monitor, alerts, the AI and debug mode.

| Variable | Default | Meaning |
| --- | --- | --- |
| `HYPERFOCAL_PASSWORD` | – | Optional single password for the UI |
| `HYPERFOCAL_READONLY` | `false` | `true` disables every write |
| `HYPERFOCAL_REJECT_DIR` | `_Rejected` | Reject sub-folder name |
| `HYPERFOCAL_RESCAN_MINUTES` | `15` | How often to re-check the library (`0` = only at start-up) |
| `HYPERFOCAL_ML` | `true` | `false` turns every AI feature off: nothing is downloaded or run |
| `HYPERFOCAL_ML_DEVICE` | `auto` | `cpu`, `cuda`, or `auto` |
| `HYPERFOCAL_ALERT_URL` | – | Integrity alerts: an ntfy topic, a Gotify `…/message` URL, or any webhook |
| `HYPERFOCAL_IMMICH_URL` / `_API_KEY` | – | [Send to Immich](#send-to-immich) |
| `HYPERFOCAL_LENTICULAR_URL` | – | [Send to Lenticular](#send-to-lenticular) |
| `HYPERFOCAL_DEBUG` | `false` | [Debug mode](docs/debug.md): detailed telemetry for finding errors and slow spots |
| `TZ` | `UTC` | Time zone, for the nightly integrity window |
| `PUID` / `PGID` / `UMASK` | `99` / `100` / `000` | Unraid's `nobody:users`; `000` lets Excire still edit sidecars over SMB |

Viewer preferences (theme, shortcuts, JPEG or RAW first, overlays…) are set per browser in the app's Settings.

## Keyboard shortcuts

Press `?` or `F1` in the app for the full list, where any shortcut can be changed. The FastRawViewer preset is the default; the Lightroom/Excire preset is a click away. The most used:

| | |
| --- | --- |
| `←` `→` · `Enter` / `Esc` | Previous / next · open / back to the grid |
| `J` · `Z` | RAW ↔ embedded JPEG · fit ↔ 100% |
| `0`–`5` · `6`–`9` | Rating · colour label |
| `Delete` · `Ctrl+Z` | Reject · undo |
| `C` | Compare the selected photos |
| `Shift+C` · `Shift+K` · `V` | Culling on/off · keep the best of a series · faces side by side |
| `⌘E` | Open in your editor (Mac) |

[All shortcuts, both presets](docs/shortcuts.md).

## Limitations

- The RAW view is half resolution until 75% zoom. X-Trans and other non-Bayer sensors stay at half resolution (use the JPEG view for pixel checks), and get an approximate development.
- Lens corrections stored as DNG opcodes (phones, drones, some Leicas) aren't applied to the RAW view.
- HEIC files get every viewing and culling feature but none of the RAW tools.
- The first AI pass is slow on a CPU (about 1–1.5 s a photo on 2 cores, so roughly a day and a half per 100,000 photos). New imports are done within minutes. Pets of the same breed and colour need more review than people.
- There's no AI keywording: search by content finds photos without writing keywords. Keep Excire for that.
- Culling's sharpness catches missed focus and shake. To choose between two sharp frames, look at 100%.

[All limitations](docs/features.md#limitations).

## More documentation

| | |
| --- | --- |
| [Features in detail](docs/features.md) | Everything the viewer, culling, library and interface do |
| [People & pets](docs/people-and-pets.md) | How recognition works, naming and reviewing, what is written, models, GPU and AI settings |
| [Immich, Lenticular and the Mac app](docs/integrations.md) | The integrations in full |
| [Sidecars and other apps](docs/excire-lightroom.md) | Field mapping, sidecar naming, Excire and Lightroom setup |
| [Safety](docs/safety.md) | Every rule, and how it is tested |
| [Configuration](docs/configuration.md) | Every environment variable |
| [Keyboard shortcuts](docs/shortcuts.md) | Both presets, full screen |
| [Performance](docs/performance.md) | Timings and how the server is built |
| [Debug mode and troubleshooting](docs/debug.md) | Telemetry, reports, the sidecar check, `hyperfocal inspect` |
| [Development](docs/development.md) | Building, testing, fuzzing, releasing |
| [Hyperfocal Import](mac-import/README.md) | The Mac app's full guide |
| [Roadmap](ROADMAP.md) | What's planned |

## Credits

[FlashRaw](https://crates.io/crates/flashraw) and [LibRaw](https://www.libraw.org/) (RAW), [libheif](https://github.com/strukturag/libheif) and [libde265](https://github.com/strukturag/libde265) (HEIC), [libjpeg-turbo](https://libjpeg-turbo.org/), [ExifTool](https://exiftool.org/) by Phil Harvey (sidecar writing), [Leaflet](https://leafletjs.com/), [OpenStreetMap](https://www.openstreetmap.org/copyright) and [Nominatim](https://nominatim.org/) (maps), [Inter](https://rsms.me/inter/) by Rasmus Andersson, and [Augenblick](https://github.com/orohde/Augenblick) for design inspiration. [FastRawViewer](https://www.fastrawviewer.com/) and [Excire Foto](https://excire.com/) inspired the workflows.

AI models, all licensed for commercial use: [YuNet](https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet) (MIT), [AuraFace](https://huggingface.co/fal/AuraFace-v1), [RF-DETR](https://github.com/roboflow/rf-detr), [pet-recognition-base](https://huggingface.co/open-noodle/pet-recognition-base), [SigLIP 2](https://huggingface.co/google/siglip2-base-patch16-224) and [MediaPipe Face Landmarker](https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker) (Apache-2.0). They run with [ONNX Runtime](https://onnxruntime.ai/) (MIT) through [ort](https://ort.pyke.io/), with Hugging Face's [tokenizers](https://github.com/huggingface/tokenizers) and preprocessing that follows [OpenCV](https://opencv.org/)'s.

## License

MIT. See [LICENSE](LICENSE). The Docker image also contains LibRaw (LGPL-2.1 / CDDL), libheif and libde265 (LGPL-3.0), used as unmodified shared system libraries under their own licenses, and ONNX Runtime's shared library (MIT) and the two MediaPipe models (Apache-2.0).
