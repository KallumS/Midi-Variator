# Midi Variator for Ableton Live

A Max for Live MIDI effect. The variations come from `reascripts/mv_vary.lua` and `mv_theory.lua`, the same files the REAPER script runs, unchanged.

**Its colours are Live's**, after Ableton Live 8's default theme: neutral greys and one amber for what is on, so it sits beside Live's own devices. The REAPER version keeps the house scheme's yellow.

## Installing

Needs **Live 12.1 or later with Max for Live** (Live Suite, or Standard with
the add-on): the device runs on Max 9's JavaScript engine (`[v8ui]`).

1. Copy `Midi Variator.amxd`, `MidiVariator.js` and `MidiVariator.maxpat` into one folder, for
   example `Music/Ableton/User Library/Presets/MIDI Effects/Max MIDI Effect/`. The `.amxd` finds
   `MidiVariator.js` beside it.
2. Drag `Midi Variator.amxd` onto a MIDI track, in front of an instrument.
3. Optional: open it in the Max editor and click **Freeze Device**, then save.
   The device then carries the script inside it and can be moved on its own.

## Using it

![Midi Variator in Live, drawn by the device's own code on a stand-in for Max](window.png)

| | |
| --- | --- |
| **Use Clip** | Takes the clip open in Detail View: its selected notes if any are selected (from the bar they start in), otherwise every note in its loop. The key is heard in the music, so there is no key to set. On a track with a Drum Rack the clip is varied as drums. |
| The middle | The engine's settings, only the ones that apply. Click the right of a value for the next, the left for the one before, or drag up and down. **Part** appears when a result has several parts: all of them, or one. |
| The list | Variations of the clip, each made from the original, with what changed and how much it keeps. Click one to hear it on the track's instrument. |
| **New Ideas** | Asks again, with a new number. |
| **Play** | Plays the chosen result again, or stops it. |
| **Insert** | Puts the chosen result where the button beside it says: **New Clip** (the first free slot on this track, from the selected scene down), **Arrangement** (at the insert marker; Live 12.2 or later) or **This Clip** (in the clip open in Detail View). If you took selected notes from that clip, only those are replaced, where they were; otherwise the notes in its loop are. Muted notes and notes outside the loop stay. A result with several parts puts the first on this track and each of the others on a new MIDI track beside it, named for the part. One undo step. If Live refuses any part of it, all of it is taken back and the status line says so. |

The settings and the key are saved with the Live set.

## In the clip view's Transform panel

![Midi Variator in Live's Transform panel, on a clip in E flat minor](tool/window.png)

`ableton/tool/` has Midi Variator as a **MIDI Tool** too: Live 12 lists it under **Transform** in a MIDI clip's view, beside Live's own. It needs Live 12.1 or later with Max for Live, as the device does.

1. Copy `Midi Variator.amxd` and `MidiVariatorTool.js` from `ableton/tool/` into one folder of your User Library, for example `User Library/MIDI Tools/Max Transformations/`, keeping the `.js` beside the `.amxd`.
2. Open a MIDI clip, open **Transform** in the clip view, and choose Midi Variator.
3. Select the notes to change, set the panel, and click **Transform**.

| | |
| --- | --- |
| **Variation** | One of eight variations; each click of **Transform** brings a new eight, because Live hands the tool a new seed each time. |
| The rest | The engine's settings, as on the device, six to a page: click the right of a line for the next value, the left for the one before, or drag up and down. **‹** and **›** turn the page. A change writes again at once while Live's **Auto** is on; otherwise click **Transform** again. |

The selected notes (or the notes in the time selection) are replaced by the variation. Muted notes stay as they are.

`python3 ableton/kit/build.py ableton/tool/tool.json` builds it from the same engine, adapter and kit as the device (`ableton/kit/miditool.js`), and `node --test ableton/tests/test_tool.js` runs it on a pretend Max: the file is a MIDI Tool of its kind, wired from `live.miditool.in` to `live.miditool.out`; what it writes stays inside the time selection; the same apply gives the same notes; a changed setting asks Live to apply again; the settings are kept with the set. `node ableton/tool/window.js` redraws its picture.

## How it is built

`ableton/device.json` describes the device; `python3 ableton/kit/build.py
ableton/device.json` writes the `.amxd`, the `.maxpat` and the script bundle
`MidiVariator.js`. The bundle is Middaw's Lua 5.4 runtime, the engine, the Noterator adapter (`ableton/adapters/`) and the shared window (`ableton/kit/generator.js`). See `ableton/kit/VENDORED.md`.

`node --test ableton/tests/test_device.js` runs the device on a pretend Max and a pretend Live set: every setting stepped through, hearing a result (every note started is stopped), each way of inserting, a full track refused, and saving and restoring with the set. Its own tests check the key heard in the clip, selected notes taken from their bar, and a Drum Rack's clip varied as drums. `node ableton/window.js` redraws the picture above from the device's own drawing code (it needs Playwright's Chromium).

## Limits

- The MIDI Tool has not been opened in Live either. Its file type is the one Ableton's own `maxdevtools` names; how Live hands it the notes and the context (`live.miditool.in`) comes from a working open-source tool, not from Cycling '74's reference, which could not be reached from where this was built.
- **It has not been opened in Live yet.** It is tested in Node against a stand-in for Max and the Live Object Model; nothing has run in Max. If the `.amxd` will not open, open `MidiVariator.maxpat` in Max and save it as a device.
- Results are heard on whatever instrument is after the device, a few milliseconds late at worst: Max's JavaScript runs off the audio thread.
- Parts put on new tracks have no instrument yet: a device cannot load one.
- The REAPER script's Replace and the CC lanes it carries are not here: Live's own clip envelopes stay on the clip, and This Clip replaces the notes.
