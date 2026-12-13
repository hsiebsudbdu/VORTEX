//! The performance panel, in a corner of the output: the title's frame rate and frame time over
//! the last second (with the rate frame generation presents at, while it runs, in brackets after
//! the title's) and a graph of the last frames' times, the same pair for the slowest hundredth and
//! thousandth of the last minute's frames and for its longest frame, how busy the card is and what
//! a frame copies, the process's and the card's memory (the card's as use / the limit of the kept
//! textures / budget), what of the card's memory each of the layer's pools holds
//! (`crate::hostmem`), and the host pipelines made and being made. F9 (`larp_hle`'s gameinput)
//! goes through its sizes: small (one line painted by [`super::painted`]: the rate, the frame time
//! and the 1 % low), medium (this panel, as text) and off. Shown from the start with
//! `LARP_PERF_OVERLAY` (`mini`, or `1` or `medium`). The settings menu, in the middle, shows
//! beside it.
//!
//! Hidden, a present reads one atomic here (and, at most every 50 ms, F9: [`poll_key`]). Shown, each of the title's frames at the host's present
//! notes its time ([`frame`]), and four times a second the panel is made anew from counts kept
//! elsewhere: atomics, the frame line's per-second figures ([`second`]) and the system's memory
//! queries; no lock of the submission path is taken.

use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};

/// The panel's size: off, small or medium.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Size {
    Off = 0,
    Small = 1,
    Medium = 2,
}

impl Size {
    pub fn of(n: u32) -> Size {
        match n % 3 {
            1 => Size::Small,
            2 => Size::Medium,
            _ => Size::Off,
        }
    }
}

/// Presses of F9 so far (the size is this modulo 3, [`Size::of`]), with the environment's start
/// size; [`UNREAD`] until the environment was read.
static TOGGLES: AtomicU32 = AtomicU32::new(UNREAD);
const UNREAD: u32 = u32::MAX;

/// [`TOGGLES`], read from the environment the first time.
fn toggles() -> u32 {
    let t = TOGGLES.load(Ordering::Acquire);
    if t != UNREAD {
        return t;
    }
    let start = match std::env::var("LARP_PERF_OVERLAY").unwrap_or_default().trim().to_ascii_lowercase().as_str() {
        "" | "0" | "off" => Size::Off,
        "mini" | "small" => Size::Small,
        _ => Size::Medium,
    };
    let _ = TOGGLES.compare_exchange(UNREAD, start as u32, Ordering::AcqRel, Ordering::Acquire);
    TOGGLES.load(Ordering::Acquire)
}

/// The panel's size now.
pub fn size() -> Size {
    Size::of(toggles())
}

/// Whether F9 is held, as last seen.
static HELD: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// F9 seen held or not (by the title's input or by [`poll_key`]): a press shows the next size.
pub fn key(held: bool) {
    if HELD.swap(held, Ordering::AcqRel) != held && held {
        toggle();
    }
}

/// F9 read while the game's window has the focus, at most every [`POLL_EVERY_MS`]: the title does not
/// poll its input at every moment (at the start, while it loads), and a press then was lost. (A
/// press is held for longer than that, and the queries are system calls: not made at each present.)
fn poll_key() {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    static LAST: AtomicU64 = AtomicU64::new(0);
    let now = START.get_or_init(std::time::Instant::now).elapsed().as_millis() as u64 + 1;
    let last = LAST.load(Ordering::Relaxed);
    if last != 0 && now - last < POLL_EVERY_MS {
        return;
    }
    LAST.store(now, Ordering::Relaxed);
    use windows::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState;
    use windows::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId};
    let mut pid = 0u32;
    // SAFETY: plain queries of the foreground window and the key's state.
    let ours = unsafe {
        let window = GetForegroundWindow();
        !window.is_invalid() && GetWindowThreadProcessId(window, Some(&mut pid)) != 0 && pid == std::process::id()
    };
    if ours {
        // SAFETY: as above.
        key(unsafe { GetAsyncKeyState(0x78) } as u16 & 0x8000 != 0);
    }
}

/// The time between two readings of F9 by [`poll_key`].
const POLL_EVERY_MS: u64 = 50;

/// The next size: small, medium, off, and small again.
pub fn toggle() {
    toggles();
    // Under the sampler's lock, so that a panel being made as it is hidden
    // is not shown after.
    let _sampler = sampler::lock();
    let now = Size::of(TOGGLES.fetch_add(1, Ordering::AcqRel).wrapping_add(1));
    if now == Size::Off {
        super::hide_corner();
    }
    super::painted::sized(now);
}

/// Shows the panel at `size` from now on (the settings menu): as F9 would after enough presses.
pub fn set_size(size: Size) {
    let t = toggles();
    let _sampler = sampler::lock();
    let ahead = (size as u32 + 3 - t % 3) % 3;
    if ahead == 0 {
        return;
    }
    TOGGLES.store(t + ahead, Ordering::Release);
    if size == Size::Off {
        super::hide_corner();
    }
    super::painted::sized(size);
}

/// Sessions of the panel so far: one more each time it shows after being off, so that its history
/// starts anew then but not from size to size.
fn session(t: u32) -> u32 {
    // Each round of three presses is one session; the start size counts as the first round's.
    t / 3
}

/// Frame generation now: frames shown for each of the title's (0: off), its name, whether it is
/// AMD's (one added to each), and whether Streamline presents the generated frames (our presents
/// then count only the title's).
pub(super) fn generation() -> (u32, &'static str, bool, bool) {
    if crate::xefg::presents() {
        return match crate::xefg::status() {
            Some((_, n)) if n > 1 => (n, "XeSS", false, false),
            _ => (0, "", false, false),
        };
    }
    if crate::slfg::live() {
        let n = crate::slfg::shown_per_frame();
        return if n > 1 { (n, "DLSS", false, true) } else { (0, "", false, true) };
    }
    match crate::dlssfg::running() {
        Some(g) => (
            crate::dlssfg::generated_each() + 1,
            g.name(),
            matches!(g, crate::dlssfg::Generator::Fsr | crate::dlssfg::Generator::Ditto),
            false,
        ),
        None => (0, "", false, false),
    }
}

/// Swap chain presents so far, on either path (the title's frames, and
/// frame generation's own with them).
static PRESENTS: AtomicU64 = AtomicU64::new(0);

/// A swap chain present was made.
pub(crate) fn presented() {
    PRESENTS.fetch_add(1, Ordering::Relaxed);
}

/// Pictures a present showed besides the title's own: XeSS frame generation's
/// proxy swap chain adds its generated frames behind the one `Present` call.
pub(crate) fn presented_besides(pictures: u32) {
    PRESENTS.fetch_add(u64::from(pictures), Ordering::Relaxed);
}

/// The frame line's figures of its last second, as f32 bits (NaN before
/// the first): the card's busy share in percent (NaN too while it is not
/// known), and the megabytes of title memory a frame copied.
static BUSY: AtomicU32 = AtomicU32::new(u32::MAX);
static COPIED: AtomicU32 = AtomicU32::new(u32::MAX);

/// The frame line's figures of the second just counted (`host`'s meter).
pub(crate) fn second(busy_percent: Option<f64>, copied_mb: f64) {
    BUSY.store(
        (busy_percent.unwrap_or(f64::NAN) as f32).to_bits(),
        Ordering::Relaxed,
    );
    COPIED.store((copied_mb as f32).to_bits(), Ordering::Relaxed);
}

/// CPU use over the last second or more: this process's and the whole PC's,
/// in percent of all logical processors, plus the busiest single thread of
/// this process (in percent of one logical CPU) and its Windows thread name.
#[derive(Clone, Debug)]
pub(crate) struct CpuSnapshot {
    pub own: f32,
    pub pc: f32,
    pub busiest: f32,
    pub busiest_tid: u32,
    pub busiest_name: String,
}

/// Whether background CPU/thread sampling is enabled (`LARP_CPU_SNAPSHOT`,
/// default on; `0`/`off`/`false`/`no` disables it completely).
fn cpu_snapshot_enabled() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| {
        !matches!(
            std::env::var("LARP_CPU_SNAPSHOT")
                .unwrap_or_default()
                .trim()
                .to_ascii_lowercase()
                .as_str(),
            "0" | "off" | "false" | "no"
        )
    })
}

#[cfg(windows)]
mod cpu_meter {
    use super::CpuSnapshot;
    use std::ffi::c_void;
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use std::sync::{Condvar, Mutex, Once, OnceLock};
    use std::time::{Duration, Instant};

    /// `SystemProcessInformation` information class for `NtQuerySystemInformation`.
    const SYSTEM_PROCESS_INFORMATION_CLASS: u32 = 5;
    /// `STATUS_INFO_LENGTH_MISMATCH`.
    const STATUS_INFO_LENGTH_MISMATCH: i32 = 0xC000_0004u32 as i32;

    /// Verified x86-64 Windows 10/11 layout of `SYSTEM_PROCESS_INFORMATION`:
    /// - `+0`: `NextEntryOffset: u32`
    /// - `+4`: `NumberOfThreads: u32`
    /// - `+80`: `UniqueProcessId: usize`
    /// - `+256`: `Threads: [SYSTEM_THREAD_INFORMATION; NumberOfThreads]`
    pub(super) const PROC_INFO_SIZE: usize = 256;
    pub(super) const PROC_NEXT_OFF: usize = 0;
    pub(super) const PROC_NUM_THREADS_OFF: usize = 4;
    pub(super) const PROC_PID_OFF: usize = 80;

    /// Verified x86-64 Windows 10/11 layout of `SYSTEM_THREAD_INFORMATION` (80 bytes):
    /// - `+0`: `KernelTime: i64`
    /// - `+8`: `UserTime: i64`
    /// - `+40`: `ClientId.UniqueProcess: usize`
    /// - `+48`: `ClientId.UniqueThread: usize`
    pub(super) const THREAD_INFO_SIZE: usize = 80;
    pub(super) const THREAD_KERNEL_OFF: usize = 0;
    pub(super) const THREAD_USER_OFF: usize = 8;
    pub(super) const THREAD_TID_OFF: usize = 48;

    type NtQuerySystemInformationFn =
        unsafe extern "system" fn(u32, *mut c_void, u32, *mut u32) -> i32;

    fn nt_query_system_information() -> Option<NtQuerySystemInformationFn> {
        static FN: OnceLock<Option<NtQuerySystemInformationFn>> = OnceLock::new();
        *FN.get_or_init(|| {
            use windows_sys::Win32::System::LibraryLoader::{GetModuleHandleA, GetProcAddress};
            // SAFETY: `ntdll.dll` is always mapped for the process lifetime and
            // `NtQuerySystemInformation` matches the standard Win32 signature.
            unsafe {
                let ntdll = GetModuleHandleA(c"ntdll.dll".as_ptr().cast());
                if ntdll.is_null() {
                    return None;
                }
                let proc = GetProcAddress(ntdll, c"NtQuerySystemInformation".as_ptr().cast())?;
                Some(std::mem::transmute::<
                    unsafe extern "system" fn() -> isize,
                    NtQuerySystemInformationFn,
                >(proc))
            }
        })
    }

    /// Parses a `SystemProcessInformation` buffer for `target_pid`, appending
    /// `(tid, kernel_ticks + user_ticks)` into `out`. Pure & bounds-checked.
    pub(super) fn parse_process_threads(
        raw: &[u8],
        target_pid: u64,
        out: &mut Vec<(u32, u64)>,
    ) -> bool {
        out.clear();
        let mut off = 0usize;
        while off.saturating_add(PROC_INFO_SIZE) <= raw.len() {
            let next_off = u32::from_le_bytes(
                raw[off + PROC_NEXT_OFF..off + PROC_NEXT_OFF + 4]
                    .try_into()
                    .unwrap(),
            ) as usize;
            let num_threads = u32::from_le_bytes(
                raw[off + PROC_NUM_THREADS_OFF..off + PROC_NUM_THREADS_OFF + 4]
                    .try_into()
                    .unwrap(),
            ) as usize;
            let pid = u64::from_le_bytes(
                raw[off + PROC_PID_OFF..off + PROC_PID_OFF + 8]
                    .try_into()
                    .unwrap(),
            );
            if pid == target_pid {
                let entry_end = if next_off != 0 {
                    off.saturating_add(next_off).min(raw.len())
                } else {
                    raw.len()
                };
                let threads_start = off + PROC_INFO_SIZE;
                let max_fit = entry_end.saturating_sub(threads_start) / THREAD_INFO_SIZE;
                let count = num_threads.min(max_fit);
                out.reserve(count);
                for i in 0..count {
                    let base = threads_start + i * THREAD_INFO_SIZE;
                    let k = i64::from_le_bytes(
                        raw[base + THREAD_KERNEL_OFF..base + THREAD_KERNEL_OFF + 8]
                            .try_into()
                            .unwrap(),
                    );
                    let u = i64::from_le_bytes(
                        raw[base + THREAD_USER_OFF..base + THREAD_USER_OFF + 8]
                            .try_into()
                            .unwrap(),
                    );
                    let tid = u64::from_le_bytes(
                        raw[base + THREAD_TID_OFF..base + THREAD_TID_OFF + 8]
                            .try_into()
                            .unwrap(),
                    ) as u32;
                    let total = (k.max(0) as u64).saturating_add(u.max(0) as u64);
                    out.push((tid, total));
                }
                return true;
            }
            if next_off == 0 {
                break;
            }
            off = match off.checked_add(next_off) {
                Some(next) if next > off => next,
                _ => break,
            };
        }
        false
    }

    /// Queries our process's per-thread CPU ticks via a single
    /// `NtQuerySystemInformation(SystemProcessInformation)` call into `buf`,
    /// reusing `buf`'s committed pages across ticks (zero `CreateToolhelp32Snapshot`,
    /// zero `OpenThread`/`GetThreadTimes` loop).
    pub(super) fn query_own_threads(buf: &mut Vec<u8>, out: &mut Vec<(u32, u64)>) -> bool {
        let Some(query) = nt_query_system_information() else {
            return false;
        };
        if buf.len() < 256 * 1024 {
            buf.resize(256 * 1024, 0);
        }
        let mut ret_len = 0u32;
        for _ in 0..8 {
            // SAFETY: `buf` is writable for `buf.len()` bytes.
            let status = unsafe {
                query(
                    SYSTEM_PROCESS_INFORMATION_CLASS,
                    buf.as_mut_ptr().cast(),
                    buf.len() as u32,
                    &mut ret_len,
                )
            };
            if status >= 0 {
                let valid = (ret_len as usize).min(buf.len());
                let valid = if valid == 0 { buf.len() } else { valid };
                let me = u64::from(std::process::id());
                return parse_process_threads(&buf[..valid], me, out);
            }
            if status != STATUS_INFO_LENGTH_MISMATCH {
                return false;
            }
            let needed = (ret_len as usize)
                .max(buf.len().saturating_mul(2))
                .saturating_add(64 * 1024)
                .min(64 * 1024 * 1024);
            if needed <= buf.len() {
                return false;
            }
            buf.resize(needed, 0);
        }
        false
    }

    fn thread_name(tid: u32) -> String {
        use windows_sys::Win32::Foundation::{CloseHandle, LocalFree};
        use windows_sys::Win32::System::Threading::{
            GetThreadDescription, OpenThread, THREAD_QUERY_LIMITED_INFORMATION,
        };
        let mut name = String::new();
        // SAFETY: queries the thread's optional description and frees the returned buffer.
        unsafe {
            let handle = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, 0, tid);
            if !handle.is_null() {
                let mut desc: *mut u16 = std::ptr::null_mut();
                if GetThreadDescription(handle, &mut desc) >= 0 && !desc.is_null() {
                    let mut len = 0usize;
                    while len < 128 && *desc.add(len) != 0 {
                        len += 1;
                    }
                    name = String::from_utf16_lossy(std::slice::from_raw_parts(desc, len));
                    LocalFree(desc.cast());
                }
                CloseHandle(handle);
            }
        }
        name
    }

    #[derive(Clone, Copy)]
    struct Reading {
        at: Instant,
        process: u64,
        idle: u64,
        total: u64,
    }

    fn read_totals() -> Option<Reading> {
        use windows_sys::Win32::Foundation::FILETIME;
        use windows_sys::Win32::System::Threading::{
            GetCurrentProcess, GetProcessTimes, GetSystemTimes,
        };
        let ticks =
            |f: FILETIME| (u64::from(f.dwHighDateTime) << 32) | u64::from(f.dwLowDateTime);
        let zero = FILETIME { dwLowDateTime: 0, dwHighDateTime: 0 };
        let (mut created, mut exited, mut kernel, mut user) = (zero, zero, zero, zero);
        let (mut idle, mut sys_kernel, mut sys_user) = (zero, zero, zero);
        // SAFETY: plain queries filling the FILETIMEs given.
        let ok = unsafe {
            GetProcessTimes(
                GetCurrentProcess(),
                &mut created,
                &mut exited,
                &mut kernel,
                &mut user,
            ) != 0
                && GetSystemTimes(&mut idle, &mut sys_kernel, &mut sys_user) != 0
        };
        ok.then(|| Reading {
            at: Instant::now(),
            process: ticks(kernel) + ticks(user),
            idle: ticks(idle),
            total: ticks(sys_kernel) + ticks(sys_user),
        })
    }

    static PUBLISHED: Mutex<Option<CpuSnapshot>> = Mutex::new(None);
    static START_EPOCH: OnceLock<Instant> = OnceLock::new();
    /// Milliseconds since `START_EPOCH` of the most recent `snapshot()` request.
    static LAST_REQUEST_MS: AtomicU64 = AtomicU64::new(0);
    static PARKED: AtomicBool = AtomicBool::new(false);
    static WAKE: (Mutex<u64>, Condvar) = (Mutex::new(0), Condvar::new());
    static STARTED: Once = Once::new();

    const IDLE_PARK_MS: u64 = 5_000;

    fn now_ms() -> u64 {
        START_EPOCH
            .get_or_init(Instant::now)
            .elapsed()
            .as_millis() as u64
            + 1
    }

    fn ensure_started() {
        STARTED.call_once(|| {
            let _ = std::thread::Builder::new()
                .name("larp-cpu-meter".into())
                .spawn(worker_loop);
        });
    }

    fn worker_loop() {
        use windows_sys::Win32::System::Threading::{
            GetCurrentThread, SetThreadPriority, THREAD_PRIORITY_BELOW_NORMAL,
        };
        // SAFETY: lowers this background telemetry thread below normal priority so it
        // never competes with `Submit`, `Subrender`, or `RenderMain`.
        unsafe {
            let _ = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
        }

        let mut raw_buf = Vec::with_capacity(512 * 1024);
        let mut cur_threads: Vec<(u32, u64)> = Vec::with_capacity(128);
        let mut prev_threads: Vec<(u32, u64)> = Vec::with_capacity(128);
        let mut prev_reading: Option<Reading> = None;
        let mut cached_name: (u32, String, u8) = (0, String::new(), 0);

        loop {
            let now = now_ms();
            let last_req = LAST_REQUEST_MS.load(Ordering::Acquire);
            if last_req == 0 || now.saturating_sub(last_req) > IDLE_PARK_MS {
                // No consumer (neither F9 Medium nor sessionwatch) asked recently:
                // park with 0% CPU until woken by a new request.
                let mut g = WAKE.0.lock().unwrap_or_else(|e| e.into_inner());
                let seen = *g;
                // SeqCst Dekker handshake with `snapshot()` prevents StoreLoad
                // reordering and guarantees zero lost wakeups.
                PARKED.store(true, Ordering::SeqCst);
                let fresh_req = LAST_REQUEST_MS.load(Ordering::SeqCst);
                if fresh_req == 0 || now_ms().saturating_sub(fresh_req) > IDLE_PARK_MS {
                    while *g == seen {
                        g = WAKE.1.wait(g).unwrap_or_else(|e| e.into_inner());
                    }
                }
                PARKED.store(false, Ordering::Release);
                drop(g);
                // Reset baseline after idle gap so the first post-wake sample is clean.
                prev_reading = None;
                prev_threads.clear();
            }

            if let Some(reading) = read_totals() {
                let got_threads = query_own_threads(&mut raw_buf, &mut cur_threads);
                if let Some(before) = prev_reading {
                    let dt_secs = reading.at.duration_since(before.at).as_secs_f64();
                    let total = reading.total.saturating_sub(before.total);
                    if total > 0 && dt_secs > 0.05 {
                        let wall = dt_secs * 1e7;
                        let busy = total.saturating_sub(reading.idle.saturating_sub(before.idle));
                        let process = reading.process.saturating_sub(before.process);
                        let pct = |part: u64| {
                            (part as f64 * 100.0 / total as f64).clamp(0.0, 100.0) as f32
                        };
                        let (busiest_tid, busiest_ticks) = if got_threads {
                            cur_threads
                                .iter()
                                .filter_map(|&(id, t)| {
                                    prev_threads
                                        .iter()
                                        .find(|p| p.0 == id)
                                        .map(|p| (id, t.saturating_sub(p.1)))
                                })
                                .max_by_key(|&(_, dt)| dt)
                                .unwrap_or((0, 0))
                        } else {
                            (0, 0)
                        };
                        let one_core =
                            (busiest_ticks as f64 * 100.0 / wall).clamp(0.0, 100.0) as f32;
                        let busiest_name = if busiest_tid == 0 {
                            String::new()
                        } else if cached_name.0 == busiest_tid
                            && !cached_name.1.is_empty()
                            && cached_name.2 < 10
                        {
                            cached_name.2 += 1;
                            cached_name.1.clone()
                        } else {
                            let name = thread_name(busiest_tid);
                            cached_name = (busiest_tid, name.clone(), 0);
                            name
                        };
                        let snap = CpuSnapshot {
                            own: pct(process),
                            pc: pct(busy),
                            busiest: one_core,
                            busiest_tid,
                            busiest_name,
                        };
                        // Lock held strictly for one struct swap (nanoseconds).
                        *PUBLISHED.lock().unwrap_or_else(|e| e.into_inner()) = Some(snap);
                    }
                }
                prev_reading = Some(reading);
                if got_threads {
                    std::mem::swap(&mut prev_threads, &mut cur_threads);
                }
            }

            std::thread::sleep(Duration::from_secs(1));
        }
    }

    /// Non-blocking snapshot read: zero syscalls, zero snapshot allocations, never
    /// blocks `Submit` or `Present`. Lazily starts/wakes the 1 Hz background worker.
    pub(super) fn snapshot() -> Option<CpuSnapshot> {
        // SeqCst Dekker handshake with `worker_loop` prevents StoreLoad
        // reordering so the worker never misses a wake transition.
        LAST_REQUEST_MS.store(now_ms(), Ordering::SeqCst);
        ensure_started();
        if PARKED.load(Ordering::SeqCst) {
            let mut g = WAKE.0.lock().unwrap_or_else(|e| e.into_inner());
            *g = g.wrapping_add(1);
            WAKE.1.notify_all();
        }
        PUBLISHED.try_lock().ok().and_then(|g| g.clone())
    }
}

/// Returns the latest CPU usage and busiest-thread snapshot computed at 1 Hz on
/// a dedicated low-priority background thread via `NtQuerySystemInformation`.
/// Completely non-blocking and syscall-free on `Submit` and `Present`.
pub(crate) fn cpu_snapshot() -> Option<CpuSnapshot> {
    if !cpu_snapshot_enabled() {
        return None;
    }
    #[cfg(windows)]
    {
        cpu_meter::snapshot()
    }
    #[cfg(not(windows))]
    {
        None
    }
}

pub(crate) use sampler::frame;

/// Frame times (ms) for the 1% low, 0.1% low, and longest frame. Both F9
/// panels use the mean duration of the slowest fraction of title frames.
pub(super) fn frame_lows(times: impl ExactSizeIterator<Item = f32>) -> Option<[f32; 3]> {
    let count = times.len();
    if count < 100 {
        return None;
    }
    let mut samples: Vec<_> = times.collect();
    let one = count.div_ceil(100);
    let tenth = count.div_ceil(1000);
    let descending = |a: &f32, b: &f32| b.total_cmp(a);
    samples.select_nth_unstable_by(one - 1, descending);
    let tail = &mut samples[..one];
    tail.sort_unstable_by(descending);
    Some([tail.iter().sum::<f32>() / one as f32, tail[..tenth].iter().sum::<f32>() / tenth as f32, tail[0]])
}

#[cfg(test)]
#[test]
fn frame_lows_match_the_sorted_tail_across_cutoffs_and_ties() {
    for n in [0usize, 99, 100, 101, 200, 999, 1000, 1001, 3600] {
        let mut times: Vec<_> = (0..n).map(|i| (i * 37 % 53 + 5) as f32).collect();
        let got = frame_lows(times.iter().copied());
        if n < 100 {
            assert_eq!(got, None);
            continue;
        }
        times.sort_by(|a, b| b.total_cmp(a));
        let mean = |k: usize| times[..k].iter().sum::<f32>() / k as f32;
        assert_eq!(got, Some([mean(n.div_ceil(100)), mean(n.div_ceil(1000)), times[0]]));
    }
}

#[cfg(all(test, windows))]
mod cpu_meter_tests {
    use super::cpu_meter::{
        PROC_INFO_SIZE, PROC_NEXT_OFF, PROC_NUM_THREADS_OFF, PROC_PID_OFF, THREAD_INFO_SIZE,
        THREAD_KERNEL_OFF, THREAD_TID_OFF, THREAD_USER_OFF, parse_process_threads,
        query_own_threads,
    };
    use super::cpu_snapshot;

    #[test]
    fn parse_process_threads_extracts_target_pid_and_handles_edge_cases() {
        let mut out = Vec::new();
        assert!(!parse_process_threads(&[], 1234, &mut out));
        assert!(out.is_empty());
        assert!(!parse_process_threads(&[0u8; PROC_INFO_SIZE - 1], 1234, &mut out));

        // Build two process entries: PID 100 (1 thread), PID 4242 (2 threads).
        let p0_len = PROC_INFO_SIZE + THREAD_INFO_SIZE;
        let p1_len = PROC_INFO_SIZE + 2 * THREAD_INFO_SIZE;
        let mut buf = vec![0u8; p0_len + p1_len];
        buf[PROC_NEXT_OFF..PROC_NEXT_OFF + 4].copy_from_slice(&(p0_len as u32).to_le_bytes());
        buf[PROC_NUM_THREADS_OFF..PROC_NUM_THREADS_OFF + 4].copy_from_slice(&1u32.to_le_bytes());
        buf[PROC_PID_OFF..PROC_PID_OFF + 8].copy_from_slice(&100u64.to_le_bytes());

        let o1 = p0_len;
        buf[o1 + PROC_NEXT_OFF..o1 + PROC_NEXT_OFF + 4].copy_from_slice(&0u32.to_le_bytes());
        buf[o1 + PROC_NUM_THREADS_OFF..o1 + PROC_NUM_THREADS_OFF + 4]
            .copy_from_slice(&2u32.to_le_bytes());
        buf[o1 + PROC_PID_OFF..o1 + PROC_PID_OFF + 8].copy_from_slice(&4242u64.to_le_bytes());

        let t0 = o1 + PROC_INFO_SIZE;
        buf[t0 + THREAD_KERNEL_OFF..t0 + THREAD_KERNEL_OFF + 8]
            .copy_from_slice(&10_000i64.to_le_bytes());
        buf[t0 + THREAD_USER_OFF..t0 + THREAD_USER_OFF + 8]
            .copy_from_slice(&25_000i64.to_le_bytes());
        buf[t0 + THREAD_TID_OFF..t0 + THREAD_TID_OFF + 8].copy_from_slice(&777u64.to_le_bytes());

        let t1 = t0 + THREAD_INFO_SIZE;
        buf[t1 + THREAD_KERNEL_OFF..t1 + THREAD_KERNEL_OFF + 8]
            .copy_from_slice(&5_000i64.to_le_bytes());
        buf[t1 + THREAD_USER_OFF..t1 + THREAD_USER_OFF + 8]
            .copy_from_slice(&15_000i64.to_le_bytes());
        buf[t1 + THREAD_TID_OFF..t1 + THREAD_TID_OFF + 8].copy_from_slice(&888u64.to_le_bytes());

        assert!(parse_process_threads(&buf, 4242, &mut out));
        assert_eq!(out, vec![(777, 35_000), (888, 20_000)]);

        // Truncated second thread entry is clamped cleanly without panicking.
        assert!(parse_process_threads(&buf[..t1 + 16], 4242, &mut out));
        assert_eq!(out, vec![(777, 35_000)]);
    }

    #[test]
    fn nt_query_system_information_finds_current_thread_and_nonblocking_snapshot_is_fast() {
        use windows_sys::Win32::System::Threading::GetCurrentThreadId;
        let me_tid = unsafe { GetCurrentThreadId() };
        let mut raw = Vec::new();
        let mut threads = Vec::new();
        assert!(
            query_own_threads(&mut raw, &mut threads),
            "NtQuerySystemInformation(SystemProcessInformation) should locate current process"
        );
        assert!(
            threads.iter().any(|&(tid, _)| tid == me_tid),
            "current tid {me_tid} not found in {:?}",
            threads
        );
        // Reusing buffer should not grow needlessly on second call.
        let cap_before = raw.capacity();
        assert!(query_own_threads(&mut raw, &mut threads));
        assert!(raw.capacity() >= cap_before);

        // `cpu_snapshot()` must be non-blocking (never waits for 1 Hz worker sleep).
        let t0 = std::time::Instant::now();
        let _ = cpu_snapshot();
        let _ = cpu_snapshot();
        assert!(
            t0.elapsed() < std::time::Duration::from_millis(50),
            "cpu_snapshot blocked caller for {:?}",
            t0.elapsed()
        );
    }
}

mod sampler {
    use std::collections::VecDeque;
    use std::sync::{Mutex, MutexGuard};
    use std::time::{Duration, Instant};

    use super::super::{Band, Panel, Row, Span, Tone};
    use crate::hostmem::{Place, Pool};
    use super::{BUSY, COPIED, Ordering, PRESENTS, Size, TOGGLES, session, toggles};

    /// The panel's width in characters with English labels: its values are
    /// laid against it, and [`Panel::fit`] widens the panel when a
    /// translated label needs more. The graph has a bar for each three
    /// pixels of the width before scaling ([`graph`] frames).
    const COLUMNS: u16 = 30;
    /// The frames the graph has bars for at a panel `columns` wide.
    fn graph(columns: u16) -> usize {
        usize::from(columns) * 4
    }
    /// How often the panel is made anew.
    const REFRESH: Duration = Duration::from_millis(250);
    /// The frames the rate and the time are of: the last second's.
    const RATE_OVER_MS: f32 = 1000.0;
    /// The frames the lows and the longest frame are of: the last minute's.
    const LOWS_OVER_MS: f32 = 60_000.0;
    /// The samples of the presents' count the presented rate is over (the
    /// last second's, at [`REFRESH`]).
    const PRESENT_SAMPLES: usize = 5;

    /// What the panel is made from, kept while it shows.
    pub(super) struct Sampler {
        /// The [`session`] it was started in: shown again, it starts anew.
        session: u32,
        last: Instant,
        /// The last frames' times, milliseconds, oldest first.
        times: VecDeque<f32>,
        /// The times of the last [`LOWS_OVER_MS`] of frames, oldest first,
        /// and their sum.
        minute: VecDeque<f32>,
        minute_ms: f32,
        refreshed: Option<Instant>,
        /// The presents' count at the last refreshes, oldest first.
        presents: VecDeque<(Instant, u64)>,
        /// The widest the panel was made while it shows: it does not
        /// narrow again as a row comes and goes or a figure loses a digit,
        /// which would move every value at the refresh.
        columns: u16,
    }

    static SAMPLER: Mutex<Option<Sampler>> = Mutex::new(None);

    pub(super) fn lock() -> MutexGuard<'static, Option<Sampler>> {
        SAMPLER.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// One of the title's frames reached the host's present (on either
    /// path).
    pub(crate) fn frame() {
        super::poll_key();
        let size = Size::of(toggles());
        if size == Size::Off {
            return;
        }
        if size == Size::Small {
            // (The small panel is painted: its record is `painted`'s.)
            super::super::painted::frame(PRESENTS.load(Ordering::Relaxed));
            return;
        }
        let mut held = lock();
        let t = TOGGLES.load(Ordering::Acquire);
        if Size::of(t) != Size::Medium {
            return;
        }
        let now = Instant::now();
        if held.as_ref().is_none_or(|s| s.session != session(t)) {
            *held = Some(Sampler {
                session: session(t),
                last: now,
                times: VecDeque::with_capacity(graph(COLUMNS) + 1),
                minute: VecDeque::new(),
                minute_ms: 0.0,
                refreshed: None,
                presents: VecDeque::with_capacity(PRESENT_SAMPLES + 1),
                columns: COLUMNS,
            });
        }
        let s = held.as_mut().expect("made above");
        if s.refreshed.is_some() {
            let ms = now.duration_since(s.last).as_secs_f32() * 1000.0;
            s.times.push_back(ms);
            while s.times.len() > graph(s.columns) {
                s.times.pop_front();
            }
            s.minute.push_back(ms);
            s.minute_ms += ms;
            while s.minute.len() > 1 && s.minute_ms - s.minute[0] >= LOWS_OVER_MS {
                s.minute_ms -= s.minute.pop_front().unwrap_or(0.0);
            }
        }
        s.last = now;
        if s.refreshed.is_some_and(|at| now.duration_since(at) < REFRESH) {
            return;
        }
        s.refreshed = Some(now);
        s.presents.push_back((now, PRESENTS.load(Ordering::Relaxed)));
        if s.presents.len() > PRESENT_SAMPLES {
            s.presents.pop_front();
        }
        let panel = s.panel().fit(s.columns);
        s.columns = panel.columns;
        super::super::show_in_corner(panel);
    }

    fn span(column: u16, text: impl Into<String>, tone: Tone) -> Span {
        Span {
            column,
            text: text.into(),
            tone,
        }
    }

    /// A span that ends at the panel's right edge.
    fn right(text: impl Into<String>, tone: Tone) -> Span {
        let text = text.into();
        span(COLUMNS.saturating_sub(larp_core::i18n::display_width(&text) as u16), text, tone)
    }

    /// A row of a label at the left and its value at the right.
    fn line(label: &str, value: impl Into<String>, tone: Tone) -> Row {
        Row {
            band: Band::Plain,
            spans: vec![span(0, label, Tone::Dim), right(value, tone)],
        }
    }

    /// A frame time as the rate it makes and itself, in the columns every
    /// such row shares: "<rate> fps  <time> ms", the time with a decimal
    /// under 100 ms.
    fn rate_and_time(ms: f32) -> String {
        let time = if ms < 99.95 { format!("{ms:.1}") } else { format!("{ms:.0}") };
        format!("{:>3.0} fps {time:>6} ms", 1000.0 / ms.max(0.001))
    }

    fn gb(bytes: u64) -> f64 {
        bytes as f64 / f64::from(1u32 << 30)
    }

    /// A size as the pools' rows give it: GB with a decimal from 1 GB on,
    /// else MB.
    fn size(bytes: u64) -> String {
        if bytes >= 1 << 30 { format!("{:.1} GB", gb(bytes)) } else { format!("{} MB", bytes >> 20) }
    }

    /// A pool's colour, distinct from the others' on the panel's dark
    /// ground.
    fn colour(pool: Pool) -> [u8; 3] {
        match pool {
            Pool::Streamed => [86, 156, 255],
            Pool::Textures => [255, 146, 72],
            Pool::Copies => [96, 206, 124],
            Pool::FedHeap => [236, 206, 76],
            Pool::Geometry => [184, 124, 255],
            Pool::RayTracing => [255, 98, 124],
            Pool::Bind => [80, 214, 214],
            Pool::FrameGen => [244, 124, 206],
            Pool::Sharpen => [140, 232, 176],
            Pool::Upload => [168, 196, 92],
            Pool::ReadBack => [204, 164, 126],
            Pool::Diagnostics => [164, 164, 196],
            Pool::AliasPool => [226, 232, 120],
        }
    }

    /// The free space of the layer's heaps, what is under [`ROW_LEAST`]
    /// together, and the card's memory no pool names.
    const FREE: [u8; 3] = [112, 132, 162];
    const OTHER: [u8; 3] = [136, 140, 150];
    const UNNAMED: [u8; 3] = [84, 92, 110];

    /// A pool with less than this on the card has no row of its own.
    const ROW_LEAST: u64 = 64 << 20;

    /// The card's memory by the layer's pools, under the `VRAM` row: a bar
    /// of the pools and the free space of the layer's heaps stacked,
    /// largest first, and the memory no pool names after them, on a scale
    /// whose whole width is the larger of `budget` and `used` (or of what
    /// the pools hold), with a mark at the budget; then, largest first, a
    /// row for each of these of [`ROW_LEAST`] or more, its name in its
    /// colour and its size, with a bar of its share of the same scale
    /// under it; the smaller ones, whatever they are, in one row.
    fn memory(rows: &mut Vec<Row>, budget: u64, used: u64) {
        let a = crate::hostmem::now();
        let mut parts: Vec<(&str, u64, [u8; 3])> =
            a.largest(Place::Card).into_iter().map(|(p, bytes)| (p.name(), bytes, colour(p))).collect();
        if a.free[Place::Card as usize] > 0 {
            parts.push((larp_core::i18n::text("perf.heaps_free"), a.free[Place::Card as usize], FREE));
        }
        parts.sort_by_key(|&(_, bytes, _)| std::cmp::Reverse(bytes));
        let named = a.total(Place::Card);
        let unnamed = used.saturating_sub(named);
        let scale = budget.max(used).max(named).max(1);
        let share = |bytes: u64| (u128::from(bytes) * u128::from(u16::MAX) / u128::from(scale)) as u16;
        let meter = |parts: Vec<(u16, [u8; 3])>, mark: Option<u16>, thick: u8| Row {
            band: Band::Meter { parts, mark, thick },
            spans: Vec::new(),
        };
        let stacked = parts.iter().map(|&(_, bytes, c)| (share(bytes), c)).chain([(share(unnamed), UNNAMED)]).collect();
        rows.push(meter(stacked, Some(share(budget)), 4));
        if unnamed > 0 {
            let at = parts.iter().position(|p| p.1 < unnamed).unwrap_or(parts.len());
            parts.insert(at, (larp_core::i18n::text("perf.unnamed_vram"), unnamed, UNNAMED));
        }
        let small: u64 = parts.iter().filter(|p| p.1 < ROW_LEAST).map(|p| p.1).sum();
        parts.retain(|p| p.1 >= ROW_LEAST);
        if small > 0 {
            parts.push((larp_core::i18n::text("perf.smaller_pools"), small, OTHER));
        }
        for (name, bytes, c) in parts {
            // The remainder's name in the panel's dim tone: its colour is
            // dimmer, as its bar's place is.
            let tone = if c == UNNAMED { Tone::Dim } else { Tone::Rgb(c) };
            let spans = vec![span(0, name, tone), right(size(bytes), Tone::Text)];
            rows.push(Row { band: Band::Plain, spans });
            rows.push(meter(vec![(share(bytes), c)], None, 2));
        }
    }

    impl Sampler {
        fn panel(&self) -> Panel {
            // The title's frames: the last second's rate, large, and its
            // frame time; after the rate, in brackets, what the swap chain
            // was given while frame generation runs.
            let (mut n, mut sum) = (0u32, 0.0f32);
            for &ms in self.times.iter().rev() {
                if sum >= RATE_OVER_MS {
                    break;
                }
                (n, sum) = (n + 1, sum + ms);
            }
            let (each, _, _, streamline) = super::generation();
            let shown = if streamline {
                // (Streamline presents the generated frames itself: the title's rate times them.)
                (each > 1 && n > 0).then(|| f64::from(n) * 1000.0 / f64::from(sum) * f64::from(each))
            } else {
                match (self.presents.front(), self.presents.back()) {
                    (Some(&(t0, c0)), Some(&(t1, c1))) if each > 0 && t1 > t0 => {
                        Some((c1 - c0) as f64 / t1.duration_since(t0).as_secs_f64())
                    }
                    _ => None,
                }
            };
            let longest = self.times.iter().copied().fold(0.0f32, f32::max);
            let mut head = Vec::new();
            if n > 0 {
                let rate = format!("{:.0}", n as f32 * 1000.0 / sum);
                let mut after = rate.chars().count() as u16 * 2 + 1;
                head.push(span(0, rate, Tone::Heading));
                if let Some(shown) = shown {
                    let shown = format!("({shown:.0})");
                    let width = shown.chars().count() as u16;
                    head.push(span(after, shown, Tone::Rgb(super::super::theme::palette().generated)));
                    after += width + 1;
                }
                head.push(span(after, "fps", Tone::Dim));
                head.push(right(format!("{:.1} ms", sum / n as f32), Tone::Value));
            } else {
                head.push(span(0, "-", Tone::Dim));
                head.push(span(3, "fps", Tone::Dim));
            }
            let mut rows = vec![
                Row {
                    band: Band::Title,
                    spans: vec![
                        span(0, "VORTEX", Tone::Rgb(super::super::theme::palette().accent)),
                        right("TELEMETRY", Tone::Dim),
                    ],
                },
                Row { band: Band::Head, spans: head },
            ];
            // The frames' times, a bar each, the top of the graph the
            // longest (at least 33.3 ms, a frame at 30 fps); one more than
            // half again as long as the median is a hitch.
            let mut sorted: Vec<f32> = self.times.iter().copied().collect();
            sorted.sort_by(f32::total_cmp);
            let median = sorted.get(sorted.len() / 2).copied().unwrap_or(0.0);
            let top = longest.max(1000.0 / 30.0);
            let bars = self
                .times
                .iter()
                .map(|&ms| {
                    let tone = if ms > 1.5 * median { Tone::Fixed } else { Tone::Value };
                    ((ms / top * 255.0).clamp(0.0, 255.0) as u8, tone)
                })
                .collect();
            rows.push(Row {
                band: Band::Bars(bars),
                spans: Vec::new(),
            });
            // The last minute's frames: the slowest hundredth and the
            // slowest thousandth of them, each as the mean of those
            // frames' times (at least one frame), and the longest.
            if let Some([one, tenth, longest]) = super::frame_lows(self.minute.iter().copied()) {
                rows.push(line(larp_core::i18n::text("perf.1pct_low"), rate_and_time(one), Tone::Value));
                rows.push(line(larp_core::i18n::text("perf.01pct_low"), rate_and_time(tenth), Tone::Value));
                rows.push(line(larp_core::i18n::text("perf.longest"), rate_and_time(longest), Tone::Dim));
            } else {
                for key in ["perf.1pct_low", "perf.01pct_low", "perf.longest"] {
                    rows.push(line(larp_core::i18n::text(key), "-", Tone::Dim));
                }
            }
            // The card's last second, from the frame line.
            let [busy, copied] =
                [&BUSY, &COPIED].map(|v| f32::from_bits(v.load(Ordering::Relaxed)));
            if !copied.is_nan() {
                let busy = if busy.is_nan() {
                    "-".to_owned()
                } else {
                    format!("{busy:.0}%")
                };
                rows.push(line(
                    "GPU",
                    format!("{busy}  {copied:.0} MB/frame"),
                    Tone::Value,
                ));
            }
            // The processors: this process's share of all logical CPUs, whole PC,
            // and the busiest single thread (near 100% => single-thread CPU limit).
            if let Some(cpu) = super::cpu_snapshot() {
                let tone = if cpu.pc >= 90.0 { Tone::Fixed } else { Tone::Value };
                rows.push(line("CPU", format!("{:.0}%  PC {:.0}%", cpu.own, cpu.pc), tone));
                let tone = if cpu.busiest >= 90.0 { Tone::Fixed } else { Tone::Value };
                rows.push(line("busiest thread", format!("{:.0}%", cpu.busiest), tone));
            }
            // Memory: the process's committed private memory, labelled
            // Commit, not RAM: it counts pages committed whether in the PC's
            // physical memory or not, so it reads above the resident figure
            // (`crate::host::private_bytes`: one counter, no walk of the
            // working set on the present thread); the card's own memory in
            // use, the target the layer aims to stay under
            // (`crate::cardmem`) and the budget, then that memory by the
            // layer's pools ([`memory`]); and the PC's memory shared with
            // the card once it is used.
            rows.push(line("Commit", format!("{:.1} GB", gb(crate::host::private_bytes())), Tone::Value));
            if let Some(g) = crate::host::host().and_then(|h| h.video_memory_groups()) {
                let over = |group: [u64; 4]| if group[1] > group[0] { Tone::Fixed } else { Tone::Value };
                let target = crate::cardmem::figures().map_or(g[0][0], |f| f.target());
                rows.push(line("VRAM", format!("{:.1} / {:.1} / {:.1} GB", gb(g[0][1]), gb(target), gb(g[0][0])), over(g[0])));
                memory(&mut rows, g[0][0], g[0][1]);
                if g[1][1] >= 1 << 29 {
                    rows.push(line(
                        larp_core::i18n::text("perf.shared"),
                        format!("{:.1} / {:.1} GB", gb(g[1][1]), gb(g[1][0])),
                        over(g[1]),
                    ));
                }
            }
            // Host pipelines made and loaded so far; and, while any is being
            // made, those being made now and those queued behind them (the
            // queue's count holds both).
            let [made, loaded, making, waiting] = crate::pipeline::host_counts();
            rows.push(line(larp_core::i18n::text("perf.pipelines"), format!("{}", made + loaded), Tone::Value));
            if waiting > 0 {
                let queued = waiting.saturating_sub(making);
                rows.push(line(
                    larp_core::i18n::text("perf.compiling"),
                    larp_core::i18n::format("perf.compiling_detail", &[&making, &queued]),
                    Tone::Fixed,
                ));
            }
            Panel { columns: COLUMNS, rows }
        }
    }
}
