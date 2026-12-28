// [INPUT]: Completed worker batches and bursts of dashboard reads on macOS.
// [OUTPUT]: Return unused allocator pages after SQLite has trimmed its caches.
// [POS]: Both Rust and SQLite use the system heap. No per-thread allocation hooks.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use std::ffi::c_void;

unsafe extern "C" {
    fn malloc_zone_pressure_relief(zone: *mut c_void, goal: usize) -> usize;
}

pub(super) fn release_free_pages() {
    // SAFETY: macOS malloc/malloc.h specifies null for all zones and zero
    // for maximal relief. Only free pages are eligible, even during a scan.
    unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
}
