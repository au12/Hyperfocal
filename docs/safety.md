# Safety

Hyperfocal was written for an archive that must not be damaged. These rules are enforced in code:

1. **Original image files are never opened for writing and never deleted.** There is no delete function anywhere in the app or the API. The only thing that can happen to an original is a rename-only move into or out of `_Rejected`.
2. **Only two kinds of change exist:**
   - writing XMP sidecars (`IMG_1234.xmp`)
   - moving a photo group between its folder and that folder's `_Rejected` sub-folder
3. **Sidecars are backed up before every change** to `/config/backups/sidecars/`, and every change is journaled, so each one can be undone.
4. **Moves are rename-only.**
   - They use `renameat2(RENAME_NOREPLACE)`, so a move can never overwrite an existing file.
   - A group move is all-or-nothing and rolls back on any error.
   - A move is never turned into copy-then-delete. A move that would cross file systems is refused.
5. **Metadata writes re-read the sidecar first and change only the fields you edited.** Edits you made in Excire or Lightroom in the meantime are kept, and undo restores only the fields Hyperfocal changed.
6. **The library is never chowned or chmodded.** The container only takes ownership of its own `/config` folder.
7. **The C decoders run outside the server.**
   - libheif (HEIC) and LibRaw run only in a short-lived helper process that reads one file and exits. It is killed if it takes longer than three minutes.
   - If one of them crashes or hangs on a damaged file, only that request fails: the server, the indexer and your files are unaffected. These libraries do get security fixes from time to time, which is why they are kept at arm's length.
   - FlashRaw, the JPEG code and the HEIF metadata reader are memory-safe Rust and run in-process. A decoder that panics on a malformed file is caught too.
8. **The AI engine sees copies, not your files.** The models run in a process of their own, which the server hands a 2048-pixel JPEG of each photo over a local connection (127.0.0.1, with a secret only the server knows). The engine never opens your library and writes nothing; a crash in it (a GPU driver, say) costs a restart of the analysis, never the server. Hyperfocal connects to the internet only to download the models (Hugging Face, OpenCV Zoo) and, with a GPU, ONNX Runtime's CUDA build and NVIDIA's libraries (PyPI), each checked against its sha256; `HYPERFOCAL_ML=false` turns that off too. Names reach the sidecars only once you confirm them, through the same journaled, backed-up writes as everything else.
9. **Read-only mode** turns every write off. It is used automatically when the library is mounted read-only or ExifTool is unavailable, and can be forced with `HYPERFOCAL_READONLY=true`.

The readers of file contents that run in-process (HEIF, XMP, EXIF, JPEG and TIFF/DNG headers, RAW files as FlashRaw opens them, GPS tracks, the helper's output) are fuzzed with cargo-fuzz every week, and so are the rules that decide which files belong to which photo (no photo may ever write another's sidecar or move its files), the photo list's queries (whatever a browser sends, the SQL must be valid) and the grouping of series. A smoke test of all of them runs on every push.

An end-to-end test runs every write path against a scratch library and compares every original byte for byte afterwards. It runs in CI on every push. The write paths it covers:

- bulk metadata edits
- merging into an existing Excire sidecar while keeping its other fields
- rejecting a RAW+JPEG+HEIF set
- two different photos with the same name (RAW and TIFF, CR3 and DNG): edits, rejects and restores of one never touch the other's files or sidecar
- a reject that would overwrite a file, which must be refused
- restore
- undo
- read-only mode
