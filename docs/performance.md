# Performance

These numbers are from a 2-vCPU test VM; an Unraid server will be faster.

| Operation | Time |
| --- | --- |
| Embedded full-size JPEG | 2–5 ms |
| Screen-size preview, first time | 60–105 ms (then cached on disk) |
| First RAW render, half-size development | 180–550 ms |
| Half-size development of a 24 MP frame (after decoding) | 31 ms |
| Switching between view tools | 30–70 ms |
| Clipping mask | 4 ms |
| Full-resolution RAW tile (512×512, RCD), on the server | 10 ms |
| Culling measurements of a RAW file (development, sharpness, clipping), in the background | 0.3–0.4 s |
| A closed-eyes check, per face (AI engine, CPU) | about 25 ms |
| RAW view of the next photo, when the view left the one before mid-development | as fast as on an idle server (was 20–55% slower) |
| First RAW view while culling develops a photo in the background | as fast as on an idle server (was 25–55% slower) |

A RAW development nobody waits for any more is stopped. When the single view moves past a photo before its RAW view is ready, FlashRaw lets go of the cores within a few milliseconds (a few tens for some CR2 and DNG files) instead of finishing a development nobody will see, and the culling pass stops the one it is in the middle of as soon as you open a RAW view (it makes it again later). A photo's render, RAW info and clipping mask share one development, which carries on while any of them still waits. Measured with Canon R6 and R5 CR3, 5D Mark IV CR2 and Pentax K-1 II DNG files.

Thumbnails and previews made in the background are encoded with mozjpeg's trellis quantization (pure Rust): at the same SSIMULACRA2 score as libjpeg-turbo, thumbnails are about 12% smaller and 2048-pixel previews about 7% smaller (up to 26%), measured on real photos. Images made while you wait (a preview opened before it was made, tiles, RAW renders) still use libjpeg-turbo, which encodes about 15 times faster. WebP was measured too and rejected: 4% smaller at best, inconsistent, and 25 times slower to encode.

Thumbnails live in append-only pack files with a checksum per record: a request is one positioned read, start-up reads a small hint file per pack instead of 300,000 directory entries, and thumbnails of photos that changed or left the library are cleared out in the background (a pack that is mostly garbage is rewritten). Thumbnails from before are moved into packs on the first start.

The server is a single Rust binary (axum, SQLite in WAL mode, FlashRaw, libjpeg-turbo with SIMD). The RAW development pass is written as plain loops the compiler vectorises (SSE2, or NEON on ARM), with an AVX2 copy picked at run time on CPUs that have it; the log says which one runs. The UI is about 70 KB of compressed Svelte 5; the map loads only when you use it. The image is Debian slim plus ExifTool, which is used only to write sidecars, and libheif and LibRaw for the helper process.

Culling's first pass measures about 200 RAW files a minute on that VM, so 300,000 photos take about a day; it works newest first, photos on screen jump the queue, and it pauses while you view photos. New imports are measured within minutes.

On the same VM, the LibRaw helper starts in a few milliseconds, and a LibRaw development takes 0.1–2 s depending on sensor size. A HEIC thumbnail or preview costs one HEVC decode, about 0.5 s for a 12-megapixel photo; after that it is cached like everything else.
