//! Fuzz target: EXIF in raw form and inside JPEG, HEIF, TIFF and PNG files (see hyperfocal::fuzzing::exif).
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| hyperfocal::fuzzing::exif(data));
