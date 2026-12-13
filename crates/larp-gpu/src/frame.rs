//! Frame pacing: the title sets a frame interval and waits for each frame
//! to begin. Ours is a clock started by the first interval set, ticking
//! once per interval; the token is the frame number. Each event kind
//! (origin, vblank, flip) happens once per tick, so two waits for the same
//! kind never end on the same tick: the title polls the origin
//! with "token on time-out" (starting its next frame at once) and is paced
//! by a blocking wait for the flip before each present.
//!
//! shortcut: event offsets are ignored (every event is at the tick); tie
//! the clock to presentation if a title paces by them.
#![allow(clippy::not_unsafe_ptr_arg_deref)]

use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use crate::object::{HRESULT, S_FALSE, S_OK, This};

/// What a wait returns when its time is up first.
const TIMEOUT: HRESULT = S_FALSE;
/// The frame-origin event: the one that starts frames and makes tokens.
const ORIGIN: u32 = 0;
/// Make the frame's token even if the wait times out (the title starts the
/// frame early).
const TOKEN_ON_TIMEOUT: u32 = 2;
const SIXTIETH: Duration = Duration::from_micros(16_667);

struct Clock {
    start: Instant,
    interval: Duration,
    /// The tick number at `start` (ticks go on across interval changes).
    first: u64,
}

static CLOCK: Mutex<Option<Clock>> = Mutex::new(None);
static FRAME: AtomicU64 = AtomicU64::new(0);
/// Per event kind (`ORIGIN`, `VBLANK`, `FLIP` and later): when the last
/// evenly-paced blocking wait finished (anchored on target when on time, or
/// re-anchored to `now` when late).
static LAST_EVEN: [Mutex<Option<Instant>>; 3] = [
    Mutex::new(None),
    Mutex::new(None),
    Mutex::new(None),
];

fn last_even(kind: u32) -> &'static Mutex<Option<Instant>> {
    &LAST_EVEN[(kind as usize).min(LAST_EVEN.len() - 1)]
}

fn clear_even() {
    for slot in &LAST_EVEN {
        *slot.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }
}

/// Computes the target instant and sleep duration for an evenly-paced blocking
/// frame wait of `kind`, ensuring each frame completes at least `interval`
/// after the previous one (never rushing early to catch up to an absolute grid
/// after a heavy frame).
fn even_wait_plan(kind: u32, interval: Duration, now: Instant) -> (Instant, Duration) {
    let begun = *last_even(kind).lock().unwrap_or_else(|e| e.into_inner());
    match begun {
        Some(b) => {
            let target = b + interval;
            (target, target.saturating_duration_since(now))
        }
        None => (now, Duration::ZERO),
    }
}

/// Records the end of an evenly-paced wait: stays locked to `target` when wake
/// drift is under 2 ms (zero cumulative frame-rate drift), or re-anchors to
/// `now` after a genuinely late frame so the following frame gets a full
/// `interval` with zero rubber-band catch-up judder.
fn record_even_end(kind: u32, target: Instant, now: Instant) {
    let mut slot = last_even(kind).lock().unwrap_or_else(|e| e.into_inner());
    *slot = Some(if now.saturating_duration_since(target) < Duration::from_millis(2) {
        target
    } else {
        now
    });
}

#[cfg(windows)]
mod hi_res {
    use std::cell::RefCell;
    use std::time::{Duration, Instant};

    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
    use windows_sys::Win32::System::Threading::{
        CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, CreateWaitableTimerExW, INFINITE, SetWaitableTimer,
        WaitForSingleObject,
    };

    /// `SYNCHRONIZE | TIMER_MODIFY_STATE`: minimum rights needed for Set + Wait.
    const TIMER_RIGHTS: u32 = 0x0010_0002;
    /// Margin reserved for the final sub-millisecond spin when Win10/11's
    /// high-resolution waitable timer (~0.5 ms kernel granularity) is active.
    const HIGH_RES_SPIN_MARGIN: Duration = Duration::from_micros(1_000);
    /// Margin reserved if falling back to standard `std::thread::sleep`.
    const FALLBACK_SPIN_MARGIN: Duration = Duration::from_millis(2);

    struct Timer(HANDLE);

    impl Timer {
        fn new() -> Option<Self> {
            // SAFETY: unnamed synchronization timer with default security attributes;
            // owned exclusively by this thread-local and closed in `Drop`.
            let h = unsafe {
                CreateWaitableTimerExW(
                    std::ptr::null(),
                    std::ptr::null(),
                    CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                    TIMER_RIGHTS,
                )
            };
            (!h.is_null()).then_some(Self(h))
        }

        fn wait_for(&self, dur: Duration) -> bool {
            // Relative due time in negative 100-nanosecond ticks.
            let ticks = (dur.as_nanos() / 100).clamp(1, i64::MAX as u128) as i64;
            let due: i64 = -ticks;
            // SAFETY: live handle owned by this thread; `due` stays valid across the call.
            let ok = unsafe { SetWaitableTimer(self.0, &due, 0, None, std::ptr::null(), 0) };
            if ok == 0 {
                return false;
            }
            // SAFETY: wait for the timer we just armed.
            unsafe { WaitForSingleObject(self.0, INFINITE) };
            true
        }
    }

    impl Drop for Timer {
        fn drop(&mut self) {
            // SAFETY: handle returned by `CreateWaitableTimerExW`, not closed elsewhere.
            unsafe { CloseHandle(self.0) };
        }
    }

    thread_local! {
        static TIMER: RefCell<Option<Option<Timer>>> = const { RefCell::new(None) };
    }

    /// Hybrid sleep until `deadline`: kernel high-res waitable timer (0% CPU)
    /// down to `<= 1 ms` remaining, then a brief spin tail for RTSS-grade
    /// microsecond frame pacing precision.
    pub(super) fn sleep_until(deadline: Instant) {
        if Instant::now() >= deadline {
            return;
        }
        TIMER.with(|cell| {
            let mut slot = cell.borrow_mut();
            let timer = slot.get_or_insert_with(Timer::new);
            for _ in 0..2 {
                let rem = deadline.saturating_duration_since(Instant::now());
                let margin = if timer.is_some() {
                    HIGH_RES_SPIN_MARGIN
                } else {
                    FALLBACK_SPIN_MARGIN
                };
                if rem <= margin {
                    break;
                }
                let coarse = rem - margin;
                match timer {
                    Some(t) if t.wait_for(coarse) => {}
                    _ => std::thread::sleep(coarse),
                }
            }
        });
        while Instant::now() < deadline {
            std::hint::spin_loop();
        }
    }
}

#[cfg(not(windows))]
mod hi_res {
    use std::time::{Duration, Instant};

    pub(super) fn sleep_until(deadline: Instant) {
        const MARGIN: Duration = Duration::from_millis(2);
        let rem = deadline.saturating_duration_since(Instant::now());
        if rem > MARGIN {
            std::thread::sleep(rem - MARGIN);
        }
        while Instant::now() < deadline {
            std::hint::spin_loop();
        }
    }
}

/// `LARP_EVEN_PACING=1`: blocking frame waits (including `FLIP`, which paces
/// the title before each `Present`) complete at least one interval apart using
/// microsecond-accurate hybrid sleep, never rushing early to catch up after a
/// late frame. Off unless set. (Origin: Zelbrad/VIda-LARP 6426a77; extended
/// to per-kind blocking waits + Win11 high-res hybrid timer.)
fn even_pacing() -> bool {
    static ON: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ON.get_or_init(|| {
        let on = std::env::var("LARP_EVEN_PACING").is_ok_and(|v| v.trim() == "1");
        if on {
            tracing::info!("frame pacing: even + high-res hybrid timer (per-kind blocking waits never rush early to catch up)");
        }
        on
    })
}

fn clock() -> std::sync::MutexGuard<'static, Option<Clock>> {
    CLOCK.lock().unwrap_or_else(|e| e.into_inner())
}

/// The title's frame-rate cap as its settings last had it, in frames a
/// second (0: none seen, or no cap), and the interval the title last asked
/// for. Both are read and written only with the clock locked, so that a
/// change of one is never overwritten by what was computed before it (#3563).
static CAP: AtomicU32 = AtomicU32::new(0);
static ASKED_NS: AtomicU64 = AtomicU64::new(SIXTIETH.as_nanos() as u64);

/// The active cap in frames a second (`0` if none): `LARP_FRAME_RATE` when
/// set, else the title's applied `frame_rate` setting.
fn effective_cap() -> u32 {
    std::env::var("LARP_FRAME_RATE")
        .ok()
        .and_then(|rate| rate.trim().parse::<u32>().ok())
        .filter(|rate| (1..=1000).contains(rate))
        .unwrap_or_else(|| CAP.load(Ordering::Relaxed))
}

/// The interval to pace by: the cap's where there is one, else `asked`.
/// After a change of the cap in a run, the title goes on asking for the
/// interval it had (#3556 / #3563).
fn paced(asked: Duration, cap: u32) -> Duration {
    match cap {
        0 => asked,
        fps => Duration::from_nanos(1_000_000_000 / u64::from(fps)),
    }
}

/// [`paced`] with what is kept; the caller holds the clock's lock.
fn current_interval() -> Duration {
    let asked = Duration::from_nanos(ASKED_NS.load(Ordering::Relaxed));
    paced(asked, effective_cap())
}

/// A new interval starts from now, after the last tick handed out.
fn restart(c: &mut Clock, interval: Duration) {
    c.first = LAST.iter().map(|t| t.load(Ordering::Relaxed)).max().unwrap_or(0);
    c.start = Instant::now();
    c.interval = interval;
    clear_even();
}

/// Device method: a frame every `length` microseconds. The period is how
/// many intervals a frame may take to reach the display (pipeline depth),
/// not part of the rate.
pub(crate) extern "system" fn set_interval(
    _: This,
    _output: This,
    length: u32,
    _period: u32,
    _flags: u32,
) -> HRESULT {
    let asked = match length {
        0 => SIXTIETH,
        us => Duration::from_micros(u64::from(us)),
    };
    let mut clock = clock();
    ASKED_NS.store(u64::try_from(asked.as_nanos()).unwrap_or(u64::MAX), Ordering::Relaxed);
    let selected = current_interval();
    tracing::info!(interval = ?asked, ?selected, "frame interval: requested and selected");
    let c = clock.get_or_insert_with(|| Clock {
        start: Instant::now(),
        interval: selected,
        first: 0,
    });
    restart(c, selected);
    S_OK
}

/// The title's settings are about to be applied with a frame-rate cap of
/// `rate` frames a second (`frame_rate`, field 0x660; `0` = no cap). Takes
/// effect immediately for both lower (30/40/60) and higher (120/240) caps.
pub fn setting_rate(rate: u32) {
    let mut clock = clock();
    if CAP.swap(rate, Ordering::Relaxed) == rate {
        return;
    }
    if let Some(c) = clock.as_mut() {
        let interval = current_interval();
        if c.interval != interval {
            tracing::info!(rate, ?interval, "frame interval: the title's new cap");
            restart(c, interval);
        }
    }
}

/// The clock's interval now (a sixtieth before the title set one).
#[allow(dead_code)]
fn clock_interval() -> Duration {
    clock().as_ref().map_or(SIXTIETH, |c| c.interval)
}

/// Device method: events are scheduled at every tick.
pub(crate) extern "system" fn schedule(
    _: This,
    _kind: u32,
    _offset: u32,
    _list: *const u8,
    _flags: u32,
) -> HRESULT {
    S_OK
}

/// Frames begun so far (frame waits that ended).
pub fn current() -> u64 {
    FRAME.load(Ordering::Relaxed)
}

/// Per event kind (origin, vblank, flip and later kinds): the last tick a
/// wait for it ended on.
static LAST: [AtomicU64; 3] = [const { AtomicU64::new(0) }; 3];

fn last(kind: u32) -> &'static AtomicU64 {
    &LAST[(kind as usize).min(LAST.len() - 1)]
}

/// The next tick after now and after the last one a wait for `kind` ended
/// on (an event happens once per tick: a wait woken a little early must not
/// let the next one end on the same tick), and how long until it.
fn next_tick(kind: u32) -> (u64, Duration, Duration) {
    let mut clock = clock();
    let c = clock.get_or_insert_with(|| Clock {
        start: Instant::now(),
        interval: current_interval(),
        first: 0,
    });
    let elapsed = c.start.elapsed().as_nanos();
    let interval = c.interval;
    let interval_ns = interval.as_nanos().max(1);
    let tick =
        (c.first + (elapsed / interval_ns + 1) as u64).max(last(kind).load(Ordering::Relaxed) + 1);
    let at = u128::from(tick - c.first) * interval_ns;
    (
        tick,
        Duration::from_nanos(at.saturating_sub(elapsed) as u64),
        interval,
    )
}
/// Device method: blocks until the next tick (or the time-out); an origin
/// wait then hands out the new frame's token. Other events keep the token
/// the title passes. Ticks are absolute (start plus whole intervals), so
/// lateness never accumulates.
pub(crate) extern "system" fn wait(
    _: This,
    kind: u32,
    timeout_ms: u32,
    _list: *const u8,
    flags: u32,
    token: *mut u64,
) -> HRESULT {
    larp_tracy::title_thread_name("title: waits for frame events");
    let _zones = crate::submitzones::enter(crate::submitzones::Place::FrameWait);
    let origin = kind == ORIGIN;
    let (mut tick, mut wait, interval) = next_tick(kind);
    let limit = Duration::from_millis(u64::from(timeout_ms));
    // A poll: its time is up before the clock's next tick can come.
    let _timed = crate::framewaits::call(if limit < interval {
        crate::framewaits::Call::EventPoll
    } else {
        crate::framewaits::Call::EventWait
    });
    // A blocking wait for an event that has happened since the last wait
    // for it ended (a frame took longer than a tick) ends at once, on the
    // tick that passed: sleeping on to the next one cost 17 ms of every
    // 730 ms frame (one run: "2.0 frame waits sleeping 16.8 ms"). Polls (a
    // time-out shorter than a tick) answer as before.
    //
    // Even pacing (`LARP_EVEN_PACING=1`) applies to ANY blocking frame wait
    // (`limit >= interval`), critically including `FLIP` (`kind == 2`) which
    // paces the title right before each `Present`, while keeping `ORIGIN` polls
    // (`limit < interval`) untouched. Bypassed automatically while XeSS FG's
    // `xefgSwapChain` + XeLL sleep is active so the two pacers never collide.
    let even = even_pacing() && limit >= interval && !crate::xefg::active();
    let mut even_target: Option<Instant> = None;
    if even {
        let (target, even_wait) = even_wait_plan(kind, interval, Instant::now());
        even_target = Some(target);
        wait = even_wait;
    } else if limit >= wait
        && tick > last(kind).load(Ordering::Relaxed) + 1
    {
        tick -= 1;
        wait = Duration::ZERO;
    }
    crate::framewaits::slept(wait.min(limit).as_micros() as u64);
    let hr = if wait > limit {
        std::thread::sleep(limit);
        TIMEOUT
    } else {
        if let Some(target) = even_target {
            hi_res::sleep_until(target);
            last(kind).fetch_max(tick, Ordering::Relaxed);
            record_even_end(kind, target, Instant::now());
        } else {
            std::thread::sleep(wait);
            last(kind).fetch_max(tick, Ordering::Relaxed);
        }
        S_OK
    };
    #[cfg(feature = "diagnostics")]
    {
        use crate::copystat::{C, add};
        add(C::PaceWaits, 1);
        add(C::PaceUs, wait.min(limit).as_micros() as u64);
    }
    // A frame begun on a time-out takes no tick: its flip still does.
    if origin && (hr == S_OK || flags & TOKEN_ON_TIMEOUT != 0) {
        // Tokens count frames (consecutive), not ticks.
        let frame = FRAME.fetch_add(1, Ordering::Relaxed) + 1;
        // The title's frame as it begins one: the origin event's new token.
        larp_tracy::frame_mark_named!("title frame (origin event)");
        crate::host::tick();
        crate::stall::start();
        crate::reflex::submit_begin();
        if !token.is_null() {
            // SAFETY: checked non-null; the title passes its token.
            unsafe { token.write(frame) };
        }
    }
    #[cfg(feature = "diagnostics")]
    tracing::trace!(
        kind,
        timeout_ms,
        flags,
        hr,
        tick,
        wait_us = wait.as_micros() as u64,
        frame = current(),
        "frame wait: returned"
    );
    hr
}

/// Device method: no statistics are kept, so none are returned.
pub(crate) extern "system" fn statistics(
    _: This,
    _token: u64,
    _kinds: u32,
    count: *mut u32,
    _out: *mut u8,
) -> HRESULT {
    if !count.is_null() {
        // SAFETY: checked non-null.
        unsafe { count.write(0) };
    }
    S_OK
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_cap_paces_in_place_of_a_stale_interval() {
        let sixtieth = SIXTIETH;
        assert_eq!(paced(sixtieth, 30), Duration::from_nanos(33_333_333));
        assert_eq!(paced(sixtieth, 40), Duration::from_millis(25));
        assert_eq!(paced(sixtieth, 120), Duration::from_nanos(8_333_333));
        // No cap seen: the title's own.
        assert_eq!(paced(sixtieth, 0), sixtieth);
    }

    #[test]
    fn the_clock_keeps_to_the_cap_and_to_the_title_without_one() {
        let interval = || clock().as_ref().map(|c| c.interval);
        // A cap seen before the clock is made by a wait.
        setting_rate(40);
        next_tick(ORIGIN);
        assert_eq!(interval(), Some(Duration::from_millis(25)));
        // The title asking for another interval does not undo it.
        set_interval(std::ptr::null_mut(), std::ptr::null_mut(), 33_333, 0, 0);
        assert_eq!(interval(), Some(Duration::from_millis(25)));
        // Raising the cap live to 120 takes effect immediately.
        setting_rate(120);
        assert_eq!(interval(), Some(Duration::from_nanos(8_333_333)));
        // The cap taken away: the title's last interval again.
        setting_rate(0);
        assert_eq!(interval(), Some(Duration::from_micros(33_333)));
        *clock() = None;
        ASKED_NS.store(SIXTIETH.as_nanos() as u64, Ordering::Relaxed);
    }

    #[test]
    fn even_pacing_tracks_blocking_flip_without_catchup_judder() {
        const FLIP: u32 = 2;
        const INTERVAL: Duration = Duration::from_nanos(33_333_333);
        clear_even();

        let t0 = Instant::now();
        // Frame 0: first FLIP anchors immediately with 0 wait.
        let (target0, wait0) = even_wait_plan(FLIP, INTERVAL, t0);
        assert_eq!(wait0, Duration::ZERO);
        record_even_end(FLIP, target0, t0);

        // Frame 1: arrives on time at +22 ms -> must wait ~11.33 ms to land at t0 + 33.33 ms.
        let t1_arrive = t0 + Duration::from_millis(22);
        let (target1, wait1) = even_wait_plan(FLIP, INTERVAL, t1_arrive);
        assert_eq!(target1, t0 + INTERVAL);
        assert_eq!(wait1, INTERVAL - Duration::from_millis(22));
        // Wakes 200 us past target (< 2 ms) -> stays locked to target1 (zero drift).
        record_even_end(FLIP, target1, target1 + Duration::from_micros(200));

        // Frame 2: heavy dense-city frame arrives 12 ms late (at t1 + 45.33 ms).
        let t2_late = target1 + INTERVAL + Duration::from_millis(12);
        let (target2, wait2) = even_wait_plan(FLIP, INTERVAL, t2_late);
        assert_eq!(wait2, Duration::ZERO);
        // Re-anchors to t2_late (>= 2 ms past target2).
        record_even_end(FLIP, target2, t2_late);

        // Frame 3: light frame arrives 20 ms after t2_late -> MUST wait full ~13.33 ms
        // so it presents 33.33 ms after Frame 2 (NOT 21.33 ms catch-up judder!).
        let t3_arrive = t2_late + Duration::from_millis(20);
        let (target3, wait3) = even_wait_plan(FLIP, INTERVAL, t3_arrive);
        assert_eq!(target3, t2_late + INTERVAL);
        assert_eq!(wait3, INTERVAL - Duration::from_millis(20));

        // Live rate change via restart clears even anchors immediately.
        clear_even();
        let (_, wait_after_clear) = even_wait_plan(FLIP, Duration::from_millis(16), t3_arrive);
        assert_eq!(wait_after_clear, Duration::ZERO);
    }

    #[test]
    fn high_res_hybrid_sleep_hits_submillisecond_accuracy() {
        let mut errors_us = Vec::new();
        let step = Duration::from_millis(10);
        let mut deadline = Instant::now() + step;
        for _ in 0..8 {
            hi_res::sleep_until(deadline);
            let actual = Instant::now();
            assert!(actual >= deadline, "woke up early before deadline");
            let err_us = actual.duration_since(deadline).as_micros() as u64;
            errors_us.push(err_us);
            deadline = actual + step;
        }
        errors_us.sort_unstable();
        let median_us = errors_us[errors_us.len() / 2];
        assert!(
            median_us < 500,
            "expected sub-0.5ms median overshoot from high-res hybrid sleep, got {median_us}us ({errors_us:?})"
        );
    }
}
