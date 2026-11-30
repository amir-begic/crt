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
     - **Group D (Scenes & Transport Macros):** Channel `4` (Notes `72–83`)
   - Setting a pad's sound slot to `000` (empty) sends MIDI notes without wasting internal audio voices.

## 2. Default `crt` Performance Layout

| K.O. II Group | Mode | Default Behavior in `crt` |
| :--- | :--- | :--- |
| **Group A** (12 Pads) | **Latch** (Optional Beat Quantize) | Instant switch to Video Clip `1–12` via active Morph Transition |
| **Group B** (12 Pads) | **Toggle / Momentary** | Layer ProRes 4444 alpha overlays, logos, & procedural oscilloscopes |
| **Group C** (12 Pads) | **Momentary Punch-In FX** | Hold to engage CRT Overdrive, VHS Glitch, Liquid Melt, Beat Strobe, Kaleidoscope, 1/8 Stutter, Invert Flash, Blackout |
| **Group D** (12 Pads) | **Macros & Scenes** | Tap Tempo, Phase Nudge ±, Morph Mode Cycle, Auto-Energy Toggle, Instant Scene Recall |

## 3. Expression, Fader & Knobs Reality Check

- **Velocity Expression:** Every Punch-In FX pad responds to **pad velocity** — tap gently for subtle texture or slam the pad for maximum intensity.
- **FX Knobs (OS 2.5+):** `CC 12` (FX Knob X) and `CC 13` (FX Knob Y) map directly to Master FX Macro X & Y in `crt`.
- **Fader Note:** On stock EP-133 firmware, the physical fader primarily modulates internal audio engine parameters and may not emit user-assignable MIDI CC. Use **`crt`'s built-in MIDI Monitor + 1-Click MIDI Learn** to verify and bind any CC, Note, Velocity, or Aftertouch message your firmware sends—or pair with the Control Deck's trackpad fader / any secondary USB MIDI knob box.
