//! Fuzz target: file names: which photo owns which sidecar and moves which files; keyword paths (see hyperfocal::fuzzing::names).
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| hyperfocal::fuzzing::names(data));
