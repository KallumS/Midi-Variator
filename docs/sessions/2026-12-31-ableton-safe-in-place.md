# 2026-12-31 - 1.7's changes in the Ableton device

The user asked for 1.7's changes to be carried over to the Ableton version.

- `main` merged into the branch: the device and the MIDI Tool now carry the 1.7 engine, with Kalibre's key finder (0016) and chord names that read the same in every key.
- The REAPER fixes are in `mv_place.lua`, which the device does not use. Their counterparts in Live were found and fixed in the kit: decision 0019.
- New tests: `ableton/kit/test/safe_suite.js`, two in `test_device.js`, one in `tool_suite.js`. All failed on the old code. Eighteen deliberate breaks: one was missed at first (the loop's end put back) and got a test.
- `kit/test/max.js` can refuse a call, silently or with an error, and gives added notes ids of their own as Live does.
- The Ableton device's decision, 0016 on this branch, is now 0018: `main` had taken the number.
- Not done: opening it in Live; copying the changed kit to the other family repositories.
- Seen, not changed: selected notes are measured in bars of four beats whatever the song's meter (`clipNotes`).
