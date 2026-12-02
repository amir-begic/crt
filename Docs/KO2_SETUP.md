# Teenage Engineering EP-133 K.O. II — MIDI Setup Guide

`crt`'s default MIDI mapping is laid out for the EP-133 K.O. II. Connect it to the Mac over **USB-C**. It's class-compliant MIDI, so it needs no driver, and `crt` picks it up when it's plugged in. Other pad controllers work too: bind their pads with **MIDI Learn** (right-click a pad in the Control Deck).

## 1. Prepare the K.O. II

- **Channel:** nothing to set. `crt`'s default mappings listen on every MIDI channel, so the K.O. II's default (all groups on channel 1) works. Keep every pad on the same channel and its default note; a pad with its own channel or note set will trigger the wrong thing (see Troubleshooting).
- **Sounds:** leave a sound on every pad you play. A pad whose sound is set up so that it sends velocity 0 does nothing in `crt`. To keep the K.O. II quiet while it drives visuals, turn its volume down instead.
- **Velocity:** turn pad velocity on so hit strength reaches `crt` (see section 3).

## 2. Default layout

| Group | Notes | Pads in `crt` |
| :--- | :--- | :--- |
| **A** | 36–47 | **Clips** (latch): switch to clip 1–12 using the current morph transition, quantized to the beat grid. |
| **B** | 48–59 | **Overlays** (toggle): show or hide the ProRes 4444 alpha overlay on that pad. |
| **C** | 60–71 | **Punch-in FX** (momentary, velocity-sensitive): hold to engage the pad's effect. Default: CRT Overdrive, VHS Tear, Glyph, Beat Strobe, Code (ASCII art), 1/8 and 1/16 Stutter, RGB Split, Hue Flip, Tunnel, Zoom, Blackout. Reassign any pad from the 16-effect library (adds Tile, Slit-scan and Type flash) in **Settings (⌘,)** or the pad's right-click menu. |
| **D** | 72–83 | **Scenes** on keys 1–9 and ENTER: click an empty pad in the Control Deck to save the current look (clip, overlay, source, generator, FX, audio modulation); hit it to recall, gliding over a beat by default. The dimmer and macro knobs never change on recall. The recalled scene stays lit. **`.` turns autopilot on and off**, **`0` is clean** (drop all FX back to a clean picture); see the README. `ENTER` is reserved for a further control and is a scene until then. |

Tap tempo, ×2 / ÷2 and phase nudge (+ / −) are in the Control Deck's top bar.

**Pad order:** the K.O. II numbers each group's notes from the bottom row up:

| Key | `.` | `0` | `ENTER` | `1` | `2` | `3` | `4` | `5` | `6` | `7` | `8` | `9` |
| :--- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Note (group base +) | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 |

`crt`'s default mapping follows this, so each key triggers the pad with the same label in the Control Deck. Presets saved with older versions of `crt` are updated when they load; MIDI-learned notes are left unchanged.

**No media yet?** Start `crt` with `--test-kit` to fill every pad with labelled test clips, overlays and scenes (see the README).

## 3. Velocity, pressure and knobs

- **Velocity:** off by default on the K.O. II, which then sends every hit at velocity 100. Press **SHIFT + ERASE**, type **301** or **302** (the options are shown as `off`, `hi` and `lo`), then **ENTER**. With velocity on, hits range from about 40 to 125.
- **What pressure does:** each punch-in uses it in its own way. **Code**, **Glyph**, **Tile** and **Type flash** change size (light = fine, hard = big), the **stutters** halve their slice on a hard press, **Slit-scan** reaches further back in time, and the rest scale their amount. Settings (⌘,) shows it per pad.
- **Aftertouch:** the K.O. II doesn't send any. Holding and squeezing a pad, including its own punch-in FX, sends no poly or channel aftertouch and no CC, so the effect strength is set by how hard the pad is hit. TE support confirmed this matches the EP-133 [MIDI implementation chart](https://teenage.engineering/guides/ep-133/system#14.1-midi-refrence), and a feature request for it is with their engineers (December 2026). `crt` handles `POLY AT` / `CHAN AT` from controllers that send it, and a Force Touch trackpad gives the same hold-and-squeeze control on the pad mirror.
- **Knobs and fader:** the default mapping has `CC 12` → Macro X, `CC 13` → Macro Y and `CC 1` → crossfader. Check in the **MIDI log** what your knobs and fader actually send, and bind them with **MIDI Learn** if they differ.

## 4. Gig mode

The K.O. II's **lock mode** ([guide §14.3](https://teenage.engineering/guides/ep-133/system#14.3-lock-mode)) keeps a mistake on stage from sticking. You can still change things while it's on, but nothing is saved to projects, patterns, scenes, pads or settings. Restarting the K.O. II undoes every change made while locked.

**Before the show, unlocked:**

Check that velocity is on (section 3) and that pad notes and channels match the table above. Make any changes now: anything you change while locked is lost when the K.O. II restarts.

**At the show:**

1. Hold **MAIN** while you power on the K.O. II. The screen shows `LOK` for about a second.
2. In `crt`, import your clips, wait until every one has a thumbnail, then turn on **LIVE LOCK** in the Control Deck.
3. If something goes wrong on the K.O. II mid-set (for example a pad re-assigned or a setting changed by accident), power it off and on again while holding **MAIN**. It comes back with the saved setup, and `crt` picks up the K.O. II again when it reconnects. Your `crt` mappings are saved on the Mac, so a K.O. II restart doesn't touch them.

**Not yet tested:** TE's guide doesn't say whether lock mode changes what the K.O. II sends over MIDI. Try it once before the first gig. Power on locked, open the **midi log**, and check that these all still work:

- pad notes, with velocity changing with how hard you hit
- **FX** + pad punch-ins
- `CC 12` / `CC 13` from the knobs and `CC 1` from the fader
- switching pad groups

## 5. Troubleshooting

Open the Control Deck's **midi log** and press the pad.

- **Nothing appears:** check the USB connection; the pads panel shows the connected device next to its LED.
- **Only `NOTE OFF` appears** (a note-on with velocity 0, which MIDI treats as a release): the pad's sound on the K.O. II is set up so that it sends velocity 0. Check that pad's sound settings (**SHIFT + SOUND**) against a working pad, or copy a working pad's sound onto it.
- **The pad triggers something from another group** (for example, a group D pad sending channel 2, note 40, which `crt` reads as a group A clip): that pad's sound has its own MIDI channel or note. In **SHIFT + SOUND**, set them to match its neighbours (the table above gives the note), or copy a neighbouring pad's sound onto it.
- **The wrong pad in the same group lights up:** check that the preset uses the default mapping, or redo the pad with MIDI Learn.
