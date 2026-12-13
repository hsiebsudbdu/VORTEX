//! Intel XeSS 3.0.2 Frame Generation (`LARP_XESS_FG=<2..4>` or `settings.ini`
//! `frame_generator = xess`) from Intel's `libxess_fg.dll` and `libxell.dll`
//! (`LARP_XESS_PATH`, `<exe>\xess`, or `<exe>`).
//!
//! Ported from MrEikka/jaxe (`v2026.12.11.1`, `735b23a2`, GPL-3.0) + VODKA
//! `v0.5.5` (`#265`). Runs on any DX12 SM 6.4+ GPU including AMD RDNA 2
//! (RX 6800 XT) via Intel's proxy swap chain (`xefgSwapChainD3D12`) with
//! HUD-less UI separation (`UI_MODE_BACKBUFFER_HUDLESS`) and XeLL latency
//! markers, paired seamlessly with FSR 4.1.2 upscaling.

use std::ffi::{CStr, c_char, c_void};
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::{Mutex, OnceLock};

use windows::Win32::Foundation::HWND;
use windows::Win32::Graphics::Direct3D12::{
    D3D12_RESOURCE_STATES, ID3D12CommandQueue, ID3D12Device, ID3D12GraphicsCommandList, ID3D12Resource,
};
use windows::Win32::Graphics::Dxgi::{DXGI_SWAP_CHAIN_DESC1, IDXGIFactory2, IDXGISwapChain3, IDXGISwapChain4};
use windows::core::{GUID, Interface};

type Handle = *mut c_void;
type LogFn = unsafe extern "C" fn(*const c_char, u32, *mut c_void);

const SUCCESS: i32 = 0;
// xefg_swapchain.h, xefg_swapchain_d3d12.h, xell.h (XeSS SDK 3.0.2).
const INIT_INVERTED_DEPTH: u32 = 1 << 0;
const INIT_HIGH_RES_MV: u32 = 1 << 2;
const INIT_JITTERED_MV: u32 = 1 << 4;
const RES_HUDLESS_COLOR: u32 = 0;
const RES_DEPTH: u32 = 1;
const RES_MOTION_VECTOR: u32 = 2;
const RV_ONLY_NOW: u32 = 1;
const UI_MODE_BACKBUFFER_HUDLESS: u32 = 4;
const LOG_WARNING: u32 = 2;
const XELL_SIMULATION_START: u32 = 0;
const XELL_SIMULATION_END: u32 = 1;
const XELL_RENDERSUBMIT_START: u32 = 2;
const XELL_RENDERSUBMIT_END: u32 = 3;
const XELL_PRESENT_START: u32 = 4;
const XELL_PRESENT_END: u32 = 5;

#[repr(C)]
struct InitParams {
    application_swap_chain: *mut c_void,
    init_flags: u32,
    max_interpolated_frames: u32,
    creation_node_mask: u32,
    visible_node_mask: u32,
    temp_buffer_heap: *mut c_void,
    buffer_heap_offset: u64,
    temp_texture_heap: *mut c_void,
    texture_heap_offset: u64,
    pipeline_library: *mut c_void,
    ui_mode: u32,
}

#[repr(C)]
struct ResourceData {
    kind: u32,
    validity: u32,
    base: [u32; 2],
    size: [u32; 2],
    resource: *mut c_void,
    incoming_state: i32,
}

#[repr(C)]
struct FrameConstants {
    view: [f32; 16],
    projection: [f32; 16],
    jitter: [f32; 2],
    motion_scale: [f32; 2],
    reset_history: u32,
    frame_render_time: f32,
}

#[repr(C)]
#[derive(Default)]
struct PresentStatus {
    frames_presented: u32,
    frame_gen_result: i32,
    is_frame_gen_enabled: u32,
}

#[repr(C)]
#[derive(Default)]
struct Properties {
    required_descriptor_count: u32,
    temp_buffer_heap_size: u64,
    temp_texture_heap_size: u64,
    constant_buffer_size: u64,
    max_supported_interpolations: u32,
}

#[repr(C)]
#[derive(Default)]
struct Version {
    major: u16,
    minor: u16,
    patch: u16,
    reserved: u16,
}

#[repr(C)]
struct SleepParams {
    minimum_interval_us: u32,
    bits: u32,
}

const _: () = {
    assert!(size_of::<InitParams>() == 72);
    assert!(size_of::<ResourceData>() == 40);
    assert!(size_of::<FrameConstants>() == 152);
    assert!(size_of::<Properties>() == 40);
};

struct Api {
    create: unsafe extern "C" fn(*mut c_void, *mut Handle) -> i32,
    set_logging: unsafe extern "C" fn(Handle, u32, LogFn, *mut c_void) -> i32,
    set_latency: unsafe extern "C" fn(Handle, Handle) -> i32,
    init_from_desc: unsafe extern "C" fn(
        Handle,
        HWND,
        *const DXGI_SWAP_CHAIN_DESC1,
        *const c_void,
        *mut c_void,
        *mut c_void,
        *const InitParams,
    ) -> i32,
    swap_chain_ptr: unsafe extern "C" fn(Handle, *const GUID, *mut *mut c_void) -> i32,
    properties: unsafe extern "C" fn(Handle, *mut Properties) -> i32,
    set_interpolated: unsafe extern "C" fn(Handle, u32) -> i32,
    set_enabled: unsafe extern "C" fn(Handle, u32) -> i32,
    tag_resource: unsafe extern "C" fn(Handle, *mut c_void, u32, *const ResourceData) -> i32,
    tag_constants: unsafe extern "C" fn(Handle, u32, *const FrameConstants) -> i32,
    set_present_id: unsafe extern "C" fn(Handle, u32) -> i32,
    last_status: unsafe extern "C" fn(Handle, *mut PresentStatus) -> i32,
    xell_create: unsafe extern "C" fn(*mut c_void, *mut Handle) -> i32,
    xell_sleep_mode: unsafe extern "C" fn(Handle, *const SleepParams) -> i32,
    xell_marker: unsafe extern "C" fn(Handle, u32, u32) -> i32,
    xell_sleep: unsafe extern "C" fn(Handle, u32) -> i32,
}

static API: OnceLock<Result<Api, String>> = OnceLock::new();
static VERSION: OnceLock<String> = OnceLock::new();

fn parse_multiplier(raw: &str) -> Option<u32> {
    raw.trim()
        .trim_end_matches(['x', 'X'])
        .parse::<u32>()
        .ok()
        .filter(|n| (2..=4).contains(n))
}

/// Multiplier asked for at swap chain creation (`LARP_XESS_FG=2..4`, or
/// `settings.ini` `frame_generator = xess`). Returns `0` when XeSS FG is not
/// selected for this run so zero DLLs are loaded.
fn asked() -> u32 {
    static ASKED: OnceLock<u32> = OnceLock::new();
    *ASKED.get_or_init(|| {
        if let Ok(v) = std::env::var("LARP_XESS_FG") {
            return parse_multiplier(&v).unwrap_or(0);
        }
        crate::dlssfg::asked_xess_multiplier()
    })
}

/// XeSS frame generation swap chain is requested for this run.
pub(crate) fn on() -> bool {
    asked() > 0
}

/// Generation paused by live settings (F10 set to `off` or another generator):
/// Intel's proxy swap chain stays and passes native frames through untouched.
static PAUSED: AtomicBool = AtomicBool::new(false);

/// Asks XeSS frame generation to run (`true`) or pause (`false`), taken at next present.
pub fn ask_running(run: bool) {
    PAUSED.store(!run, Relaxed);
}

/// Whether XeSS FG is currently unpaused and its swap chain presents.
pub(crate) fn active() -> bool {
    presents() && !PAUSED.load(Relaxed)
}

/// XeSS frame generation can run in this session (its swap chain was created at startup).
pub fn can_run() -> bool {
    presents()
}

/// Intel's swap chain presents in this run (read lock-free on every frame).
pub(crate) fn presents() -> bool {
    CHAIN_PRESENTS.load(Relaxed)
}

static CHAIN_PRESENTS: AtomicBool = AtomicBool::new(false);
static SHOWN_EACH: AtomicU32 = AtomicU32::new(0);
static GENERATED: AtomicU64 = AtomicU64::new(0);

/// For overlay and F10 menu: XeSS FG version and multiplier while actively generating.
pub(crate) fn status() -> Option<(String, u32)> {
    let each = SHOWN_EACH.load(Relaxed);
    (each > 1).then(|| (VERSION.get().cloned().unwrap_or_default(), each))
}

fn runtime_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Ok(p) = std::env::var("LARP_XESS_PATH") {
        let trimmed = p.trim();
        if !trimmed.is_empty() {
            dirs.push(PathBuf::from(trimmed));
        }
    }
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        dirs.push(dir.join("xess"));
        dirs.push(dir.to_path_buf());
    }
    dirs
}

fn load() -> Result<Api, String> {
    use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LOAD_WITH_ALTERED_SEARCH_PATH, LoadLibraryExW};
    let dirs = runtime_dirs();
    let dir = dirs
        .iter()
        .find(|d| d.join("libxess_fg.dll").is_file() && d.join("libxell.dll").is_file())
        .ok_or_else(|| {
            let searched: Vec<String> = dirs.iter().map(|d| d.display().to_string()).collect();
            format!("libxess_fg.dll + libxell.dll not found in [{}]", searched.join(", "))
        })?;
    let open = |name: &str| -> Result<_, String> {
        let path = dir.join(name);
        let wide: Vec<u16> = path.to_string_lossy().encode_utf16().chain([0]).collect();
        // SAFETY: null-terminated UTF-16 path.
        let module = unsafe { LoadLibraryExW(wide.as_ptr(), null_mut(), LOAD_WITH_ALTERED_SEARCH_PATH) };
        if module.is_null() {
            Err(format!("failed to load {}", path.display()))
        } else {
            Ok(module)
        }
    };
    let xell = open("libxell.dll")?;
    let fg = open("libxess_fg.dll")?;
    let find = |m, name: &CStr| -> Result<usize, String> {
        // SAFETY: loaded module handle and null-terminated export name.
        unsafe { GetProcAddress(m, name.as_ptr().cast()) }
            .map(|f| f as usize)
            .ok_or_else(|| format!("missing export {}", name.to_string_lossy()))
    };
    macro_rules! f {
        ($m:expr, $n:literal) => {
            // SAFETY: export matches the XeSS SDK 3.0.2 C ABI signature.
            unsafe { std::mem::transmute::<usize, _>(find($m, $n)?) }
        };
    }
    let mut v = Version::default();
    let get_version: unsafe extern "C" fn(*mut Version) -> i32 = f!(fg, c"xefgSwapChainGetVersion");
    // SAFETY: valid out pointer.
    if unsafe { get_version(&mut v) } == SUCCESS {
        let _ = VERSION.set(format!("{}.{}.{}", v.major, v.minor, v.patch));
    }
    tracing::info!(dir = %dir.display(), version = VERSION.get().map_or("?", String::as_str), "XeSS frame generation: loaded runtime");
    Ok(Api {
        create: f!(fg, c"xefgSwapChainD3D12CreateContext"),
        set_logging: f!(fg, c"xefgSwapChainSetLoggingCallback"),
        set_latency: f!(fg, c"xefgSwapChainSetLatencyReduction"),
        init_from_desc: f!(fg, c"xefgSwapChainD3D12InitFromSwapChainDesc"),
        swap_chain_ptr: f!(fg, c"xefgSwapChainD3D12GetSwapChainPtr"),
        properties: f!(fg, c"xefgSwapChainGetProperties"),
        set_interpolated: f!(fg, c"xefgSwapChainSetNumInterpolatedFrames"),
        set_enabled: f!(fg, c"xefgSwapChainSetEnabled"),
        tag_resource: f!(fg, c"xefgSwapChainD3D12TagFrameResource"),
        tag_constants: f!(fg, c"xefgSwapChainTagFrameConstants"),
        set_present_id: f!(fg, c"xefgSwapChainSetPresentId"),
        last_status: f!(fg, c"xefgSwapChainGetLastPresentStatus"),
        xell_create: f!(xell, c"xellD3D12CreateContext"),
        xell_sleep_mode: f!(xell, c"xellSetSleepMode"),
        xell_marker: f!(xell, c"xellAddMarkerData"),
        xell_sleep: f!(xell, c"xellSleep"),
    })
}

fn api() -> Option<&'static Api> {
    match API.get_or_init(load) {
        Ok(api) => Some(api),
        Err(why) => {
            static SAID: AtomicBool = AtomicBool::new(false);
            if !SAID.swap(true, Relaxed) {
                tracing::warn!(why, "XeSS frame generation: not loaded; frames are presented as they are");
            }
            None
        }
    }
}

unsafe extern "C" fn log(message: *const c_char, level: u32, _: *mut c_void) {
    if message.is_null() {
        return;
    }
    // SAFETY: SDK passes a null-terminated message string for the callback duration.
    let text = unsafe { CStr::from_ptr(message) }.to_string_lossy();
    if level >= 3 {
        tracing::warn!(%text, "XeSS frame generation");
    } else {
        tracing::info!(%text, "XeSS frame generation");
    }
}

struct Running {
    fg: Handle,
    xell: Handle,
    id: u32,
    flags: u32,
    enabled: bool,
    tagged: bool,
}

// SAFETY: accessed under `RUNNING` mutex on the presenter thread.
unsafe impl Send for Running {}

static RUNNING: Mutex<Option<Running>> = Mutex::new(None);

fn held() -> std::sync::MutexGuard<'static, Option<Running>> {
    RUNNING.lock().unwrap_or_else(|e| e.into_inner())
}

/// Creates Intel's proxy swap chain for `hwnd` when XeSS FG is requested.
/// Returns `None` to fall back to the plain DXGI swap chain.
pub(crate) fn swap_chain(
    factory: &IDXGIFactory2,
    device: &ID3D12Device,
    queue: &ID3D12CommandQueue,
    hwnd: HWND,
    desc: &DXGI_SWAP_CHAIN_DESC1,
) -> Option<IDXGISwapChain3> {
    if !on() {
        return None;
    }
    let api = api()?;
    let mut xell = null_mut();
    // SAFETY: live device and out pointer.
    if unsafe { (api.xell_create)(device.as_raw(), &mut xell) } != SUCCESS || xell.is_null() {
        tracing::warn!("XeSS frame generation: XeLL could not be made; presenting without it");
        return None;
    }
    // SAFETY: live XeLL context; XeSS FG requires latency reduction enabled.
    unsafe { (api.xell_sleep_mode)(xell, &SleepParams { minimum_interval_us: 0, bits: 1 }) };
    let mut fg = null_mut();
    // SAFETY: live device and out pointer.
    if unsafe { (api.create)(device.as_raw(), &mut fg) } != SUCCESS || fg.is_null() {
        tracing::warn!("XeSS frame generation: not supported on this device; presenting without it");
        return None;
    }
    let flags = INIT_INVERTED_DEPTH;
    let params = InitParams {
        application_swap_chain: null_mut(),
        init_flags: flags,
        max_interpolated_frames: u32::MAX,
        creation_node_mask: 0,
        visible_node_mask: 0,
        temp_buffer_heap: null_mut(),
        buffer_heap_offset: 0,
        temp_texture_heap: null_mut(),
        texture_heap_offset: 0,
        pipeline_library: null_mut(),
        ui_mode: UI_MODE_BACKBUFFER_HUDLESS,
    };
    let mut chain = null_mut();
    // SAFETY: live handles, factory, queue, and description outlive the call.
    let code = unsafe {
        (api.set_logging)(fg, LOG_WARNING, log, null_mut());
        (api.set_latency)(fg, xell);
        let code = (api.init_from_desc)(fg, hwnd, desc, null(), queue.as_raw(), factory.as_raw(), &params);
        if code == SUCCESS {
            (api.swap_chain_ptr)(fg, &IDXGISwapChain4::IID, &mut chain)
        } else {
            code
        }
    };
    if code != SUCCESS || chain.is_null() {
        tracing::warn!(code, "XeSS frame generation: its swap chain could not be made; presenting without it");
        return None;
    }
    let mut props = Properties::default();
    // SAFETY: live context and out struct.
    unsafe { (api.properties)(fg, &mut props) };
    let uncapped = std::env::var_os("LARP_XESS_FG_UNCAPPED").is_some_and(|v| v == "1");
    let interpolated = if uncapped {
        asked() - 1
    } else {
        (asked() - 1).min(props.max_supported_interpolations.max(1))
    };
    // SAFETY: live context.
    let set = unsafe { (api.set_interpolated)(fg, interpolated) };
    if set != SUCCESS {
        tracing::warn!(code = set, interpolated, "XeSS frame generation: the multiplier was refused");
    }
    tracing::info!(
        version = VERSION.get().map_or("?", String::as_str),
        asked = asked(),
        most = props.max_supported_interpolations + 1,
        multiplier = interpolated + 1,
        "XeSS frame generation: its swap chain presents"
    );
    // JAXE 735b23a2 fix: cast IDXGISwapChain4 BEFORE setting CHAIN_PRESENTS so a
    // failed cast never leaves a plain swap chain treated as Intel's.
    let chain = unsafe { IDXGISwapChain4::from_raw(chain) }.cast().ok()?;
    *held() = Some(Running { fg, xell, id: 0, flags, enabled: false, tagged: false });
    CHAIN_PRESENTS.store(true, Relaxed);
    SHOWN_EACH.store(0, Relaxed);
    Some(chain)
}

/// Disables generation cleanly before `ResizeBuffers` and clears cached HUD-less texture.
pub(crate) fn before_resize() {
    if !presents() {
        return;
    }
    if let (Some(api), mut running) = (api(), held())
        && let Some(r) = running.as_mut()
    {
        set_enabled(api, r, false);
    }
    *HUDLESS.lock().unwrap_or_else(|e| e.into_inner()) = None;
}

fn flat(m: [[f32; 4]; 4]) -> [f32; 16] {
    let mut out = [0.0; 16];
    for (i, row) in m.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(row);
    }
    out
}

const IDENTITY: [f32; 16] = [
    1.0, 0.0, 0.0, 0.0,
    0.0, 1.0, 0.0, 0.0,
    0.0, 0.0, 1.0, 0.0,
    0.0, 0.0, 0.0, 1.0,
];

/// Tags the upcoming frame's depth, motion vectors, HUD-less color, and camera
/// constants on `list`. Returns `[depth, vectors]` for the caller to hold on
/// the list until execution finishes.
#[must_use]
pub(crate) fn tag(
    list: &ID3D12GraphicsCommandList,
    hudless: &ID3D12Resource,
    hudless_state: D3D12_RESOURCE_STATES,
    size: [u32; 2],
) -> Option<[ID3D12Resource; 2]> {
    let mut running = held();
    let r = running.as_mut()?;
    let api = api()?;
    r.tagged = false;
    if PAUSED.load(Relaxed) {
        set_enabled(api, r, false);
        return None;
    }
    let id = r.id;
    // SAFETY: live XeLL context (only called while XeSS FG is unpaused so
    // live F10 `off` incurs zero `xell_sleep` overhead).
    unsafe {
        (api.xell_sleep)(r.xell, id);
        for marker in [XELL_SIMULATION_START, XELL_SIMULATION_END, XELL_RENDERSUBMIT_START] {
            (api.xell_marker)(r.xell, id, marker);
        }
    }
    let Some(input) = crate::dlssfg::take_for_xefg() else {
        COUNTS[NO_INPUTS].fetch_add(1, Relaxed);
        set_enabled(api, r, false);
        return None;
    };
    let want = (if input.depth_inverted { INIT_INVERTED_DEPTH } else { 0 })
        | (if input.vectors_jittered { INIT_JITTERED_MV } else { 0 })
        | (if input.vectors_at_output { INIT_HIGH_RES_MV } else { 0 });
    if want != r.flags {
        static SAID: AtomicBool = AtomicBool::new(false);
        if !SAID.swap(true, Relaxed) {
            tracing::warn!(
                made = r.flags,
                frame = want,
                "XeSS frame generation: frame motion vectors/depth flags mismatch; presented as-is (said once)"
            );
        }
        set_enabled(api, r, false);
        return None;
    }
    let make_tag = |kind: u32, res: &ID3D12Resource, sz: [u32; 2], state: D3D12_RESOURCE_STATES| ResourceData {
        kind,
        validity: RV_ONLY_NOW,
        base: [0, 0],
        size: sz,
        resource: res.as_raw(),
        incoming_state: state.0,
    };
    let rest = crate::dlssfg::XEFG_INPUT_STATE;
    let (view, projection) = input.camera.map_or((IDENTITY, IDENTITY), |(v, p)| (flat(v), flat(p)));
    let constants = FrameConstants {
        view,
        projection,
        jitter: input.jitter,
        motion_scale: input.vectors_scale,
        reset_history: u32::from(input.reset || !r.enabled),
        frame_render_time: 0.0,
    };
    let raw = list.as_raw();
    // SAFETY: live XeSS FG context, open command list, and resources held until list retirement.
    let code = unsafe {
        let mut code = (api.tag_resource)(r.fg, raw, id, &make_tag(RES_DEPTH, &input.depth, input.vectors_size, rest));
        if code == SUCCESS {
            code = (api.tag_resource)(
                r.fg,
                raw,
                id,
                &make_tag(RES_MOTION_VECTOR, &input.vectors, input.vectors_size, rest),
            );
        }
        if code == SUCCESS {
            code = (api.tag_resource)(r.fg, raw, id, &make_tag(RES_HUDLESS_COLOR, hudless, size, hudless_state));
        }
        if code == SUCCESS {
            code = (api.tag_constants)(r.fg, id, &constants);
        }
        code
    };
    if code != SUCCESS {
        static SAID: AtomicBool = AtomicBool::new(false);
        if !SAID.swap(true, Relaxed) {
            tracing::warn!(code, "XeSS frame generation: frame tagging failed; presented as-is (said once)");
        }
        set_enabled(api, r, false);
        return Some([input.depth, input.vectors]);
    }
    r.tagged = true;
    COUNTS[TAGGED].fetch_add(1, Relaxed);
    set_enabled(api, r, true);
    Some([input.depth, input.vectors])
}

const TAGGED: usize = 0;
const NO_INPUTS: usize = 1;
const PRESENTS: usize = 2;
const WITH_GENERATED: usize = 3;
static COUNTS: [AtomicU64; 4] = [const { AtomicU64::new(0) }; 4];
static LAST_RESULT: AtomicI32 = AtomicI32::new(0);
static LAST_ENABLED: AtomicU32 = AtomicU32::new(0);

fn report() {
    static LAST: Mutex<Option<std::time::Instant>> = Mutex::new(None);
    let mut last = LAST.lock().unwrap_or_else(|e| e.into_inner());
    let now = std::time::Instant::now();
    match *last {
        Some(at) if now.duration_since(at) < std::time::Duration::from_secs(5) => return,
        None => {
            *last = Some(now);
            return;
        }
        _ => *last = Some(now),
    }
    let [tagged, no_inputs, presents, with_generated] = COUNTS.each_ref().map(|c| c.swap(0, Relaxed));
    tracing::info!(
        presents,
        tagged,
        no_upscaler_inputs = no_inputs,
        with_generated,
        last_result = LAST_RESULT.load(Relaxed),
        reported_enabled = LAST_ENABLED.load(Relaxed),
        "XeSS frame generation: status over the last 5 s"
    );
}

fn set_enabled(api: &Api, r: &mut Running, on: bool) {
    if r.enabled != on {
        // SAFETY: live context.
        unsafe { (api.set_enabled)(r.fg, u32::from(on)) };
        r.enabled = on;
        if !on {
            SHOWN_EACH.store(0, Relaxed);
        }
    }
}

/// Immediately before `Present`: submits XeLL markers and hands the present ID to XeSS FG.
pub(crate) fn before_present() {
    if !presents() {
        return;
    }
    let running = held();
    let (Some(r), Some(api)) = (running.as_ref(), api()) else { return };
    if !r.tagged {
        return;
    }
    // SAFETY: live contexts.
    unsafe {
        (api.xell_marker)(r.xell, r.id, XELL_RENDERSUBMIT_END);
        (api.set_present_id)(r.fg, r.id);
        (api.xell_marker)(r.xell, r.id, XELL_PRESENT_START);
    }
}

/// Immediately after `Present`: records XeLL end marker and counts generated frames.
pub(crate) fn after_present() {
    if !presents() {
        return;
    }
    let mut running = held();
    let (Some(r), Some(api)) = (running.as_mut(), api()) else { return };
    if !r.tagged {
        r.id = r.id.wrapping_add(1);
        COUNTS[PRESENTS].fetch_add(1, Relaxed);
        report();
        return;
    }
    let mut status = PresentStatus::default();
    // SAFETY: live contexts and out struct.
    unsafe {
        (api.xell_marker)(r.xell, r.id, XELL_PRESENT_END);
        (api.last_status)(r.fg, &mut status);
    }
    r.id = r.id.wrapping_add(1);
    COUNTS[PRESENTS].fetch_add(1, Relaxed);
    if status.frames_presented > 1 {
        COUNTS[WITH_GENERATED].fetch_add(1, Relaxed);
    }
    LAST_RESULT.store(status.frame_gen_result, Relaxed);
    LAST_ENABLED.store(status.is_frame_gen_enabled, Relaxed);
    report();
    if r.enabled && status.frame_gen_result < 0 {
        static SAID_FAIL: AtomicU64 = AtomicU64::new(0);
        let n = SAID_FAIL.fetch_add(1, Relaxed);
        if n < 4 || n.is_multiple_of(256) {
            tracing::warn!(
                result = status.frame_gen_result,
                count = n + 1,
                "XeSS frame generation: generating failed; paused for this frame"
            );
        }
        set_enabled(api, r, false);
        return;
    }
    if status.frames_presented > 1 {
        crate::overlay::perf::presented_besides(status.frames_presented - 1);
        if GENERATED.fetch_add(u64::from(status.frames_presented - 1), Relaxed) == 0 {
            tracing::info!(shown = status.frames_presented, "XeSS frame generation: generating");
        }
        SHOWN_EACH.store(status.frames_presented, Relaxed);
    }
}

static HUDLESS: Mutex<Option<(ID3D12Resource, u64, u32, i32)>> = Mutex::new(None);

/// Resting state of [`hudless_like`]'s cached texture between presents.
pub(crate) const HUDLESS_REST: D3D12_RESOURCE_STATES = D3D12_RESOURCE_STATES(0x40 | 0x80);

/// Returns a cached HUD-less texture matching `back`'s dimensions and format.
pub(crate) fn hudless_like(device: &ID3D12Device, back: &ID3D12Resource) -> Option<ID3D12Resource> {
    use windows::Win32::Graphics::Direct3D12::{
        D3D12_HEAP_FLAG_NONE, D3D12_HEAP_PROPERTIES, D3D12_HEAP_TYPE_DEFAULT,
        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET,
    };
    // SAFETY: live resource.
    let mut desc = unsafe { back.GetDesc() };
    let mut slot = HUDLESS.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((texture, ..)) = slot.as_ref().filter(|(_, w, h, f)| (*w, *h, *f) == (desc.Width, desc.Height, desc.Format.0)) {
        return Some(texture.clone());
    }
    desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    desc.Alignment = 0;
    let heap = D3D12_HEAP_PROPERTIES { Type: D3D12_HEAP_TYPE_DEFAULT, ..Default::default() };
    let mut made: Option<ID3D12Resource> = None;
    // SAFETY: plain texture creation.
    if let Err(e) = unsafe { device.CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc, HUDLESS_REST, None, &mut made) } {
        static SAID: AtomicBool = AtomicBool::new(false);
        if !SAID.swap(true, Relaxed) {
            tracing::warn!(error = %e, "XeSS frame generation: no HUD-less picture of the back buffer's size (said once)");
        }
        return None;
    }
    let made = made?;
    tracing::info!(
        width = desc.Width,
        height = desc.Height,
        format = desc.Format.0,
        "XeSS frame generation: HUD-less picture made at the back buffer's size"
    );
    *slot = Some((made.clone(), desc.Width, desc.Height, desc.Format.0));
    Some(made)
}

#[cfg(test)]
mod tests {
    use super::parse_multiplier;

    #[test]
    fn parses_valid_multipliers_only() {
        assert_eq!(parse_multiplier("2"), Some(2));
        assert_eq!(parse_multiplier("2x"), Some(2));
        assert_eq!(parse_multiplier("3X"), Some(3));
        assert_eq!(parse_multiplier(" 4x "), Some(4));
        assert_eq!(parse_multiplier("0"), None);
        assert_eq!(parse_multiplier("1"), None);
        assert_eq!(parse_multiplier("5x"), None);
        assert_eq!(parse_multiplier("off"), None);
    }
}
