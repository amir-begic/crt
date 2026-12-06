# `crt` Engine Architecture

## Threads and handoffs

`crt` runs in separate real-time domains. They exchange data through fixed-size buffers guarded by short `os_unfair_lock` sections (no allocation, no waiting on the UI), so the audio callback is never blocked by rendering or the UI.

1. **CoreAudio real-time thread (`CRTAudio`)**
   - Captures Rekordbox's audio with a macOS 14.2+ process tap (`AudioHardwareCreateProcessTap`). While Rekordbox isn't running it taps the system mix, and switches to Rekordbox by itself once it starts. A hardware line-in can be selected instead.
   - Runs a 2048-point Hann-windowed `vDSP` FFT every 256 samples (~5.3 ms at 48 kHz): 6-band energy, spectral-flux onsets (kick / snare / hat), and a breakdown → buildup → drop state machine.
   - Publishes an `AudioAnalysisSnapshot` plus waveform and spectrum buffers through a triple buffer, and an onset-strength history (`OnsetHistory`) for tempo detection.

2. **CoreMIDI thread (`CRTMIDI`)**
   - Receives MIDI 1.0 channel-voice messages (as UMP event lists) from every connected source, with hot-plug.
   - Pushes events into a fixed-size ring buffer (`EventRingBuffer`; drops the oldest when full) that the render thread drains at the start of every frame.
   - MIDI Learn binds the next note or CC to an action. The default mapping is the K.O. II profile: four groups of 12 pads (notes 36–83), in the K.O. II's own note order (see `ShowPreset.ko2Note`).

3. **Beat clock (`CRTClock`)**
   - A `ClockSource` protocol with three sources:
     - **Audio beat clock** (default): tempo and beat phase from the captured audio. `TempoEstimator` autocorrelates the last 8 s of onset strength four times a second, folds tempos into 80–160 BPM and finds the phase; `AudioBeatClockSource` turns that into a steady clock with locking, hold (breakdowns) and tap / ×2 / ÷2 / phase-nudge overrides. A nudge is an offset on top of the detected phase, so it survives re-locking. `DownbeatDetector` finds beat 1 of the bar from per-frame kick / snare / bass levels (`BeatFeatureHistory`, ~16 s): backbeat on 2 and 4 plus kick and bass accent on 1; the clock moves the bar forward by whole beats once one position wins clearly for 2 s, and not within 8 s of the user setting the bar (clicking the beat lights, `setDownbeat`, or a whole-beat nudge).
     - **Ableton Link:** the Link SDK (`Vendor/link` submodule, Link 3.1.5) through its `abl_link` C wrapper (`CAbletonLink` target). CRT only follows the session and never commits tempo. With no peers it runs its internal clock and the Control Deck shows `int clock`.
     - **Pro DJ Link** (experimental): listens for CDJ beat packets on UDP 50001 and takes their BPM. It doesn't apply pitch or align the phase yet, and hasn't been tested on CDJs.
   - Clip triggers are quantized to the beat grid (`scheduleClipTrigger`).

4. **Media (`CRTMedia`)**
   - `ProResCacheManager` transcodes imported clips in the background (`utility` QoS) with `AVAssetReader` / `AVAssetWriter` to intra-frame **ProRes 422 LT/Proxy** (decks) or **ProRes 4444** (overlays with alpha), and makes a thumbnail. LIVE LOCK refuses new transcodes.
   - `VideoDeckPlayer` plays a slot with `AVPlayer` + `AVPlayerLooper`. Frames come from `AVPlayerItemVideoOutput` as IOSurface-backed 8-bit BGRA `CVPixelBuffer`s.
   - A clip or overlay pad can hold a live camera instead of a file (`MediaSlot.cameraDeviceID`, set from the pad's right-click menu). `CameraFeed` runs one `AVCaptureSession` per camera, shared by every deck showing it, and keeps only the newest BGRA IOSurface frame, so the decks, blends and FX treat it like a clip. A camera that's unplugged leaves its last frame on screen and is picked up again when it comes back.
     - The source layer can show a camera too: generator `camera` with `ShowPreset.sourceCamera`. It has its own deck, which runs only while the layer shows it (and for about 2 s after, so a scene that comes back doesn't restart the camera).
     - Framing (`CameraFraming`, per pad and for the source layer): a camera is always cropped to the output's shape, never stretched, and can be mirrored and zoomed (1–4×). The renderer does this in a pass before the composite (`camera_fit_fragment`) into a texture per input, so the composite shader samples a camera like a file.
     - Capture format: the largest one at or below the render size, at the highest frame rate up to 60 fps (`CameraFeed.bestFormatIndex`); it follows the output resolution setting.
   - `BankFrameZeroCache` decodes each slot's first frame ahead of time, so a clip switch shows the new picture immediately; motion follows once the new player item is ready. Beat stutter re-seeks the player, so loop points can land a few ms late.
   - `TestKitGenerator` writes the labelled test media for the `--test-kit` launch flag.

5. **Metal render thread (`CRTRender`)**
   - Driven by a `CVDisplayLink` (display refresh rate).
   - Video frames are wrapped into Metal textures without a copy through `CVMetalTextureCache`, as `bgra8Unorm_srgb`, so sampling converts sRGB to linear light.
   - One command buffer per frame:
     1. Deck composite in 16-bit float (`rgba16Float`): the two decks with the morph transition (crossfade, luma wipe, liquid melt, feedback smear), the generative source layer (plasma family, 8 blend modes; `sampleScene` includes it so resampling glitches process it), the overlay layer (8 blend modes) and the procedural glitch generator.
     2. Ping-pong feedback trails (`rgba16Float`).
     3. Frame history (48 downscaled frames for Slit-scan) and, only while Tile or Slit-scan is held, a scene punch-in pass before the master FX.
     4. Master FX (CRT phosphor and scanlines, VHS glitch, liquid warp, strobe, Code, Glyph, Type flash, Hue flip), a highlight rolloff, and the sRGB encode into an 8-bit `bgra8Unorm` target.
     5. Blit to the fullscreen output's `CAMetalLayer` and the Control Deck preview.
     6. While recording (the `rec` key, MIDI-learnable), one more pass scales the master output into a `CVPixelBuffer` from `SetRecorder`'s pool. When the encoder has no free buffer the frame is skipped, so the output never waits. The captured audio reaches the recorder through `AudioRecordingSink`. `SetRecorder` writes HEVC + AAC `.mov` files to `~/Movies/CRT` on its own queue. Picture and sound share host time, and the audio clock's drift is corrected in the samples (at most 1 % per buffer, silence for stalls), because AAC ignores gaps in timestamps.

6. **UI (`CRTUI`, `CRTApp`)**
   - `PerformanceEngineController` (main actor) owns the subsystems and the show preset, and hands the preset to the render thread under a lock. The SwiftUI Control Deck reads meters at 30 Hz from a separate `LiveMonitorModel`, so meter updates don't redraw the whole window.
