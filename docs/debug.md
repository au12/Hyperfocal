# Debug mode, telemetry and troubleshooting a file

## Debug mode and telemetry

For finding what fails, what is slow, and where memory, CPU time and a phone's battery go, on your own library and devices. Set `HYPERFOCAL_DEBUG=true` (on Unraid: *Debug mode*, in the Advanced View) and restart the container. It is off by default, and off it costs nothing: each hook in the code is a single check.

It records, in `AppData/debug` (one NDJSON file per kind and day; at most `HYPERFOCAL_DEBUG_MAX_MB`, 1 GB, and `HYPERFOCAL_DEBUG_DAYS`, 30):

- **Errors.** Every warning and error, plus debug-level detail (a file that could not be read, a thumbnail that failed), grouped by the line of code that logged it, with counts and examples. Panics, and a run that ended without shutting down (a crash, or the container killed for memory), with its last known memory figures. HTTP errors with their message. From the index, every per-file error the scanner and the background passes recorded, grouped by message, file type and camera.
- **Speed.** Every request per route: count, p50/p95/max, bytes, transfers the browser gave up, and requests it gave up before the answer was ready. The work behind them: reading and decoding RAW files (per decoder) and developing them, the wait for a decoder, thumbnails and previews, JPEG encoding, metadata, the scanner, culling, the AI engine and its own steps, sidecar writes, hashing. Every SQL statement, with the rows its full scans walked.
- **Resources**, every `HYPERFOCAL_DEBUG_INTERVAL` seconds: CPU per thread pool, with wake-ups and time spent waiting for a CPU; memory split into what the app holds, what the allocator keeps after freeing, and mapped files; every memory cache with its hits, misses and evictions; the indexes held in memory; child processes (the AI engine, ExifTool); the container's memory limit, out-of-memory kills, CPU throttling and pressure stalls; disk reads; the GPU (with the NVIDIA runtime, every 2 minutes while the AI engine is loaded); the progress of every background pass.
- **Browsers.** Every browser with Hyperfocal open reports about once a minute while it is visible, and not at all while hidden: script errors and failed requests; how long the single view takes to show each photo (thumbnail, then preview, full JPEG or RAW); the grid's thumbnail loading; long tasks and the scripts behind them; slow taps and key presses; frames dropped while scrolling or panning; network use per route, with the server's share of each request's time (`Server-Timing`); event-stream traffic; memory (the JavaScript heap, decoded images, graphics); and the battery's level and drain where the browser tells (Chrome, Edge).

**Settings → Debug** shows the live picture, and:

- **Download report**: one `.tar.gz` with a one-page summary, a full JSON report (with a census of the library by file type and camera, which is to say by decoder path) and the telemetry files of the last days. Passwords, tokens and API keys are left out; folder and file names are in it. It is compressed: three busy days usually come to a few MB, rarely more than 20.
- **Copy summary**: the one-page summary as text, to paste into a conversation.
- **Mark a moment**: say what you saw ("the RAW view hung on this photo"); it is saved with what was on screen and what the server was doing, so it can be found in the timeline. Also from the bug tab on the left edge of the screen, or `Alt+Shift+M` (`⌥⇧M`) anywhere.
- **Sidecar check**: proves, for the whole library, that your work is on disk. It reads every photo's files the way the scanner does and checks that what the app shows (ratings, picks, labels, keywords, locations and place names, titles, rotation) is what the sidecars say; that every value Hyperfocal saved (from the history) is still there, or was changed later by another app rather than lost; that every confirmed, named face and pet is in its sidecar; and that Hyperfocal can write every folder and sidecar, and AppData (where it backs up each sidecar before writing). Problems name the file, the field, the owner and permissions, and the user Hyperfocal runs as, so a folder with the wrong owner stands out. It reads only, checks what it found a second time to rule out edits made while it ran, and gives the whole list as CSV (also in the report).
- **Release free memory**: asks the allocator to give back what it keeps after freeing, and says how much that was, which tells real memory use from memory merely held.

![Settings → Debug](screenshots/desktop-debug.jpg)

![Debug mode on a phone: the panel, and a moment marked from the single view](screenshots/mobile-debug.jpg)

The same data is at `GET /api/debug/summary`, `/api/debug/live`, `/api/debug/bundle?days=3` and `/api/debug/sidecars` (`POST /api/debug/sidecars/start` runs the sidecar check, `GET /api/debug/sidecars/report` gives its CSV), behind the login like the rest of the API. Remove the variable to turn debug mode off, and delete `AppData/debug` to remove its files.

## Troubleshooting a file

`hyperfocal inspect` shows what every decoder makes of a file: metadata from FlashRaw and LibRaw, both developments with timings and clipping, the embedded previews, the DNG opcodes a DNG carries (bad-pixel repairs, lens shading gains, distortion) and what FlashRaw does with each, and for HEIC the decoded size and colour space. It only reads the file.

```bash
docker exec hyperfocal hyperfocal inspect "/photos/2024/Trip/IMG_0001.CR3"
# add --render /config/inspect to also save the RAW developments as JPEGs
```
