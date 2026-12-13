# Building VORTEX from Source

## Prerequisites (Windows 10/11 x64)
- **Rust toolchain** (stable `x86_64-pc-windows-msvc`, Rust 1.85+ / Edition 2024)
- **Visual Studio 2022 Build Tools** (Desktop development with C++ + Windows 10/11 SDK)
- **Windows PowerShell 5.1+** (built into Windows 10/11, used for the WPF Launcher and CLI runner)

## 1. Run Unit Tests
```powershell
cargo test --locked -p larp-core -j 6
cargo test --locked -p larp-gpu --lib -j 6 -- overlay::
cargo test --locked -p larp-hle --lib -j 6 -- settings::
```

## 2. Build Portable Release Binary (Recommended for Distribution)
Builds a universal `x86_64-pc-windows-msvc` executable that runs on **all** modern Intel and AMD CPUs:
```powershell
$env:RUSTFLAGS = ''
cargo build --locked --release --bin vortex -j 6
```
Output binary:
- `target\release\vortex.exe`
- `target\release\vortex.pdb` (matching debug symbols for ETW / crash diagnostics)

## 3. Optional: Machine-Specific Native Build (For Personal Use Only)
If building strictly for your own CPU (do **not** distribute publicly, as other CPUs may hit `STATUS_ILLEGAL_INSTRUCTION`):
```powershell
$env:RUSTFLAGS = '-C target-cpu=native'
cargo build --locked --release --bin vortex -j 6
```

## 4. Assemble a Portable Release Folder
```text
VORTEX/
├── VORTEX-Launcher.cmd        # Double-click launcher (from launcher/)
├── README.md
├── LICENSE
├── CREDITS.md
├── CHANGELOG.md
├── BUILD.md
└── bin/
    ├── vortex.exe             # From target/release/vortex.exe
    ├── vortex.pdb             # Optional matching symbols
    ├── VORTEX-Launcher.ps1    # From launcher/
    ├── vortex-launch.ps1      # From launcher/
    ├── fsr/                   # Optional user-supplied AMD FidelityFX DLLs
    ├── xess/                  # Optional user-supplied Intel XeSS SDK DLLs
    ├── dlss/                  # Optional user-supplied NVIDIA DLSS / Streamline DLLs
    ├── D3D12/                 # Optional user-supplied DirectX 12 Agility SDK DLLs
    └── shader-replace/        # Optional user-supplied AMD replacement shaders
```

## 5. Validate Launcher Without Launching a Title
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\launcher\VORTEX-Launcher.ps1 -ValidateOnly
powershell -NoProfile -ExecutionPolicy Bypass -File .\launcher\vortex-launch.ps1 -DryRun
```
