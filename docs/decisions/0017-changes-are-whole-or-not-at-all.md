# 0017. A change to the project is whole, or it does not happen

Taken 2026-12-30. Stands. Replaces how 0005 tells a pooled item, and what it
does with one.

## Context

A review found that varying in place could lose music: notes outside a trimmed
item's edges were deleted, a note REAPER refused was never noticed, an error
left the undo step and the screen refresh open, a replaced item came back
unmuted, and a looped item starting part-way into its source was read short.

Checking it found the largest fault. `canRewrite` took `POOLEDEVTS` in an
item's chunk to mean "shared". REAPER writes that id for **every** MIDI item:
all 45 in two of the user's projects had one, none of them shared. So every
item was replaced, never rewritten, and lost its take FX, extra takes and
muted notes. The mock gave the id only to pooled items, so it agreed.

What REAPER 7.86 does was then seen by running it, not assumed:

- The source is `<SOURCE MIDIPOOL` in every item of a pool, only while two or
  more share it. Alone again, it is `<SOURCE MIDI`.
- Setting an item's chunk with a new `POOLEDEVTS` id makes it independent and
  keeps the item, its take, effects, mute and extension data.
- Setting the old chunk back restores it exactly, and pools it again.
- `MIDI_InsertNote` cuts a PPQ position down to a whole number.

## Decision

- **Everything that changes the project goes through `change`**: one undo
  block and one refresh, always closed; each step puts its opposite on a list
  first; every note, controller and chunk is checked; on any refusal or error
  the list is run backwards and `FAILED` returned. An in-place change is put
  back by its chunk, a new item by deleting it. Replaced items are deleted last.
- **A pooled item is separated, then rewritten where it is.** Only an item
  that plays a `.mid` file, or loops, is replaced.
- **Only the notes an item plays are replaced.** The stretch and the notes it
  held, whole, are kept in `P_EXT:MidiVariatorFull` in the take's own PPQ, so
  *Put Back* is exact even after the item is moved, trimmed or extended.
- An item REAPER cannot describe is left alone, and the change fails.

## Consequences

- Take FX, extra takes, muted notes, text events and CC curves now survive
  varying in place, pooled or not. In an item with several takes, separating
  it separates every pooled take.
- A replaced item keeps its mute, its muted notes and, unless it loops, the
  music outside its edges. It still loses take FX, extra takes, text events
  and curves. A loop is written out as what is heard; a part of its source
  that no pass reaches is not kept.
- Variations from 1.6 and before have no stretch: all their unmuted notes are
  replaced, as before. What an older version already lost cannot come back.

## Alternatives

**Count the items sharing each id.** Needs every chunk in the project;
`MIDIPOOL` says the same. Rejected.

**Leave rollback to REAPER's undo.** It would also undo whatever the user did
if the block recorded nothing. Rejected.
