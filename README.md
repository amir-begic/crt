# `crt` — Native macOS DJ Visualizer for Apple Silicon M4

An ultra-low-latency, 16-bit linear HDR live visual performance engine built natively in **Swift + Metal 3 + VideoToolbox + CoreAudio + CoreMIDI** for **Rekordbox** and the **Teenage Engineering EP-133 K.O. II**.

## Highlights

- **Apple M4 Hardware ProRes Engine:** Automatically optimizes imported video clips into intra-frame **ProRes 422 LT/Proxy** (and **ProRes 4444** for alpha overlays) decoded directly into Unified Memory (`IOSurface` → `CVMetalTextureCache`) with zero CPU↔GPU copies and **Frame-0 bank pre-warming** for instantaneous 0-frame clip switching.
- **Driverless Rekordbox Audio Reactivity:** Captures Rekordbox audio natively via macOS 14.2+ **CoreAudio Process Tap** (no BlackHole required) with optional hardware line-in support for standalone CDJ mixers. Runs lock-free `vDSP` 6-band FFT, onset flux, and a **Breakdown → Buildup → Drop** state machine.
- **Exact Beat & BPM Sync:** Pluggable `ClockSource` architecture featuring **Ableton Link** (Rekordbox Performance Mode), audio/tap tempo with phase nudge, and **Pro DJ Link** UDP listener scaffolding for CDJs.
- **16-Bit Linear HDR Metal 3 Pipeline:** Dual-deck transitions/morphs (Crossfade, Luma Wipe, Liquid Displacement, Feedback Smear), multi-layer alpha + procedural audio-reactive overlays, ping-pong feedback trails, and modular **CRT / VHS Glitch / Liquid Warp / Beat Strobe / Kaleidoscope** shaders.
- **EP-133 K.O. II Hybrid MIDI Performance:** Native CoreMIDI UMP engine with a built-in 4-Group K.O. II hardware profile (Latch clips, Toggle overlays, Momentary Punch-In FX with velocity expression), 1-click **MIDI Learn**, live raw MIDI monitor, and visual 3×4 pad mirror UI.
- **Live Gig Hardening:** Dual-window output (Control Deck on MacBook, clean fullscreen `CAMetalLayer` on HDMI/projector), HDMI hot-plug recovery, `LIVE LOCK` mode (disables App Nap & background transcoding), and `.crtset` show presets.

## Quick Start on MacBook M4 (macOS 14.2+ / macOS 15)

### Option 1: Build & Run Packaged `.app` (Recommended for CoreAudio Process Tap Permissions)
```bash
chmod +x Scripts/build_app.sh
./Scripts/build_app.sh release
open dist/CRT.app
```

### Option 2: Open Directly in Xcode
```bash
open Package.swift
```
Select the **CRTApp** scheme (`My Mac`), press `⌘R` to run, or `⌘U` to run unit tests (`CRTCoreTests` & `CRTAudioTests`).

### Option 3: CLI Build & Test
```bash
swift test
swift run CRTApp
```

## Documentation

- [EP-133 K.O. II MIDI Setup Guide](Docs/KO2_SETUP.md)
- [Engine Architecture & Latency Budget](Docs/ARCHITECTURE.md)
