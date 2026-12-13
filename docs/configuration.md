# Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `HYPERFOCAL_PHOTOS` | `/photos` | Library root inside the container |
| `HYPERFOCAL_CONFIG` | `/config` | Index database, caches, sidecar backups, journal |
| `HYPERFOCAL_CACHE` | `$HYPERFOCAL_CONFIG/cache` | Thumbnail and preview cache |
| `HYPERFOCAL_PORT` | `8080` | HTTP port |
| `HYPERFOCAL_PASSWORD` | – | Optional single password for the UI |
| `HYPERFOCAL_READONLY` | `false` | `true` disables every write |
| `HYPERFOCAL_RENAME_SIDECARS` | `true` | Rename darktable/digiKam-style `IMG_1234.CR3.xmp` sidecars to `IMG_1234.xmp` (see [Working alongside Excire Foto](excire-lightroom.md#working-alongside-excire-foto-lightroom-and-bridge)) |
| `HYPERFOCAL_REJECT_DIR` | `_Rejected` | Reject sub-folder name. `_rejected` in any case is always treated as a reject folder. |
| `HYPERFOCAL_RESCAN_MINUTES` | `15` | Full re-check interval (`0` = only at start-up) |
| `HYPERFOCAL_PREGEN_THUMBS` | `true` | Build all thumbnails in the background |
| `HYPERFOCAL_PREGEN_PREVIEWS` | `true` | At idle, make screen-size previews of recent imports ahead of time, within the preview disk budget |
| `HYPERFOCAL_PREGEN_DAYS` | `14` | How far back "recent imports" goes, in days |
| `HYPERFOCAL_RAW_CACHE_MB` | `1536` | RAM for developed RAW data |
| `HYPERFOCAL_PREVIEW_CACHE_MB` | `4096` | Disk budget for screen-size previews |
| `HYPERFOCAL_INDEX_THREADS` | cores, 2–8 | Parallel metadata readers |
| `HYPERFOCAL_THUMB_THREADS` | cores ÷ 8, 1–4 | Thumbnails built at once in the background (they always give way to the viewer) |
| `HYPERFOCAL_DECODE_CONCURRENCY` | cores ÷ 4, 1–4 | RAW files developed at once |
| `HYPERFOCAL_RAW_DECODER` | `auto` | `auto`: FlashRaw, with LibRaw when FlashRaw cannot read a file. `libraw`: LibRaw for every RAW file. |
| `HYPERFOCAL_INTEGRITY` | `true` | Archive integrity monitor: hash every original and verify it again over time |
| `HYPERFOCAL_VERIFY_DAYS` | `90` | Every original is verified once in this many days |
| `HYPERFOCAL_VERIFY_HOUR` | `4` | Start of the nightly verification window (local hour; set `TZ`) |
| `HYPERFOCAL_VERIFY_MINUTES` | `120` | Length of the nightly window. Outside it, new and changed files are still hashed, at most 4 GB an hour. |
| `HYPERFOCAL_HASH_MBPS` | `60` | Read rate while hashing, MB/s (`0` = unlimited). Reading pauses while you are viewing photos. |
| `HYPERFOCAL_CULL` | `true` | Culling help: measure every photo once in the background (sharpness of the subject from the RAW, clipping, and closed eyes with the AI features) for stacks, possible rejects and the best frame of a series |
| `HYPERFOCAL_DUPES` | `true` | Duplicates report: fingerprint every photo's thumbnail in the background, for near-duplicates and series (exact copies need only the integrity monitor) |
| `HYPERFOCAL_ALERT_URL` | – | Where integrity alerts go: an ntfy topic URL, a Gotify `…/message` URL, or any webhook |
| `HYPERFOCAL_ALERT_FORMAT` | `auto` | `ntfy`, `gotify` or `json` (`auto` decides from the URL) |
| `HYPERFOCAL_ALERT_TOKEN` | – | Access token for the alert service (ntfy token, Gotify app token, or a bearer token for a webhook) |
| `HYPERFOCAL_ML`, `HYPERFOCAL_ML_DEVICE`, … | | The AI features: see [Setting it up](people-and-pets.md#setting-it-up) |
| `HYPERFOCAL_PEOPLE_XMP` | `true` | Write confirmed names to the sidecars (`false`: names stay in the index) |
| `HYPERFOCAL_ML_SIZE` | `2048` | Long side of the image analysed for faces and pets, px |
| `HYPERFOCAL_ML_CONCURRENCY` | `2` | Photos prepared for the AI engine at once |
| `HYPERFOCAL_IMMICH_URL` | – | Send to Immich: the Immich server as Hyperfocal reaches it, e.g. `http://192.168.1.10:2283` |
| `HYPERFOCAL_IMMICH_API_KEY` | – | An Immich API key (Account settings → API keys) with `asset.read`, `asset.upload`, `album.read`, `album.create` and `albumAsset.create` |
| `HYPERFOCAL_IMMICH_LIBRARY_PATH` | – | Where Immich sees this photo folder, if it reads it as an external library (e.g. `/mnt/media/photos`): photos it has are then found by path instead of uploaded |
| `HYPERFOCAL_IMMICH_PUBLIC_URL` | the URL above | Immich's address for links in the browser, when the one above is internal |
| `HYPERFOCAL_DEBUG` | `false` | `true`: debug mode, detailed telemetry for finding errors, slow spots and where memory and battery go (see [Debug mode and telemetry](debug.md#debug-mode-and-telemetry)); `trace` also records trace-level log events |
| `HYPERFOCAL_DEBUG_MAX_MB` | `1024` | Disk budget for debug mode's files in `AppData/debug` (the oldest days go first) |
| `HYPERFOCAL_DEBUG_DAYS` | `30` | Debug mode's files older than this are deleted |
| `HYPERFOCAL_DEBUG_INTERVAL` | `30` | Seconds between debug mode's samples of the process, the container and every background pass |
| `TZ` | `UTC` | Time zone of the container, for the nightly window (for example `Europe/Lisbon`) |
| `PUID` / `PGID` | `99` / `100` | User and group the app runs as (Unraid `nobody:users`) |
| `UMASK` | `000` | `000` matches Unraid share permissions, so Excire can still edit sidecars over SMB |

Viewer and culling preferences are set per browser in the app's Settings dialog. They include the theme, shortcut preset and your own shortcuts, whether single view opens as JPEG or RAW, where full-resolution RAW is demosaiced, auto-advance, prefetch depth, sharpening strengths, the peaking colour, the over- and underexposure styles and offline copies.

## Behind a reverse proxy

All URLs are relative, so Hyperfocal also works under a sub-path. The live-update stream sends `X-Accel-Buffering: no`, so nginx (and Nginx Proxy Manager) does not buffer it; no other proxy settings are needed. LAN-only setup: see the [README](../README.md#behind-nginx-proxy-manager).
