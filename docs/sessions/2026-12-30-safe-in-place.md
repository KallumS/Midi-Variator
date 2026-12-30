# 30 December 2026: safe in place (1.7)

An outside review reported six faults in `mv_place`. All six were real.
Checking them against the user's own projects found a seventh, the largest:
the pooled test was true of every MIDI item, so nothing was ever rewritten in
place. Decision [0017](../decisions/0017-changes-are-whole-or-not-at-all.md).

- **REAPER can be run for real from here.** A second instance with
  `-newinst -nosplash -cfgfile <scratch>/reaper.ini -new` keeps its own
  settings folder, and runs `Scripts/__startup.lua` from it. It needs an empty
  `vstpath_arm64` (or it scans plug-ins) and `[audioconfig] mode=2` (or it can
  stop on an audio device message). Two probes settled how pooling works
  before any code was written; a third ran the finished `mv_place`.
- **The mock had agreed with the bug**: it gave a pool id only to pooled
  items. It now pools as REAPER does, and can be told to refuse or raise.
- Twelve sabotages with `tools/bite.sh`, one or more for each fault: all bit.
- **Not done:** the window itself has not been tried in REAPER. 1.7 was
  released the same day, at the user's word.
