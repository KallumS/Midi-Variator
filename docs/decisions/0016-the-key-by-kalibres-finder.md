# 0016. The key is found by Kalibre's finder

Taken 2026-12-24. Stands.

## Context

`mv_theory.lua` is Midi Suggester's `ms_theory.lua`, copied. That one now finds
keys and chords with Kalibre's finder (Midi Suggester's 0010, Kalibre's 0232).

## Decision

Copy it again, unchanged, below its heading.

## Consequences

- A progression that ends away from home (ii V I IV) is read in its own key,
  not in the one it ends on.
- The scale is still the seven notes the music is made of (0004); the key only
  breaks ties, as before. Broken chords are still read by the bar (0009).

## Alternatives

None: the copy is kept the same as Midi Suggester's on purpose.
