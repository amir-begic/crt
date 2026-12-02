# Teenage Engineering EP-133 K.O. II — Live MIDI Setup Guide

Connect your **EP-133 K.O. II** directly to your MacBook M4 via **USB-C** (class-compliant MIDI — no drivers needed).

## 1. Create a Silent "Visual Controller" Project on the K.O. II

So your pads trigger visuals in `crt` without firing internal drum samples:

1. Switch to an empty Project slot on the K.O. II (e.g., Project `9`).
2. Hold **`SHIFT` + `SOUND`** to enter Sound Edit mode.
3. For each pad you want to use as a pure MIDI trigger:
   - Press **`+` / `-`** until you reach the MIDI settings (`mid. chn`).
   - Turn **Knob X** to assign MIDI channels cleanly by Group:
     - **Group A (Base Video Clips):** Channel `1` (or Omni, Notes `36–47`)
     - **Group B (Overlays & Procedural Layers):** Channel `2` (Notes `48–59`)
     - **Group C (Momentary Punch-In FX):** Channel `3` (Notes `60–71`)
     - **Group D (Scenes):** Channel `4` (Notes `72–83`)
   - Setting a pad's sound slot to `000` (empty) sends MIDI notes without wasting internal audio voices.

## 2. Default `crt` Performance Layout

| K.O. II Group | Mode | Default Behavior in `crt` |
| :--- | :--- | :--- |
| **Group A** (12 Pads) | **Latch** (Optional Beat Quantize) | Instant switch to Video Clip `1–12` via active Morph Transition |
| **Group B** (12 Pads) | **Toggle / Momentary** | Layer ProRes 4444 alpha overlays, logos, & procedural oscilloscopes |
| **Group C** (12 Pads) | **Momentary Punch-In FX** | Hold to engage the effect assigned to the pad. Default: CRT Overdrive, VHS Tear, Glyph, Beat Strobe, Code (ASCII art), 1/8 and 1/16 Stutter, RGB Split, Hue Flip, Tunnel, Zoom, Blackout. Reassign any pad from the 16-effect library (adds Tile, Slit-scan and Type flash) in **Settings (⌘,)** or the pad's right-click menu. |
| **Group D** (12 Pads) | **Scenes** | 12 scenes: click an empty pad to save the current look (clip, overlay, FX), hit it to recall. The recalled scene stays lit. Tap tempo is the **tap** key in the top bar. |

**Pad order:** the K.O. II numbers each group's notes from the bottom row up, measured on the device:

| Key | `.` | `0` | `ENTER` | `1` | `2` | `3` | `4` | `5` | `6` | `7` | `8` | `9` |
| :--- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Note (base +) | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 |

`crt`'s default mapping follows this, so each key triggers the pad with the same label in the Control Deck. Presets saved before this was fixed are migrated when they load (MIDI-learned notes are left unchanged).

**A pad does nothing in `crt`?** Check the MIDI log. If that pad only ever shows `NOTE OFF` (the K.O. II sends a note-on with velocity 0, which MIDI treats as a release), the problem is the pad's setup on the K.O. II, not `crt`. Fix that pad's sound settings on the device until a press shows `NOTE ON … vel=` above 0.

**A pad triggers something from another group?** That pad's sound has its own MIDI channel or note set on the K.O. II (seen: a group D pad sending channel 2, note 40, which `crt` reads as a group A clip). In **SHIFT + SOUND**, set its MIDI channel and note to match its neighbours (the table above gives the note), or copy a neighbouring pad's sound onto it.

## 3. Expression, Fader & Knobs Reality Check

- **Pad Pressure:** Punch-in pads respond to **pad velocity**, and to **aftertouch** while held if your firmware sends it. Each effect uses pressure in its own way: **Code**, **Glyph**, **Tile** and **Type flash** change size (light touch = fine, hard press = big), the **stutters** halve their slice on a hard press, **Slit-scan** reaches further back in time, and the rest scale their amount. Settings (⌘,) shows what pressure does on each pad.
  - **Turn pad velocity on:** it is **off by default** on the K.O. II, which then sends a fixed velocity. Press **SHIFT + ERASE** to open system settings, type **301** (`pad vel hi`, soft touch) or **302** (`pad vel lo`, vigorous playing), then **ENTER**.
  - **Aftertouch:** not sent. Measured with a raw MIDI monitor (02.12.2026): holding and squeezing pads, including the K.O. II's own punch-in FX, sends no poly or channel aftertouch and no CC, so the pressure is set by how hard the pad is hit. `crt` still handles `POLY AT` / `CHAN AT` if a firmware update ever adds it.
- **FX Knobs (OS 2.5+):** `CC 12` (FX Knob X) and `CC 13` (FX Knob Y) map directly to Master FX Macro X & Y in `crt`.
- **Fader Note:** On stock EP-133 firmware, the physical fader primarily modulates internal audio engine parameters and may not emit user-assignable MIDI CC. Use **`crt`'s built-in MIDI Monitor + 1-Click MIDI Learn** to verify and bind any CC, Note, Velocity, or Aftertouch message your firmware sends—or pair with the Control Deck's trackpad fader / any secondary USB MIDI knob box.
