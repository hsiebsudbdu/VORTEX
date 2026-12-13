# VORTEX Changelog

## v1.0.0 — Initial Standalone Release (2026-12-13)

### Runtime & GPU Performance Engineering
- **D3D12MA `GPU_UPLOAD` TLSF Buffer Pool (`LARP_GPU_UPLOAD_POOL=1`):** Pools sub-4 MiB ReBAR `GPU_UPLOAD` buffers inside a 16 MiB elevated-residency TLSF heap with automatic COM-release recycling, eliminating per-frame `CreateCommittedResource` / `MakeResident` / `MapGpuVA` stalls and hidden driver alignment bloat.
- **SRV DCC / HTILE Metadata Preservation (`LARP_PRESERVE_SRV_DCC=1`):** Preserves compressed `SHADER_RESOURCE` layouts across RT/UAV/DSV->SRV barriers with plane-0-only multi-plane depth-stencil safety (`D32S8`/`D24S8`), `SyncAfter = SYNC_ALL` return barriers, and cross-queue bracket tracking.
- **Hardware-Adaptive Thread Scheduler & Memory Pager:**
  - Automatically adapts worker job priority (`NORMAL` on `<=12` logical threads to prevent `dstorage`/streaming starvation; `ABOVE_NORMAL` on `>12` threads) and lifts `IDLE`/`LOWEST` feeders to `BELOW_NORMAL` (`LARP_IDLE_FLOOR_PRIO=-1`).
  - Automatically scales warm streaming arena retention (`64 / 256 / 512 MiB`) and mip upload pool (`48 / 96 / 128 MiB`) based on system RAM (`GlobalMemoryStatusEx`).
  - Improved warm-first Buddy page allocator with coalesced batch eviction hysteresis (`32 MiB`) and `512 B × 4,096` ReBAR stripe locks.
- **Off-Lock `OwnedSlab` & O(1) TexHeap Fast-Refuse:** Moves `ID3D12Device::CreateHeap` and heap releases off `SLABS` lock; initializes D3D12MA free-list sentinels to `m_ListsCount`.
- **Microsecond Hybrid Even Frame Pacer (`LARP_EVEN_PACING=1`):** High-resolution waitable timer + sub-millisecond spin tail for steady 30/40/60 FPS pacing, auto-bypassed while XeSS Frame Generation is active.
- **Audio & DSP Reliability:** `HIGHEST` priority audio workers + x86-64 MXCSR FTZ/DAZ (`0x8040`) denormal protection.
- **Frame Generation:** Universal Intel XeSS 3.x SwapChain FG support (`UI_MODE_BACKBUFFER_HUDLESS`, zero overhead when disabled) alongside AMD FSR, NVIDIA DLSS, and enhanced MVFG.
- **Opt-In VRR/FreeSync Downscale Override (`LARP_TEARING=1`) & Triple Buffering (`LARP_SWAPCHAIN_BUFFERS=3`).**

### VORTEX UI & Launcher
- **Unified Crimson Studio Palette:** High-contrast matte carbon surfaces (`#0D0C0E` / `#151317`) with crisp rose-crimson accent (`#F43F5E`) shared seamlessly across:
  - Frameless 2-pane WPF Launcher (`VORTEX-Launcher.ps1`)
  - In-game `F10` Settings Menu (Classic and Modern views)
  - In-game `F9` Performance Overlay (Mini painted strip and Full telemetry panel)
- **Hardware-Adaptive WPF Launcher & CLI Runner:**
  - Exact 64-bit VRAM detection (`qwMemorySize`), GPU vendor/architecture classification (`AMD-RDNA2`, `AMD-RDNA34`, `NVIDIA-RTX`, `Intel-Arc`, `Safe-8GB`), live hardware telemetry bar, optional SDK drop-in status indicators, and dry-run plan preview.
- **Portable Release Binary:** Compiled for universal `x86_64-pc-windows-msvc` compatibility across all Intel and AMD x86-64 processors (with runtime CPUID AVX2/AVX-512 dispatch inside codecs/hashing).
