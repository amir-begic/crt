# `crt` — Live DJ Visualizer for macOS

A native macOS live visual engine for DJ sets, built with **Swift, Metal, AVFoundation, CoreAudio and CoreMIDI** for Apple Silicon. It listens to the music (from Rekordbox, the system mix or a line-in), follows its beat, and is played from a pad controller over MIDI, with a built-in profile for the **Teenage Engineering EP-133 K.O. II**.

## Highlights

- **Clips and overlays in ProRes:** imported videos (`.mov`, `.mp4`) are transcoded in the background to intra-frame **ProRes 422 LT/Proxy**, or **ProRes 4444** for overlays with alpha. Playback uses `AVPlayer` with IOSurface-backed frames wrapped into Metal textures without a copy. Each pad's first frame is decoded ahead of time, so a clip switch shows the new picture at once; motion follows a moment later, once the player is ready.
- **Audio reactivity without loopback drivers:** captures Rekordbox through a macOS 14.2+ **CoreAudio process tap** (no BlackHole needed), falls back to the system mix while Rekordbox isn't running, or uses a hardware line-in. A `vDSP` analyzer computes 6-band energy, onsets and a breakdown → buildup → drop state.
- **Beat sync:** by default follows the tempo of the music itself, with tap tempo, ×2 / ÷2 and phase nudge as overrides. **Ableton Link** is available as an alternative clock. **Pro DJ Link** (CDJ network beat packets) is experimental and untested (see the limits below).
- **Metal render pipeline:** two video decks with transitions (crossfade, luma wipe, liquid melt, feedback smear), an alpha overlay layer, a generative source layer (plasma, moiré, acid tunnel, bad signal, melt field, corrupt gradient, liquid chrome; two pickable palette colors, default orange-red and cyan, and a color range control that narrows the palette down to a duotone), audio-reactive glitch generators that process it (datamosh, bitcrush, pixel drip, sparkle, window cascade), feedback trails and a master FX stack (CRT, VHS, liquid warp, strobe, plus the punch-ins below). Compositing runs in 16-bit float linear light; the output is sRGB-encoded 8-bit.
- **Pad controller over MIDI:** four 12-pad groups (clips, overlays, momentary punch-in FX with velocity, scenes), **MIDI Learn** for any note or CC, a raw MIDI monitor, and a 3×4 pad mirror. The default mapping matches the K.O. II's pad layout; other controllers work through MIDI Learn.
- **Live use:** a Control Deck window plus a clean fullscreen output on a second display (HDMI/projector) with hot-plug recovery, a **LIVE LOCK** mode (keeps the app from napping and blocks background transcoding), and `.crtset` show presets you can switch between mid-show on the bar (see [Sets](#sets)).

## Status and limits

- **Requirements:** macOS 14.2 or later on Apple Silicon (Metal 3). The Rekordbox process tap needs the audio-recording permission (see Beat Sync).
- **Pro DJ Link** listens for CDJ beat packets but ignores pitch and doesn't align the beat phase yet, and hasn't been tested on CDJs.
- **Clip timing:** clip starts and beat stutter loops are driven by `AVPlayer` seeks, so they can land a few milliseconds late.
- **Video formats:** anything AVFoundation can read (`.mov`, `.mp4`, `.m4v`). WebM isn't supported.
- **Pad pressure:** velocity sets the effect strength on the hit. Pressure while a pad is held needs MIDI aftertouch, which the K.O. II doesn't send (other controllers or a Force Touch trackpad can).

## Quick Start

### Get the code and build
```bash
git clone --recurse-submodules https://github.com/amir-begic/crt.git
cd crt
./Scripts/build_app.sh release
open dist/CRT.app
```
`--recurse-submodules` also fetches the Ableton Link SDK (`Vendor/link`). In an existing clone, run `git pull` and then `git submodule update --init --recursive`; `build_app.sh` also fetches Link if it's missing.

Run the packaged `.app` rather than `swift run` for normal use: macOS grants the audio-capture permission to the app bundle.

### Test kit: every pad filled

To try a pad controller or the Control Deck without importing media, start CRT with `--test-kit`:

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
| **D** scenes | 12 scenes, each with a different clip, overlay (every other scene), source generator, glitch generator, morph mode and CRT strength |

Your MIDI mappings and master look are kept; everything else in the current preset is replaced. Save it with **set → save set as…** to keep it.

The media is ProRes (422 LT for clips, 4444 for overlays) at 960×540, two bars per loop. It's generated on first use (a few seconds) into `~/Library/Caches/local.dj.crt/TestKit/v1` (about 330 MB) and reused after that. Delete the folder to free the space or force a regenerate. The generator is [`Sources/CRTMedia/TestKitGenerator.swift`](Sources/CRTMedia/TestKitGenerator.swift).

### Other ways to build and test
```bash
swift run CRTApp      # run from the command line
./Scripts/test.sh     # tests (Swift Testing); works with full Xcode or just the Command Line Tools
open Package.swift    # open in Xcode: scheme CRTApp, ⌘R to run, ⌘U to test (needs full Xcode)
```

## Control Deck Design

The Control Deck is styled as a dark instrument faceplate, inspired by Teenage Engineering hardware (no TE logos, product images or typefaces are used):

- **One accent:** a glossy orange, `#EC4301`. Orange marks only what is live or armed: lit pads, the active group, LIVE LOCK, HDMI output, MIDI learn.
- **Neutral faceplate:** near-black chassis and panels, warm off-white lowercase legends, numbered panels (`01 output`, `02 pads`, `03 fx`), black display windows for readouts.
- **Hardware-style controls:** keys, key-styled menus, square LEDs, and faders with tick marks.
- **Type:** [Doto](https://github.com/oliverlalan/Doto), a dot-matrix face with round dots, for the BPM, section and pad numbers; [Space Mono](https://github.com/googlefonts/spacemono) for everything else.

All colors, fonts, spacing and control styles live in [`Sources/CRTUI/CRTTheme.swift`](Sources/CRTUI/CRTTheme.swift). Views don't hard-code visual values; change the tokens there.

### Pop-out preview

To keep an eye on the output while the DJ software runs fullscreen, press **pop out** on the preview (or **⌘⇧P**, View menu). The preview moves into a small floating window that:

- stays on top, also over fullscreen apps in their own Space (e.g. Rekordbox in fullscreen),
- doesn't take keyboard focus from the DJ software when clicked or dragged,
- can be dragged anywhere and resized (it keeps 16:9),
- remembers its position and size, and reopens at launch if it was open when CRT quit.

Close it (or press **dock** in the Control Deck, or ⌘⇧P again) to put the preview back into the Control Deck.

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
- **+ / −** (next to ×2 / ÷2) nudge the beat forward or back in small steps to line it up with the music; **⌥-click** moves it by a whole beat.
- **tap** sets tempo and beat immediately. CRT goes back to following the music as soon as the detected tempo agrees with your taps, or after it has clearly disagreed for 8 seconds.
- **Beat 1 of the bar** is found from the music: the clap or snare on 2 and 4, and the extra kick and bass on 1. About 10–15 seconds after locking (roughly 6 bars), the first beat light lands on beat 1 and stays there; CRT only moves the bar when one position clearly wins for 2 seconds. Tracks without a backbeat or accent (some minimal techno) may stay where they locked. To set it by hand, **click the beat lights** right on the "one" of the music: that beat becomes beat 1 at once. (**⌥-click + / −** shifts by a whole beat too.) CRT keeps your choice for 8 seconds, then goes on detecting, so it moves the bar again only if the music clearly says otherwise. With the audio clock only (not Link or Pro DJ Link).

**Input key** (right of the audio display) shows what CRT hears: `in: rkbx` (Rekordbox only), `in: mix` (every app, notification sounds included: the fallback while Rekordbox isn't running; CRT switches to Rekordbox by itself as soon as it starts, and back to the mix if it quits) or `in: line`. Click it to toggle line-in.

**Stuck on `locking…`?** Check that the audio display shows a signal while Rekordbox plays. If it says `no signal`, macOS is blocking audio capture and CRT only receives silence: allow the app under **System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only** (**CRT** for the packaged app; Terminal or your editor when using `swift run`), then restart CRT. To see what detection hears, start CRT with logging; it prints one line per second:

```bash
CRT_TEMPO_LOG=1 dist/CRT.app/Contents/MacOS/CRTApp
```

How it works: the audio analyzer emits an onset-strength value (plus kick, snare and bass levels) every 256 samples ([`AudioAnalyzerDSP`](Sources/CRTAudio/AudioAnalyzerDSP.swift) → [`OnsetHistory`](Sources/CRTCore/OnsetHistory.swift)). Four times a second, [`TempoEstimator`](Sources/CRTClock/TempoEstimator.swift) autocorrelates the last 8 seconds, scores candidate tempos on up to eight beat multiples, and finds the beat phase. [`AudioBeatClockSource`](Sources/CRTClock/AudioBeatClockSource.swift) turns that into a steady beat clock, and [`DownbeatDetector`](Sources/CRTClock/DownbeatDetector.swift) scores the four positions of the bar over the last 16 seconds to find beat 1.

### Tempo bench

Runs audio through the real analyzer and clock offline, with simulated time:

```bash
swift run -c release CRTTempoBench              # synthetic scenarios with known tempo and beat 1 (pass/fail)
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

Limits on Rekordbox's side: a deck can't follow Link when the BPM is outside its ±100% tempo range, or when DVS is in REL or ABS mode. Users report that Rekordbox sometimes gets a playing deck's downbeat wrong, so CRT's beat LEDs can be correct for the Link session but off from the track. Use the nudge keys to line them up.

**At gigs:** Link has no master, so any Link app on the same network (Ableton Live, a phone app) can change the session tempo, and Rekordbox decks with deck LINK on will follow it. Run the DJ laptop on its own network, or make sure nothing else on it has Link turned on. If Link misbehaves, switch CRT's clock back to **audio**; your decks aren't affected either way.

Sources: [rekordbox FAQ: Ableton Link](https://rekordbox.com/en/support/faq/ableton-link), [Pioneer DJ community: Make Ableton Link bidirectional](https://community.pioneerdj.com/hc/en-us/community/posts/22976380697753/comments/22984247507993), [Pioneer DJ forums: Ableton Link sync issues](https://forums.pioneerdj.com/hc/fr/community/posts/9447177736729-Ableton-Link-Sync-Issues).

## Punch-In Pads

The 12 Group C pads are momentary punch-ins: hold a pad to engage its effect, release to drop it. Each pad can hold any effect from a 16-effect library. Assign them in **Settings (⌘,)**, from the **assign** key in the pads panel, or by right-clicking a pad. Assignments are saved with the show preset, and MIDI keeps working because the controller triggers pad slots (notes 60–71 in the default mapping), not fixed effects.

Pad pressure shapes the effect: velocity on the hit, then aftertouch while held if the controller sends it (poly aftertouch changes only its own pad, channel aftertouch all held pads). Without a controller, hold a pad in the pad mirror on a Force Touch trackpad and press harder. Each effect uses pressure in its own way (Settings shows it per pad): sizes for Code, Glyph, Tile and Type flash, slice length for the stutters, time depth for Slit-scan, and amount for the rest. On the K.O. II, pad velocity is off by default and there's no aftertouch: see the [setup guide](Docs/KO2_SETUP.md).

Some of the effects in more detail:

- **Code:** the image redrawn as ASCII art. Each character cell picks the printable ASCII character whose shape best matches that patch of the image, so edges become `/`, `|`, `_` and `(` and the picture stays recognisable. Pressure sets the character size, from about 320 characters across (light touch) to about 20 huge ones (hard press) at 1080p.
- **Glyph:** a glitchy glyph field in the image's colours; rows slip sideways on the beat and cells corrupt on snares. Pressure sets the glyph size.
- **Tile:** the screen as a grid of copies (2×2 to 8×8 with pressure) with thin gaps; odd rows and columns slide half a tile on alternate beats, and a few tiles mirror each bar.
- **Slit-scan:** each row of the picture comes from a slightly earlier moment (the top is live), so motion bends and melts. Pressure sets how far back the bottom reaches, up to about 0.8 s.
- **Type flash:** words slam in one per beat, in the Doto dot-matrix face with hot-pink and cyan offset copies. Type the words in **Settings (⌘,)** (comma-separated, up to 16; saved with the show preset). Pressure sets the text size.

## Scenes

Group D's keys (1–9 and ENTER on the K.O. II) hold **scenes**: a complete look you can recall in one hit.

- **Save:** click an empty scene pad in the Control Deck. **Replace:** right-click a scene → **update with current look**. **Clear:** right-click → **clear scene**. A scene holds the clip, the overlay, the source layer and the glitch generator with their amounts, every FX and CRT setting, the morph mode and the audio modulation routes.
- **Recall:** hit the pad. The scene's clip and overlay come back and the look fades across over a beat (right-click → **scene transition** to choose cut, 1 beat or 1 bar). Values glide; modes and generator kinds switch at the start, except that a source being turned on or off fades in or out.
- **Stays as it is:** the master dimmer, the deck crossfader, the macro knobs and the auto switch. A scene never darkens or flashes the room, and never jumps away from where your knobs are.
- The pad shows what the scene holds (e.g. `clip 7 · layer 3 · datamosh`), and the recalled scene stays lit.
- The punch-in pad layout isn't part of a scene, so the same pad always plays the same effect.

## Sets

A show can run several `.crtset` sets, e.g. one per DJ or one per part of the night, and switch between them without the picture stopping. The set keys sit in the header of the **output** panel: **‹ set name ›**.

- **Build the list:** **set → add sets…** (or **load set…**, which also switches to it). The list is kept on this Mac (the files stay where they are), and CRT reopens the last set on screen when it starts.
- **Switch:** **‹ ›**, the set menu, **⌘[ / ⌘]**, **⌘1…⌘9** for the first nine sets, or a MIDI note or knob (right-click **‹** or **›** → **midi learn**). The chosen set lights up (`→ name`) and goes live on the next bar line, once its opening clip is decoded. Choose it again to switch at once; choose the set on screen (or **⌘.**) to cancel.
- **On the switch:** the decks crossfade to the new set's opening scene (its lowest scene pad, else its first clip) and the look glides over a bar. The old set's overlay and any queued clip are dropped.
- **Stays as it is:** MIDI mappings (the first set loaded brings its own, after that the controller never changes mid-show), the master dimmer, the deck crossfader, the macro knobs, the auto switch and autopilot on/off. Held punch-ins keep going.
- **Edits during the show** (a saved scene, a punch-in assignment) are kept when you switch away and back, until CRT quits. **save set as…** writes the set on screen to a file.

## Autopilot

When you're busy at the decks, **autopilot** plays the punch-ins for you, in time with the music. Turn it on with the **autopilot** key in the top bar, the **`.`** key in group D on the K.O. II, or bind any note or knob with **right-click → midi learn autopilot**.

- **On the beat:** hits start on a beat and last 1, 2 or 4 beats.
- **Follows the track:** a big hit for a bar when a drop lands; 1/8 then 1/16 stutters at the end of each 4-bar phrase of a buildup; regular hits in a groove (twice as often in a drop); a soft, calm effect in a breakdown. Strength follows the energy of the music.
- **Amount** (right-click the key, or Settings):

  | amount | groove | drop | buildup stutter | breakdown |
  | :--- | :--- | :--- | :--- | :--- |
  | subtle | every 8 bars | every 4 bars | last bar | none |
  | low | every 4 bars | every 2 bars | last bar | every 8 bars |
  | mid | every 2 bars | every bar | last bar | every 8 bars |
  | high | every bar | every 2 beats | last 2 bars | every 4 bars |
  | max | every 2 beats | every beat | last 2 bars | every 4 bars |

  Hits are shorter on the busy amounts, so they still read as separate hits.
- **Uses your pads:** it picks from the effects on the group C pads, never the same one twice in a row. Untick **autopilot may use** for an effect in **Settings (⌘,)** to leave it out. Strobe and Blackout are left out by default.
- **You stay in charge:** hitting a punch-in yourself pauses autopilot for four bars.
- **Clips and scenes:** autopilot also changes the picture itself, on beat 1 of a bar:
  - **Clips (group A):** a new clip every phrase (16 bars; 8 or 32 under **right-click → clips every**), never during a buildup. It uses every loaded clip once before any repeats.
  - **Scenes (group D):** a saved scene on big moments: when a drop lands, or when the groove comes back after a breakdown of 4 bars or more. At most one scene every 16 bars. With no scenes saved, it only changes clips.
  - Changing a clip or recalling a scene yourself pauses clip and scene autopilot for a phrase.
  - Turn **punch-ins**, **clips** and **scenes** on or off separately with right-click on the key. For example, play the clips yourself and let autopilot do the FX.
- **Visible:** while it's on, the key is lit, the preview gets an orange border (also the pop-out preview over fullscreen DJ software) and the pads light up as it plays them.
- It needs music: with no audio signal it stays quiet. Settings are saved with the show preset.

## Clean key

When the picture gets messy mid-set, press **clean** (top bar, or **`0`** in group D on the K.O. II; right-click the key to bind another note or knob with MIDI Learn). In one press it:

- drops every punch-in, held or played by autopilot,
- turns the overlay off and fades the source layer and glitch generator out,
- resets the CRT, feedback and warp amounts to their calm defaults,
- pauses autopilot for four bars.

The clip keeps playing and the beat keeps running, and the master dimmer, deck position and morph mode stay as they are, so it's never a blackout. The key flashes when it fires.

## Third-Party Fonts

Both fonts are bundled unmodified in [`Sources/CRTUI/Resources/Fonts`](Sources/CRTUI/Resources/Fonts), each with its licence file, and are registered for the app process only at launch:

| Font | Copyright | Licence |
|---|---|---|
| Doto (`Doto-Variable.ttf`) | © 2024 The Doto Project Authors | SIL Open Font License 1.1 (`Doto-OFL.txt`) |
| Space Mono (`SpaceMono-Regular.ttf`, `SpaceMono-Bold.ttf`) | © 2016 The Space Mono Project Authors | SIL Open Font License 1.1 (`SpaceMono-OFL.txt`) |

## Documentation

- [EP-133 K.O. II MIDI setup guide](Docs/KO2_SETUP.md) (pad layout, velocity, troubleshooting)
- [Engine architecture](Docs/ARCHITECTURE.md)
