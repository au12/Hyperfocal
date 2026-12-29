# Immich, Lenticular and the Mac app

## Send to Immich

Set `HYPERFOCAL_IMMICH_URL` and `HYPERFOCAL_IMMICH_API_KEY`, and *Send to Immich* appears in the selection bar's menu, the single view, and the albums' menus. Make the key in Immich under Account settings → API keys, with the permissions `asset.read`, `asset.upload`, `album.read`, `album.create` and `albumAsset.create`.

For each photo, Hyperfocal looks for it in Immich before uploading anything:

1. **Sent before:** the asset it became, while it is still there and the file has not changed since.
2. **In Immich's external library:** if Immich reads the same photo folder (an external library), set `HYPERFOCAL_IMMICH_LIBRARY_PATH` to the path Immich sees it at. A photo at `2019/Trip/IMG_1.CR3` is then looked up as `/mnt/media/photos/2019/Trip/IMG_1.CR3`, and used as it is.
3. **Uploaded before:** by its content (SHA-1), from Hyperfocal, the Immich CLI or a phone.

Only photos found nowhere are uploaded. A RAW file goes as a full-size JPEG (choose *Original RAW* to send the RAW itself): the camera's own JPEG of a RAW+JPEG pair, or else the largest JPEG inside the RAW with the photo's metadata copied in by ExifTool (capture time, camera and lens, exposure, GPS, and from the sidecar rating, label, title and keywords) and its orientation set, so it looks in Immich as it does here at a fraction of the size. The XMP sidecar goes along with every upload.

Sending runs in the background, with progress in the header and a summary at the end that opens the album in Immich. Nothing in the library changes, and nothing in Immich is changed or deleted besides the album being added to.

## Send to Lenticular

[Lenticular](https://github.com/au12/lenticular) merges a handheld burst (8 or more frames of the same scene) into one image with real extra detail: up to twice the resolution, less noise. Run its Docker image next to Hyperfocal, set `HYPERFOCAL_LENTICULAR_URL` to Lenticular's address as your browser reaches it (for example `http://192.168.1.10:8090`, or `https://lenticular.example.com` behind your reverse proxy), and *Send to Lenticular* appears:

- in the photo menu and the selection bar's menu, for the selected frames (two or more);
- on a single photo of a series (culling on), for the whole series;
- in the series review, for the series or the frames selected in it.

Lenticular opens in a new tab with the frames and its verdict on the burst; you choose the settings and start the merge there. Map the same photo share into both containers (read-only is fine for both). Lenticular matches paths whose leading folders differ, so the two mount points can differ; only if Hyperfocal's photo folder is a subfolder of Lenticular's, set `HYPERFOCAL_LENTICULAR_LIBRARY_PATH` to that subfolder (for example `Raw`). The merged images come back through the share: Lenticular saves them in its output folder, and when that folder is inside the photo share (its template's default is `Photos/Lenticular`), Hyperfocal lists them after its next rescan, or as soon as you open the folder.

## Open in your editor (Mac)

Opens a photo's original in DxO PhotoLab, Photoshop, Capture One or any other Mac app, or shows it in Finder, straight from the share as your Mac mounts it. Nothing is downloaded or copied, so the editor works on the original and its sidecars (DxO's `.dop`, for example) land next to it. Hyperfocal already moves a photo's `IMG_1234.CR3.dop` along with it on a reject or restore.

1. Install **Hyperfocal Import**, a Mac app, once on each Mac: `curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash`. A web page can't start an app; this one handles Hyperfocal's `hyperfocal://` links, without opening a window, and mounts the library's share first when it has dropped. (It also [imports cards](#import-a-card-mac), which you don't have to set up to use Open in. Until v0.6 a separate app, Hyperfocal Opener, did the opening; the same line replaces it.)
2. In **Settings → Open in**, set *Library folder on this computer* (for example `/Volumes/Photo/Library`; kept per browser) and the editors. `DxO PhotoLab` opens the newest version installed. Use **Test** to check the folder.
3. Press **⌘E**, or use the open button in the single view, the selection's ⋯ menu, or the info panel's File section. The ▾ next to the button has the other editors, *Show in Finder* and *Copy path*.

The first time, the browser asks to open Hyperfocal Import (Chrome: tick *Always allow*), and the app asks you to allow the folder and each editor. It only opens image files inside folders you allowed, never follows a symlink out of them, and changes nothing. *Copy path* works on any computer without the app. More in [mac-import/README.md](../mac-import/README.md#open-in-your-editor).

If the editor writes XMP (DxO PhotoLab's metadata sync, for example), it shares `IMG_1234.xmp` with Hyperfocal and Excire: check that it keeps Hyperfocal's fields (picks, faces, people) before turning that on.

## Import a card (Mac)

**Hyperfocal Import**, the same Mac app that [opens photos in your editor](#open-in-your-editor-mac), is also the way in: put a card in your laptop and its RAW photos are filed in the library by the date they were taken (`2026/1205`, or a folder per camera such as `2026/GRIII/12`), its JPEGs go to Immich, and videos stay on the card.

- It mounts the library's share again when it has dropped, before it reads or writes anything.
- It shows where every file will go before copying, proves each copy against the card before it counts, never replaces a file, and doesn't bring back a photo you rejected here.
- With Hyperfocal's address set in the app, Hyperfocal checks each copy where it lies (it hashes the file on the server and the app compares), so a RAW photo crosses the network once instead of being read back.
- JPEGs go to Immich first, then the RAW photos to the library.
- When the server is slow or away it can hold the RAW photos, or everything, on the laptop and send them later.
- When it is done it asks whether to clear the imported photos off the card (No unless you say so), and asks Hyperfocal to look for the new photos.

Install: `curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash`. See [mac-import/README.md](../mac-import/README.md).

![Hyperfocal Import: the preview of a card](screenshots/import-preview.png)
