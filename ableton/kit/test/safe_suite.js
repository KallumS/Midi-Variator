/* A change to the Live set is whole, or it does not happen: the tests of
 * live.js's writing, which every generator device shares.
 *   require('../kit/test/safe_suite.js')({ bundle })
 * Refusals are silent, as most of Live's are, and thrown. */
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { load, liveSet } = require('./max.js');

const note = (pitch, start, extra) => Object.assign({ pitch, start_time: start, duration: 1, velocity: 100 }, extra || {});
const NEW = [{ start: 0, len: 1, pitch: 80, vel: 90 }, { start: 1, len: 1, pitch: 81, vel: 90 }];
const MORE = [{ name: 'Two', notes: NEW }, { name: 'Three', notes: NEW }];
const bare = (list) => list.map((n) => { const c = Object.assign({}, n); delete c.note_id; return c; })
  .sort((a, b) => a.start_time - b.start_time || a.pitch - b.pitch);
const at = (c) => bare(c.notes).map((n) => n.pitch + '@' + n.start_time);

module.exports = function (o) {
  function live(notes, extra, opts) {
    const set = liveSet(Object.assign({ tracks: 2 }, opts || {}));
    const c = set.clip(8, notes || [], extra);
    set.open(c);
    return { set, c, L: load(o.bundle, { set }).ctx.Live };
  }
  function select(c, pitches) { c.selected = c.notes.filter((n) => pitches.includes(n.pitch)).map((n) => n.note_id); }

  test('This Clip: selected notes are replaced where they were, and the rest stay', () => {
    const { c, L } = live([note(40, 0), note(60, 4), note(62, 5), note(41, 5), note(42, 7)]);
    select(c, [60, 62]);
    const taken = L.clipNotes();
    c.selected = [];
    const r = L.replaceInClip(NEW, taken.beats, taken);
    assert.ok(r.ok, r.message);
    assert.deepStrictEqual(at(c), ['40@0', '80@4', '41@5', '81@5', '42@7']);
    assert.strictEqual(c.props.loop_end, 8);
  });

  test('This Clip: another result takes the place of the last one, not a place on top of it', () => {
    const { c, L } = live([note(40, 0), note(60, 4)]);
    select(c, [60]);
    const taken = L.clipNotes();
    L.replaceInClip(NEW, taken.beats, taken);
    const r = L.replaceInClip([{ start: 0, len: 1, pitch: 90, vel: 90 }], taken.beats, taken);
    assert.ok(r.ok, r.message);
    assert.deepStrictEqual(at(c), ['40@0', '90@4']);
  });

  test('This Clip: selected notes that have gone are said to be gone, and nothing changes', () => {
    const { c, L } = live([note(40, 0), note(60, 4), note(62, 5)]);
    select(c, [60, 62]);
    const taken = L.clipNotes();
    c.notes = c.notes.filter((n) => n.pitch !== 62);
    const r = L.replaceInClip(NEW, taken.beats, taken);
    assert.ok(!r.ok);
    assert.match(r.message, /Use Clip/);
    assert.deepStrictEqual(at(c), ['40@0', '60@4']);
  });

  test('This Clip: selected notes outside the loop are replaced there', () => {
    const { c, L } = live([note(40, 0), note(60, 12)]);
    select(c, [60]);
    const taken = L.clipNotes();
    assert.ok(L.replaceInClip(NEW, taken.beats, taken).ok);
    assert.deepStrictEqual(at(c), ['40@0', '80@12', '81@13']);
    assert.strictEqual(c.props.loop_end, 8, 'the loop is as it was');
  });

  test('This Clip: muted notes and notes outside the loop stay', () => {
    const { c, L } = live([note(39, 0), note(60, 4), note(61, 5, { mute: 1 }), note(70, 12)], { loop_start: 4, loop_end: 8 });
    const taken = L.clipNotes();
    assert.strictEqual(taken.notes.length, 1);
    assert.ok(L.replaceInClip(NEW, taken.beats, taken).ok);
    assert.deepStrictEqual(at(c), ['39@0', '80@4', '61@5', '81@5', '70@12']);
  });

  test('This Clip: a longer result lengthens the loop, but not over notes hidden after it', () => {
    const a = live([note(60, 0)]);
    assert.ok(a.L.replaceInClip(NEW, 12).ok);
    assert.strictEqual(a.c.props.loop_end, 12);
    const b = live([note(60, 0), note(70, 9)]);
    const r = b.L.replaceInClip(NEW, 12);
    assert.ok(!r.ok);
    assert.match(r.message, /after its loop/);
    assert.deepStrictEqual(at(b.c), ['60@0', '70@9']);
    assert.strictEqual(b.c.props.loop_end, 8);
  });

  test('This Clip: a loop that starts before beat 0 is written where it is', () => {
    const { c, L } = live([note(60, -4)], { loop_start: -4, loop_end: 4 });
    assert.ok(L.replaceInClip(NEW, 8, L.clipNotes()).ok);
    assert.deepStrictEqual(at(c), ['80@-4', '81@-3']);
  });

  for (const throws of [false, true]) {
    const how = throws ? 'with an error' : 'silently';
    for (const fn of ['add_new_notes', 'remove_notes_by_id']) {
      test('This Clip: ' + fn + ' refused ' + how + ' leaves the clip as it was, and says so', () => {
        const { set, c, L } = live([note(60, 0, { probability: 0.5, velocity_deviation: 7, release_velocity: 20 }), note(61, 1, { mute: 1 })]);
        const before = bare(c.notes);
        set.throws = throws;
        // The older way round takes a list in one argument, so a refusal has to outlast both.
        set.fail[fn] = 1;
        if (fn === 'remove_notes_by_id') c.fns.remove_notes_by_id = () => { if (throws) throw new Error('refused'); };
        const r = L.replaceInClip(NEW, 12, L.clipNotes());
        assert.ok(!r.ok, 'it says it did not work');
        assert.match(r.message, /nothing was changed/);
        assert.deepStrictEqual(bare(c.notes), before);
        assert.strictEqual(c.props.loop_end, 8);
        assert.strictEqual(set.undo, set.undoEnds, 'the undo step is closed');
      });
    }
    for (const [fn, n] of [['create_clip', 1], ['create_clip', 3], ['add_new_notes', 1], ['add_new_notes', 2], ['create_midi_track', 1], ['create_midi_track', 2]]) {
      test('New Clip: ' + fn + ' number ' + n + ' refused ' + how + ' leaves no clip and no track behind', () => {
        const { set, L } = live();
        const names = set.tracks.map((t) => t.props.name);
        set.throws = throws;
        set.fail[fn] = n;
        const r = L.newClip(NEW, 4, 'One', MORE);
        assert.ok(!r.ok, 'it says it did not work');
        assert.match(r.message, /nothing was changed/);
        assert.deepStrictEqual(set.tracks.map((t) => t.props.name), names);
        for (const t of set.tracks) for (const s of t.kids.clip_slots) assert.ok(!s.kids.clip, 'a clip was left');
        assert.strictEqual(set.undo, set.undoEnds, 'the undo step is closed');
      });
    }
    for (const [fn, n] of [['create_midi_clip', 2], ['add_new_notes', 1], ['add_new_notes', 3], ['create_midi_track', 1]]) {
      test('Arrangement: ' + fn + ' number ' + n + ' refused ' + how + ' leaves nothing behind', () => {
        const { set, L } = live();
        set.throws = throws;
        set.fail[fn] = n;
        const r = L.arrangementClip(NEW, 4, 'One', MORE);
        assert.ok(!r.ok, 'it says it did not work');
        assert.match(r.message, /nothing was changed/);
        assert.strictEqual(set.tracks.length, 2);
        assert.strictEqual(set.arrangement.length, 0);
        assert.strictEqual(set.undo, set.undoEnds, 'the undo step is closed');
      });
    }
    test('New Track: a refusal ' + how + ' leaves no track behind', () => {
      const { set, L } = live();
      set.throws = throws;
      set.fail.add_new_notes = 2;
      const r = L.newTrackClip(NEW, 4, 'One', MORE);
      assert.ok(!r.ok);
      assert.strictEqual(set.tracks.length, 2);
    });
  }

  test('This Clip: a loop Live will only lengthen part of the way is put back, with the notes', () => {
    const { set, c, L } = live([note(60, 0)]);
    const put = set.setProp;
    set.setProp = (obj, prop, args) => put(obj, prop, prop === 'loop_end' ? [Math.min(args[0], 10)] : args);
    const r = L.replaceInClip(NEW, 12);
    assert.ok(!r.ok);
    assert.match(r.message, /nothing was changed/);
    assert.strictEqual(c.props.loop_end, 8);
    assert.deepStrictEqual(at(c), ['60@0']);
  });

  test('A clip that can’t be read is not changed', () => {
    const { c, L } = live([note(60, 0)]);
    c.fns.get_notes_extended = () => undefined;
    const r = L.replaceInClip(NEW, 8);
    assert.ok(!r.ok);
    assert.deepStrictEqual(at(c), ['60@0']);
  });

  test('When the clip can’t be put back either, it says to use Undo', () => {
    const { c, L } = live([note(60, 0)]);
    c.fns.add_new_notes = () => {};
    const r = L.replaceInClip(NEW, 8);
    assert.ok(!r.ok);
    assert.match(r.message, /Undo/);
    assert.doesNotMatch(r.message, /nothing was changed/);
  });
};
