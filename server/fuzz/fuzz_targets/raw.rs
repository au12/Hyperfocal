//! Fuzz target: RAW files as FlashRaw opens them, and their embedded previews (see hyperfocal::fuzzing::raw).
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| hyperfocal::fuzzing::raw(data));
