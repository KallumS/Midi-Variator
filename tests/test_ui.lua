--[[ The whole script, headless.

     ReaImGui only exists inside REAPER, so a mock stands in its place and
     the real "Midi Variator.lua" is run against it and the mocked REAPER.
     It cannot say the window looks right. It can say that nothing raises,
     that no call reaches a ReaImGui function that does not exist, that every
     push is popped, that every button wears the dark ink, that what the
     preview shows is what gets made, and that clicking every button in every
     state leaves the script working.

       lua5.4 tests/test_ui.lua
]]

local HERE = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
local C = dofile(HERE .. "/check.lua")
local ok, eq = C.ok, C.eq
local P = dofile(HERE .. "/reaper_mock.lua")
local F = dofile(HERE .. "/fixtures.lua")
local T = dofile(C.SCRIPTS .. "mv_theory.lua")
local V = dofile(C.SCRIPTS .. "mv_vary.lua")
local Place = dofile(C.SCRIPTS .. "mv_place.lua")   -- to read items as the script does
Place.use(V)
local SCRIPT = C.SCRIPTS .. "Midi Variator.lua"

------------------------------------------------------------------------------
-- A ReaImGui that records
------------------------------------------------------------------------------

local g = {}
local function resetFrame()
  g.idDepth, g.colDepth, g.colStack = 0, 0, {}
  g.buttons, g.ink, g.texts, g.checkboxes, g.headings, g.sliders = {}, {}, {}, {}, {}, {}
  g.ticked = {}
  g.rects = {}
  g.theme, g.begun, g.fontStack, g.varStack, g.tips, g.lines = {}, false, {}, {}, {}, {}
  g.headingFonts, g.boxes, g.lineX, g.same, g.overflow = {}, {}, 0, false, nil
end
resetFrame()

local ImGui = {}
local consts = { "Col_Text", "Col_TextDisabled", "Col_WindowBg", "Col_PopupBg", "Col_Border",
  "Col_FrameBg", "Col_FrameBgHovered", "Col_FrameBgActive", "Col_TitleBg", "Col_TitleBgActive",
  "Col_TitleBgCollapsed", "Col_Button", "Col_ButtonHovered", "Col_ButtonActive", "Col_CheckMark",
  "Col_SliderGrab", "Col_SliderGrabActive", "Col_Separator", "Col_ScrollbarBg", "Col_ScrollbarGrab",
  "Col_ScrollbarGrabHovered", "Col_ScrollbarGrabActive", "Cond_FirstUseEver", "Key_Escape",
  "Col_MenuBarBg", "Col_Header", "Col_HeaderHovered", "Col_HeaderActive", "Col_ResizeGrip",
  "Col_ResizeGripHovered", "Col_ResizeGripActive", "StyleVar_FrameBorderSize" }
for i, k in ipairs(consts) do ImGui[k] = i end
local colName = {}
for _, k in ipairs(consts) do if k:find("^Col_") then colName[ImGui[k]] = k end end
ImGui.FontFlags_Bold = 1
ImGui.PopupFlags_AnyPopup = 3072

local function effective(idx)
  for i = #g.colStack, 1, -1 do if g.colStack[i].idx == idx then return g.colStack[i].col end end
end

function ImGui.CreateContext(name) return { name = name } end
function ImGui.SetNextWindowSize() end
function ImGui.SetNextWindowBgAlpha(_, a) assert(a >= 0 and a <= 1) end
-- SetNextWindowSizeConstraints(ctx, size_min_w, size_min_h, size_max_w, size_max_h, optional custom_callback)
function ImGui.SetNextWindowSizeConstraints(_, minW, minH, maxW, maxH)
  for _, v in ipairs({ minW, minH, maxW, maxH }) do
    if type(v) ~= "number" then error("SetNextWindowSizeConstraints takes four numbers") end
  end
  g.minW, g.minH = minW, minH
end
function ImGui.Begin(_, name)
  g.title, g.begun = name, true
  return not g.collapsed, not g.closeClick
end
function ImGui.End() end
function ImGui.IsKeyPressed(_, key) return (g.keys and g.keys[key]) or false end
-- bool IsAnyItemFocused(ctx); bool IsPopupOpen(ctx, string str_id, optional integer flags)
function ImGui.IsAnyItemFocused() return g.focused or false end
function ImGui.IsPopupOpen(_, id, flags)
  if type(id) ~= "string" then error("IsPopupOpen(ctx, str_id, flags)") end
  return (flags == ImGui.PopupFlags_AnyPopup and g.popup) or false
end
-- ImGui_Font font = CreateFont(string family_or_file, integer size, optional integer flags)
function ImGui.CreateFont(family, size, flags)
  return { family = family, size = size, bold = flags and flags & ImGui.FontFlags_Bold ~= 0 }
end
function ImGui.PushFont(_, font) g.fontStack[#g.fontStack + 1] = font end
function ImGui.PopFont() g.fontStack[#g.fontStack] = nil end
local function fontSize() return g.fontStack[1] and g.fontStack[1].size or 13 end
function ImGui.PushStyleVar(_, idx, a)
  if idx == ImGui.StyleVar_ItemSpacing then g.spacing = a end
  if idx == ImGui.StyleVar_ItemInnerSpacing then g.inner = a end
  if idx == ImGui.StyleVar_FramePadding then g.padX = a end
  g.varStack[#g.varStack + 1] = { idx = idx, a = a }
end
function ImGui.PopStyleVar(_, n) for _ = 1, (n or 1) do g.varStack[#g.varStack] = nil end end
local function styleVar(idx)
  for i = #g.varStack, 1, -1 do if g.varStack[i].idx == idx then return g.varStack[i].a end end
end

-- Where each item would sit, to catch a row that runs off the window's edge
-- (the mock's window is GetContentRegionAvail's 720 wide). A change's box is
-- let off: its line cannot wrap, so its tooltip carries the whole of it.
local AVAIL = 720
local function layout(label, w, wraps)
  local x = g.same and (g.sameAt or (g.lineX + g.sameGap)) or 0
  g.same, g.sameAt = false, nil
  if wraps then w = math.min(w, AVAIL - x) end
  g.lineX = x + w
  if (x + w > AVAIL + 0.5 or (wraps and x > AVAIL - 1)) and not tostring(label):find("##change", 1, true) then
    g.overflow = g.overflow or label
  end
end
function ImGui.SameLine(_, offset, spacing)
  g.same = true
  g.sameAt = (offset and offset > 0) and offset or nil
  g.sameGap = (spacing and spacing >= 0) and spacing or (g.spacing or 8)
end
function ImGui.SeparatorText(_, s)
  local f = g.fontStack[#g.fontStack]
  g.headingFonts[#g.headingFonts + 1] = f and f.bold or false
  layout(s, ImGui.CalcTextSize(nil, s))
  g.headings[#g.headings + 1] = s
end
local function text(s, wraps)
  if type(s) ~= "string" then error("Text got a " .. type(s)) end
  g.texts[#g.texts + 1] = s
  layout(s, ImGui.CalcTextSize(nil, s), wraps)
end
function ImGui.Text(_, s) text(s) end
function ImGui.TextWrapped(_, s) text(s, true) end
function ImGui.Dummy(_, w) layout("a gap", w or 0) end
function ImGui.SetNextItemWidth(_, w)
  if type(w) ~= "number" then error("width is a " .. type(w)) end
  g.itemWidth = w
end
function ImGui.PushID(_, v)
  if v == nil then error("PushID with nil") end
  g.idDepth = g.idDepth + 1
end
function ImGui.PopID()
  g.idDepth = g.idDepth - 1
  if g.idDepth < 0 then error("PopID without a push") end
end
function ImGui.PushStyleColor(_, idx, col)
  if type(idx) ~= "number" then error("PushStyleColor with a " .. type(idx) .. " index") end
  if type(col) ~= "number" or col % 256 == 0 then error("style colour must be an opaque 0xRRGGBBAA") end
  g.colStack[#g.colStack + 1] = { idx = idx, col = col }
  g.colDepth = g.colDepth + 1
  if not g.begun then g.theme[colName[idx] or idx] = col end
end
function ImGui.PopStyleColor(_, n)
  for _ = 1, (n or 1) do g.colStack[#g.colStack] = nil end
  g.colDepth = g.colDepth - (n or 1)
  if g.colDepth < 0 then error("PopStyleColor without a push") end
end
function ImGui.Button(_, label, w)
  if type(label) ~= "string" then error("Button label is a " .. type(label)) end
  layout(label, (w and w > 0) and w or ImGui.CalcTextSize(nil, (label:gsub("##.*$", ""))) + 2 * (g.padX or 8))
  g.buttons[#g.buttons + 1] = label
  g.ink[#g.buttons] = { bg = effective(ImGui.Col_Button), text = effective(ImGui.Col_Text) }
  if g.clickTarget == #g.buttons then g.clicked = label; return true end
  return false
end
function ImGui.Checkbox(_, label, v)
  if type(v) ~= "boolean" then error("Checkbox value is a " .. type(v)) end
  g.checkboxes[#g.checkboxes + 1] = label
  g.ticked[label] = v
  g.boxes[#g.boxes + 1] = { label = label, edge = effective(ImGui.Col_Border),
                            size = styleVar(ImGui.StyleVar_FrameBorderSize) or 0 }
  layout(label, fontSize() * 28 / 13 + (g.inner or 0) + ImGui.CalcTextSize(nil, (label:gsub("##.*$", ""))))
  if g.toggle == label then return true, not v end
  return false, v
end
-- boolean retval, integer v = SliderInt(ctx, label, v, v_min, v_max, format)
function ImGui.SliderInt(_, label, v, lo, hi, fmt)
  for _, x in ipairs({ v, lo, hi }) do
    if math.type(x) ~= "integer" then error("SliderInt needs integers, got " .. tostring(x)) end
  end
  if v < lo or v > hi then error("slider value outside its range") end
  g.sliders[#g.sliders + 1] = label
  g.boxes[#g.boxes + 1] = { label = label, edge = effective(ImGui.Col_Border),
                            size = styleVar(ImGui.StyleVar_FrameBorderSize) or 0 }
  layout(label, g.itemWidth or 0)
  if g.slide and g.slide[label] then return true, g.slide[label] end
  return false, v
end
function ImGui.IsItemHovered() return true end
function ImGui.SetTooltip(_, s)
  if type(s) ~= "string" then error("tooltip is a " .. type(s)) end
  g.tips[#g.tips + 1] = s
end
-- As ImGui: from where the next item goes to the window's right edge.
function ImGui.GetContentRegionAvail()
  local x = g.same and (g.sameAt or (g.lineX + g.sameGap)) or 0
  return 720 - x, 400
end
function ImGui.GetWindowDrawList() return {} end
function ImGui.GetCursorScreenPos() return 0, 0 end
function ImGui.InvisibleButton(_, id, w) layout(id, w); return false end
function ImGui.DrawList_AddRectFilled(_, x1, y1, x2, y2, col)
  if x2 < x1 or y2 < y1 then error("rect is inside out") end
  g.rects[#g.rects + 1] = col
end
function ImGui.DrawList_AddLine(_, x1, y1, x2, y2, col, thick)
  for _, v in ipairs({ x1, y1, x2, y2, col }) do
    if type(v) ~= "number" then error("line argument is a " .. type(v)) end
  end
  g.lines[#g.lines + 1] = { col = col, thick = thick or 1 }
end
local HIG = dofile(HERE .. "/hig_mock.lua")(ImGui)
setmetatable(ImGui, { __index = function(_, k)
  error("the script called ImGui." .. tostring(k) .. ", which the mock does not have")
end })

------------------------------------------------------------------------------
-- REAPER, and running the script
------------------------------------------------------------------------------

local tmp = os.tmpname()
os.remove(tmp)
os.execute('mkdir -p "' .. tmp .. '"')
local shim = assert(io.open(tmp .. "/imgui.lua", "w"))
shim:write("return function(version) return _G.__MOCK_IMGUI end\n")
shim:close()
_G.__MOCK_IMGUI = ImGui

-- The script seeds itself from the clock; a fixed clock makes its seed
-- known, so the test can make the same variations and compare.
os.time = function() return 1000 end
os.clock = function() return 0 end

P.install()
local deferred, atexitFn, gaveUp
local function absolute(path)
  if path:match("^/") then return path end
  return (os.getenv("PWD") or ".") .. "/" .. path
end
reaper.ImGui_GetBuiltinPath = function() return tmp end
reaper.MB = function(msg) gaveUp = msg end
reaper.get_action_context = function() return true, absolute(SCRIPT), 0, 1, 0, 0, 0 end
reaper.defer = function(f) deferred = f end
reaper.atexit = function(f) atexitFn = f end
reaper.set_action_options = function() end
reaper.SetToggleCommandState = function() end
reaper.RefreshToolbar2 = function() end

local function start()
  deferred, atexitFn = nil, nil
  dofile(SCRIPT)
end

-- One frame, optionally clicking the n-th button drawn in it.
local function frame(click, opts)
  resetFrame()
  opts = opts or {}
  g.clickTarget, g.clicked, g.toggle, g.slide = click, nil, opts.toggle, opts.slide
  local f = deferred
  deferred = nil
  if not f then error("the script stopped deferring") end
  f()
  if g.idDepth ~= 0 then error("PushID left unbalanced: " .. g.idDepth) end
  if g.colDepth ~= 0 then error("PushStyleColor left unbalanced: " .. g.colDepth) end
  if P.undoDepth ~= 0 then error("an undo block left open") end
  if P.refreshDepth ~= 0 then error("screen refresh left off") end
  return g.clicked
end

local function has(list, text)
  for _, t in ipairs(list) do if t:find(text, 1, true) then return true end end
  return false
end

local function buttonIndex(label)
  for i, b in ipairs(g.buttons) do if b == label then return i end end
end
local function click(label)
  frame()
  local i = buttonIndex(label)
  if not i then error("no button called " .. label) end
  frame(i)
  frame()
end
local function toggle(label) frame(); frame(nil, { toggle = label }); frame() end
local function slide(label, v) frame(); frame(nil, { slide = { [label] = v } }); frame() end

local function checkInk(tag)
  for i, b in ipairs(g.buttons) do
    eq(g.ink[i].text, 0x14171CFF, tag .. ": button '" .. b .. "' wears the dark ink")
  end
end

-- An item holding a fixture, as long as its music in whole bars.
local function barsOf(notes)
  local finish = 0
  for _, n in ipairs(notes) do finish = math.max(finish, n.start + n.len) end
  return math.ceil(finish / 4 - 1e-9) * 4
end
local function project(fixture, name, lenQN)
  P.reset()
  local tr = P.track("Piano")
  local item = P.item(tr, 0, lenQN or barsOf(F[fixture]), F[fixture], name or fixture)
  P.selected = { item }
  return tr, item
end

local function notesOfItem(item)
  local out = {}
  for _, n in ipairs(P.notesOf(item)) do
    out[#out + 1] = ("%d@%.4f+%.4f v%d"):format(n.pitch, n.start, n.len, n.vel)
  end
  return table.concat(out, " ")
end
local function notesOfList(list)
  local out = {}
  for _, n in ipairs(list) do out[#out + 1] = ("%d@%.4f+%.4f v%d"):format(n.pitch, n.start, n.len, n.vel) end
  return table.concat(out, " ")
end

------------------------------------------------------------------------------
-- No ReaImGui: it says so and stops
------------------------------------------------------------------------------

do
  local keep = reaper.ImGui_GetBuiltinPath
  reaper.ImGui_GetBuiltinPath = false   -- absent (nil would make the mock raise)
  gaveUp = nil
  start()
  ok(gaveUp and gaveUp:find("ReaImGui"), "without ReaImGui it says what is missing")
  eq(deferred, nil, "and does not start")
  reaper.ImGui_GetBuiltinPath = keep
end

------------------------------------------------------------------------------
-- Starting with nothing selected
------------------------------------------------------------------------------

P.reset()
start()
ok(deferred ~= nil, "the script defers a frame")
frame()
eq(#g.buttons, 1, "with nothing read there is one button")
ok(has(g.texts, "Import a .mid file"), "and it says what to do")
eq(#g.headings, 1, "only the first step is shown: no dead controls")
click("Use Selected Items")
ok(has(g.texts, "Select a MIDI item first."), "pressing it with nothing selected says so")

------------------------------------------------------------------------------
-- A melody: preview, make, vary in place, put back
------------------------------------------------------------------------------

local tr, item = project("noir", "Noir")
P.ext = {}
start()                       -- reads the selection it starts with
frame()
eq(#g.headings, 4, "a selected item on start: all four steps")
eq(g.headings[2], "Scale", "the second is the scale")
ok(has(g.texts, "“Noir”   8 bars of 4/4, 28 notes, D Minor (Natural)"), "the source described")
ok(has(g.texts, "Variation 1 of 4"), "four variations previewed")
ok(has(g.texts, "subtle — about 2 changes in 28 notes"), "the amount said in words and changes")
ok(not has(g.buttons, "Chord Voicing") and not has(g.buttons, "Chord Quality"),
   "no chord switches for a melody: no dead controls")
ok(not has(g.checkboxes, "Chord Changes May Leave the Scale"), "nor the box to leave the scale")
ok(has(g.buttons, "Notes") and has(g.buttons, "Rhythm"), "the other switches are there")
ok(not has(g.buttons, "Put Back the Original"), "nothing to put back in an original")
checkInk("melody")
do
  local grey, yellow = false, false
  for _, c in ipairs(g.rects) do
    if c == 0x6D7581FF then grey = true end
    if c == 0xFFF200FF then yellow = true end
  end
  ok(grey and yellow, "the roll draws the original grey and the variation yellow")
end

-- Stepping through the batch.
click(">")
ok(has(g.texts, "Variation 2 of 4"), "> shows the next variation")
click("<")
click("<")
ok(has(g.texts, "Variation 4 of 4"), "< wraps round to the last")

-- What is made is what was previewed. The seed is known from the fixed
-- clock: the script's first seed.
do
  local seed = (1000 * 7 + 0 + 1 * 31) % 2147483000 + 1
  local src = { notes = F.noir, lead = 0, beats = 32, barBeats = 4, pulse = 1 }
  local expected = V.series(src, V.analyse(src, T), (function()
    local o = V.defaults(); o.amount = 0.35; return o end)(), seed, 4, T, 1, {})
  click("Make 4 Variations")
  eq(#tr.items, 5, "four new items")
  ok(has(g.texts, "Made 4 variations after “Noir”"), "and it says so")
  for i = 1, 4 do
    eq(notesOfItem(tr.items[i + 1]), notesOfList(expected[i].notes),
       ("variation %d is exactly the one previewed"):format(i))
    eq(tr.items[i + 1].take.name, "Noir - variation " .. i, "numbered")
  end
  eq(#P.selected, 4, "the new ones are selected")
  ok(has(g.buttons, "Put Back the Original"), "and can be put back")
  eq(P.undoNames[#P.undoNames], "Midi Variator: Make Variations", "one undo step")
end

-- Making more numbers on from the last.
click("Make 4 Variations")
eq(#tr.items, 9, "four more")
eq(tr.items[9].take.name, "Noir - variation 8", "numbered on from the ones before")

-- Vary the selected ones in place, then put their original back.
do
  local before = notesOfItem(tr.items[6])
  click("Vary Selected in Place")
  ok(has(g.texts, "Varied 4 items in place"), "varied in place")
  eq(#tr.items, 9, "no new items")
  ok(notesOfItem(tr.items[6]) ~= before, "the notes changed")
  click("Put Back the Original")
  ok(has(g.texts, "Put the original back in 4 items."), "put back")
  eq(notesOfItem(tr.items[6]), notesOfItem(tr.items[1]), "each plays the original again")
end

-- Amount 0: exact copies but for the feel; no changes listed.
slide("##amount", 0)
ok(has(g.texts, "none — exact copies"), "amount 0 says so")
ok(has(g.texts, "No changes to the notes."), "and lists nothing")
slide("##amount", 100)
ok(has(g.texts, "bold, still recognisable"), "amount 100 is bold")

-- One variation: no arrows to step through.
slide("##count", 1)
ok(has(g.texts, "Variation 1 of 1"), "one variation")
ok(not has(g.buttons, ">") and not has(g.buttons, "<"), "no arrows for one: no dead controls")
ok(has(g.buttons, "Make 1 Variation"), "and the button says one")

-- Switches: off is grey, on is yellow.
do
  frame()
  local i = buttonIndex("Rhythm")
  eq(g.ink[i].bg, 0xFFF200FF, "a switch that is on is yellow")
  click("Rhythm")
  i = buttonIndex("Rhythm")
  eq(g.ink[i].bg, 0xA9AFBAFF, "clicked, it is off and grey")
  click("Towards the End")
  i = buttonIndex("Towards the End")
  eq(g.ink[i].bg, 0xFFF200FF, "Where: the chosen one is yellow")
  toggle("Keep the First and Last Notes")
  toggle("Grow Across the Series")
end

-- Settings are saved on the way out and come back.
atexitFn()
do
  local blob = P.ext["MidiVariator:state"]
  ok(blob and blob:find("amount=100") and blob:find("rhythm=0") and blob:find("focus=2")
     and blob:find("keepEnds=0") and blob:find("grow=1") and blob:find("count=1"),
     "settings are saved: " .. tostring(blob))
  P.ext["MidiVariator:state"] = "amount=500;count=-3;focus=9;rhythm=7;nonsense=1;grow"
  project("twinkle", "Twinkle")
  start()
  frame()
  ok(has(g.texts, "bold, still recognisable"), "an amount out of range is clamped to 100")
  ok(has(g.texts, "Variation 1 of 1"), "a count below one is clamped to one")
  eq(g.ink[buttonIndex("Towards the Start")].bg, 0xFFF200FF, "a focus past the end is clamped to the last")
  eq(g.ink[buttonIndex("Rhythm")].bg, 0xFFF200FF, "a switch saved as 7 is simply on")
end

------------------------------------------------------------------------------
-- Apple's Human Interface Guidelines (decision 0015)
------------------------------------------------------------------------------

HIG.check({
  ok = ok, eq = eq, frame = function() frame() end,
  loaded = function()
    P.ext = {}
    project("noir", "Noir")
    start()
    frame()
    frame()
  end,
  warned = function()
    P.ext = {}
    P.reset()
    start()
    click("Use Selected Items")
    return "Select a MIDI item first."
  end,
  dismiss = function() click("Dismiss") end,
  quit = function() atexitFn() end,
  restart = function() start(); frame() end,
  saved = function() return P.ext["MidiVariator:state"] end,
  setSaved = function(v) P.ext["MidiVariator:state"] = v end,
  sizeKey = "textSize",
})

------------------------------------------------------------------------------
-- Other material
------------------------------------------------------------------------------

P.ext = {}
project("piano", "Piano")
start()
frame()
ok(has(g.buttons, "Chord Voicing") and has(g.buttons, "Chord Quality"), "a piano part gets the chord switches")
ok(has(g.checkboxes, "Chord Changes May Leave the Scale"), "and, with Chord quality on, the box to leave the scale")
click("Chord Quality")
ok(not has(g.checkboxes, "Chord Changes May Leave the Scale"), "Chord quality off: the box goes, no dead controls")
click("Chord Quality")
toggle("Chord Changes May Leave the Scale")
atexitFn()
ok(P.ext["MidiVariator:state"]:find("outside=1"), "leaving the scale is remembered")
P.ext = {}
start()
frame()
checkInk("piano")

-- Arpeggios: Chord quality changes them, Chord voicing has nothing to do.
P.ext = {}
project("arpeggios", "Arps")
start()
frame()
ok(has(g.buttons, "Chord Quality"), "arpeggiated chords get the Chord quality switch")
ok(not has(g.buttons, "Chord Voicing"), "but not Chord voicing: no chords struck together")
ok(has(g.checkboxes, "Chord Changes May Leave the Scale"), "and the box to leave the scale")
checkInk("arpeggios")

project("drums", "Beat", 8)
start()
frame()
ok(has(g.texts, "drums"), "drums are recognised")
ok(not buttonIndex("Notes"), "and get no Notes switch: a drum has no pitch to bend")
checkInk("drums")

-- Audition: the variation shown, in the original's place; stepping swaps
-- it while it plays; Stop, REAPER's stop, Make and closing all clean up.
do
  P.ext = {}
  local tr, item = project("noir", "Noir")
  start()
  frame()
  local seed = (1000 * 7 + 0 + 1 * 31) % 2147483000 + 1
  local src = { notes = F.noir, lead = 0, beats = 32, barBeats = 4, pulse = 1 }
  local o = V.defaults(); o.amount = 0.35
  local run = V.series(src, V.analyse(src, T), o, seed, 4, T, 1, {})
  ok(has(g.buttons, "Audition"), "an Audition button")
  click("Audition")
  ok(P.playing, "it plays")
  ok(has(g.buttons, "Stop"), "and the button says Stop")
  eq(g.ink[buttonIndex("Stop")].bg, 0xFFF200FF, "lit while it plays")
  eq(#tr.items, 2, "a temporary item")
  eq(item.mute, 1, "the original silent")
  eq(notesOfItem(tr.items[2]), notesOfList(run[1].notes), "playing the variation shown")
  click(">")
  eq(notesOfItem(tr.items[2]), notesOfList(run[2].notes), "> brings the next one straight in")
  ok(P.playing, "still playing")
  click("Stop")
  ok(not P.playing, "Stop stops")
  eq(#tr.items, 1, "and takes the temporary item away")
  eq(item.mute, 0, "the original heard again")
  ok(has(g.buttons, "Audition"), "the button says Audition again")

  -- REAPER's own stop.
  click("Audition")
  P.playing = false
  frame()
  eq(#tr.items, 1, "stopped in REAPER: cleaned up")
  ok(has(g.buttons, "Audition"), "and the button knows")

  -- Make while it plays: it stops first, and only the variations are made.
  click("Audition")
  click("Make 4 Variations")
  ok(not P.playing, "Make stops the audition")
  eq(#tr.items, 5, "and makes four, nothing else")
  eq(item.mute, 0, "the original unmuted")

  -- Closing the window while it plays.
  P.selected = { item }
  click("Use Selected Items")
  click("Audition")
  atexitFn()
  ok(not P.playing and item.mute == 0, "closing the window stops it")

  -- Starting again after a crash sweeps up what was left.
  click("Audition")
  start()
  eq(item.mute, 0, "a new start unmutes what a crash left muted")
  eq(#tr.items, 5, "and removes the temporary item")
end

-- Forms: what comes after the original. Previewed as made, home is the
-- original's notes, an echo has the changes of what it echoes - and
-- unticking in an echo unticks in both.
do
  P.ext = {}
  local tr = project("noir", "Noir")
  start()
  frame()
  for _, name in ipairs({ "All New", "Home Between", "In Pairs", "A Refrain" }) do
    ok(has(g.buttons, name), "the form " .. name .. " is offered")
  end
  ok(has(g.texts, "A  A' A'' A''' A(4)"), "and the letters of the one chosen")
  click("Home Between")
  ok(has(g.texts, "A  A' A A'' A"), "Home between: A' A A'' A")
  eq(g.ink[buttonIndex("Home Between")].bg, 0xFFF200FF, "lit")
  click(">")
  ok(has(g.texts, "The original again, played afresh"), "the second is home")
  ok(has(g.texts, "No changes: the original, with only the feel new."), "with no changes")
  local seed = (1000 * 7 + 0 + 1 * 31) % 2147483000 + 1
  local src = { notes = F.noir, lead = 0, beats = 32, barBeats = 4, pulse = 1 }
  local o = V.defaults(); o.amount = 0.35; o.form = 2
  local expected = V.series(src, V.analyse(src, T), o, seed, 4, T, 1, {})
  click("Make 4 Variations")
  for i = 1, 4 do
    eq(notesOfItem(tr.items[i + 1]), notesOfList(expected[i].notes), ("form: variation %d as previewed"):format(i))
  end
  eq(V.likeness(F.noir, P.notesOf(tr.items[3])), 1, "the one home plays every note of the original")

  P.selected = { tr.items[1] }
  click("Use Selected Items")
  click("In Pairs")
  click(">")
  ok(has(g.texts, "An echo of variation 1 — the same changes, played afresh"), "the second echoes the first")
  local box
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) then box = box or l end end
  toggle(box)
  ok(g.ticked[box] == false, "unticked in the echo")
  click("<")
  ok(g.ticked[box] == false, "is unticked in what it echoes too")
  local before = #tr.items
  click("Make 4 Variations")
  local a, b = P.notesOf(tr.items[before + 1]), P.notesOf(tr.items[before + 2])
  local pa, pb = {}, {}
  for _, n in ipairs(a) do pa[#pa + 1] = n.pitch end
  for _, n in ipairs(b) do pb[#pb + 1] = n.pitch end
  eq(table.concat(pb, ","), table.concat(pa, ","), "the echo made plays the same notes")

  slide("##count", 1)
  ok(not has(g.buttons, "In Pairs"), "one variation: no forms, no dead controls")
  atexitFn()
  ok(P.ext["MidiVariator:state"]:find("form=3"), "the form is remembered")
  P.ext["MidiVariator:state"] = "form=99;count=4"
  start()
  frame()
  eq(g.ink[buttonIndex("A Refrain")].bg, 0xFFF200FF, "a form past the end is clamped to the last")
end

-- Unticking a change: a box for each, the preview and what is made both
-- leave it out, and a new batch starts with every box ticked.
do
  P.ext = {}
  local tr = project("noir", "Noir")
  start()
  frame()
  local boxes = {}
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) then boxes[#boxes + 1] = l end end
  ok(#boxes >= 2, "every change has a box (" .. #boxes .. ")")
  for _, l in ipairs(boxes) do ok(g.ticked[l], "ticked to begin with") end
  local label = boxes[1]
  local id = tonumber(label:match("##change1%.(%d+)$"))
  ok(id, "the box knows its change")
  toggle(label)
  ok(g.ticked[label] == false, "unticked, the box stays, unticked")
  local seed = (1000 * 7 + 0 + 1 * 31) % 2147483000 + 1
  local src = { notes = F.noir, lead = 0, beats = 32, barBeats = 4, pulse = 1 }
  local o = V.defaults(); o.amount = 0.35
  local an = V.analyse(src, T)
  local with = V.series(src, an, o, seed, 4, T, 1, {})
  local without = V.series(src, an, o, seed, 4, T, 1, {}, { [1] = { [id] = true } })
  ok(notesOfList(with[1].notes) ~= notesOfList(without[1].notes), "set up: unticking changes the notes")
  click("Make 4 Variations")
  eq(notesOfItem(tr.items[2]), notesOfList(without[1].notes), "what is made leaves the unticked change out")
  eq(notesOfItem(tr.items[3]), notesOfList(with[2].notes), "and the other variations are as they were")
  -- A setting changed: a new batch, every box ticked.
  P.selected = { tr.items[1] }
  click("Use Selected Items")
  local first
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) then first = first or l end end
  toggle(first)
  slide("##amount", 50)
  slide("##amount", 35)
  local all = true
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) and not g.ticked[l] then all = false end end
  ok(all, "after a setting changes, every box is ticked again")
  -- Unticked in one variation, not in the next.
  frame()
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) then first = l; break end end
  toggle(first)
  click(">")
  local nextAll = true
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) and not g.ticked[l] then nextAll = false end end
  ok(nextAll, "an unticked box belongs to its own variation")
  click("<")
  ok(g.ticked[first] == false, "and is still unticked coming back")
end

-- Develop: only near the top of the slider, never for drums, and what it
-- previews at 100% is what it makes.
do
  P.ext = {}
  local tr = project("noir", "Noir")
  start()
  frame()
  ok(not has(g.buttons, "Develop the Motif"), "at 35% there is no Develop switch: no dead controls")
  slide("##amount", 70)
  ok(not has(g.buttons, "Develop the Motif"), "nor at 70%, where it cannot happen")
  slide("##amount", 100)
  ok(has(g.buttons, "Develop the Motif"), "at 100% there is")
  eq(g.ink[buttonIndex("Develop the Motif")].bg, 0xFFF200FF, "on by default")
  ok(has(g.texts, "and now and then a stretch developed"), "and the amount says so")
  local seed = (1000 * 7 + 0 + 1 * 31) % 2147483000 + 1
  local src = { notes = F.noir, lead = 0, beats = 32, barBeats = 4, pulse = 1 }
  local o = V.defaults(); o.amount = 1
  local expected = V.series(src, V.analyse(src, T), o, seed, 4, T, 1, {})
  local developed = 0
  for _, var in ipairs(expected) do
    for _, c in ipairs(var.moves) do if c.kind == "develop" then developed = developed + 1 end end
  end
  ok(developed > 0, "set up: this batch has something developed")
  click("Make 4 Variations")
  for i = 1, 4 do
    eq(notesOfItem(tr.items[i + 1]), notesOfList(expected[i].notes),
       ("at 100%%, variation %d is exactly the one previewed"):format(i))
  end
  -- What the list of changes shows across a few sets: developed or not.
  local DEVELOPED = { "a sequence", "upside down", "reverse order", "intervals widened",
                      "intervals narrowed", "first half again" }
  local function anyDeveloped()
    local found = false
    for _ = 1, 3 do
      for _ = 1, 4 do
        frame()
        for _, t in ipairs(g.checkboxes) do
          for _, w in ipairs(DEVELOPED) do if t:find(w, 1, true) then found = true end end
        end
        click(">")
      end
      click("New Set")
    end
    return found
  end
  ok(anyDeveloped(), "on: the list shows stretches developed")
  click("Develop the Motif")
  eq(g.ink[buttonIndex("Develop the Motif")].bg, 0xA9AFBAFF, "switched off, it is grey")
  ok(not anyDeveloped(), "off: none")
  ok(not has(g.texts, "and now and then a stretch developed"), "and the amount no longer says so")
  atexitFn()
  ok(P.ext["MidiVariator:state"]:find("develop=0"), "and that is remembered")
  P.ext = {}
  project("drums", "Beat", 8)
  start()
  slide("##amount", 100)
  ok(not has(g.buttons, "Develop the Motif"), "drums are never developed: no switch")
end

-- Two items at once, on two tracks, sounding together: varied as one
-- piece (Vary them together, on by default), each variation of the tune
-- over the same variation of the chords - exactly as previewed.
do
  P.reset()
  P.ext = {}
  local a = P.track("Melody")
  local b = P.track("Chords")
  P.selected = { P.item(a, 0, 16, F.twinkle, "Tune"), P.item(b, 0, 16, F.popChords, "Harmony") }
  P.item(b, 16, 4, F.single, "In the way")   -- only on the chords' track
  start()
  frame()
  ok(has(g.texts, "“Tune”") and has(g.texts, "“Harmony”"), "both sources listed")
  ok(has(g.buttons, "Vary Them Together"), "items that sound together can be varied together")
  eq(g.ink[buttonIndex("Vary Them Together")].bg, 0xFFF200FF, "on by default")
  local srcs = Place.read()
  local combined = V.combine(srcs)
  local o = V.defaults(); o.amount = 0.35
  local seed = (1000 * 7 + 0 + 1 * 31) % 2147483000 + 1
  local run = V.series(combined, V.analyse(combined, T), o, seed, 4, T, 1, {})
  local listed = false
  for _, l in ipairs(g.checkboxes) do
    if l:find("“" .. srcs[1].name .. "” + “" .. srcs[2].name .. "”", 1, true) then listed = true end
  end
  ok(listed, "the changes are listed once, for both")
  click("Make 4 Variations")
  eq(#a.items, 5, "the melody's variations on the melody's track")
  eq(#b.items, 6, "the chords' on the chords' track")
  local function sorted(tr)
    local out = {}
    for _, it in ipairs(tr.items) do if it.take.name:find("variation") then out[#out + 1] = it end end
    table.sort(out, function(x, y) return P.posQN(x) < P.posQN(y) end)
    return out
  end
  local va, vb = sorted(a), sorted(b)
  eq(P.posQN(va[1]), 32, "the place taken on the chords' track is skipped for the tune too")
  for i = 1, 4 do
    local parts = V.split(run[i].notes, combined)
    local ta = srcs[1].track == a and 1 or 2
    eq(notesOfItem(va[i]), notesOfList(parts[ta]), ("together: the tune's variation %d as previewed"):format(i))
    eq(notesOfItem(vb[i]), notesOfList(parts[3 - ta]), ("and the chords' %d"):format(i))
    eq(P.posQN(va[i]), P.posQN(vb[i]), "lined up with each other")
  end
  -- Varied in place together.
  P.selected = { va[1], vb[1] }
  click("Vary Selected in Place")
  ok(has(g.texts, "Varied 2 items in place"), "varied in place together")

  -- Off: each on its own, as before.
  P.selected = { a.items[1], b.items[1] }
  click("Use Selected Items")
  click("Vary Them Together")
  eq(g.ink[buttonIndex("Vary Them Together")].bg, 0xA9AFBAFF, "switched off")
  srcs = Place.read()
  -- Make and Vary selected in place each drew a new seed.
  local function nextSeed(x) return (1000 * 7 + 0 + x * 31) % 2147483000 + 1 end
  local alone = V.series(srcs[1], V.analyse(srcs[1], T), o, nextSeed(nextSeed(seed)), 4, T, 1, {})
  local had = {}
  for _, it in ipairs(srcs[1].track.items) do had[it] = true end
  click("Make 4 Variations")
  local firstNew
  for _, it in ipairs(srcs[1].track.items) do
    if not had[it] and (not firstNew or P.posQN(it) < P.posQN(firstNew)) then firstNew = it end
  end
  eq(notesOfItem(firstNew), notesOfList(alone[1].notes), "off: each varied on its own")
  atexitFn()
  ok(P.ext["MidiVariator:state"]:find("together=0"), "and that is remembered")
end

-- Items that do not sound together: no switch.
do
  P.reset()
  local a = P.track("Melody")
  P.selected = { P.item(a, 0, 16, F.twinkle, "One"), P.item(a, 32, 16, F.twinkle, "Two") }
  start()
  frame()
  ok(not has(g.buttons, "Vary Them Together"), "items apart in time: nothing to vary together")
  project("noir", "Noir")
  start()
  frame()
  ok(not has(g.buttons, "Vary Them Together"), "nor one item alone")
end

-- A collapsed window still pops its theme.
do
  project("noir", "Noir")
  start()
  g.collapsed = true
  frame()
  g.collapsed = false
  frame()
end

-- The source item deleted behind the script's back.
do
  local tr2, it = project("noir", "Noir")
  start()
  frame()
  reaper.DeleteTrackMediaItem(tr2, it)
  click("Make 4 Variations")
  ok(has(g.texts, "The item is no longer in the project"), "a deleted source is noticed, not written from")
  eq(#tr2.items, 0, "and nothing is made")
end

------------------------------------------------------------------------------
-- Varying in place items that share their MIDI, or have to be replaced
--
-- Pasted copies are often pooled: each is given MIDI of its own. An item
-- playing a .mid from disk is replaced by a new one (decision 0017).
-- The window once kept its list of selected items from before the click
-- and asked REAPER about the deleted ones - "bad argument #1 to
-- 'GetSetMediaItemInfo_String' (MediaItem expected)" in REAPER itself.
------------------------------------------------------------------------------

do
  P.reset()
  P.ext = {}
  local tr = P.track("Piano")
  local copies = {
    P.item(tr, 0, 16, F.twinkle, "Twinkle", { pooled = true }),
    P.item(tr, 16, 16, F.twinkle, "Twinkle", { pooled = true }),
    P.item(tr, 32, 16, F.twinkle, "Twinkle", { file = "/music/twinkle.mid" }),
  }
  P.selected = { copies[1], copies[2], copies[3] }
  start()
  frame()
  click("Vary Selected in Place")
  ok(has(g.texts, "Varied 3 items in place"), "pooled and file items are varied in place")
  ok(copies[1].alive and copies[2].alive, "the pooled copies are the same items")
  ok(copies[1].pool ~= copies[2].pool, "each now with MIDI of its own")
  ok(not copies[3].alive, "the one playing a file was replaced")
  eq(#P.selected, 3, "all three selected")
  ok(has(g.buttons, "Put Back the Original"), "which can be put back")
  click("Vary Selected in Place")
  ok(has(g.texts, "Varied 3 items in place"), "and varied again")
  click("Put Back the Original")
  ok(has(g.texts, "Put the original back in 3 items."), "and put back")
end

-- REAPER refusing part-way: the window says nothing was changed, and why.
for _, case in ipairs({
  { "Vary Selected in Place", "REAPER couldn’t vary the items. Nothing was changed." },
  { "Put Back the Original", "REAPER couldn’t put the original back. Nothing was changed." },
  { "Make 4 Variations", "REAPER couldn’t make the items. Nothing was changed." },
  { "Audition", "REAPER couldn’t play the variation. Nothing was changed." },
}) do
  P.reset()
  P.ext = {}
  local tr = P.track("Piano")
  P.selected = { P.item(tr, 0, 16, F.twinkle, "Twinkle") }
  start()
  frame()
  if case[1] == "Put Back the Original" then click("Vary Selected in Place") end
  P.fail.MIDI_InsertNote = { at = 2, how = "refuse" }
  click(case[1])
  P.fail = {}
  ok(has(g.texts, case[2]), case[1] .. ": a refusal is said")
  ok(has(g.texts, "(REAPER refused a note)"), case[1] .. ": with the reason")
  eq(#tr.items, 1, case[1] .. ": and nothing is left behind")
  eq(P.undoDepth, 0, case[1] .. ": the undo step closed")
  eq(P.refreshDepth, 0, case[1] .. ": the screen refresh put back")
  frame()
end

------------------------------------------------------------------------------
-- The scale: picking one, pivoting, and staying in the original's notes
------------------------------------------------------------------------------

local function pcsOfItems(items)
  local pcs = {}
  for _, it in ipairs(items) do
    for _, n in ipairs(P.notesOf(it)) do pcs[n.pitch % 12] = true end
  end
  return pcs
end

do
  P.ext = {}
  local tr = project("twinkle", "Twinkle")
  start()
  frame()
  ok(has(g.texts, "Heard as C Major."), "it says what it heard")
  eq(g.ink[buttonIndex("C")].bg, 0xFFF200FF, "the heard root is lit")
  eq(g.ink[buttonIndex("Major")].bg, 0xFFF200FF, "and the heard scale")
  ok(not has(g.buttons, "Back to What It Heard"), "nothing to go back to yet: no dead controls")
  ok(not has(g.checkboxes, "Bring the Original into This Scale"), "nor anything to bring into a scale")
  ok(has(g.texts, "Choose another scale to take the variations there."), "and it says what picking does")

  -- Pivot to C minor.
  click("Minor (Natural)")
  eq(g.ink[buttonIndex("Minor (Natural)")].bg, 0xFFF200FF, "the picked scale is lit")
  ok(has(g.buttons, "Back to What It Heard"), "now there is a way back")
  ok(has(g.checkboxes, "Bring the Original into This Scale"), "and the pivot is offered")
  ok(has(g.texts, "Moved into C Minor (Natural): E → Eb, A → Ab."), "and says what the pivot moves")
  click("Make 4 Variations")
  local made = {}
  for i = 2, 5 do made[#made + 1] = tr.items[i] end
  local pcs = pcsOfItems(made)
  local cminor = { [0] = true, [2] = true, [3] = true, [5] = true, [7] = true, [8] = true, [10] = true }
  local outside = {}
  for pc in pairs(pcs) do if not cminor[pc] then outside[#outside + 1] = pc end end
  eq(#outside, 0, "every note made is in C minor")
  local kept = V.decode(tr.items[2].ext.MidiVariator)
  local hasE = false
  for _, n in ipairs(kept) do if n.pitch == 64 then hasE = true end end
  ok(hasE, "but the original kept inside is the real one, in C major")
  click("Put Back the Original")
  ok(pcsOfItems({ tr.items[2] })[4], "so putting it back brings the E back")

  -- Vary in place follows the picked scale too.
  click("Vary Selected in Place")
  pcs = pcsOfItems(made)
  outside = {}
  for pc in pairs(pcs) do if not cminor[pc] then outside[#outside + 1] = pc end end
  eq(#outside, 0, "varied in place: still all in C minor")

  -- Not pivoting: the original's notes stay, the changes use the scale.
  P.selected = { tr.items[1] }
  toggle("Bring the Original into This Scale")
  ok(has(g.texts, "notes of the original outside C Minor (Natural) stay as they are"),
     "unticked, it says the original stays as it is")

  -- Picking the heard key again is going back.
  click("Major")
  ok(not has(g.buttons, "Back to What It Heard"), "picking what it heard goes back to it")
  click("D")
  ok(has(g.buttons, "Back to What It Heard"), "a new root is a pick")
  click("Back to What It Heard")
  eq(g.ink[buttonIndex("C")].bg, 0xFFF200FF, "back: C lit again")
  ok(not has(g.buttons, "Back to What It Heard"), "and the way back hides itself")

  -- A scale every note is already in: nothing to bring in.
  click("F")
  ok(has(g.texts, "Every note of the original is in F Major already"), "Twinkle has no B: F major holds it all")
  ok(not has(g.checkboxes, "Bring the Original into This Scale"), "and no box that would do nothing")

  -- Reading another item forgets the pick: it belonged to that music.
  click("Use Selected Items")
  ok(not has(g.buttons, "Back to What It Heard"), "a new source starts from what is heard")

  -- Stay in the original's notes: the picker goes away.
  click("Stay in the Original’s Notes")
  ok(has(g.texts, "Changes use only C D E F G A."), "it lists the notes it will use")
  ok(not has(g.buttons, "Minor (Natural)") and not has(g.buttons, "Db"), "no picker while it is on")
  eq(g.ink[buttonIndex("Stay in the Original’s Notes")].bg, 0xFFF200FF, "the switch is lit")
  local before = #tr.items
  slide("##amount", 100)
  click("Make 4 Variations")
  made = {}
  for i = before + 1, #tr.items do made[#made + 1] = tr.items[i] end
  eq(#made, 4, "made")
  pcs = pcsOfItems(made)
  ok(not pcs[11] and not pcs[10], "no B or Bb: only the notes Twinkle plays")

  atexitFn()
  local blob = P.ext["MidiVariator:state"]
  ok(blob:find("own=1") and blob:find("fit=0"), "both switches are remembered: " .. blob)
  P.ext["MidiVariator:state"] = "own=5;fit=-2"
  start()
  frame()
  eq(g.ink[buttonIndex("Stay in the Original’s Notes")].bg, 0xFFF200FF, "own clamped to on")
end

-- Drums have no scale step, and the steps close up.
do
  project("drums", "Beat", 8)
  start()
  frame()
  eq(#g.headings, 3, "drums: three steps")
  eq(g.headings[2], "What May Change", "the scale step is left out")
  ok(has(g.texts, "2"), "and numbered on without a gap")
end

-- Drums first and a melody second: the scale is the melody's.
do
  P.reset()
  local a = P.track("Drums")
  local b = P.track("Tune")
  P.selected = { P.item(a, 0, 8, F.drums, "Beat"), P.item(b, 0, 16, F.twinkle, "Tune") }
  P.ext = {}
  start()
  frame()
  ok(has(g.texts, "Heard as C Major in “Tune”."), "the key comes from the item that has one, named")
  click("Minor (Natural)")
  click("Make 4 Variations")
  eq(#a.items, 5, "the drums are varied")
  eq(#b.items, 5, "and the tune")
end

------------------------------------------------------------------------------
-- The final sweep of Apple's Foundations (decision 0015, 1.5)
------------------------------------------------------------------------------

do
  local contrast, GROUND = HIG.contrast, 0x23272EFF
  local function rgb(col)
    return math.floor(col / 16777216) % 256, math.floor(col / 65536) % 256, math.floor(col / 256) % 256
  end
  local function lum(col) local r, gg, b = rgb(col); return r + gg + b end
  local function size200() HIG.menuFrame({ frame = function() frame() end }, "Text Size 200%") end

  -- The theme: popups a step lighter, every grey blue-shifted, words 7:1,
  -- the edges of controls 3:1.
  P.ext = {}
  project("noir", "Noir")
  start()
  frame()
  local th = g.theme
  eq(th.Col_PopupBg, 0x2A2F37FF, "menus and tooltips are a step lighter than the window")
  ok(lum(th.Col_PopupBg) > lum(th.Col_WindowBg), "lighter, not darker")
  eq(th.Col_Border, 0x3A404AFF, "with an edge of their own")
  for name, col in pairs(th) do
    local r, gg, b = rgb(col)
    if col ~= 0xFFF200FF then ok(r < gg and gg < b, tostring(name) .. " is a blue-shifted grey (R < G < B)") end
  end
  for _, name in ipairs({ "Col_MenuBarBg", "Col_Header", "Col_HeaderHovered", "Col_HeaderActive",
                          "Col_ResizeGrip", "Col_ScrollbarGrab" }) do
    ok(th[name], name .. " is the house's, not ImGui's own")
  end
  ok(contrast(th.Col_Text, th.Col_PopupBg) >= 7, "a menu's words are 7:1 on it")
  ok(contrast(th.Col_TextDisabled, th.Col_PopupBg) >= 7, "and so are its keys, which ImGui writes in TextDisabled")
  for _, name in ipairs({ "Col_MenuBarBg", "Col_HeaderHovered", "Col_HeaderActive" }) do
    ok(contrast(th.Col_Text, th[name]) >= 7, "words are 7:1 on " .. name)
  end
  ok(contrast(th.Col_ScrollbarGrab, th.Col_ScrollbarBg) >= 3, "the scrollbar's thumb is 3:1 on its track")
  ok(contrast(th.Col_ResizeGrip, th.Col_WindowBg) >= 3, "the resize corner is 3:1 on the window")
  ok(#g.boxes >= 3, "boxes and sliders drawn: " .. #g.boxes)
  for _, b in ipairs(g.boxes) do
    ok(b.size >= 1 and b.edge and contrast(b.edge, GROUND) >= 3 and contrast(b.edge, th.Col_FrameBg) >= 3,
       "'" .. b.label .. "' has an edge 3:1 on the window and on its own fill")
  end

  -- Headings bold, the title naming the source, the roll's notes in words,
  -- the arrows named.
  ok(#g.headingFonts >= 3, "headings drawn")
  for i, b in ipairs(g.headingFonts) do ok(b, "heading " .. i .. " is bold") end
  ok(g.title:find("^Midi Variator — Noir###"), "the title names the source: " .. tostring(g.title))
  ok(has(g.texts, "the darker notes are the original and the bright ones the variation"),
     "the roll's notes are told apart in words")
  ok(has(g.tips, "Previous Variation") and has(g.tips, "Next Variation"), "the arrows say their names")
  local full
  for _, l in ipairs(g.checkboxes) do
    local text = l:match("^(.*)##change")
    if text then full = full or has(g.tips, text .. "\n") end
  end
  ok(full, "a change's tooltip carries its whole line, in case the window cuts it short")
  eq(g.minW, 400, "the window cannot be made narrower than 400 points")

  -- Nothing runs off the edge at 200%.
  size200()
  ok(not g.overflow, "at 200%, nothing runs off the window's edge: " .. tostring(g.overflow))
  eq(g.minW, 800, "and its least width grows with the text")
  P.ext = {}
  project("piano", "Piano")
  start()
  frame()
  size200()
  ok(has(g.checkboxes, "Chord Changes May Leave the Scale") and not g.overflow,
     "nor with the chord switches and their box: " .. tostring(g.overflow))
  P.ext = {}
  P.reset()
  local a, b = P.track("Melody"), P.track("Chords")
  P.selected = { P.item(a, 0, 16, F.twinkle, "Tune"), P.item(b, 0, 16, F.popChords, "Harmony") }
  start()
  frame()
  size200()
  ok(g.title:find("Tune and 1 more", 1, true), "two items are named in the title: " .. tostring(g.title))
  ok(not g.overflow, "nor with two items: " .. tostring(g.overflow))
  click("Make 4 Variations")
  ok(has(g.buttons, "Put Back the Original") and not g.overflow,
     "nor with Make, Vary Selected in Place and Put Back the Original in a row: " .. tostring(g.overflow))
  P.ext = {}

  -- Escape lets go of what it holds before it closes the window.
  project("noir")
  start()
  frame()
  g.focused = true
  frame()
  g.focused = false
  g.keys = { [ImGui.Key_Escape] = true }
  frame()
  g.keys = nil
  ok(deferred ~= nil, "Escape with the keyboard on a control lets go of it, and the window stays")
  g.popup = true
  frame()
  g.popup = false
  g.keys = { [ImGui.Key_Escape] = true }
  frame()
  g.keys = nil
  ok(deferred ~= nil, "Escape with a menu open closes the menu, and the window stays")
  frame()
  g.keys = { [ImGui.Key_Escape] = true }
  frame()
  g.keys = nil
  ok(deferred == nil, "Escape with nothing held closes the window")

  -- Unticked changes are not thrown away without asking.
  project("noir", "Noir")
  start()
  frame()
  local box
  for _, l in ipairs(g.checkboxes) do if l:find("##change", 1, true) then box = box or l end end
  toggle(box)
  ok(g.ticked[box] == false, "a change unticked")
  P.calls.ask, P.answer = nil, 2
  click("New Set")
  eq(P.calls.ask, 1, "a new set over unticked changes asks first")
  eq(P.asked and P.asked.kind, 1, "with OK and Cancel")
  ok(g.ticked[box] == false, "Cancel keeps the box unticked")
  click("Use Selected Items")
  ok(g.ticked[box] == false and P.calls.ask == 2, "reading the item again asks too")
  g.closeClick = true
  frame()
  g.closeClick = false
  ok(deferred ~= nil and P.calls.ask == 3, "closing the window asks, and Cancel keeps it open")
  P.answer = 1
  click("New Set")
  ok(P.calls.ask == 4 and g.ticked[box] ~= false, "OK lets them go")
  P.answer = nil
  click("New Set")
  eq(P.calls.ask, 4, "with nothing unticked, nothing is asked")
  g.closeClick = true
  frame()
  g.closeClick = false
  ok(deferred == nil, "and closing just closes")
  P.ext = {}
end

------------------------------------------------------------------------------
-- Every button, from a fresh start, in every state
------------------------------------------------------------------------------

local STATES = {
  { "a melody", function() project("noir", "Noir") end },
  { "a piano part", function() project("piano", "Piano") end },
  { "drums", function() project("drums", "Beat", 8) end },
  { "variations selected", function()
      local t = project("twinkle", "Twinkle")
      start(); frame(); click("Make 4 Variations")
    end },
  { "nothing selected", function() P.reset() end },
  -- Picked in the window, so done after the script starts (third entry).
  { "a scale picked", function() project("twinkle", "Twinkle") end,
    function() click("Dorian") end },
  { "a pivot switched off", function() project("twinkle", "Twinkle") end,
    function() click("Minor (Natural)"); toggle("Bring the Original into This Scale") end },
  { "own notes", function() project("twinkle", "Twinkle") end,
    function() click("Stay in the Original’s Notes") end },
  { "arpeggios", function() project("arpeggios", "Arps") end },
  { "a tune and its chords", function()
      P.reset()
      local a, b = P.track("Melody"), P.track("Chords")
      P.selected = { P.item(a, 0, 16, F.twinkle, "Tune"), P.item(b, 0, 16, F.popChords, "Harmony") }
    end },
  { "a melody at 100%", function() project("noir", "Noir") end,
    function() slide("##amount", 100) end },
}

local reached = {}
for _, state in ipairs(STATES) do
  state[2]()
  P.ext = {}
  start()
  frame()
  if state[3] then state[3]() end
  local count = #g.buttons
  for i = 1, count do
    state[2]()
    P.ext = {}
    start()
    frame()
    if state[3] then state[3]() end
    local label = g.buttons[i]
    if label then
      local okCall, err = pcall(function()
        frame(i)
        frame()
        frame()
      end)
      ok(okCall, ("%s: clicking '%s' works (%s)"):format(state[1], label, tostring(err)))
      reached[label] = true
      checkInk(state[1] .. " after " .. label)
      ok(not g.overflow, ("%s after '%s': nothing runs off the window's edge: %s"):format(
         state[1], label, tostring(g.overflow)))
    end
  end
end
for _, name in ipairs({ "Use Selected Items", "Notes", "Rhythm", "Add Notes", "Leave Notes Out",
                        "Chord Voicing", "Chord Quality", "Timing", "Velocity", "Lengths", "Anywhere", "Towards the End", "Towards the Start",
                        "<", ">", "New Set", "Make 4 Variations", "Vary Selected in Place",
                        "Put Back the Original", "Stay in the Original’s Notes", "Back to What It Heard",
                        "Db", "B", "Major", "Minor Pentatonic", "Diminished Half-Whole",
                        "Develop the Motif", "Vary Them Together", "Audition", "All New", "Home Between", "In Pairs", "A Refrain" }) do
  ok(reached[name], "the sweep reached '" .. name .. "'")
end

C.done()
