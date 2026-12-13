# VORTEX Credits & Attribution

VORTEX is free software distributed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**.
It builds upon the extraordinary engineering of the open-source Xbox Series compatibility community.

## Upstream Projects & Foundations
- **[LarpCity (`larp`)](https://github.com/larpcity/larp)** (`GPL-3.0-or-later`) — Primary upstream codebase, D3D12 enhanced barriers, HLE runtime, settings framework, and community optimizations.
- **CNF (`larp` commit `1c2a608`)** (`GPL-3.0-or-later`) — Original `larp` runtime base.
- **[VIctory](https://github.com/Marvisak/VIctory)** by Marvisak and contributors (`GPL-3.0-or-later`) — Foundational Windows Xbox Series compatibility layer.
- **[Darner](https://github.com/tyr0nsur/Darner)** by tyr0nsur and contributors (`GPL-3.0-or-later`) — DualSense HID, HDR10, exposure, modern F10 UI architecture, painted performance strip, phone/audio fixes, and direct mouse camera.
- **[XCL](https://github.com/ivall/xcl)** by ivall and contributors (`GPL-2.0-only`) — Behavioral reference.
- **VODKA (`skuza-oss/vodka`)** & **JAXE** — Intel XeSS 3.x SwapChain Frame Generation integration (`xefg.rs`), `frame_generator = xess` settings wiring, and AMD resource-layout transition fixes.
- **Swordpdf (`ps5-mvfg`)** — Motion-vector frame generation driving/edge reconstruction refinements.

## Open-Source Libraries
- **AMD D3D12 Memory Allocator (D3D12MA)** (`MIT`) — GPU heap/buffer TLSF sub-allocation.
- **libdeflate** (`MIT`) — High-speed hardware-accelerated decompression.
- **libopus** (`BSD-3-Clause`) — Low-latency audio decoding.
- **mimalloc** (`MIT`) — High-performance allocator.
- **windows-rs** (`MIT / Apache-2.0`) — Rust Win32 / Direct3D 12 bindings.

## Upstream Community Contributors
Special thanks to all contributors across LarpCity, VIctory, Darner, `larp-amd`, `VIda-LARP`, and `larp-amd-linux`, including:
`@vanya890`, `@ZerefDragnee1l`, `@Kal0s-design`, `@weidana678-star`, `@snakeed`, `@erdtreefaithful`, `@yyc160`, `@kadiratesdev`, `@ambrosia-works`, `@Lakanya`, `@smacket-dev`, `@prikhi`, `@SteamEngineAmur`, `@ExzoTikStyle`, `@unluckiestly`, `@mikakod`, `@az1111mb`, `@HolyRoses`, `@DriifterSelf`, `@Logan1h`, `@iws322112`, `@rtho782`, `@kirksw`, `@talfour`, `@Sans0001010`, `@owsware`, `@Bud-Open`, **Mitto**, `@Dyll-Dot`, `@Skilletz-ttv`, `@Spo7ty`, `@iceboerg00`, `@Bov3rs`, `@Zelbrad`, `@StormicK`, `@MrStuffnStuff`, `@cadae`, `@r32601366`, `@greedtv92`, `@IndianStalker`, `@Kassadd`, `@860776819`, `@Logard0`, `@Lynat1k`, `@Wraithstalker90`, `@H-Bole`, `@Magn-coder`, `@SheppardX`, `@Omnicrash`, `@compl3xity1337`.

## License Compliance
In accordance with GPL-3.0-or-later:
- Full corresponding source code (including the VORTEX runtime and WPF/PowerShell launcher sources) is provided alongside all binary releases.
- No copyrighted game binaries, game assets, or proprietary third-party SDK DLLs are redistributed.
