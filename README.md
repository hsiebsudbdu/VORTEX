# VORTEX

[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-F43F5E.svg)](LICENSE)
[![Platform: Windows 10/11 x64](https://img.shields.io/badge/platform-Windows%2010%2F11%20x64-1D1A20.svg)](#requirements)
[![Graphics: Native Direct3D 12](https://img.shields.io/badge/graphics-Direct3D%2012-2E141C.svg)](#architecture-highlights)

**VORTEX** is a hardware-adaptive, open-source Xbox Series (Scarlett / D3D12.X) compatibility runtime for Windows 10/11, derived from [LarpCity (`larp`)](https://github.com/larpcity/larp) and [VIctory](https://github.com/Marvisak/VIctory) under **GPL-3.0-or-later**.

> **Legal Notice:** This repository and its release packages contain **zero game files, proprietary assets, copyrighted media, or third-party proprietary SDK binaries**. You must supply your own legally obtained Xbox Series executable and data files. VORTEX is an independent open-source compatibility runtime and is not affiliated with or endorsed by any hardware vendor, platform holder, or software publisher.

---

## Visual Preview (Crimson Studio UI)

<p align="center">
  <img src="docs/media/vortex-crimson-launch.png" alt="VORTEX Crimson Launcher" width="820"/>
</p>

| In-Game Settings (`F10` Modern) | In-Game Settings (`F10` Classic) |
|---|---|
| ![F10 Modern](docs/media/f10-modern.png) | ![F10 Classic](docs/media/f10-classic.png) |

| Performance Telemetry (`F9` Full) | Performance Bar (`F9` Mini) |
|---|---|
| ![F9 Full](docs/media/f9-full.png) | ![F9 Mini](docs/media/f9-mini.png) |

---

## Key Features

### 1. Hardware-Adaptive Auto-Profiler (AMD / NVIDIA / Intel)
VORTEX automatically inspects your exact 64-bit GPU VRAM (`qwMemorySize`), GPU architecture, system RAM, logical CPU count, and display mode at launch, tuning runtime budgets without leaking vendor-specific flags across GPUs:

| Detected Hardware Class | Auto-Tuned Runtime Behavior |
|---|---|
| **AMD RDNA 2 (`RX 6000`)** | SM 6.2 FP16/FMA + modifiers, `LARP_HOST_FLOAT=1`, `LARP_RT_WHOLE=1`, SRV DCC/HTILE preservation, D3D12MA `GPU_UPLOAD` TLSF pool, optional `shader-replace/` auto-detection |
| **AMD RDNA 3 / 4 (`RX 7000` / `9000`)** | Native FP16/FMA + RT whole-heap + SRV DCC/HTILE preservation + D3D12MA `GPU_UPLOAD` pool |
| **NVIDIA GeForce RTX** | Clean native Streamline / DLSS / Reflex pipeline, **zero AMD overrides**, D3D12MA `GPU_UPLOAD` pool, SRV DCC preservation |
| **Intel Arc** | Clean XeSS pipeline, **zero AMD overrides**, D3D12MA `GPU_UPLOAD` pool, VRAM-scaled streaming |
| **8 GB VRAM (`Safe-8GB`)** | Automatic `LARP_ALIAS_SHARE=1`, `3000 MB` stream budget, `256 MiB` kept mip cache, `128 MiB` RT positions to prevent PCIe shared-RAM spill |
| **6C/12T vs 8C/16T+ CPUs** | Automatic thread priority tiering (`<=12T` keeps worker jobs at `NORMAL` so `dstorage` & streaming threads never starve; `>12T` promotes jobs to `ABOVE_NORMAL`) |
| **8 GB / 16 GB / 32 GB+ RAM** | Scales warm page arena (`64 / 256 / 512 MiB`) and mip staging pool (`48 / 96 / 128 MiB`) to eliminate OS `VirtualFree` TLB shootdowns and `DemandZero` fault storms |

### 2. Unified Crimson Studio UI & Overlay System
A cohesive, high-contrast **Crimson** identity (matte carbon `#0D0C0E` surfaces with crisp `#F43F5E` rose-crimson accents) shared across every surface:
- **VORTEX Frameless WPF Launcher** (`VORTEX-Launcher.cmd`) — 2-pane studio layout (`Launch`, `Graphics`, `Engine`, `Modules`) with live hardware detection, custom toggle switches, and dark dry-run preview.
- **In-Game Settings Menu (`F10`)** — both Classic and Modern views.
- **In-Game Performance Overlay (`F9`)** — both Mini strip and Full telemetry panel.

### 3. ETW-Proven Stutter, Streaming & Frame-Pacing Architecture
- **D3D12MA `GPU_UPLOAD` TLSF Buffer Pool (`LARP_GPU_UPLOAD_POOL=1`):** Replaces per-frame `CreateCommittedResource` calls on ReBAR upload buffers (up to 4 MiB) with a persistent 16 MiB elevated-residency TLSF pool, eliminating kernel `MakeResident` / `MapGpuVA` / `WaitForSynchronizationObjectFromCpu` micro-freezes and ~500 MB+ of hidden driver alignment padding.
- **SRV DCC / HTILE Metadata Preservation (`LARP_PRESERVE_SRV_DCC=1`):** Preserves `D3D12_BARRIER_LAYOUT_SHADER_RESOURCE` across RT/UAV/DSV->SRV transitions with full plane-0 multi-plane depth-stencil safety (`D32S8`/`D24S8`) and cross-queue barrier tracking.
- **Off-Lock `OwnedSlab` & O(1) TLSF Refusal:** Moves `ID3D12Device::CreateHeap` and heap releases outside mutexes; initializes D3D12MA free-list sentinels to `m_ListsCount` for O(1) fragmented-heap refusal.
- **Warm-First Buddy Pager & `512 B × 4096` ReBAR Stripe Locks:** Absorbs high-speed streaming sawtooth bursts with minimal `VirtualAlloc`/`VirtualFree` churn and 16× lower upload-copy lock contention.
- **Microsecond Hybrid Even Frame Pacer (`LARP_EVEN_PACING=1`):** Uses Windows 11 `CREATE_WAITABLE_TIMER_HIGH_RESOLUTION` with sub-millisecond spin tail for rock-steady 30/40/60 FPS caps (auto-bypassed while XeSS Frame Generation is active).
- **Audio Starvation & Denormal Protection:** `HIGHEST` priority audio workers + x86-64 MXCSR FTZ/DAZ (`0x8040`) eliminating DSP voice dropouts.
- **Universal Frame Generation Support:** Supports Intel XeSS 3.x SwapChain FG (runs on AMD, NVIDIA, and Intel SM 6.4+ GPUs via optional SDK drop-in), AMD FSR, NVIDIA DLSS, and built-in MVFG.

---

## Verified Hardware & Testing Disclosure

> **Transparency Notice:** Live gameplay benchmarking, ETW kernel tracing, and D3D12 Debug Layer hardware verification for VORTEX v1.0.0 were performed **exclusively on the single reference machine listed below**.
>
> Support for **NVIDIA RTX**, **AMD RDNA 3/4**, **Intel Arc**, and **8 GB VRAM** configurations is built on upstream multi-vendor codepaths (`LarpCity`, `Darner`, `VODKA`, `JAXE`), standard D3D12 runtime capability detection (`GPUUploadHeapSupported`, host wave size, `resolve_host_float_bits`), strict vendor flag isolation in `vortex-launch.ps1`, and offline unit/dry-run matrix tests—**not yet live-benchmarked on physical NVIDIA, Intel Arc, or RDNA 3/4 silicon**. Feedback and real-hardware reports on other GPUs are welcome via GitHub Issues.

### Reference Test Machine (Live-Verified)
- **CPU:** AMD Ryzen 5 7500F (6 Cores / 12 Threads, Zen 4)
- **RAM:** 16 GB Single-Channel DDR5-5200 (1×16 GB DIMM)
- **GPU:** AMD Radeon RX 6800 XT 16 GB (RDNA 2, Resizable BAR / SAM enabled)
- **OS & Display:** Windows 11 26H2 (Build 26300), native Direct3D 12, `1920x1080 @ 180 Hz`

### Real Measured Telemetry (Reference Machine, `2560x1440` FSR 4.1.2 Quality `0.667`, Series X)
| Scenario | Measured Result | Notes |
|---|---|---|
| **Native (FG Off) — 36-min city stress test (`421` windows)** | **`34.49 AVG / 33.30 MED FPS`**, `P99 = 36.7 ms`, `dFrm MED = 1.10 ms` | `0` crashes, `0` dropped pipelines, ~500 MB lower driver VRAM overhead |
| **Intel XeSS 3.0.2 SwapChain 2x FG — 57-min session (`531` windows)** | **`~63.5 AVG / 62.0 MED` presented FPS**, `P99 MED = 36.4 ms` | `0 / 531` freezes `>= 150 ms`, `4.54–5.30 GB` steady RAM |
| **D3D12MA `GPU_UPLOAD` TLSF Pool (Hardware + D3D12 Debug Layer)** | **`15.3 µs` pooled vs `719.6 µs` committed (`47.2×` faster)** | `0` D3D12 Debug Layer errors/warnings across `1,800` 6-thread allocs; eliminates `8,716` ETW `CreateCommittedResource` stalls / 19.6 s |

---

## Quick Start

1. Extract the **VORTEX** release folder anywhere on an SSD (keep the folder self-contained; `cache\`, `data\`, and `logs\` stay isolated inside it).
2. Install the [Microsoft Visual C++ 2015–2022 x64 Redistributable](https://aka.ms/vs/17/release/vc_redist.x64.exe) if not already present.
3. *(Optional)* Drop official redistributable SDK DLLs into `bin\fsr\`, `bin\xess\`, `bin\dlss\`, or `bin\D3D12\` (see the `README.txt` inside each folder).
4. Double-click **`VORTEX-Launcher.cmd`**, click **Browse...** to select your own Xbox Series title executable (`.exe`), and click **Launch VORTEX**.
5. In-game hotkeys:
   - **`F10`** — Open / close VORTEX Settings
   - **`F9`** — Cycle Performance Overlay (`Mini` -> `Full` -> `Off`)
   - **`Alt+Enter`** — Toggle Borderless Fullscreen / Windowed

---

## Command-Line Usage

```powershell
# Inspect auto-detected hardware and computed environment variables without launching:
powershell -NoProfile -ExecutionPolicy Bypass -File .\bin\vortex-launch.ps1 -DryRun

# Launch directly from CLI:
powershell -NoProfile -ExecutionPolicy Bypass -File .\bin\vortex-launch.ps1 `
    -TitleExe "D:\Titles\MyTitle\game_scarlett_master.exe" `
    -Profile Auto `
    -FrameRate 60
```

---

## Key Environment Switches

| Variable | Default | Purpose |
|---|---|---|
| `LARP_GPU_UPLOAD_POOL` | `1` | Set `0` to disable the D3D12MA `GPU_UPLOAD` TLSF buffer pool |
| `LARP_PRESERVE_SRV_DCC` | `1` | Set `0` to fall back to `GENERIC_READ` SRV layout widening |
| `LARP_EVEN_PACING` | `1` | High-resolution hybrid frame pacer for FPS caps (auto-off during XeSS FG) |
| `LARP_TEARING` | `0` (opt-in) | Force `DXGI_PRESENT_ALLOW_TEARING` for VRR/FreeSync downscaling |
| `LARP_SWAPCHAIN_BUFFERS` | `3` | Swapchain buffer count (`2`–`4`) |
| `LARP_ARENA_KEEP` | Auto (`64`/`256`/`512`) | Warm streaming page arena cache in MiB |
| `LARP_MIPS_POOL` | Auto (`48`/`96`/`128`) | Mip upload staging pool in MiB |
| `LARP_KEPT_MIPS_MB` | Auto (`256`/`512`/`1024`) | Resident GPU mip texture cache in MiB |
| `LARP_JOB_PRIO` | Auto (`0` if `<=12T`, `1` if `>12T`) | Worker job thread priority |
| `LARP_IDLE_FLOOR_PRIO` | `-1` | Minimum priority floor rescuing low-priority I/O feeders |

---

## Building from Source

See **[BUILD.md](BUILD.md)** for full build instructions (Rust toolchain, MSVC, Windows SDK, portable x86-64 vs native CPU tuning).

---

## Credits & License

VORTEX is licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**. See **[LICENSE](LICENSE)** and **[CREDITS.md](CREDITS.md)** for full upstream attribution.
