//! Fuzz target: series (bursts) and their best frames (see hyperfocal::fuzzing::series).
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| hyperfocal::fuzzing::series(data));
