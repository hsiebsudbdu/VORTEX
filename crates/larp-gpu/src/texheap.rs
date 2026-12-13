//! Host textures for the textures the title places, cut from heaps that
//! stay.
//!
//! A committed texture is an allocation of the graphics kernel's on
//! Microsoft's runtime, and the title places textures by the thousand a
//! second while it streams: a capture of a drive had 171,774 of them in
//! 150 s at 0.31 ms each on the title's render thread, 72% of the time of
//! its long frames. A texture placed in a heap that
//! is there already asks the kernel for nothing.
//!
//! The heaps and their pieces are D3D12 Memory Allocator's (`d3d12ma/`,
//! built by `build.rs`), behind the functions here: heaps of [`BLOCK`]
//! bytes in two pools of the layer's, by what they may hold
//! (`d3d12ma/shim.cpp` has why the pools are the layer's and their heaps of
//! one size), and a piece taken back when the host destroys the texture
//! placed in it (the piece is the texture's private data).
//!
//! Whether a heap may be made for a texture is the budget's word
//! (`crate::cardmem::may_grow`): while the card's use with one more heap is
//! at or under the target, it may; from there a texture takes free space of
//! the heaps there are, which `crate::mips` holds free by dropping kept
//! textures. A texture that finds no room there has a heap made all the
//! same, counted: it is one the title shows. A texture larger than a heap
//! has a heap of its own, counted.
//!
//! A texture that takes 128 KiB or less at the default 64 KiB is placed
//! on 4 KiB instead where the host allows it and it then takes less
//! (`d3d12ma/shim.cpp` `on_4k`): the title streams tens of thousands of
//! textures smaller than 64 KiB, and at the default each takes that. They
//! have heaps of their own, so that their coming and going leaves the
//! larger textures' heaps whole spaces.
//! Counted with the budget's line (`crate::cardmem`).
//!
//! The layer lets a texture go only once the submissions that name
//! it have finished, so a piece is not taken again while the card may use
//! it. A piece holds what the texture before it held: the levels a
//! placement shows are uploaded before they are read
//! (`crate::texevents`).

use std::ffi::c_void;
use std::sync::OnceLock;

use windows::Win32::Graphics::Direct3D12::{
    D3D12_BARRIER_LAYOUT_UNDEFINED, D3D12_RANGE, D3D12_RESOURCE_DESC, D3D12_RESOURCE_DESC1,
    D3D12_RESOURCE_DIMENSION_BUFFER, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, D3D12_RESOURCE_FLAG_NONE,
    D3D12_RESOURCE_STATE_COMMON, D3D12_RESOURCE_STATES, D3D12_TEXTURE_LAYOUT_ROW_MAJOR, ID3D12Device,
    ID3D12Device10, ID3D12Heap, ID3D12Resource,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_SAMPLE_DESC;
use windows::Win32::Graphics::Dxgi::{CreateDXGIFactory2, DXGI_CREATE_FACTORY_FLAGS, IDXGIAdapter, IDXGIFactory4};
use windows::core::{GUID, HRESULT, IUnknown, Interface};

unsafe extern "C" {
    fn larp_d3d12ma_create(device: *mut c_void, adapter: *mut c_void, block: u64, heaps: *mut *mut c_void) -> HRESULT;
    fn larp_d3d12ma_texture(
        heaps: *mut c_void,
        device: *mut c_void,
        desc: *const D3D12_RESOURCE_DESC,
        state: i32,
        grow: i32,
        texture: *mut *mut c_void,
        bytes: *mut u64,
        how: *mut u32,
        saved: *mut u64,
    ) -> HRESULT;
    fn larp_d3d12ma_bytes(heaps: *mut c_void, all: *mut u64, taken: *mut u64);
    fn larp_d3d12ma_blocks(heaps: *mut c_void, count: *mut u64, bytes: *mut u64);
    fn larp_d3d12ma_gpu_upload_create(
        device: *mut c_void,
        adapter: *mut c_void,
        block: u64,
        residency_priority: u32,
        out_pool: *mut *mut c_void,
    ) -> HRESULT;
    fn larp_d3d12ma_gpu_upload_alloc(
        pool: *mut c_void,
        size: u64,
        align: u64,
        out_heap: *mut *mut c_void,
        out_offset: *mut u64,
        out_piece: *mut *mut c_void,
    ) -> HRESULT;
    fn larp_d3d12ma_gpu_upload_bytes(pool: *mut c_void, all: *mut u64, taken: *mut u64);
    #[cfg(test)]
    fn larp_d3d12ma_gpu_upload_destroy(pool: *mut c_void);
}

/// The size of a heap of the pools': textures of up to this are cut from
/// such heaps (the allocator's own default size for its heaps).
pub(crate) const BLOCK: u64 = 64 << 20;

/// The allocator and its pools (the shim's `Heaps`), kept for the run.
struct Allocator(*mut c_void);
// SAFETY: D3D12 Memory Allocator's allocator is made for use from any
// thread (its own locks).
unsafe impl Send for Allocator {}
// SAFETY: as above.
unsafe impl Sync for Allocator {}

static ALLOCATOR: OnceLock<Option<Allocator>> = OnceLock::new();

fn allocator(host: &crate::host::Host) -> Option<&'static Allocator> {
    ALLOCATOR
        .get_or_init(|| {
            // SAFETY: plain queries and object creation; the allocator
            // holds the device and the adapter it is given.
            let made = unsafe {
                (|| -> windows::core::Result<Allocator> {
                    let adapter: IDXGIAdapter = CreateDXGIFactory2::<IDXGIFactory4>(DXGI_CREATE_FACTORY_FLAGS(0))?
                        .EnumAdapterByLuid(host.device.GetAdapterLuid())?;
                    let mut allocator = std::ptr::null_mut();
                    larp_d3d12ma_create(host.device.as_raw(), adapter.as_raw(), BLOCK, &mut allocator).ok()?;
                    Ok(Allocator(allocator))
                })()
            };
            match made {
                Ok(allocator) => {
                    tracing::info!(
                        "placed textures: host textures cut from D3D12 Memory Allocator's heaps of {} MB in the \
                         layer's pools, a heap made while the card's budget allows",
                        BLOCK >> 20
                    );
                    Some(allocator)
                }
                Err(e) => {
                    tracing::error!(error = %e, "placed textures: no allocator for their host textures: none is made");
                    None
                }
            }
        })
        .as_ref()
}

/// A host texture of `desc` (the host's layout) in `state`, placed in a
/// piece of a heap of the allocator's (module comment: whether one may be
/// made for it). `None`, said once, if the allocator or the host refuses
/// it.
#[track_caller]
pub(crate) fn texture(
    host: &crate::host::Host,
    desc: *const D3D12_RESOURCE_DESC,
    state: D3D12_RESOURCE_STATES,
) -> Option<(ID3D12Resource, u64)> {
    let allocator = allocator(host)?;
    let mut texture = std::ptr::null_mut();
    let (mut bytes, mut how, mut saved) = (0u64, 0u32, 0u64);
    let grow = crate::cardmem::may_grow(BLOCK);
    // SAFETY: the allocator and the device are live; `desc` is a whole
    // description the caller holds; the out pointers are ours.
    let made = unsafe {
        larp_d3d12ma_texture(
            allocator.0,
            host.device.as_raw(),
            desc,
            state.0,
            grow.into(),
            &mut texture,
            &mut bytes,
            &mut how,
            &mut saved,
        )
    };
    if made.is_err() || texture.is_null() {
        static SAID: std::sync::Once = std::sync::Once::new();
        SAID.call_once(|| {
            tracing::error!(
                error = %windows::core::Error::from(made),
                bytes,
                "placed textures: a host texture could not be placed in a heap: none is made (said once)"
            );
        });
        return None;
    }
    match how & 3 {
        1 => crate::cardmem::add(crate::cardmem::PAST_TARGET, 1),
        2 => crate::cardmem::add(crate::cardmem::OWN_HEAP, 1),
        _ => {}
    }
    crate::cardmem::add(crate::cardmem::PLACED, 1);
    if how & 4 != 0 {
        crate::cardmem::add(crate::cardmem::PLACED_SMALL, 1);
        crate::cardmem::add(crate::cardmem::PLACED_SMALL_SAVED, saved);
    }
    crate::made::at("texture placed in a heap", bytes);
    // SAFETY: a reference the call gave us.
    Some((unsafe { ID3D12Resource::from_raw(texture) }, bytes))
}

/// The bytes of the heaps on the card and, of them, those in pieces taken
/// (the allocator's own counts); `None` before the first texture. A piece
/// given back is free space of its heap, for the next texture: the heap
/// itself goes back to the system only when it is empty, so letting
/// textures go lowers the second figure and, as a rule, not the card's
/// memory in use.
pub(crate) fn bytes() -> Option<[u64; 2]> {
    let allocator = ALLOCATOR.get()?.as_ref()?;
    let (mut heaps, mut taken) = (0u64, 0u64);
    // SAFETY: the allocator is live for the run; the out pointers are ours.
    unsafe { larp_d3d12ma_bytes(allocator.0, &mut heaps, &mut taken) };
    Some([heaps, taken])
}

/// The pools' heaps, their count and bytes, and the bytes of all the
/// allocator's heaps (the rest are heaps of one texture); `None` before
/// the first texture. A pass over the heaps: for a line, not a frame.
pub(crate) fn blocks() -> Option<[u64; 3]> {
    let allocator = ALLOCATOR.get()?.as_ref()?;
    let (mut count, mut pooled, mut all, mut taken) = (0u64, 0u64, 0u64, 0u64);
    // SAFETY: the allocator is live for the run; the out pointers are ours.
    unsafe {
        larp_d3d12ma_blocks(allocator.0, &mut count, &mut pooled);
        larp_d3d12ma_bytes(allocator.0, &mut all, &mut taken);
    }
    Some([count, pooled, all])
}

/// Block size of the isolated `D3D12_HEAP_TYPE_GPU_UPLOAD` buffer pool (16 MiB = 256 × 64 KiB slots).
const GPU_UPLOAD_BLOCK: u64 = 16 << 20;
/// Largest buffer sub-allocated from the `GPU_UPLOAD` pool; larger buffers fall back to committed.
const GPU_UPLOAD_MAX: u64 = 4 << 20;
/// Placement alignment for D3D12 buffers (`D3D12_DEFAULT_RESOURCE_PLACEMENT_ALIGNMENT`).
const GPU_UPLOAD_ALIGN: u64 = 64 << 10;
/// Private-data GUID attaching a `D3D12MA::Allocation` to its placed `GPU_UPLOAD` buffer.
const GPU_UPLOAD_PIECE_KEY: GUID = GUID::from_u128(0x9d7a_4b31_6c8e_45f2_b1a9_0c3e_71d4_2f88);

struct GpuUploadPool(*mut c_void);
// SAFETY: D3D12 Memory Allocator's allocator and pool synchronize internally across threads.
unsafe impl Send for GpuUploadPool {}
// SAFETY: as above.
unsafe impl Sync for GpuUploadPool {}

static GPU_UPLOAD_POOL: OnceLock<Option<GpuUploadPool>> = OnceLock::new();

fn gpu_upload_pool_for(host: &crate::host::Host) -> Option<&'static GpuUploadPool> {
    if !crate::perf_flags::gpu_upload_pool() || !host.gpu_upload_supported() {
        return None;
    }
    GPU_UPLOAD_POOL
        .get_or_init(|| {
            let residency_priority = if crate::residency::enabled() {
                crate::residency::Priority::Elevated.raw().0 as u32
            } else {
                0
            };
            // SAFETY: plain adapter query and D3D12MA pool creation on the live host device.
            let made = unsafe {
                (|| -> windows::core::Result<GpuUploadPool> {
                    let adapter: IDXGIAdapter = CreateDXGIFactory2::<IDXGIFactory4>(DXGI_CREATE_FACTORY_FLAGS(0))?
                        .EnumAdapterByLuid(host.device.GetAdapterLuid())?;
                    let mut pool = std::ptr::null_mut();
                    larp_d3d12ma_gpu_upload_create(
                        host.device.as_raw(),
                        adapter.as_raw(),
                        GPU_UPLOAD_BLOCK,
                        residency_priority,
                        &mut pool,
                    )
                    .ok()?;
                    Ok(GpuUploadPool(pool))
                })()
            };
            match made {
                Ok(pool) => {
                    tracing::info!(
                        block_mb = GPU_UPLOAD_BLOCK >> 20,
                        max_mb = GPU_UPLOAD_MAX >> 20,
                        "GPU_UPLOAD pool: small ReBAR buffers sub-allocated in D3D12MA TLSF heaps (LARP_GPU_UPLOAD_POOL=0 to disable)"
                    );
                    Some(pool)
                }
                Err(error) => {
                    tracing::warn!(%error, "GPU_UPLOAD pool: unavailable; small ReBAR buffers will be committed individually");
                    None
                }
            }
        })
        .as_ref()
}

fn gpu_upload_buffer_in(
    pool: *mut c_void,
    device: &ID3D12Device,
    size: u64,
    uav: bool,
    enhanced: bool,
) -> Option<(ID3D12Resource, *mut u8)> {
    if size == 0 || size > GPU_UPLOAD_MAX {
        return None;
    }
    let aligned = size.checked_next_multiple_of(GPU_UPLOAD_ALIGN)?;
    if aligned > GPU_UPLOAD_MAX {
        return None;
    }
    let mut raw_heap = std::ptr::null_mut();
    let mut offset = 0u64;
    let mut raw_piece = std::ptr::null_mut();
    // SAFETY: `pool` is live; out pointers are ours.
    let allocated = unsafe {
        larp_d3d12ma_gpu_upload_alloc(
            pool,
            aligned,
            GPU_UPLOAD_ALIGN,
            &mut raw_heap,
            &mut offset,
            &mut raw_piece,
        )
    };
    if allocated.is_err() || raw_heap.is_null() || raw_piece.is_null() {
        return None;
    }
    // SAFETY: `larp_d3d12ma_gpu_upload_alloc` hands over one owned reference to each COM object.
    let heap = unsafe { ID3D12Heap::from_raw(raw_heap) };
    let piece = unsafe { IUnknown::from_raw(raw_piece) };

    let flags = if uav {
        D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS
    } else {
        D3D12_RESOURCE_FLAG_NONE
    };
    let mut buffer: Option<ID3D12Resource> = None;
    // SAFETY: `heap` is live and `[offset .. offset + aligned)` is exclusively owned by `piece`.
    let placed = unsafe {
        if enhanced {
            let device10 = device.cast::<ID3D12Device10>().ok()?;
            let desc1 = D3D12_RESOURCE_DESC1 {
                Dimension: D3D12_RESOURCE_DIMENSION_BUFFER,
                Width: aligned,
                Height: 1,
                DepthOrArraySize: 1,
                MipLevels: 1,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
                Flags: flags,
                ..Default::default()
            };
            device10.CreatePlacedResource2(
                &heap,
                offset,
                &desc1,
                D3D12_BARRIER_LAYOUT_UNDEFINED,
                None,
                None,
                &mut buffer,
            )
        } else {
            let desc = D3D12_RESOURCE_DESC {
                Dimension: D3D12_RESOURCE_DIMENSION_BUFFER,
                Width: aligned,
                Height: 1,
                DepthOrArraySize: 1,
                MipLevels: 1,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
                Flags: flags,
                ..Default::default()
            };
            device.CreatePlacedResource(
                &heap,
                offset,
                &desc,
                D3D12_RESOURCE_STATE_COMMON,
                None,
                &mut buffer,
            )
        }
    };
    if let Err(error) = placed {
        static SAID: std::sync::Once = std::sync::Once::new();
        SAID.call_once(|| {
            tracing::warn!(%error, aligned, enhanced, "GPU_UPLOAD pool: CreatePlacedResource failed; falling back to committed (said once)");
        });
        return None;
    }
    let buffer = buffer?;
    // SAFETY: live resource and COM interface; the TLSF slot is released only when the host
    // destroys `buffer` (after all Shadow, descriptor-slot, and GPU-flight references drop).
    if let Err(error) = unsafe { buffer.SetPrivateDataInterface(&GPU_UPLOAD_PIECE_KEY, &piece) } {
        static SAID: std::sync::Once = std::sync::Once::new();
        SAID.call_once(|| {
            tracing::warn!(%error, "GPU_UPLOAD pool: SetPrivateDataInterface failed; falling back to committed (said once)");
        });
        return None;
    }
    drop(piece);
    drop(heap);

    let mut data = std::ptr::null_mut();
    let write_only = D3D12_RANGE { Begin: 0, End: 0 };
    // SAFETY: `buffer` is a live placed resource in a `GPU_UPLOAD` heap.
    if let Err(error) = unsafe { buffer.Map(0, Some(&write_only), Some(&mut data)) } {
        static SAID: std::sync::Once = std::sync::Once::new();
        SAID.call_once(|| {
            tracing::warn!(%error, aligned, "GPU_UPLOAD pool: Map failed; falling back to committed (said once)");
        });
        return None;
    }
    if data.is_null() {
        return None;
    }
    // Recycled TLSF slices may hold bytes from prior buffers; zero the slice over ReBAR (~3 us per
    // 64 KiB vs ~650 us for a committed WDDM paging-queue stall) to match committed-buffer zeroing.
    // SAFETY: `data` points to `aligned` writable bytes mapped for `buffer`.
    unsafe {
        std::ptr::write_bytes(data.cast::<u8>(), 0, aligned as usize);
        #[cfg(target_arch = "x86_64")]
        std::arch::x86_64::_mm_sfence();
    }
    crate::made::at("card buffer (pooled GPU_UPLOAD)", aligned);
    Some((buffer, data.cast()))
}

/// Allocates a persistently CPU-mapped `D3D12_HEAP_TYPE_GPU_UPLOAD` buffer of `size` bytes
/// (up to 4 MiB) from the isolated D3D12MA TLSF pool, avoiding per-buffer WDDM
/// `CreateCommittedResource` / `MakeResident` / `MapGpuVA` / `SetResidencyPriority` kernel stalls
/// and AMD's 256 KiB committed-allocation padding bloat. Returns `None` for sizes > 4 MiB or when
/// disabled/unavailable so callers fall back seamlessly to committed buffers.
pub(crate) fn gpu_upload_buffer(
    host: &crate::host::Host,
    size: u64,
    uav: bool,
    enhanced: bool,
) -> Option<(ID3D12Resource, *mut u8)> {
    let pool = gpu_upload_pool_for(host)?;
    gpu_upload_buffer_in(pool.0, &host.device, size, uav, enhanced)
}

/// `[heaps_bytes, taken_bytes]` of the isolated `GPU_UPLOAD` buffer pool (`None` before first use).
pub(crate) fn gpu_upload_bytes() -> Option<[u64; 2]> {
    let pool = GPU_UPLOAD_POOL.get()?.as_ref()?;
    let (mut heaps, mut taken) = (0u64, 0u64);
    // SAFETY: `pool` is live for the run; out pointers are ours.
    unsafe { larp_d3d12ma_gpu_upload_bytes(pool.0, &mut heaps, &mut taken) };
    Some([heaps, taken])
}

#[cfg(test)]
mod gpu_upload_pool_tests {
    use super::*;
    use std::sync::Arc;
    use std::time::Instant;
    use windows::Win32::Graphics::Direct3D::D3D_FEATURE_LEVEL_12_0;
    use windows::Win32::Graphics::Direct3D12::{
        D3D12_FEATURE_D3D12_OPTIONS16, D3D12_FEATURE_DATA_D3D12_OPTIONS16, D3D12_HEAP_FLAG_NONE,
        D3D12_HEAP_PROPERTIES, D3D12_HEAP_TYPE_GPU_UPLOAD, D3D12CreateDevice, D3D12GetDebugInterface,
        ID3D12Debug, ID3D12InfoQueue,
    };

    struct OwnedPool(*mut c_void);
    unsafe impl Send for OwnedPool {}
    unsafe impl Sync for OwnedPool {}
    impl Drop for OwnedPool {
        fn drop(&mut self) {
            // SAFETY: created by `larp_d3d12ma_gpu_upload_create`, freed once after all buffers drop.
            unsafe { larp_d3d12ma_gpu_upload_destroy(self.0) };
        }
    }

    #[test]
    #[ignore = "requires a real D3D12 GPU_UPLOAD (ReBAR) adapter"]
    fn gpu_upload_pool_reuses_slots_concurrently_with_zero_debug_layer_errors() {
        // Enable D3D12 Debug Layer when installed on the host.
        let mut debug: Option<ID3D12Debug> = None;
        if unsafe { D3D12GetDebugInterface(&mut debug) }.is_ok()
            && let Some(debug) = debug
        {
            unsafe { debug.EnableDebugLayer() };
        }

        let factory: IDXGIFactory4 =
            unsafe { CreateDXGIFactory2(DXGI_CREATE_FACTORY_FLAGS(0)) }.expect("CreateDXGIFactory2");
        let adapter: IDXGIAdapter = unsafe { factory.EnumAdapters(0) }.expect("EnumAdapters(0)");
        let mut device: Option<ID3D12Device> = None;
        unsafe { D3D12CreateDevice(&adapter, D3D_FEATURE_LEVEL_12_0, &mut device) }.expect("D3D12CreateDevice");
        let device = device.expect("device");

        let mut opts16 = D3D12_FEATURE_DATA_D3D12_OPTIONS16::default();
        unsafe {
            device
                .CheckFeatureSupport(
                    D3D12_FEATURE_D3D12_OPTIONS16,
                    (&raw mut opts16).cast(),
                    size_of_val(&opts16) as u32,
                )
                .expect("CheckFeatureSupport(OPTIONS16)");
        }
        assert!(opts16.GPUUploadHeapSupported.as_bool(), "test adapter lacks GPU_UPLOAD");

        let info_queue = device.cast::<ID3D12InfoQueue>().ok();
        if let Some(iq) = &info_queue {
            unsafe { iq.ClearStoredMessages() };
        }

        let mut raw_pool = std::ptr::null_mut();
        unsafe {
            larp_d3d12ma_gpu_upload_create(
                device.as_raw(),
                adapter.as_raw(),
                GPU_UPLOAD_BLOCK,
                crate::residency::Priority::Elevated.raw().0 as u32,
                &mut raw_pool,
            )
            .ok()
            .expect("larp_d3d12ma_gpu_upload_create");
        }
        let pool = Arc::new(OwnedPool(raw_pool));

        // 1. Verify legacy COMMON (`enhanced = false`) + Device10 UNDEFINED (`enhanced = true`)
        //    coexist in the same GPU_UPLOAD pool and refuse > GPU_UPLOAD_MAX cleanly.
        assert!(gpu_upload_buffer_in(pool.0, &device, 0, true, false).is_none());
        assert!(gpu_upload_buffer_in(pool.0, &device, GPU_UPLOAD_MAX + 65536, true, false).is_none());
        let (b_legacy, p_legacy) =
            gpu_upload_buffer_in(pool.0, &device, 65536, true, false).expect("legacy COMMON");
        let (b_enh, p_enh) =
            gpu_upload_buffer_in(pool.0, &device, 131072, true, true).expect("Device10 UNDEFINED");
        assert_ne!(p_legacy, p_enh);
        assert_ne!(unsafe { b_legacy.GetGPUVirtualAddress() }, unsafe { b_enh.GetGPUVirtualAddress() });
        unsafe {
            std::ptr::write_bytes(p_legacy, 0xA5, 65536);
            std::ptr::write_bytes(p_enh, 0x5A, 131072);
        }
        drop((b_legacy, b_enh));

        // 2. Concurrent 6-thread stress: 1,800 alloc/write/drop cycles (300/thread) must reuse
        //    the single 16 MiB block cleanly without creating extra heaps.
        let t_pool = Instant::now();
        let handles: Vec<_> = (0..6)
            .map(|tid| {
                let pool = Arc::clone(&pool);
                let device = device.clone();
                std::thread::spawn(move || {
                    let sizes = [65536u64, 65536, 131072, 262144, 65536, 524288];
                    for i in 0..300usize {
                        let sz = sizes[(tid + i) % sizes.len()];
                        let enhanced = (i & 3) == 0;
                        let (buf, ptr) = gpu_upload_buffer_in(pool.0, &device, sz, true, enhanced)
                            .expect("pooled GPU_UPLOAD alloc");
                        // Verify clean non-null pointer & writable range.
                        unsafe {
                            std::ptr::write_volatile(ptr, (tid as u8).wrapping_add(i as u8));
                            std::ptr::write_volatile(ptr.add(sz as usize - 1), 0xFF);
                        }
                        drop(buf);
                    }
                })
            })
            .collect();
        for h in handles {
            h.join().unwrap();
        }
        let pool_elapsed = t_pool.elapsed();

        let (mut heaps_after, mut taken_after) = (0u64, 0u64);
        unsafe { larp_d3d12ma_gpu_upload_bytes(pool.0, &mut heaps_after, &mut taken_after) };
        assert_eq!(taken_after, 0, "all pooled buffers dropped -> 0 bytes taken");
        assert_eq!(heaps_after, GPU_UPLOAD_BLOCK, "1,800 allocs reused a single 16 MiB heap");

        // 3. Compare single-thread 64 KiB pooled vs unpooled CreateCommittedResource(GPU_UPLOAD).
        let t_p64 = Instant::now();
        for _ in 0..200 {
            let (buf, _) = gpu_upload_buffer_in(pool.0, &device, 65536, true, false).unwrap();
            drop(buf);
        }
        let us_pooled = t_p64.elapsed().as_secs_f64() * 1e6 / 200.0;

        let heap_props = D3D12_HEAP_PROPERTIES { Type: D3D12_HEAP_TYPE_GPU_UPLOAD, ..Default::default() };
        let desc = D3D12_RESOURCE_DESC {
            Dimension: D3D12_RESOURCE_DIMENSION_BUFFER,
            Width: 65536,
            Height: 1,
            DepthOrArraySize: 1,
            MipLevels: 1,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
            Flags: D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS,
            ..Default::default()
        };
        let t_c64 = Instant::now();
        for _ in 0..200 {
            let mut b: Option<ID3D12Resource> = None;
            let mut p = std::ptr::null_mut();
            let wo = D3D12_RANGE { Begin: 0, End: 0 };
            unsafe {
                device
                    .CreateCommittedResource(
                        &heap_props,
                        D3D12_HEAP_FLAG_NONE,
                        &desc,
                        D3D12_RESOURCE_STATE_COMMON,
                        None,
                        &mut b,
                    )
                    .unwrap();
                let b = b.unwrap();
                b.Map(0, Some(&wo), Some(&mut p)).unwrap();
                crate::residency::set_resource(&device, &b, crate::residency::Priority::Elevated);
                drop(b);
            }
        }
        let us_committed = t_c64.elapsed().as_secs_f64() * 1e6 / 200.0;
        println!(
            "GPU_UPLOAD 64 KiB: pooled={us_pooled:.1} us vs committed={us_committed:.1} us ({:.1}x faster); 6T x 300 mixed={pool_elapsed:?}",
            us_committed / us_pooled
        );

        if let Some(iq) = &info_queue {
            let n = unsafe { iq.GetNumStoredMessages() };
            let mut errs = 0u64;
            for i in 0..n {
                let mut len = 0usize;
                let _ = unsafe { iq.GetMessage(i, None, &mut len) };
                if len > 0 {
                    let mut buf = vec![0u8; len];
                    let ptr = buf.as_mut_ptr().cast::<windows::Win32::Graphics::Direct3D12::D3D12_MESSAGE>();
                    if unsafe { iq.GetMessage(i, Some(ptr), &mut len) }.is_ok() {
                        let msg = unsafe { &*ptr };
                        if msg.Severity.0 <= 2 {
                            let text = unsafe { std::ffi::CStr::from_ptr(msg.pDescription.cast()) }.to_string_lossy();
                            eprintln!("D3D12 Debug [sev={} id={}]: {text}", msg.Severity.0, msg.ID.0);
                            errs += 1;
                        }
                    }
                }
            }
            assert_eq!(errs, 0, "D3D12 Debug Layer reported {errs} warnings/errors");
        }
        drop(pool);
    }
}

#[cfg(test)]
mod search_tests {
    //! The allocator's search of one heap (`BlockMetadata_TLSF::
    //! CreateAllocationRequest`), on virtual blocks: no device.
    use std::ffi::c_void;
    use std::time::{Duration, Instant};

    unsafe extern "C" {
        fn larp_d3d12ma_test_heap(pieces: u32, piece: u64) -> *mut c_void;
        fn larp_d3d12ma_test_ask(heap: *mut c_void, bytes: u64, align: u64, rounds: u32) -> u32;
        fn larp_d3d12ma_test_heap_of(sizes: *const u64, count: u32, holes: u32) -> *mut c_void;
        fn larp_d3d12ma_test_place(heap: *mut c_void, bytes: u64, align: u64, flags: u32) -> u64;
        fn larp_d3d12ma_test_heap_free(heap: *mut c_void);
    }

    /// `ALLOCATION_FLAG_STRATEGY_MIN_MEMORY` and `_MIN_TIME`.
    const MIN_MEMORY: u32 = 0x0001_0000;
    const MIN_TIME: u32 = 0x0002_0000;

    const PIECE: u64 = 64 << 10;

    /// A heap of `pieces` 64 KiB pieces with every other one free.
    struct Fragmented(*mut c_void);

    impl Fragmented {
        fn new(pieces: u32) -> Self {
            // SAFETY: a plain function of the shim's; no device is used.
            let heap = unsafe { larp_d3d12ma_test_heap(pieces, PIECE) };
            assert!(!heap.is_null());
            Self(heap)
        }

        /// How many of `rounds` requests for `bytes` the heap refuses.
        fn refused(&self, bytes: u64, rounds: u32) -> u32 {
            // SAFETY: the heap is live until drop.
            unsafe { larp_d3d12ma_test_ask(self.0, bytes, PIECE, rounds) }
        }

        /// What one refusal of two pieces' bytes takes: the least of
        /// several timed runs.
        fn refusal(&self, rounds: u32) -> Duration {
            let run = || {
                let from = Instant::now();
                assert_eq!(self.refused(2 * PIECE, rounds), rounds);
                from.elapsed() / rounds
            };
            (0..7).map(|_| run()).min().unwrap()
        }
    }

    impl Drop for Fragmented {
        fn drop(&mut self) {
            // SAFETY: made by `new`, freed once.
            unsafe { larp_d3d12ma_test_heap_free(self.0) }
        }
    }

    #[test]
    fn a_fragmented_heap_places_what_fits_and_refuses_what_does_not() {
        let heap = Fragmented::new(1024);
        assert_eq!(heap.refused(PIECE / 4, 64), 0);
        assert_eq!(heap.refused(PIECE, 64), 0);
        assert_eq!(heap.refused(PIECE + 1, 64), 64);
        assert_eq!(heap.refused(2 * PIECE, 64), 64);
        assert_eq!(heap.refused(PIECE, 64), 0, "a refusal leaves the heap as it was");
    }

    /// The search still goes on to the lists of larger pieces when the
    /// first one it finds does not fit: a 96 KiB hole at 64 KiB cannot
    /// hold 64 KiB on 256 KiB, the 128 KiB hole at 256 KiB can, and it is
    /// in a later list.
    #[test]
    fn a_piece_in_a_later_list_is_found_when_the_first_fails_alignment() {
        const K: u64 = 1 << 10;
        let sizes = [64 * K, 96 * K, 96 * K, 128 * K, 128 * K];
        // SAFETY: plain functions of the shim's; no device is used.
        let raw = unsafe { larp_d3d12ma_test_heap_of(sizes.as_ptr(), 5, 0b01010) };
        assert!(!raw.is_null());
        let heap = Fragmented(raw);
        // SAFETY: the heap is live until drop.
        let place = |bytes, align, flags| unsafe { larp_d3d12ma_test_place(heap.0, bytes, align, flags) };
        assert_eq!(place(96 * K, 1, MIN_MEMORY), 64 * K, "the first hole is where the test means it to be");
        assert_eq!(place(128 * K, 1, MIN_MEMORY), 256 * K, "and the second");
        for (flags, name) in [(0, "default"), (MIN_TIME, "MIN_TIME"), (MIN_MEMORY, "MIN_MEMORY")] {
            assert_eq!(place(64 * K, 256 * K, flags), 256 * K, "{name}");
        }
        assert_eq!(place(64 * K, 512 * K, 0), u64::MAX, "no hole starts on 512 KiB");
    }

    /// The search gives the same answers as the released file's, so
    /// only its cost can be told apart: it must not walk every free
    /// piece of a heap to refuse. The assertion is on the ratio of two
    /// times measured here, each the least of seven runs: about 1 now,
    /// about 300 with the released file (113 us against 0.36 us).
    #[test]
    fn a_refusal_does_not_walk_the_free_pieces() {
        let (few, many) = (Fragmented::new(16), Fragmented::new(64 << 10));
        let (few, many) = (few.refusal(20_000), many.refusal(200));
        println!("a refusal by a heap of 8 free pieces {few:?}, of 32,768 free pieces {many:?}");
        assert!(many < few * 32, "8 free pieces {few:?}, 32,768 free pieces {many:?}");
    }
}
