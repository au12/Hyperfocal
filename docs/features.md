# Features in detail

The [README](../README.md) has the overview; this is everything Hyperfocal does, section by section.

## Viewing and culling (FastRawViewer-style)

- **Embedded JPEG or real RAW, on one key (`J`).** The camera JPEG appears instantly. The RAW view is developed from the sensor data, so what you judge is the real file, not the camera's rendering.
- **Two RAW decoders.** FlashRaw reads RAW files first, in-process. When it cannot read a file (a camera newer than it, or a damaged file), LibRaw takes over. A RAW view drawn by LibRaw says so on its histogram.
- **Full-resolution RAW for focus checks.** Zoomed in to 75% or more, the RAW view switches from half resolution to the full sensor resolution, demosaiced with RCD (the algorithm RawTherapee and darktable use) one tile at a time, nearest the centre first. Tiles are demosaiced on your device's graphics chip (instant exposure and tone changes) or on the server (smaller JPEG tiles); *Auto* uses the graphics chip on computers and the server on phones. Both give the same pixels to within one level.
- **Zoom tiles for everything else.** JPEG, HEIC, TIFF and PNG files, and a RAW file's embedded JPEG, zoom in through tiles too: past what the largest preview shows, the viewer asks only for the tiles in view, at a level of a pyramid (full size and its halvings) that fits the zoom, so a 45–100 MP image pans at 1:1 without ever loading whole.
- **Zoom stays put from photo to photo.** Zoomed in, moving to the next or previous photo keeps the zoom and the spot in the frame, so a burst can be checked at 100% frame by frame. `Z` goes back to fit.
- **Compare view.** Select 2–4 photos and press `C` to see them side by side, with zoom and pan synced at 100% (1:1 pixels) or separate. The active photo takes ratings, labels, picks and rejects; `↑`/`↓` steps it through the folder against the others, which makes picking the sharpest frame of a burst quick.
- **HEIC/HEIF** from phones and from cameras that shoot `.HIF`. Colours are converted properly: Display P3 to sRGB, and HDR (PQ/HLG) tone-mapped to SDR. RAW+HEIF pairs are grouped like RAW+JPEG.
- **View tools that never touch the file.** Every tool only changes what you see:
  - two levels of screen sharpening
  - focus peaking
  - over- and underexposure overlays
  - shadow boost
  - highlight inspection
  - linear mode
  - inverted colours
  - white balance (as shot, daylight or auto)
  - exposure correction in ⅓ and 1 EV steps
- **Calibrated against FastRawViewer.** The RAW rendering in every mode (normal, linear, shadow boost, highlight inspection), both sharpening levels and the exposure statistics were matched to FastRawViewer screenshots and stats of the same file.
- **Clipping measured on the raw data,** before white balance, per channel. This is the same idea as FastRawViewer's RAW-based over/underexposure display.
  - Canon's own white levels are read from the maker note, so pulled ISOs (160, 320, 640, 1250 …) clip where the sensor really does, not at the nominal 14-bit maximum.
  - The exposure stats count a sample as clipped where FastRawViewer does: for Canon, from 1.083 times the level that renders white; otherwise within 0.05 EV of saturation. Underexposed means a signal of less than 62 above black (14-bit scale), FastRawViewer's default.
  - The overexposure overlay marks from 0.22–0.45 EV below saturation, like FastRawViewer's, and it **follows the exposure correction**: at +1 EV it shows what would have clipped with a stop more exposure, and a negative correction shrinks it to what is clipped in the RAW data, never less.
  - Overlays are per channel: cyan, magenta or yellow for a clipped channel, red, green or blue for an underexposed one.
  - The underexposure overlay marks deep shadow, where every channel is underexposed (white). FastRawViewer marks a pixel when any one channel is, which also catches saturated colours and scenes under warm or coloured light (one channel is weak there though the picture is not dark); *Underexposure marks: Any channel* in Settings → Viewer shows it that way. Culling's *Too dark* counts deep shadow the same way, every channel underexposed.
  - The RAW histogram is drawn in EV below clipping, with the share of clipped and underexposed samples per channel.
- **Rate, label, pick, reject.** Ratings 0–5, colour labels, pick and reject flags.
  - Rejecting moves the photo, its sidecar and its JPEG/HEIF twin into a `_Rejected` sub-folder next to it, the way FastRawViewer does. A different photo that only shares the name (a TIFF saved as `IMG_1234.tif`, say) stays put.
  - Restore moves it back, and `Ctrl+Z` undoes anything.
- **Fast navigation.**
  - The next photos are prefetched, in the direction you are going.
  - Hold an arrow key to scrub: every photo shows as you pass it, from its thumbnail (loaded well ahead), and the full image loads as soon as you let go or stop. Only thumbnails load for the photos passed on the way, so the view never falls behind.
  - High-priority requests jump ahead of background work.
  - Developed RAW data stays in RAM, so switching between view tools takes 30–70 ms.
- **Selection like a file manager.** Click selects one photo, `Ctrl`/`⌘`-click adds or removes one, `Shift`-click selects a range (repeat it to grow or shrink the range), and dragging draws a selection rectangle (with `Shift` to add, `Ctrl`/`⌘` to toggle; the grid scrolls at the edges). `Shift` with the arrows, `Home`/`End` or `PgUp`/`PgDn` extends from the keyboard. A plain arrow key moves on to a single photo, as in Finder, Explorer and Lightroom.
- **Keyboard first.** You can pick FastRawViewer's default shortcuts or a Lightroom / Excire preset. Plain `0–5` and `6–9` work in both. Any shortcut can be changed in the shortcuts dialog (`F1`), and reset to the defaults.

## Culling help (Excire-style)

Turn culling on with **Cull** in the toolbar (`Shift+C`). Nothing is ever rejected for you: what Hyperfocal finds is shown and filtered, and every reject is still yours, undoable as always.

- **Series as stacks.** Each burst, run of attempts or panorama sweep at one moment becomes one tile showing its best frame and how many frames it holds. Frames up to 2 seconds apart stay together unless the scene clearly changes; after a longer pause (up to a minute) they must look alike, more so the longer the pause, judged by search by content's visual fingerprint and the perceptual hash. `Shift+G` unfolds a stack in place; *Unfold all* opens them all. The best frame is the one you rated or picked, else the one with the fewest closed eyes, then the sharpest.
- **Series review.** `Enter` or `R` on a stack (or a click on its count, or *Review N series*) shows the series' frames side by side, as large as the screen allows, with each frame's sharpness and problems and the best one marked, and why. `←`/`→` go through the frames, `↑`/`↓` to the series before and after, `Enter` opens a frame (the single view, its arrows and its filmstrip stay within the series), `Esc` goes back to the library on the series. **Keep best** (`Shift+K`) keeps the best frame, moves the rest to `_Rejected` as one undoable move and goes on to the next series; a frame can also be kept or rejected from its tile, or several selected frames kept together.
- **Possible rejects.** Every photo is measured once in the background (the ones on screen first), and the grid marks what may be wrong with it: *Blurry*, *Eyes closed*, *Clipped* or *Too dark*. The culling bar filters by them, alone or together with *Weaker frames* (every frame of a series but its best), so a shoot's likely rejects can be checked in one pass.
- **Sharpness of the subject, from the RAW.** Sharpness is measured where it matters: on the faces, else on the sharpest part of the frame, on the RAW's half-size development (one pixel per 2×2 sensor quad, so no demosaicing detail is invented). It compares how much each edge's energy drops when it is blurred a little more (a sharp edge loses a lot, a soft one hardly anything), along the strongest edges in four directions, with the sensor noise measured and taken out first so high ISO does not pass for detail. Scores are scaled to the same print size, so a 45 MP and a 20 MP frame compare fairly. Sort by *Sharpness* for the sharpest frames first, or reverse it for the softest.
- **Closed eyes.** With the AI features on (the default), every face large enough gets MediaPipe's face landmarks and blink scores; a photo where someone blinked or looked down is marked. Faces turned away are judged from the eye that is visible.
- **Faces side by side.** `V` in the single view lines up a close-up of every face across all frames of the series, each with its sharpness and eyes, the frame on screen outlined. The best frame for every person shows at a glance; click a face to go to its frame.
- **Clipping from the RAW data:** the share of the photo with a clipped channel, counted as the RAW histogram counts it. It is flagged from 5% (a blown sky or window, not a few speculars); the info panel shows any amount.
- **People filters.** How many people are in the photo (none, 1, 2, 3–5, 6+), portraits (one person, close) or groups (three or more), eyes open or closed. Faces too small to matter (under 2.5% of the frame's height) and doubtful detections, such as statues, are not counted.
- **Measurements in the info panel:** sharpness in words and as a score, and what it was measured on (the faces, a pet or the sharpest part); closed eyes; clipping and deep shadows; and the series the photo belongs to, its frames and its best one.
- **Advanced settings.** Settings → Advanced tunes the numbers behind all of this for your shooting: how series are cut (burst, longest pause, likeness after a pause, scene changes, fewest frames, mixed cameras) with a live preview of how many series they make of the folder open, how the best frame is chosen, when a photo counts as blurry, blinking, clipped or too dark, how close Find similar and search by content must be, and the Duplicates report's levels. The defaults were calibrated on a hand-labelled real shoot (669 RAWs: an event, wildlife, pets, flowers, the moon): 98% of the frames that belong together are joined, with no two scenes mixed.

## Library management (Excire-style)

- **Your folders, as they are.** The Year/Event (or Year/Month) tree is shown exactly as it is on disk. Any folder can be viewed with or without its sub-folders.
- **Timeline and saved collections.** Browse by capture date across folders (year, month, day), and save any search and filter combination as a collection, such as "5★ picks from 2019 with no location". Quick collections: Picks, Five stars, Without location, All rejected.
- **Albums.** Hand-picked photos from anywhere in the library, in an order of their own. `B` adds the photos you are on (or the selection) to the album you used last, `Shift+B` picks or creates one by typing, `Alt+B` takes photos out of the album shown. In an album, drag photos (or a selection) into place; a cover, a note and the albums' own order in the sidebar are yours to set. Albums only point at photos: deleting one, or taking a photo out, never moves or deletes a file, and every change can be undone from History. A photo moved or renamed by another app keeps its place, and is found again when a file with the same name and size turns up. Albums live in the index (back up `/config`), not in the sidecars.
- **Search and filters.**
  - Full-text search covers file name, folder, title, caption, keywords, place, camera and lens.
  - The search looks in the folder shown and its sub folders (or in the collection, album or period shown). *Search the whole library*, under the results (or when there are none) and next to the search in the toolbar, takes it to every folder; clearing the search goes back to the folder.
  - Filters cover rating, label, pick state, file type, camera, lens, keyword, date range, GPS, people and pets by name, people (how many, portraits or groups, eyes) and possible rejects.
  - Sort by capture time, name, rating, modification date, size or sharpness.
- **XMP and IPTC editing.**
  - Fields: title, caption, creator, copyright, keywords (including `Places|Portugal|Lisbon` hierarchies), sub-location, city, state and country.
  - Edit one photo, or select many and edit them all at once.
- **Library tools** in the sidebar: Keywords, Geotag from a track, Duplicates and Archive integrity (with its count of problems), described below.
- **Keyword manager.** Rename, move, merge and remove keywords across the whole library, hierarchies included, as one background change that can be undone as a whole.
- **Locations.**
  - Place photos on a map by clicking it or searching for a place name (`Shift+L`). City, state and country are filled in from the position (you can turn this off).
  - Works in bulk for any selection.
  - **Locations** in the sidebar (or `M`) shows every photo with a location on a map, clustered; the search field and the filters narrow it. Click a group to zoom in, or a photo to open it over the map. `M`, `G` or `Esc` goes back to the photos you were looking at.
- **Geotag from a track.** Load GPX, KML, TCX or NMEA files, or a phone's location history (Google Takeout's Records or Timeline export), and Hyperfocal matches capture times against them. The camera's time zone is detected, clock drift can be corrected, and the result is previewed on a map before anything is written to the sidecars.
- **Archive integrity monitor.** Every original gets a content hash when it is first indexed and is verified again over time (a full pass every 90 days by default), in a nightly window and at a gentle read rate, so array disks are not kept spinning. Originals that changed, went missing or became unreadable are reported in the app and, optionally, through ntfy, Gotify or a webhook. For JPEG, HEIC and TIFF/DNG only the image data is hashed, so a metadata edit by another app is not reported as damage. A file moved to another folder is recognised by its hash. Report-only: nothing is ever repaired or deleted.
- **Search by content.** Turn on the ✦ AI switch in the search field and describe what is in the photo — "dog on the beach", "candles on a cake", "red car at night", in English or the other languages SigLIP 2 learned — and the best matches come first, combined with any filter, folder or album. *Find similar* (single view, info panel, selection menu) shows the photos that look most like one. Every photo is looked at once in the background by the built-in AI engine (newest first; the header says how far it has got), from its thumbnail, and nothing leaves your network. Its models (about 1 GB) are downloaded the first time.
- **Duplicates report.** Four searches, each for the whole library, one folder, or a folder against the rest of the library (Excire's scopes):
  - *Exact copies* come from the integrity monitor's content hashes. For JPEG, HEIC, TIFF and DNG only the image data is hashed, so a copy that another app wrote a caption or keywords into still counts as a copy; a whole-file comparison (Excire's exact mode) misses those.
  - *Near-duplicates* are resized, recompressed or re-exported copies and light edits, found by a 64-bit perceptual hash of each photo's thumbnail, made in the background, and turned or mirrored copies, found through the hashes of each photo's seven turned and mirrored versions. Strict, normal and loose levels.
  - *Look-alikes* (with search by content on) are found by what the photos show: crops, edits, other renderings and mirror images that pixel fingerprints miss, each with how alike it is. Over the whole library this uses an inverted-file index, a few seconds for 300,000 photos.
  - *Series* are bursts, brackets and runs of attempts, as culling finds them (Settings → Advanced); a shorter or longer pause can be picked for the report.
  - Each group suggests a keeper (RAW over JPEG, then the most pixels, then the most metadata; in a series the frame you rated or picked, else the sharpest) and says why. Click another photo to keep it instead, open the group in the compare view, mark it "not duplicates", or move the others to `_Rejected` with one click, journaled and undoable like any reject. Only exact copies can be rejected all at once (*Reject all but the keepers*): near-duplicates, look-alikes and series are different files, so each group is rejected on its own, after a look. A RAW and its JPEG twin count as one photo.

  ![Duplicates on a phone: exact copies, near-duplicates and a pair in the compare view](screenshots/mobile-duplicates.jpg)

- **Send to Immich.** Select photos (or an album) and send them to your Immich server, into a new or existing Immich album. Photos Immich already has are used as they are, never uploaded twice: found by path when Immich reads this library as an external library, or by content when the same file was uploaded before. RAW files go as a full-size JPEG by default (the camera's own JPEG of a RAW+JPEG pair, or the JPEG inside the RAW, carrying capture time, camera, lens, GPS, rating and keywords), or as the original with its sidecar. Progress shows in the header; nothing in the library changes, and nothing in Immich is changed or deleted besides adding to the album. See [Send to Immich](integrations.md#send-to-immich).
- **History.** Every change is journaled with what it changed from and to, and can be undone from the History dialog.
- **Live updates.** Changes made in another tab, or picked up from disk, appear immediately.

## People & pets

- **Faces, dogs and cats, recognised on your server.** Hyperfocal's AI engine finds them (on the CPU or an NVIDIA GPU) and matches each one against every face it knows. Nothing leaves your network. See [People & pets](people-and-pets.md#people--pets).
- **Name a group once.** Its photos get the name, and new photos of that person or pet are suggested for a yes or no. Merge, split, hide strangers, and filter the grid by a person.
- **Names go to the sidecars,** as `People|Name` and `Pets|Name` keywords, MWG face regions (Lightroom, digiKam) and IPTC "person shown", undoable like every other edit. Names other apps already wrote come in.
- **On the photo.** The info panel lists who is in a photo; `Shift+F` draws the faces and pets on the single view, where you can name them.
- **Set the detectors right.** Every face and animal has a menu (a right-click, or hold it). *Not a face* takes a false detection out of everything for good; *It's a dog* / *It's a cat* turns a pet's face that was taken for a person's into that animal, which then finds its pet.

## Interface

- Dark and light themes in a graphite-and-glass design set in Inter, with small animations for actions: the photo zooms out of its tile into the single view and back, the filmstrip slides, ratings and flags pop, filters and toggles glide, rejected photos fold out of the grid. Everything falls back to instant changes when the system asks for reduced motion. Layout ideas from [Augenblick](https://github.com/orohde/Augenblick).
- **Side panels your size.** Drag the edge between the sidebar or the info panel and the photos to resize it, or double-click it for the default width. The tab in the middle of the edge hides the panel, and brings it back from the edge of the window (`F7` for the sidebar, `I` for the info panel, `Tab` for both). The widths are kept in the browser.
- **Menus of its own, never the browser's.** Right-click a photo in the grid or the single view for its menu: open, compare, rating, colour label, pick, albums, location, Open in, reject (on several selected photos, it acts on all of them). People and pets, faces, the sidebar and the info panel have theirs; fields, links and selected text keep the browser's (copy and paste).
- **Side panels in your order.** Right-click any section or entry of the sidebar or the info panel (hold it on a phone) to move it up or down or hide it. The same menu lists what is hidden, to show it again, and can reset the panel. Albums also get their own actions there, and keep the library's order (shared by every device); everything else is kept in the browser.
- A mobile layout built for one-handed culling:
  - bottom navigation
  - a reject / rate / pick / RAW-JPEG action bar
  - a tools sheet
  - swipe navigation
- Can be added to the home screen as an app (web app manifest; browsers require HTTPS for this, for example through your reverse proxy).
- **Offline copies.** Over HTTPS, the thumbnails, previews and folder lists you looked at stay viewable when the server cannot be reached (Settings → Offline; signing out clears them).
- Optional password. All URLs are relative, so it also works under a sub-path.

## Limitations

- The RAW view is developed at half resolution (a 2×2 Bayer quad per pixel) until you zoom in to 75% or more; then Bayer sensors are shown at full resolution, tile by tile. X-Trans and other non-Bayer sensors stay at half resolution: for pixel-level checks on those, the embedded JPEG view shows the camera JPEG at full resolution.
- Fujifilm X-Trans, Canon sRAW/mRAW, monochrome and linear DNG files use an approximate development path (FlashRaw develops them, and clipping and the histogram come from the developed values), about 0.2–0.4 s.
- Phone, drone and some Leica DNGs carry lens corrections as DNG opcodes (shading gains, vignetting, distortion). The RAW view of a Bayer DNG shows the sensor data without them, so its corners can look darker and straight lines bent next to the JPEG view; the camera's bad-pixel repairs are applied. `hyperfocal inspect` lists a file's opcodes.
- HEIC/HEIF files get the image view, metadata and every culling feature, but none of the RAW tools: they hold no sensor data.
- LibRaw 0.21, the version in the Docker image, has no colour data for some cameras released after 2022. FlashRaw handles those, but if LibRaw has to take over for one, its RAW view can look flat in colour.
- The AI features download their models once (about 1.7 GB with all of them on), and a first analysis takes a while on a CPU (see [Speed](people-and-pets.md#speed)). Telling apart two pets of the same breed and colour is harder than telling people apart: expect more suggestions to review.
- Hyperfocal does no AI keywording: search by content and *Find similar* find photos by what they show without writing keywords. Keep Excire for keywords for now.
- Culling measures sharpness on the half-size development (and a JPEG at about 3000 pixels): it catches a missed focus, shake and motion blur, but to choose between two sharp frames, look at 100%. Faces smaller than 64 pixels there are not measured, and eyes looking down can count as closed.
- Near-duplicates compare a perceptual hash of each thumbnail (and of it turned and mirrored): resized, recompressed, re-exported, lightly edited, turned and mirrored copies are found; crops are found by look-alikes, which need search by content. The Duplicates report's series keeper is the sharpest frame by an estimate from the thumbnail; culling's stacks use the measurements above.
