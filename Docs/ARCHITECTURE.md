# `crt` Engine Architecture & Latency Specification

## Threading & Memory Isolation

`crt` is partitioned into isolated real-time domains connected exclusively by lock-free buffers and atomic snapshots so Rekordbox's Audio Workgroup threads are never preempted:

1. **CoreAudio Real-Time Thread (`CRTAudio`):**
   - Captures Rekordbox directly via macOS 14.2+ `AudioHardwareCreateProcessTap` (128 frames @ 48 kHz = 2.67 ms) or a selectable HAL hardware line-in for standalone CDJs.
   - Executes zero-allocation `vDSP` 2048-point Hann FFT (256-sample hop = 5.33 ms), 6-band DJ energy extraction, spectral flux onset detectors, and a Breakdown → Buildup → Drop state machine.
   - Publishes an immutable `AudioAnalysisSnapshot` + 512-sample raw waveform / 256-bin FFT buffer into a lock-free triple buffer.

2. **CoreMIDI Real-Time Thread (`CRTMIDI`):**
   - Receives USB-C MIDI 1.0/2.0 UMP packets from the EP-133 K.O. II on Apple's high-priority CoreMIDI callback thread.
   - Writes events into a lock-free Single-Producer Single-Consumer (SPSC) ring buffer drained once at the top of every Metal frame (< 1 ms latency).

3. **Master Beat Clock (`CRTClock`):**
   - Pluggable `ClockSource` protocol supporting:
     - **Ableton Link** (primary for Rekordbox Performance mode — sub-millisecond BPM & beat/bar phase). Uses the real Link SDK (`Vendor/link` submodule, Link 3.1.5) through its `abl_link` C wrapper (`CAbletonLink` target). CRT only follows the session and never commits tempo, so tap/BPM edits can't change Rekordbox's tempo. With no peers it runs the internal clock and the deck shows `int clock`.
     - **Audio Beat Clock** (default): tempo and beat phase detected from the captured audio (onset autocorrelation over 8 s, folded into 80–160 BPM), with tap, ×2 / ÷2 and phase nudge as overrides. See README "Beat Sync".
     - **Pro DJ Link UDP** (CDJ/XDJ standalone network beat packets).

4. **Apple M4 Media Engine (`CRTMedia`):**
   - Background `utility` QoS auto-transcoder converts imported MP4/MOV/WebM clips into intra-frame **Apple ProRes 422 LT/Proxy** (base decks) and **Apple ProRes 4444** (alpha overlays) using hardware `AVAssetWriter`.
   - Active decks decode via `VTDecompressionSession` into `IOSurface`-backed `CVPixelBuffer` instances wrapped zero-copy into Metal textures via `CVMetalTextureCache`.
   - All 12 pads in the active bank pre-warm Frame 0 in Unified Memory for 0-frame clip switching.

5. **Metal 3 Render Thread (`CRTRender`):**
   - Driven by an external-display-locked refresh callback (`CVDisplayLink`).
   - Single `MTLCommandBuffer` per frame executing in 16-bit linear HDR (`rgba16Float`):
     1. Dual-deck YCbCr → Linear RGB + Video-to-Video Morph (Crossfade, Luma Wipe, Liquid Displacement, Feedback Smear).
     2. Multi-layer Overlay Compositor (ProRes 4444 alpha + 8 GPU blend modes + procedural audio-reactive Metal generators).
     3. Ping-Pong Feedback Buffer.
     4. Frame history (48 downscaled frames for Slit-scan) and, only while Tile or Slit-scan is held, a scene punch-in pass that reshapes the scene before the master FX.
     5. Master FX Post-Processing (CRT/Analog phosphor + scanlines + halation, VHS Glitch, Liquid Warp, Beat Strobe, Code glyphs, Type flash, Hue Flip).
     6. Tone-map & zero-copy blit to External HDMI `CAMetalLayer` and downscaled SwiftUI preview.
