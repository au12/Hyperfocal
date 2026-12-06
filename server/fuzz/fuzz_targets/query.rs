//! Fuzz target: the photo list's query string, turned into SQL (see hyperfocal::fuzzing::query).
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| hyperfocal::fuzzing::query(data));
