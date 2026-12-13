//! Balanced critical-path Windows thread priority controls for 6-core / 12-thread
//! hosts where the console title's `JobWorkers` + `DrawPkt` threads (`HIGHEST`, +2)
//! otherwise preempt `Subrender` command-list recording workers (`NORMAL`, 0) and
//! starve the `Pager` streaming thread (`BELOW_NORMAL`, -1).
//!
//! Tiered hierarchy (all opt-out via `LARP_THREAD_BALANCE=0` and tunable):
//! - Tier 0 (`TIME_CRITICAL`, 15 — never modified): `Submit`, `AudioMix`
//! - Tier 0.5 (`HIGHEST`, +2 — real-time fixed-rate audio workers, tiny bursts
//!   every 10–20 ms; prevents phone-call Opus SILK / DSP reverb buffer underruns):
//!   - `LARP_AUDIO_WORKER_PRIO` (default `2`): async Opus (`larp-apu-*`) and DSP (`larp-dsp-*`)
//! - Tier 1 (`ABOVE_NORMAL`, +1 — lean GPU frame critical path + synchronous submit helpers,
//!   kept under 12 logical CPUs so it never self-starves or locks out streaming):
//!   - `LARP_RENDERMAIN_PRIO` (default `1`): `RenderMain`
//!   - `LARP_SUBRENDER_PRIO` (default `1`): `Subrender` recording workers
//!   - `LARP_SUBMIT_HELPER_PRIO` (default `1`): `larp-mip-recorder`, `larp-drain-mirrors`,
//!     `larp-relay`, `larp-land`, `larp-late-wait`
//! - Tier 2 (`NORMAL`, 0 — bulk title jobs + streaming workers sharing remaining cores fairly
//!   instead of 13 `JobWorkers`/`DrawPkt` threads at Prio 9 starving `dstorage` & `StreamedChunks`):
//!   - `LARP_JOB_PRIO` (default `0`): `JobWorkers` + `DrawPkt`
//!   - `LARP_PAGER_PRIO` (default `0`): `Pager` streaming allocator thread
//!   - `LARP_DSTORAGE_PRIO` (default `0`): `DStorage` decompression + mip-landing workers
//! - Tier 3 (`BELOW_NORMAL`, -1 — floor for title `IDLE`/`LOWEST` threads such as the DStorage
//!   request feeder so Windows restores I/O & event dynamic priority boosts instead of starving
//!   at un-boostable Prio 1):
//!   - `LARP_IDLE_FLOOR_PRIO` (default `-1`)

use std::ffi::OsStr;
use std::sync::OnceLock;

pub const PRIO_IDLE: i32 = -15;
pub const PRIO_LOWEST: i32 = -2;
pub const PRIO_BELOW_NORMAL: i32 = -1;
pub const PRIO_NORMAL: i32 = 0;
pub const PRIO_ABOVE_NORMAL: i32 = 1;
pub const PRIO_HIGHEST: i32 = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Config {
    pub enabled: bool,
    pub job_prio: i32,
    pub rendermain_prio: i32,
    pub subrender_prio: i32,
    pub submit_helper_prio: i32,
    pub pager_prio: i32,
    pub dstorage_prio: i32,
    pub audio_worker_prio: i32,
    pub idle_floor_prio: i32,
}

/// Returns the default `JobWorkers`/`DrawPkt` priority for a host with `logical_cpus` hardware
/// threads. On 4–6 core hosts (`<= 12` threads), keeping 13+ bulk title workers at `ABOVE_NORMAL`
/// crowds `Prio 9` past the CPU count and starves `dstorage` & `StreamedChunks` (`NORMAL`), so
/// `NORMAL` (0) shares remaining cores fairly below the lean `RenderMain`/`Subrender` critical path.
/// On 8+ core hosts (`> 12` threads), `ABOVE_NORMAL` (+1) has ample headroom without starvation.
pub const fn default_job_prio_for_threads(logical_cpus: usize) -> i32 {
    if logical_cpus <= 12 {
        PRIO_NORMAL
    } else {
        PRIO_ABOVE_NORMAL
    }
}

fn detected_logical_cpus() -> usize {
    std::thread::available_parallelism()
        .map(std::num::NonZeroUsize::get)
        .unwrap_or(12)
}

impl Default for Config {
    fn default() -> Self {
        Self::for_logical_cpus(detected_logical_cpus())
    }
}

impl Config {
    /// Builds the default tiered priority policy adapted for `logical_cpus` hardware threads.
    pub const fn for_logical_cpus(logical_cpus: usize) -> Self {
        Self {
            enabled: true,
            job_prio: default_job_prio_for_threads(logical_cpus),
            rendermain_prio: PRIO_ABOVE_NORMAL,
            subrender_prio: PRIO_ABOVE_NORMAL,
            submit_helper_prio: PRIO_ABOVE_NORMAL,
            pager_prio: PRIO_NORMAL,
            dstorage_prio: PRIO_NORMAL,
            audio_worker_prio: PRIO_HIGHEST,
            idle_floor_prio: PRIO_BELOW_NORMAL,
        }
    }
}

fn parse_enabled(raw: Option<&OsStr>) -> bool {
    let Some(raw) = raw else { return true };
    !matches!(
        raw.to_string_lossy().trim().to_ascii_lowercase().as_str(),
        "0" | "off" | "false" | "no"
    )
}

fn parse_prio(name: &str, raw: Option<&OsStr>, default: i32) -> i32 {
    let Some(raw) = raw else { return default };
    let text = raw.to_string_lossy();
    let s = text.trim();
    if s.is_empty() {
        return default;
    }
    let parsed = match s.to_ascii_lowercase().as_str() {
        "lowest" => Some(PRIO_LOWEST),
        "below_normal" | "below" => Some(PRIO_BELOW_NORMAL),
        "normal" => Some(PRIO_NORMAL),
        "above_normal" | "above" => Some(PRIO_ABOVE_NORMAL),
        "highest" => Some(PRIO_HIGHEST),
        _ => s.parse::<i32>().ok(),
    };
    match parsed {
        Some(v) => v.clamp(PRIO_LOWEST, PRIO_HIGHEST),
        None => {
            tracing::warn!("{name}: invalid thread priority {raw:?}; using default {default}");
            default
        }
    }
}

/// Maps a title's `SetThreadPriority(thread, requested)` call according to `cfg`.
/// `TIME_CRITICAL` (15), `NORMAL` (0), and `BELOW_NORMAL` (-1) pass through unchanged;
/// `HIGHEST` (+2) maps to `cfg.job_prio`, `ABOVE_NORMAL` (+1) maps to `cfg.rendermain_prio`,
/// and `IDLE` (-15) / `LOWEST` (-2) lift to `cfg.idle_floor_prio` so streaming feeders
/// regain Windows dynamic I/O/event priority boosts.
pub fn map_title_priority(cfg: Config, requested: i32) -> i32 {
    if !cfg.enabled {
        return requested;
    }
    match requested {
        PRIO_HIGHEST => cfg.job_prio,
        PRIO_ABOVE_NORMAL => cfg.rendermain_prio,
        PRIO_IDLE | PRIO_LOWEST => cfg.idle_floor_prio,
        _ => requested,
    }
}

/// Process-wide cached thread balance configuration read once from env vars.
pub fn config() -> Config {
    static CFG: OnceLock<Config> = OnceLock::new();
    *CFG.get_or_init(|| {
        let logical_cpus = detected_logical_cpus();
        let default_job = default_job_prio_for_threads(logical_cpus);
        let enabled = parse_enabled(std::env::var_os("LARP_THREAD_BALANCE").as_deref());
        let cfg = Config {
            enabled,
            job_prio: parse_prio(
                "LARP_JOB_PRIO",
                std::env::var_os("LARP_JOB_PRIO").as_deref(),
                default_job,
            ),
            rendermain_prio: parse_prio(
                "LARP_RENDERMAIN_PRIO",
                std::env::var_os("LARP_RENDERMAIN_PRIO").as_deref(),
                PRIO_ABOVE_NORMAL,
            ),
            subrender_prio: parse_prio(
                "LARP_SUBRENDER_PRIO",
                std::env::var_os("LARP_SUBRENDER_PRIO").as_deref(),
                PRIO_ABOVE_NORMAL,
            ),
            submit_helper_prio: parse_prio(
                "LARP_SUBMIT_HELPER_PRIO",
                std::env::var_os("LARP_SUBMIT_HELPER_PRIO").as_deref(),
                PRIO_ABOVE_NORMAL,
            ),
            pager_prio: parse_prio(
                "LARP_PAGER_PRIO",
                std::env::var_os("LARP_PAGER_PRIO").as_deref(),
                PRIO_NORMAL,
            ),
            dstorage_prio: parse_prio(
                "LARP_DSTORAGE_PRIO",
                std::env::var_os("LARP_DSTORAGE_PRIO").as_deref(),
                PRIO_NORMAL,
            ),
            audio_worker_prio: parse_prio(
                "LARP_AUDIO_WORKER_PRIO",
                std::env::var_os("LARP_AUDIO_WORKER_PRIO").as_deref(),
                PRIO_HIGHEST,
            ),
            idle_floor_prio: parse_prio(
                "LARP_IDLE_FLOOR_PRIO",
                std::env::var_os("LARP_IDLE_FLOOR_PRIO").as_deref(),
                PRIO_BELOW_NORMAL,
            ),
        };
        tracing::info!(
            enabled = cfg.enabled,
            logical_cpus,
            job = cfg.job_prio,
            rendermain = cfg.rendermain_prio,
            subrender = cfg.subrender_prio,
            submit_helper = cfg.submit_helper_prio,
            pager = cfg.pager_prio,
            dstorage = cfg.dstorage_prio,
            audio_worker = cfg.audio_worker_prio,
            idle_floor = cfg.idle_floor_prio,
            "thread balance: hardware-adaptive tiered critical-path policy (LARP_THREAD_BALANCE=0 to disable)"
        );
        cfg
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_adapt_to_cpu_thread_count_and_prevent_streaming_starvation() {
        let cfg12 = Config::for_logical_cpus(12);
        assert!(cfg12.enabled);
        assert_eq!(cfg12.job_prio, PRIO_NORMAL);
        assert_eq!(cfg12.rendermain_prio, PRIO_ABOVE_NORMAL);
        assert_eq!(cfg12.subrender_prio, PRIO_ABOVE_NORMAL);
        assert_eq!(cfg12.submit_helper_prio, PRIO_ABOVE_NORMAL);
        assert_eq!(cfg12.pager_prio, PRIO_NORMAL);
        assert_eq!(cfg12.dstorage_prio, PRIO_NORMAL);
        assert_eq!(cfg12.audio_worker_prio, PRIO_HIGHEST);
        assert_eq!(cfg12.idle_floor_prio, PRIO_BELOW_NORMAL);

        // 6C/12T: Bulk JobWorkers (+2) share NORMAL (0) with streaming; IDLE/LOWEST lifted to -1.
        assert_eq!(map_title_priority(cfg12, PRIO_HIGHEST), PRIO_NORMAL);
        assert_eq!(map_title_priority(cfg12, PRIO_ABOVE_NORMAL), PRIO_ABOVE_NORMAL);
        assert_eq!(map_title_priority(cfg12, PRIO_NORMAL), PRIO_NORMAL);
        assert_eq!(map_title_priority(cfg12, PRIO_BELOW_NORMAL), PRIO_BELOW_NORMAL);
        assert_eq!(map_title_priority(cfg12, PRIO_LOWEST), PRIO_BELOW_NORMAL);
        assert_eq!(map_title_priority(cfg12, PRIO_IDLE), PRIO_BELOW_NORMAL);
        assert_eq!(map_title_priority(cfg12, 15), 15);

        // 8C/16T+: ample headroom keeps JobWorkers at ABOVE_NORMAL while preserving IDLE rescue.
        let cfg16 = Config::for_logical_cpus(16);
        assert_eq!(cfg16.job_prio, PRIO_ABOVE_NORMAL);
        assert_eq!(map_title_priority(cfg16, PRIO_HIGHEST), PRIO_ABOVE_NORMAL);
        assert_eq!(map_title_priority(cfg16, PRIO_IDLE), PRIO_BELOW_NORMAL);
    }

    #[test]
    fn disabled_passes_every_priority_through_untouched() {
        let cfg = Config { enabled: false, ..Config::default() };
        for p in [-15, -2, -1, 0, 1, 2, 15] {
            assert_eq!(map_title_priority(cfg, p), p);
        }
    }

    #[test]
    fn parser_handles_words_numbers_clamping_and_off_switches() {
        assert!(parse_enabled(None));
        assert!(parse_enabled(Some(OsStr::new("1"))));
        for off in ["0", "off", "OFF", "false", " no "] {
            assert!(!parse_enabled(Some(OsStr::new(off))));
        }
        assert_eq!(parse_prio("X", Some(OsStr::new("highest")), 0), PRIO_HIGHEST);
        assert_eq!(parse_prio("X", Some(OsStr::new("above_normal")), 0), PRIO_ABOVE_NORMAL);
        assert_eq!(parse_prio("X", Some(OsStr::new("normal")), 1), PRIO_NORMAL);
        assert_eq!(parse_prio("X", Some(OsStr::new("15")), 1), PRIO_HIGHEST);
        assert_eq!(parse_prio("X", Some(OsStr::new("-15")), 1), PRIO_LOWEST);
        assert_eq!(parse_prio("X", Some(OsStr::new("bogus")), 1), 1);
    }
}
