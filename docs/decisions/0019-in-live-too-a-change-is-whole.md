# 0019. In Live too, a change is whole, and This Clip replaces only what was taken

Taken 2026-12-31. Stands.

## Context

0017 made the REAPER script's changes whole or not at all. The Ableton device has its own writing code (`ableton/kit/live.js`), so none of that reached it by merging, and four of the same faults were there:

- **This Clip** removed every note in the loop, even when only some selected notes had been taken, and put the result at the loop's start rather than where they were.
- Muted notes, which are not varied, were removed with the rest. The MIDI Tool dropped them too.
- Live refuses most calls silently. A refused clip, track or set of notes was reported as added. A refused track was worse: the user's next track was renamed and written to in its place.
- What was made before a refusal stayed.

## Decision

- **Selected notes are replaced where they were**, by note id, and nothing else is touched. The device remembers the ids it last wrote, so a second Insert replaces the first; if Undo brought the originals back, those are found instead. If neither is whole, it says so and changes nothing.
- Without a selection, or in another clip, the result takes the place of the notes heard in the loop. **Muted notes and notes outside the loop stay.** If the result is longer than the loop and hidden notes lie where it would go, it refuses and suggests New Clip.
- **Each thing made is checked, and `whole()` takes everything back** if one fails, inside the same undo step. If taking back fails too, the message says to use Undo in Live.
- A loop that isn't a whole number of beats keeps its length.

## What did not carry over

Live has no pooled MIDI, so there is nothing to separate. A Live clip keeps its own mute and envelopes because This Clip rewrites its notes and never replaces the clip. Loops are read from the loop itself, so REAPER's start-offset fault has no equivalent. The undo step was already closed on an error.

## Consequences

- `ableton/kit/test/safe_suite.js` holds this for any device built on the kit, with refusals both silent and thrown.
- The kit is shared: the other family repositories still have the old `live.js` until it is copied to them.
- Not opened in Live. The calls and note fields are from Cycling '74's reference; how Live refuses them is assumed.
