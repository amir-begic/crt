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

### First: fetch the Ableton Link SDK
```bash
git submodule update --init --recursive
```
`build_app.sh` does this automatically if it's missing.

### Option 1: Build & Run Packaged `.app` (Recommended for CoreAudio Process Tap Permissions)
```bash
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
swift run CRTApp
swift test   # needs full Xcode: the Command Line Tools don't ship XCTest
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

**At gigs:** Link has no master, so any Link app on the same network (Ableton Live, a phone app) can change the session tempo, and Rekordbox decks with deck LINK on will follow it. Run the DJ laptop on its own network, or make sure nothing else on it has Link turned on. If Link misbehaves, switch CRT's clock to **tap / audio**; your decks aren't affected either way.

Sources: [rekordbox FAQ: Ableton Link](https://rekordbox.com/en/support/faq/ableton-link), [Pioneer DJ community: Make Ableton Link bidirectional](https://community.pioneerdj.com/hc/en-us/community/posts/22976380697753/comments/22984247507993), [Pioneer DJ forums: Ableton Link sync issues](https://forums.pioneerdj.com/hc/fr/community/posts/9447177736729-Ableton-Link-Sync-Issues).

## Third-Party Fonts

Both fonts are bundled unmodified in [`Sources/CRTUI/Resources/Fonts`](Sources/CRTUI/Resources/Fonts), each with its licence file, and are registered for the app process only at launch:

| Font | Copyright | Licence |
|---|---|---|
| Doto (`Doto-Variable.ttf`) | © 2024 The Doto Project Authors | SIL Open Font License 1.1 (`Doto-OFL.txt`) |
| Space Mono (`SpaceMono-Regular.ttf`, `SpaceMono-Bold.ttf`) | © 2016 The Space Mono Project Authors | SIL Open Font License 1.1 (`SpaceMono-OFL.txt`) |

## Documentation

- [EP-133 K.O. II MIDI Setup Guide](Docs/KO2_SETUP.md)
- [Engine Architecture & Latency Budget](Docs/ARCHITECTURE.md)
