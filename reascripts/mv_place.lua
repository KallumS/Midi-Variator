--[[ Midi Variator - everything that talks to REAPER.

     Reading a MIDI item, putting variations of it into the project, and
     rewriting items in place. Nothing here draws, so tests/test_place.lua
     can run it against a REAPER that only records what it is asked to do.

     Every signature used here was checked against REAPER's API
     documentation, not guessed: TimeMap_GetTimeSigAtTime returns
     num, denom, tempo with no retval in front; TimeMap_QNToMeasures returns
     the measure index first and the measure's start and end after it;
     MIDI_InsertCC has no noSort argument, unlike MIDI_InsertNote.

     Every variation is a NEW MIDI item made with CreateNewMIDIItemInProj,
     never a copy of the original item. A copy could share the original's
     MIDI (a pooled "ghost" copy, or a .mid file on disk that both point at),
     and then changing the copy would change the original too. See decision
     0002.
]]

local M = {}

M.OK, M.NOTHING, M.NO_ITEM, M.FAILED = 0, 1, 2, 3

-- Where a variation keeps its original. On the item, so it travels with it.
M.EXT = "P_EXT:MidiVariator"
-- The stretch of the take a variation was written into, and the notes it took
-- the place of, whole - even where they ran past the item's edges.
M.FULL = "P_EXT:MidiVariatorFull"

-- The engine, for keeping an original inside an item (encode/decode).
-- Handed in by whoever loads this file, so this file needs no path.
local V
function M.use(engine) V = engine end

------------------------------------------------------------------------------
-- Changing the project safely (decision 0017)
--
-- Every change to the project goes through `change`: one undo step, always
-- closed, and all or nothing. Whatever is done puts its opposite on the
-- `undo` list first; if REAPER refuses a step, or anything raises, the
-- list is run backwards.
------------------------------------------------------------------------------

M.lastError = nil    -- why the last change failed, in words
M.halfDone = false   -- true if putting things back failed too

-- Stops the change unless REAPER did what it was asked.
local function must(done, what)
  if not done then error({ what = what }, 0) end
  return done
end

local function reason(err)
  if type(err) == "table" then return err.what end
  return (tostring(err):gsub("^.-([^/\\]+:%d+: )", "%1"))
end

local function rollBack(undo)
  for i = #undo, 1, -1 do
    if undo[i] then
      local ran, done = pcall(undo[i])
      if not ran or done == false then M.halfDone = true end
    end
  end
end

-- Runs body(undo). Returns what it returns, or FAILED and 0.
local function change(name, body)
  M.lastError, M.halfDone = nil, false
  local undo = {}
  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  local ran, result, count = pcall(body, undo)
  if not ran then
    M.lastError = reason(result)
    rollBack(undo)
    result, count = M.FAILED, 0
  end
  reaper.PreventUIRefresh(-1)
  reaper.Undo_EndBlock(name, -1)
  reaper.UpdateArrange()
  return result, count
end

------------------------------------------------------------------------------
-- Reading
------------------------------------------------------------------------------

-- The beat the ear counts in, in quarter notes: a quarter in 4/4, an eighth
-- in 5/8, a dotted quarter in 6/8 and 12/8. (Midi Suggester's rule.)
function M.pulse(num, den)
  if den == 8 and num % 3 == 0 and num > 3 then return 1.5 end
  return 4 / den
end

local function valid(ptr, kind)
  if not ptr then return false end
  if reaper.ValidatePtr2 then return reaper.ValidatePtr2(0, ptr, kind) end
  return true
end

-- The selected MIDI items, in the order REAPER lists them.
function M.selectedItems()
  local items = {}
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
    local item = reaper.GetSelectedMediaItem(0, i)
    local take = item and reaper.GetActiveTake(item)
    if take and reaper.TakeIsMIDI(take) then items[#items + 1] = item end
  end
  return items
end

-- The item's source length in quarter notes, for a looped item.
local function sourceQN(take, pos, startQN)
  local len, isQN = reaper.GetMediaSourceLength(reaper.GetMediaItemTake_Source(take))
  if not len or len <= 0 then return nil end
  if isQN then return len end
  return reaper.TimeMap2_timeToQN(0, pos + len) - startQN
end

--[[  Every copy of a take position that the item plays: once, or once per
      pass of the loop for an item that plays past its source's end - which
      an item starting part-way into its source does even when it is no
      longer than the source. Returns a function giving, for a PPQ position,
      the list of positions in quarter notes from the item's start. ]]
local function passes(item, take, pos, startQN, lengthQN)
  local L
  local sourceStart = reaper.MIDI_GetProjQNFromPPQPos(take, 0) - startQN
  if reaper.GetMediaItemInfo_Value(item, "B_LOOPSRC") == 1 then
    L = sourceQN(take, pos, startQN)
    if L and sourceStart + L >= lengthQN - 1e-6 then L = nil end
  end
  return function(ppq)
    local rel = reaper.MIDI_GetProjQNFromPPQPos(take, ppq) - startQN
    if not L then return { rel } end
    local out = {}
    for k = -1, math.ceil((lengthQN - sourceStart) / L) + 1 do out[#out + 1] = rel + k * L end
    return out
  end, L
end

-- The unmuted notes the item plays (or, with `wantMuted`, the muted ones it
-- would), from its own start, cut to its edges.
local function readNotes(item, take, pos, startQN, lengthQN, wantMuted)
  local at = passes(item, take, pos, startQN, lengthQN)
  local notes = {}
  local _, count = reaper.MIDI_CountEvts(take)
  for i = 0, count - 1 do
    local ok, _, muted, sp, ep, chan, pitch, vel = reaper.MIDI_GetNote(take, i)
    if ok and muted == (wantMuted or false) then
      local len = reaper.MIDI_GetProjQNFromPPQPos(take, ep) - reaper.MIDI_GetProjQNFromPPQPos(take, sp)
      for _, s in ipairs(at(sp)) do
        local a, b = math.max(0, s), math.min(lengthQN, s + len)
        if b - a > 1e-6 then
          notes[#notes + 1] = { pitch = pitch, start = a, len = b - a, vel = vel, chan = chan }
        end
      end
    end
  end
  table.sort(notes, function(a, b)
    if a.start ~= b.start then return a.start < b.start end
    return a.pitch < b.pitch
  end)
  return notes
end

-- The CC, pitch bend, program and aftertouch events the item plays, from
-- its own start, so a variation keeps the original's pedal and bends.
local function readCCs(item, take, pos, startQN, lengthQN)
  local at = passes(item, take, pos, startQN, lengthQN)
  local out = {}
  local _, _, ccs = reaper.MIDI_CountEvts(take)
  for i = 0, (ccs or 0) - 1 do
    local ok, _, muted, ppq, chanmsg, chan, m2, m3 = reaper.MIDI_GetCC(take, i)
    if ok then
      for _, s in ipairs(at(ppq)) do
        if s >= -1e-9 and s < lengthQN - 1e-9 then
          out[#out + 1] = { at = math.max(0, s), muted = muted, chanmsg = chanmsg, chan = chan, m2 = m2, m3 = m3 }
        end
      end
    end
  end
  return out
end

--[[  M.FULL: "MV1|from|to|start,end,pitch,vel,chan;..." in the take's own
      PPQ, so it holds wherever the item is moved, trimmed or extended.
      Returns { from, to, notes }, or nil if there is none. ]]
local function readFull(item)
  local _, text = reaper.GetSetMediaItemInfo_String(item, M.FULL, "", false)
  local from, to, body = (text or ""):match("^MV1|([^|]*)|([^|]*)|(.*)$")
  from, to = tonumber(from), tonumber(to)
  if not from or not to then return nil end
  local notes = {}
  for one in body:gmatch("[^;]+") do
    local a, b, pitch, vel, chan = one:match("^([^,]+),([^,]+),(%d+),(%d+),(%d+)$")
    a, b = tonumber(a), tonumber(b)
    if not a or not b then return nil end
    notes[#notes + 1] = { sp = a, ep = b, pitch = tonumber(pitch), vel = tonumber(vel), chan = tonumber(chan) }
  end
  return { from = from, to = to, notes = notes }
end

-- A variation's name without its " - variation 3", so a variation of a
-- variation is named after the original, not "... - variation 3 - variation 1".
local function baseName(name)
  name = (name or ""):gsub(" %- variation %d*$", ""):gsub(" %- variation$", "")
  return name ~= "" and name or "MIDI"
end

--[[  One item, ready for the engine.

      If the item is a variation - it carries its original - the notes are
      that ORIGINAL, not what the item plays now. That is what keeps every
      variation a variation of the original.

      Notes are in quarter notes from the bar line at or before the item, as
      the engine wants; `lead` is where the item starts within that bar. ]]
function M.readItem(item)
  local take = reaper.GetActiveTake(item)
  if not take or not reaper.TakeIsMIDI(take) then return nil, M.NO_ITEM end
  local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
  local startQN = reaper.TimeMap2_timeToQN(0, pos)
  local lengthQN = reaper.TimeMap2_timeToQN(0, pos + len) - startQN

  -- A hair past the item's start, so an item that begins exactly on a bar
  -- line is counted in that bar and not the one before it.
  local _, barStart, barEnd = reaper.TimeMap_QNToMeasures(0, startQN + 1e-6)
  local num, den = reaper.TimeMap_GetTimeSigAtTime(0, pos)
  if not num or num <= 0 or not den or den <= 0 then num, den = 4, 4 end
  local barBeats = (barEnd and barStart) and (barEnd - barStart) or 0
  if barBeats <= 0 then barBeats = num * 4 / den end
  barStart = barStart or startQN
  local lead = startQN - barStart

  local _, text = reaper.GetSetMediaItemInfo_String(item, M.EXT, "", false)
  local stored, _, name, index = V.decode(text)
  local notes = stored
  if not notes then
    notes = readNotes(item, take, pos, startQN, lengthQN)
    name, index = reaper.GetTakeName(take), 0
  end
  local original = {}
  for i, n in ipairs(notes) do original[i] = { pitch = n.pitch, start = n.start, len = n.len, vel = n.vel, chan = n.chan } end
  local forEngine = {}
  for i, n in ipairs(notes) do
    forEngine[i] = { pitch = n.pitch, start = n.start + lead, len = n.len, vel = n.vel, chan = n.chan }
  end

  return {
    notes = forEngine, original = original, lead = lead, beats = lead + lengthQN,
    barBeats = barBeats, pulse = M.pulse(num, den), num = num, den = den,
    name = baseName(name), index = index or 0, stored = stored ~= nil,
    full = stored and readFull(item) or nil,
    item = item, take = take, track = reaper.GetMediaItem_Track(item),
    pos = pos, len = len, startQN = startQN, lengthQN = lengthQN, originQN = barStart,
  }
end

-- Every selected MIDI item, read. Returns the list, or nil and NO_ITEM /
-- NOTHING.
function M.read()
  local items = M.selectedItems()
  if #items == 0 then return nil, M.NO_ITEM end
  local out = {}
  for _, item in ipairs(items) do
    local src = M.readItem(item)
    if src and #src.notes > 0 then out[#out + 1] = src end
  end
  if #out == 0 then return nil, M.NOTHING end
  table.sort(out, function(a, b) return a.startQN < b.startQN end)
  return out
end

------------------------------------------------------------------------------
-- Writing
------------------------------------------------------------------------------

--[[  Where the variations of `src` go: straight after it on its own track,
      one after another, each starting the same distance into its bar as the
      original does. The step is the original's length rounded up to whole
      bars. A place already taken by another item is skipped, so nothing on
      the track is ever covered. Returns positions in quarter notes. ]]
function M.slots(src, count)
  local step = math.max(1, math.ceil(src.lengthQN / src.barBeats - 1e-6)) * src.barBeats
  local taken = {}
  for i = 0, reaper.CountTrackMediaItems(src.track) - 1 do
    local it = reaper.GetTrackMediaItem(src.track, i)
    local p = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
    local l = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
    taken[#taken + 1] = { reaper.TimeMap2_timeToQN(0, p), reaper.TimeMap2_timeToQN(0, p + l) }
  end
  local out, j = {}, 1
  while #out < count and j < count + 10000 do
    local s = src.startQN + j * step
    local e = s + src.lengthQN
    local free = true
    for _, t in ipairs(taken) do
      if t[1] < e - 1e-6 and t[2] > s + 1e-6 then free = false; break end
    end
    if free then
      out[#out + 1] = s
      taken[#taken + 1] = { s, e }
    end
    j = j + 1
  end
  return out
end

--[[  Where the variations of several items varied together go: each the
      same distance after its own item, so the melody's third variation
      plays over the chords' third. The step is the whole group's length
      rounded up to whole bars; a place is used only if every item's slot
      in it is free on its own track. Returns at[k] = positions for srcs[k]. ]]
function M.slotsTogether(srcs, count)
  local first, finish = math.huge, -math.huge
  for _, s in ipairs(srcs) do
    first = math.min(first, s.startQN)
    finish = math.max(finish, s.startQN + s.lengthQN)
  end
  local bb = srcs[1].barBeats
  local step = math.max(1, math.ceil((finish - first) / bb - 1e-6)) * bb
  local taken = {}   -- per track, what is already there
  for _, s in ipairs(srcs) do
    if not taken[s.track] then
      taken[s.track] = {}
      for i = 0, reaper.CountTrackMediaItems(s.track) - 1 do
        local it = reaper.GetTrackMediaItem(s.track, i)
        local p = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
        local l = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
        table.insert(taken[s.track], { reaper.TimeMap2_timeToQN(0, p), reaper.TimeMap2_timeToQN(0, p + l) })
      end
    end
  end
  local at = {}
  for k = 1, #srcs do at[k] = {} end
  local j = 1
  while #at[1] < count and j < count + 10000 do
    local free = true
    for _, s in ipairs(srcs) do
      local a, b = s.startQN + j * step, s.startQN + j * step + s.lengthQN
      for _, t in ipairs(taken[s.track]) do
        if t[1] < b - 1e-6 and t[2] > a + 1e-6 then free = false; break end
      end
    end
    if free then
      for k, s in ipairs(srcs) do
        local a = s.startQN + j * step
        at[k][#at[k] + 1] = a
        table.insert(taken[s.track], { a, a + s.lengthQN })
      end
    end
    j = j + 1
  end
  return at
end

-- The number the next variation of `src` gets: one more than the highest
-- among the variations of the same original already on its track.
function M.nextIndex(src)
  local most = 0
  for i = 0, reaper.CountTrackMediaItems(src.track) - 1 do
    local it = reaper.GetTrackMediaItem(src.track, i)
    local _, text = reaper.GetSetMediaItemInfo_String(it, M.EXT, "", false)
    local _, _, name, index = V.decode(text)
    if name == src.name and index and index > most then most = index end
  end
  return most + 1
end

-- REAPER cuts a PPQ position down to a whole number, so one that is only
-- arithmetic away from a whole number (959.9999999) must be made whole.
local function whole(ppq)
  local near = math.floor(ppq + 0.5)
  return math.abs(ppq - near) < 1e-3 and near or ppq
end

local function toPPQ(take, qn) return whole(reaper.MIDI_GetPPQPosFromProjQN(take, qn)) end
local function toQN(take, ppq) return reaper.MIDI_GetProjQNFromPPQPos(take, ppq) end

local function insertNote(take, muted, sp, ep, chan, pitch, vel)
  -- The last argument is noSort: every note in the batch, then one sort.
  must(reaper.MIDI_InsertNote(take, false, muted, sp, ep, chan, pitch, vel, true), "REAPER refused a note")
end

local function insertCC(take, c, ppq)
  must(reaper.MIDI_InsertCC(take, false, c.muted, ppq, c.chanmsg, c.chan, c.m2, c.m3), "REAPER refused a controller")
end

-- Every note of a take as REAPER has it, placed in project quarter notes.
local function rawNotes(take)
  local out = {}
  local _, count = reaper.MIDI_CountEvts(take)
  for i = 0, count - 1 do
    local ok, _, muted, sp, ep, chan, pitch, vel = reaper.MIDI_GetNote(take, i)
    must(ok, "REAPER couldn’t read a note")
    out[#out + 1] = { index = i, muted = muted, a = toQN(take, sp), b = toQN(take, ep),
                      chan = chan, pitch = pitch, vel = vel }
  end
  return out
end

-- Whether a raw note is one the item plays: unmuted, and inside from..to.
local function plays(n, from, to)
  return not n.muted and math.min(n.b, to) - math.max(n.a, from) > 1e-6
end

--[[  Where in the project the notes of `src` belong: from, to, and the place
      its first beat goes. A variation knows the stretch it was written into;
      one made before that was kept (1.6 and earlier) owns all its notes. ]]
local function stretch(src)
  if src.full then
    local from = toQN(src.take, src.full.from)
    return from, toQN(src.take, src.full.to), from
  end
  if src.stored then return -math.huge, math.huge, src.startQN end
  return src.startQN, src.startQN + src.lengthQN, src.startQN
end

-- Engine notes (from the bar line) into the take, the item's start at
-- `atQN`. The notes played between `from` and `to` (everything, if they are
-- not given) are replaced; muted ones and ones outside stay.
local function writeNotes(take, src, notes, atQN, from, to)
  local old = rawNotes(take)
  for i = #old, 1, -1 do
    if plays(old[i], from or -math.huge, to or math.huge) then
      must(reaper.MIDI_DeleteNote(take, old[i].index), "REAPER refused to take a note out")
    end
  end
  for _, n in ipairs(notes) do
    local s = atQN + n.start - src.lead
    insertNote(take, false, toPPQ(take, s), toPPQ(take, s + n.len), n.chan or 0, n.pitch, n.vel or 100)
  end
  reaper.MIDI_Sort(take)
end

-- Text kept on an item, read back to be sure it is there.
local function keep(item, parm, text)
  reaper.GetSetMediaItemInfo_String(item, parm, text, true)
  local _, back = reaper.GetSetMediaItemInfo_String(item, parm, "", false)
  must(back == text, "REAPER couldn’t keep the original in the item")
end

local function keepOriginal(item, src, index)
  keep(item, M.EXT, V.encode(src.original, src.lengthQN, src.name, index))
end

local function keepFull(item, take, from, to, notes)
  local function num(ppq) return (("%.4f"):format(ppq):gsub("0+$", ""):gsub("%.$", "")) end
  local body = {}
  for i, n in ipairs(notes) do
    body[i] = table.concat({ num(toPPQ(take, n.a)), num(toPPQ(take, n.b)), n.pitch, n.vel, n.chan }, ",")
  end
  keep(item, M.FULL, ("MV1|%s|%s|%s"):format(num(toPPQ(take, from)), num(toPPQ(take, to)), table.concat(body, ";")))
end

-- What the replacement of an item needs besides its variation: the muted
-- notes and, unless it loops, everything outside its edges.
local function carryRest(take, src, looped, from, to)
  if looped then
    for _, n in ipairs(readNotes(src.item, src.take, src.pos, src.startQN, src.lengthQN, true)) do
      insertNote(take, true, toPPQ(take, src.startQN + n.start), toPPQ(take, src.startQN + n.start + n.len),
                 n.chan, n.pitch, n.vel)
    end
    return {}
  end
  local played = {}
  for _, n in ipairs(rawNotes(src.take)) do
    if plays(n, from, to) then played[#played + 1] = n
    else insertNote(take, n.muted, toPPQ(take, n.a), toPPQ(take, n.b), n.chan, n.pitch, n.vel) end
  end
  return played
end

--[[  A new item holding `notes`, at `atQN` on the source's track (or on
      `track`), carrying the source's CCs, colour and volume, and its
      original. With `replacing` it is to take the source's place, and
      carries all of it: muted, and the music outside its edges too. ]]
local function build(undo, src, notes, atQN, index, track, replacing)
  local alive = valid(src.take, "MediaItem_Take*") and valid(src.item, "MediaItem*")
  local looped, before, length = false, 0, src.lengthQN
  if alive then
    local _, L = passes(src.item, src.take, src.pos, src.startQN, src.lengthQN)
    looped = L ~= nil
    if replacing and not looped then
      before = math.max(0, src.startQN - toQN(src.take, 0))
      length = math.max(before + src.lengthQN, sourceQN(src.take, src.pos, src.startQN) or 0)
    end
  end
  track = track or src.track
  local item = must(reaper.CreateNewMIDIItemInProj(track, reaper.TimeMap2_QNToTime(0, atQN),
                                                   reaper.TimeMap2_QNToTime(0, atQN + length), false),
                    "REAPER couldn’t make an item")
  undo[#undo + 1] = function() return reaper.DeleteTrackMediaItem(track, item) end
  local take = must(reaper.GetActiveTake(item), "REAPER couldn’t make an item")
  local beyond = length > src.lengthQN + 1e-6   -- the source reaches past the item's edges
  if beyond then
    reaper.SetMediaItemTakeInfo_Value(take, "D_STARTOFFS", reaper.GetMediaItemTakeInfo_Value(src.take, "D_STARTOFFS"))
    reaper.SetMediaItemInfo_Value(item, "D_LENGTH", src.len)
    must(math.abs(toQN(take, 0) - (atQN - before)) < 1e-3, "REAPER couldn’t trim the new item like the old one")
  end
  if alive then
    if beyond then
      local _, _, ccs = reaper.MIDI_CountEvts(src.take)
      for i = 0, (ccs or 0) - 1 do
        local ok, _, muted, ppq, chanmsg, chan, m2, m3 = reaper.MIDI_GetCC(src.take, i)
        must(ok, "REAPER couldn’t read a controller")
        insertCC(take, { muted = muted, chanmsg = chanmsg, chan = chan, m2 = m2, m3 = m3 },
                 toPPQ(take, toQN(src.take, ppq)))
      end
    else
      for _, c in ipairs(readCCs(src.item, src.take, src.pos, src.startQN, src.lengthQN)) do
        insertCC(take, c, reaper.MIDI_GetPPQPosFromProjQN(take, atQN + c.at))
      end
    end
    reaper.SetMediaItemInfo_Value(item, "I_CUSTOMCOLOR", reaper.GetMediaItemInfo_Value(src.item, "I_CUSTOMCOLOR"))
    reaper.SetMediaItemInfo_Value(item, "D_VOL", reaper.GetMediaItemInfo_Value(src.item, "D_VOL"))
    if replacing then reaper.SetMediaItemInfo_Value(item, "B_MUTE", reaper.GetMediaItemInfo_Value(src.item, "B_MUTE")) end
  end
  writeNotes(take, src, notes, atQN)
  local played = {}
  if replacing and alive then
    local from, to = stretch(src)
    played = carryRest(take, src, looped, from, to)
    reaper.MIDI_Sort(take)
  end
  local name = index > 0 and ("%s - variation %d"):format(src.name, index) or src.name
  reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", name, true)
  keepOriginal(item, src, index)
  keepFull(item, take, atQN, atQN + src.lengthQN, src.stored and {} or played)
  reaper.UpdateItemInProject(item)
  return item
end

local function selectOnly(items)
  reaper.SelectAllMediaItems(0, false)
  for _, it in ipairs(items) do reaper.SetMediaItemSelected(it, true) end
end

--[[  Variations after each source. `jobs` is a list of { src, list of note
      lists }. One undo step; the new items end up selected, so pressing
      "Vary Selected in Place" re-rolls just them.

      Returns OK and how many were made, or FAILED and nothing made. ]]
function M.make(jobs)
  return change("Midi Variator: Make Variations", function(undo)
    local made = {}
    for _, job in ipairs(jobs) do
      -- (Items varied together come with their places worked out together.)
      local at = job.at or M.slots(job.src, #job.variations)
      for i, notes in ipairs(job.variations) do
        must(at[i], "there is no free place on the track")
        made[#made + 1] = build(undo, job.src, notes, at[i], (job.first or 1) + i - 1)
      end
    end
    if #made > 0 then selectOnly(made) end
    return M.OK, #made
  end)
end

--[[  How an item's notes can be changed where they are, and its state chunk:

      "rewrite"  its MIDI is its own.
      "separate" its MIDI is shared with other items (pooled): it is given a
                 pool of its own first, or they would all change.
      "replace"  it plays a .mid file on disk, or loops, when every pass
                 would play the same variation: a new item takes its place.
                 (Unless it was varied before it was drawn out into a loop:
                 then its stretch is known, and is rewritten.)

      EVERY MIDI item has a POOLEDEVTS id, shared or not; the source is
      called MIDIPOOL only while something shares it. Seen in REAPER 7.86 -
      see decision 0017. An item REAPER cannot describe is left alone. ]]
local function wayToChange(src)
  local got, chunk = reaper.GetItemStateChunk(src.item, "", false)
  must(got and chunk and chunk:find("<SOURCE ", 1, true), "REAPER couldn’t describe the item")
  if chunk:find("<SOURCE MIDI%w*%s*\n%s*FILE ") then return "replace", chunk end
  local _, L = passes(src.item, src.take, src.pos, src.startQN, src.lengthQN)
  if L and not src.full then return "replace", chunk end
  if chunk:find("<SOURCE MIDIPOOL", 1, true) then return "separate", chunk end
  return "rewrite", chunk
end

-- Whether an item's notes can be rewritten just as it is.
function M.canRewrite(src)
  local ran, way = pcall(wayToChange, src)
  return ran and way == "rewrite"
end

-- Gives a pooled item MIDI of its own, everything else about it kept.
local function separate(item, chunk)
  local alone = chunk:gsub("(\n%s*POOLEDEVTS ){[^}\n]*}", function(before) return before .. reaper.genGuid("") end)
  must(reaper.SetItemStateChunk(item, alone, false), "REAPER couldn’t separate a pooled item")
  local got, now = reaper.GetItemStateChunk(item, "", false)
  must(got and now and not now:find("<SOURCE MIDIPOOL", 1, true), "REAPER couldn’t separate a pooled item")
end

--[[  `notes` into the item `src` was read from - or, with `back`, its
      original. Returns the item holding them afterwards: the same one, or its
      replacement, when the old one goes on the `old` list to be deleted once
      everything else has worked. ]]
local function rewrite(undo, old, src, notes, back)
  local way, chunk = wayToChange(src)
  if way == "replace" then
    local item = build(undo, src, notes, src.startQN, src.index, nil, true)
    old[#old + 1] = { src = src, undoAt = #undo }
    return item
  end
  undo[#undo + 1] = function() return reaper.SetItemStateChunk(src.item, chunk, false) end
  if way == "separate" then separate(src.item, chunk) end
  src.take = must(reaper.GetActiveTake(src.item), "REAPER lost the take")
  local from, to, at = stretch(src)
  local played
  if not src.stored then
    played = {}
    for _, n in ipairs(rawNotes(src.take)) do
      if plays(n, from, to) then played[#played + 1] = n end
    end
  end
  if back and src.full and #src.full.notes > 0 then
    writeNotes(src.take, src, {}, at, from, to)
    for _, n in ipairs(src.full.notes) do insertNote(src.take, false, n.sp, n.ep, n.chan, n.pitch, n.vel) end
    reaper.MIDI_Sort(src.take)
  else
    writeNotes(src.take, src, notes, at, from, to)
  end
  if played then
    keepFull(src.item, src.take, from, to, played)
    keepOriginal(src.item, src, src.index)
  end
  reaper.UpdateItemInProject(src.item)
  return src.item
end

-- The replaced items deleted: last, when nothing else can go wrong. Once
-- one is gone its replacement must stay, whatever happens to the next.
local function deleteOld(undo, old)
  for _, o in ipairs(old) do
    must(reaper.DeleteTrackMediaItem(o.src.track, o.src.item), "REAPER refused to take the old item out")
    undo[o.undoAt] = false
  end
end

--[[  Each item in `items` rewritten with `notesFor(src, k)` - a new
      variation of its original, in place. One undo step. ]]
function M.varyInPlace(items, notesFor)
  return M.varyGroupsInPlace(items, function(srcs, k) return { notesFor(srcs[1], k) } end, false)
end

--[[  The same, with the items that sound together varied as one piece
      (when `together`): `notesFor(srcs, k)` gets a group's sources and
      returns a note list for each. Every item is read before any is
      rewritten, and each rewrite replaces only its own item. ]]
function M.varyGroupsInPlace(items, notesFor, together)
  if #items == 0 then return M.NO_ITEM, 0 end
  return change("Midi Variator: Vary in Place", function(undo)
    local srcs = {}
    for _, item in ipairs(items) do
      local src = M.readItem(item)
      if src and #src.notes > 0 then srcs[#srcs + 1] = src end
    end
    local groups = {}
    if together then
      table.sort(srcs, function(a, b) return a.startQN < b.startQN end)
      groups = V.groups(srcs)
    else
      for j = 1, #srcs do groups[j] = { j } end
    end
    local out, old = {}, {}
    for k, grp in ipairs(groups) do
      local members = {}
      for i, j in ipairs(grp) do members[i] = srcs[j] end
      local lists = notesFor(members, k)
      for i, src in ipairs(members) do out[#out + 1] = rewrite(undo, old, src, lists[i]) end
    end
    deleteOld(undo, old)
    if #out > 0 then selectOnly(out) end
    return #out > 0 and M.OK or M.NOTHING, #out
  end)
end

-- Each variation in `items` given back its original's notes. Items that
-- are not variations are left alone. One undo step.
function M.restore(items)
  if #items == 0 then return M.NO_ITEM, 0 end
  return change("Midi Variator: Put Back the Original", function(undo)
    local out, old = {}, {}
    for _, item in ipairs(items) do
      local src = M.readItem(item)
      if src and src.stored then out[#out + 1] = rewrite(undo, old, src, src.notes, true) end
    end
    deleteOld(undo, old)
    if #out > 0 then selectOnly(out) end
    return #out > 0 and M.OK or M.NOTHING, #out
  end)
end

------------------------------------------------------------------------------
-- Hearing a variation first
--
-- The variation plays IN THE ORIGINAL'S PLACE: a temporary item on the
-- original's own track, at the original's position, with the original
-- item muted - so it is heard through the same instrument, sends and
-- volume, with the rest of the project around it. The project plays from
-- the bar the first item starts in, and stops at the end of the last.
--
-- A track in fixed item lanes (REAPER 7) plays only one lane, so there the
-- variation goes on a temporary track under it with a copy of its FX
-- instead (Midi Suggester's way).
--
-- Stopping - here, with REAPER's own transport, or at the end - takes the
-- temporary items and tracks away, unmutes the originals and puts the edit
-- cursor back. All of it is outside any undo block, so it leaves no undo
-- history; each thing is marked (P_EXT:MidiVariatorAudition) so that
-- whatever a crash leaves behind is swept up when the script starts.
------------------------------------------------------------------------------

M.AUDITION = "P_EXT:MidiVariatorAudition"
M.AUDITION_NAME = "Midi Variator Audition"

local audition = { items = {}, tracks = {}, muted = {}, srcs = {} }
M.audition = audition

local function validTrack(track) return valid(track, "MediaTrack*") end

-- A track under `src`'s, with a copy of its FX, so it sounds the same.
local function trackBelow(src)
  local idx = reaper.GetMediaTrackInfo_Value(src.track, "IP_TRACKNUMBER")
  if idx <= 0 then idx = reaper.CountTracks(0) end   -- 1-based number = the slot after it
  reaper.InsertTrackAtIndex(idx, true)
  local track = reaper.GetTrack(0, idx)
  reaper.GetSetMediaTrackInfo_String(track, "P_NAME", M.AUDITION_NAME, true)
  reaper.GetSetMediaTrackInfo_String(track, M.AUDITION, "track", true)
  for fx = 0, reaper.TrackFX_GetCount(src.track) - 1 do
    reaper.TrackFX_CopyToTrack(src.track, fx, track, fx, false)
  end
  return track
end

function M.auditioning() return #audition.items > 0 end

function M.auditionStop()
  if not M.auditioning() and #audition.tracks == 0 and #audition.muted == 0 then return end
  local was = {}
  for k, v in pairs(audition) do was[k] = v end
  audition.items, audition.tracks, audition.muted, audition.srcs = {}, {}, {}, {}
  audition.playing = false
  -- Each step on its own: one going wrong must not leave the original muted.
  local steps = {}
  local function step(f) steps[#steps + 1] = f end
  step(function() if was.playing and reaper.GetPlayState() & 1 == 1 then reaper.OnStopButton() end end)
  for _, item in ipairs(was.items) do
    step(function()
      if valid(item, "MediaItem*") then reaper.DeleteTrackMediaItem(reaper.GetMediaItem_Track(item), item) end
    end)
  end
  for _, track in ipairs(was.tracks) do
    step(function() if validTrack(track) then reaper.DeleteTrack(track) end end)
  end
  for _, item in ipairs(was.muted) do
    step(function()
      if valid(item, "MediaItem*") then
        reaper.SetMediaItemInfo_Value(item, "B_MUTE", 0)
        reaper.GetSetMediaItemInfo_String(item, M.AUDITION, "", true)
      end
    end)
  end
  step(function() reaper.SetEditCurPos(was.cursor, false, false) end)
  reaper.PreventUIRefresh(1)
  for _, f in ipairs(steps) do pcall(f) end
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
end

--[[  Plays `lists[j]` in the place of `srcs[j]`, for every source, from the
      first one's bar. Returns OK, NOTHING if no source is still there, or
      FAILED - with nothing left behind - if REAPER refused. ]]
function M.auditionStart(srcs, lists)
  M.auditionStop()
  M.lastError, M.halfDone = nil, false
  audition.cursor = reaper.GetCursorPosition()
  local from, to = math.huge, -math.huge
  local undo = {}
  reaper.PreventUIRefresh(1)
  local ran, err = pcall(function()
    for j, src in ipairs(srcs) do
      if valid(src.item, "MediaItem*") and lists[j] then
        local track = src.track
        if reaper.GetMediaTrackInfo_Value(track, "I_FREEMODE") == 2 then
          track = trackBelow(src)
          audition.tracks[#audition.tracks + 1] = track
        end
        local item = build(undo, src, lists[j], src.startQN, 0, track)
        audition.items[#audition.items + 1] = item
        audition.srcs[#audition.items] = src
        undo[#undo] = nil   -- from here auditionStop takes it away
        reaper.GetSetMediaItemInfo_String(item, M.AUDITION, "item", true)
        -- An item the user had muted stays muted afterwards.
        if reaper.GetMediaItemInfo_Value(src.item, "B_MUTE") == 0 then
          audition.muted[#audition.muted + 1] = src.item
          reaper.GetSetMediaItemInfo_String(src.item, M.AUDITION, "muted", true)
          reaper.SetMediaItemInfo_Value(src.item, "B_MUTE", 1)
        end
        from, to = math.min(from, src.originQN), math.max(to, src.startQN + src.lengthQN)
      end
    end
  end)
  if not ran then rollBack(undo) end
  reaper.PreventUIRefresh(-1)
  if not ran then
    M.lastError = reason(err)
    M.auditionStop()
    return M.FAILED
  end
  if not M.auditioning() then return M.NOTHING end
  audition.startAt = reaper.TimeMap2_QNToTime(0, from)
  audition.stopAt = reaper.TimeMap2_QNToTime(0, to)
  reaper.SetEditCurPos(audition.startAt, false, false)
  audition.playing = true
  reaper.OnPlayButton()
  reaper.UpdateArrange()
  return M.OK
end

-- Another variation into the items already playing, without stopping:
-- stepping through a batch while it plays. If REAPER refuses, the
-- audition stops and it returns FAILED.
function M.auditionSwap(lists)
  local ran, err = pcall(function()
    for k, item in ipairs(audition.items) do
      local src = audition.srcs[k]
      if valid(item, "MediaItem*") and lists[k] then
        writeNotes(reaper.GetActiveTake(item), src, lists[k], src.startQN)
      end
    end
  end)
  if not ran then
    M.lastError = reason(err)
    M.auditionStop()
    return M.FAILED
  end
  reaper.UpdateArrange()
  return M.OK
end

-- Called every frame. How far through the audition is, 0 to 1, or nil
-- once it has stopped, for any reason.
function M.auditionTick()
  if not M.auditioning() then return nil end
  if reaper.GetPlayState() & 1 == 0 then M.auditionStop(); return nil end
  local at = reaper.GetPlayPosition()
  if at >= audition.stopAt then M.auditionStop(); return nil end
  local span = math.max(audition.stopAt - audition.startAt, 1e-9)
  return math.max(0, math.min(1, (at - audition.startAt) / span))
end

-- Whatever a crash left behind: temporary items and tracks removed, muted
-- originals unmuted.
function M.sweep()
  for t = reaper.CountTracks(0) - 1, 0, -1 do
    local track = reaper.GetTrack(0, t)
    local _, mark = reaper.GetSetMediaTrackInfo_String(track, M.AUDITION, "", false)
    if mark == "track" then
      reaper.DeleteTrack(track)
    else
      for i = reaper.CountTrackMediaItems(track) - 1, 0, -1 do
        local item = reaper.GetTrackMediaItem(track, i)
        local _, m = reaper.GetSetMediaItemInfo_String(item, M.AUDITION, "", false)
        if m == "item" then
          reaper.DeleteTrackMediaItem(track, item)
        elseif m == "muted" then
          reaper.SetMediaItemInfo_Value(item, "B_MUTE", 0)
          reaper.GetSetMediaItemInfo_String(item, M.AUDITION, "", true)
        end
      end
    end
  end
end

return M
