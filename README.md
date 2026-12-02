# `crt` — Native macOS DJ Visualizer for Apple Silicon M4

An ultra-low-latency, 16-bit linear HDR live visual performance engine built natively in **Swift + Metal 3 + VideoToolbox + CoreAudio + CoreMIDI** for **Rekordbox** and the **Teenage Engineering EP-133 K.O. II**.

## Highlights

- **Apple M4 Hardware ProRes Engine:** Automatically optimizes imported video clips into intra-frame **ProRes 422 LT/Proxy** (and **ProRes 4444** for alpha overlays) decoded directly into Unified Memory (`IOSurface` → `CVMetalTextureCache`) with zero CPU↔GPU copies and **Frame-0 bank pre-warming** for instantaneous 0-frame clip switching.
- **Driverless Rekordbox Audio Reactivity:** Captures Rekordbox audio natively via macOS 14.2+ **CoreAudio Process Tap** (no BlackHole required) with optional hardware line-in support for standalone CDJ mixers. Runs lock-free `vDSP` 6-band FFT, onset flux, and a **Breakdown → Buildup → Drop** state machine.
- **Beat & BPM Sync:** follows the tempo of whatever Rekordbox is playing, detected from the audio (default), with tap tempo, ×2 / ÷2 and phase nudge as overrides. **Ableton Link** and **Pro DJ Link** (UDP scaffolding for CDJs) are available as alternative clocks.
- **16-Bit Linear HDR Metal 3 Pipeline:** Dual-deck transitions/morphs (Crossfade, Luma Wipe, Liquid Displacement, Feedback Smear), alpha overlays, audio-reactive **glitch generators** (datamosh, bitcrush, pixel drip, sparkle, window cascade), ping-pong feedback trails, and modular **CRT / VHS Glitch / Liquid Warp / Beat Strobe / Glyph / Code (ASCII art) / Hue Flip** shaders.
- **EP-133 K.O. II Hybrid MIDI Performance:** Native CoreMIDI UMP engine with a built-in 4-Group K.O. II hardware profile (Latch clips, Toggle overlays, Momentary Punch-In FX with velocity expression), 1-click **MIDI Learn**, live raw MIDI monitor, and visual 3×4 pad mirror UI.
- **Live Gig Hardening:** Dual-window output (Control Deck on MacBook, clean fullscreen `CAMetalLayer` on HDMI/projector), HDMI hot-plug recovery, `LIVE LOCK` mode (disables App Nap & background transcoding), and `.crtset` show presets.

## Quick Start on MacBook M4 (macOS 14.2+ / macOS 15)

### Get the code and build
On a new machine:
```bash
git clone --recurse-submodules git@github.com:amir-begic/crt.git
cd crt
./Scripts/build_app.sh release
```
`--recurse-submodules` also fetches the Ableton Link SDK (`Vendor/link`). In an existing clone, run `git pull` and then `git submodule update --init --recursive`; `build_app.sh` also fetches Link if it's missing.

### Option 1: Build & Run Packaged `.app` (Recommended for CoreAudio Process Tap Permissions)
```bash
./Scripts/build_app.sh release
open dist/CRT.app
```

### Test kit: every pad filled

To try the K.O. II or the Control Deck without importing media, start CRT with `--test-kit`:

```bash
open dist/CRT.app --args --test-kit
# or, from the CLI / a script:
CRT_TEST_KIT=1 swift run CRTApp
```

It loads a **Test Kit** preset with every pad filled:

| Group | Contents |
| :--- | :--- |
| **A** clips | 12 generated clips, each in its own colour and labelled with its group and key (`A 7`, `A .`, `A ent`), with a beat counter and moving stripes at 128 BPM |
| **B** layers | 12 transparent overlays labelled `B 7` etc., with a ring pulsing on the beat |
| **C** punch-ins | the default 12-effect layout |
| **D** scenes | 12 scenes, each with a different clip, overlay (every other scene), glitch generator, morph mode and CRT strength |

Your MIDI mappings and master look are kept; everything else in the current preset is replaced. Save it with **preset → save preset…** to keep it.

The media is ProRes (422 LT for clips, 4444 for overlays) at 960×540, two bars per loop. It's generated on first use (a few seconds) into `~/Library/Caches/local.dj.crt/TestKit/v1` (about 330 MB) and reused after that. Delete the folder to free the space or force a regenerate. The generator is [`Sources/CRTMedia/TestKitGenerator.swift`](Sources/CRTMedia/TestKitGenerator.swift).

### Option 2: Open Directly in Xcode
```bash
open Package.swift
```
Select the **CRTApp** scheme (`My Mac`), press `⌘R` to run, or `⌘U` to run unit tests (`CRTCoreTests`, `CRTAudioTests`, `CRTClockTests`).

### Option 3: CLI Build & Test
```bash
swift run CRTApp
./Scripts/test.sh   # Swift Testing; works with full Xcode or just the Command Line Tools
```

## Control Deck Design

The Control Deck is styled as a dark instrument faceplate, inspired by Teenage Engineering hardware (no TE logos, product images or typefaces are used):

- **One accent:** the glossy orange of the OB-4, `#EC4301`, sampled from the official product photo. Orange marks only what is live or armed: lit pads, the active group, LIVE LOCK, HDMI output, MIDI learn.
- **Neutral faceplate:** near-black chassis and panels, warm off-white lowercase legends, numbered panels (`01 output`, `02 pads`, `03 fx`), black display windows for readouts.
- **Hardware-style controls:** keys, key-styled menus, square LEDs, and faders with tick marks.
- **Type:** [Doto](https://github.com/oliverlalan/Doto), a dot-matrix face with round dots like the OB-4's display, for the BPM, section and pad numbers; [Space Mono](https://github.com/googlefonts/spacemono) for everything else.

All colors, fonts, spacing and control styles live in [`Sources/CRTUI/CRTTheme.swift`](Sources/CRTUI/CRTTheme.swift). Views don't hard-code visual values; change the tokens there.

### UI snapshots

To check the UI without Screen Recording permission, have the app render its own window to a PNG and quit:

```bash
CRT_SNAPSHOT=/tmp/deck.png swift run -c release CRTApp
# optional: CRT_SNAPSHOT_DELAY=4 (seconds before capture, default 2)
```

The Metal preview renders black in snapshots; everything else is captured as drawn.

## Beat Sync

CRT's default clock (**clock: audio**) follows the tempo of the music it hears through the Rekordbox process tap or line-in. There's nothing to set up in Rekordbox, and it follows tempo changes between tracks by itself.

- **Status** under the beat LEDs: `audio` (orange, following the music), `locking…` (no confident tempo yet), `hold` (breakdown or silence: keeps the last tempo and beat running), `tap` (you set the tempo).
- **Locking** takes about 5 seconds of a steady beat. After a cut to a track with a different tempo, it switches within about 4–6 seconds, gliding the beat into place rather than jumping.
- **Tempo range:** detected tempos are folded into **80–160 BPM**, which is exactly one octave, so every tempo has one place in it. 85 BPM hip-hop stays 85, 128 house stays 128, and 172 drum & bass reads as 86. Press **×2** or **÷2** to fix a half- or double-tempo reading; CRT keeps that choice while the groove continues.
- **tap** sets tempo and beat immediately. CRT goes back to following the music as soon as the detected tempo agrees with your taps, or after it has clearly disagreed for 8 seconds.
- **Beat 1 of the bar** isn't detected: the beat lights land on the beats, but the bar count starts wherever CRT locked. Use tap or nudge to line up the downbeat.

**Input key** (right of the audio display) shows what CRT hears: `in: rkbx` (Rekordbox only), `in: mix` (every app, notification sounds included: the fallback while Rekordbox isn't running; CRT switches to Rekordbox by itself as soon as it starts, and back to the mix if it quits) or `in: line`. Click it to toggle line-in.

**Stuck on `locking…`?** Check that the audio display shows a signal while Rekordbox plays. If it says `no signal`, macOS is blocking audio capture and CRT only receives silence: allow the app under **System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only** (**CRT** for the packaged app; Terminal or your editor when using `swift run`), then restart CRT. To see what detection hears, start CRT with logging; it prints one line per second:

```bash
CRT_TEMPO_LOG=1 dist/CRT.app/Contents/MacOS/CRTApp
```

How it works: the audio analyzer emits an onset-strength value every 256 samples ([`AudioAnalyzerDSP`](Sources/CRTAudio/AudioAnalyzerDSP.swift) → [`OnsetHistory`](Sources/CRTCore/OnsetHistory.swift)). Four times a second, [`TempoEstimator`](Sources/CRTClock/TempoEstimator.swift) autocorrelates the last 8 seconds, scores candidate tempos on up to eight beat multiples, and finds the beat phase. [`AudioBeatClockSource`](Sources/CRTClock/AudioBeatClockSource.swift) turns that into a steady beat clock.

### Tempo bench

Runs audio through the real analyzer and clock offline, with simulated time:

```bash
swift run -c release CRTTempoBench              # synthetic scenarios with known tempo (pass/fail)
swift run -c release CRTTempoBench track.m4a    # detected tempo, second by second, for real files
```

## Ableton Link

Beat sync uses the [Ableton Link](https://github.com/Ableton/link) SDK (© Ableton AG), vendored as a git submodule in `Vendor/link` and licensed under **GPLv2-or-later**. Distributing a CRT build that includes Link requires either releasing CRT under a GPL-compatible licence or a proprietary licence from Ableton (link-devs@ableton.com).

CRT only follows the Link session. It never sends a tempo or beat change, so tap tempo, nudge and manual BPM in CRT can't change Rekordbox's tempo.

### Syncing with Rekordbox

Rekordbox's Link only works in one direction. The Link session has its own BPM, set in Rekordbox's Ableton Link subscreen, and decks follow it. A deck playing at its own tempo doesn't send that tempo to Link. If CRT shows a different BPM from your deck (for example 72 while the deck plays 150), this is why.

1. Use **Performance mode**. Link doesn't sync in Export mode.
2. Turn on the global **LINK** button.
3. Set the **Link BPM** in the Ableton Link subscreen to your set's tempo. With a controller connected, the tempo slider can't change the Link BPM; change it in the subscreen, or MIDI-map a button or encoder to it.
4. Turn on the deck's **LINK** button (it replaces BEAT SYNC while Link is on) for each deck that should play at the Link tempo.
5. Start CRT with the clock set to **ableton link**. The status under the beat LEDs shows `link N` in orange when CRT is synced with N peers, or `int clock` when it has no peers and is running its internal clock.

Limits on Rekordbox's side: a deck can't follow Link when the BPM is outside its ±100% tempo range, or when DVS is in REL or ABS mode. Users report that Rekordbox sometimes gets a playing deck's downbeat wrong, so CRT's beat LEDs can be correct for the Link session but off from the track. Use CRT's phase nudge to line them up.

**At gigs:** Link has no master, so any Link app on the same network (Ableton Live, a phone app) can change the session tempo, and Rekordbox decks with deck LINK on will follow it. Run the DJ laptop on its own network, or make sure nothing else on it has Link turned on. If Link misbehaves, switch CRT's clock back to **audio**; your decks aren't affected either way.

Sources: [rekordbox FAQ: Ableton Link](https://rekordbox.com/en/support/faq/ableton-link), [Pioneer DJ community: Make Ableton Link bidirectional](https://community.pioneerdj.com/hc/en-us/community/posts/22976380697753/comments/22984247507993), [Pioneer DJ forums: Ableton Link sync issues](https://forums.pioneerdj.com/hc/fr/community/posts/9447177736729-Ableton-Link-Sync-Issues).

## Punch-In Pads

The 12 K.O. II Group C pads are momentary punch-ins: hold a pad to engage its effect, release to drop it. Each pad can hold any effect from a 16-effect library. Assign them in **Settings (⌘,)**, from the **assign** key in the pads panel, or by right-clicking a pad. Assignments are saved with the show preset, and MIDI keeps working because the K.O. II triggers pad slots (notes 60–71), not fixed effects.

Pad pressure shapes the effect: velocity on the hit, then aftertouch while held if the K.O. II sends it. Without the K.O. II, hold a pad in the pad mirror on a Force Touch trackpad and press harder. Each effect uses pressure in its own way (Settings shows it per pad): sizes for Code, Glyph, Tile and Type flash, slice length for the stutters, time depth for Slit-scan, and amount for the rest. Pad velocity is off by default on the K.O. II: see the [setup guide](Docs/KO2_SETUP.md).

Some of the effects in more detail:

- **Code:** the image redrawn as ASCII art. Each character cell picks the printable ASCII character whose shape best matches that patch of the image, so edges become `/`, `|`, `_` and `(` and the picture stays recognisable. Pressure sets the character size, from about 320 characters across (light touch) to about 20 huge ones (hard press) at 1080p.
- **Glyph:** a glitchy glyph field in the image's colours; rows slip sideways on the beat and cells corrupt on snares. Pressure sets the glyph size.
- **Tile:** the screen as a grid of copies (2×2 to 8×8 with pressure) with thin gaps; odd rows and columns slide half a tile on alternate beats, and a few tiles mirror each bar.
- **Slit-scan:** each row of the picture comes from a slightly earlier moment (the top is live), so motion bends and melts. Pressure sets how far back the bottom reaches, up to about 0.8 s.
- **Type flash:** words slam in one per beat, in the Doto dot-matrix face with hot-pink and cyan offset copies. Type the words in **Settings (⌘,)** (comma-separated, up to 16; saved with the show preset). Pressure sets the text size.

## Third-Party Fonts

Both fonts are bundled unmodified in [`Sources/CRTUI/Resources/Fonts`](Sources/CRTUI/Resources/Fonts), each with its licence file, and are registered for the app process only at launch:

| Font | Copyright | Licence |
|---|---|---|
| Doto (`Doto-Variable.ttf`) | © 2024 The Doto Project Authors | SIL Open Font License 1.1 (`Doto-OFL.txt`) |
| Space Mono (`SpaceMono-Regular.ttf`, `SpaceMono-Bold.ttf`) | © 2016 The Space Mono Project Authors | SIL Open Font License 1.1 (`SpaceMono-OFL.txt`) |

## Documentation

- [EP-133 K.O. II MIDI Setup Guide](Docs/KO2_SETUP.md)
- [Engine Architecture & Latency Budget](Docs/ARCHITECTURE.md)
