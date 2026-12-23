--[[
Minimap (add-on v0.6.9): a round, north-up map of the zone around this
character, drawn with windower.prim images and one texts object
(docs/features/minimap.md).

  * Frame styles, chosen in the app (t=addon name=minimap style=A|B):
    A crystal bezel (default: a thin octagon hugging the map, flat bottom)
    with the zone timer on a plate under the bezel; B compass ring with the
    zone timer in a pill under the ring.
  * Map view: everything inside the round window (the map picture, the
    dots, the target ring and line, the dashed range ring and the player
    arrow) is one texture rendered by the add-on's native module
    bin/vananav.dll (crates/vananav-native) and shown on the
    map prim. Without the module the minimap shows nothing; the chat and
    //lxr status say why.
  * Map: the zone's own map picture, read by the native module straight
    from the game's own files (windower.ffxi_path; nothing is extracted,
    copied or shipped). The module finds the map files on a background
    thread when it starts; until then, and in a zone without a map, the
    dots show alone in the window. Zone, floor and positions come from
    windower.ffxi.get_map_data.
  * Player arrow in the centre turned to the heading.
  * Dots: teal party / alliance (trusts and pets too), lavender other
    players, mint NPCs, coral enemies (claimed or not).
    The current target gets a pink ring and a solid pink line from the
    player. A dashed range ring (RANGE yalms). Entities on another floor
    (another map id) are hidden.
  * Zone timer: time since the last zone change, HH:MM:SS, then
    "1d 02:43:55" past 24 h. Starts again on login; survives an add-on
    reload in the same zone (start time saved per character).
  * Frame buttons: zoom +, zoom - and the zone timer
    toggle (A slides the plate down out of / back up behind the bezel, B
    shows / hides the pill); A also has an opacity button that opens a
    slider for the whole minimap's opacity. Mouse wheel over the map zooms.
    Drag the frame to move it.
  * Saved per character in data/settings.xml (minimap): position, zoom,
    timer shown, zone timer start; and what the app last sent: shown,
    style, size, opacity.

The view: the native module samples the map around the player's sub-pixel
map position, cuts the round window (anti-aliased edge, the same radius as
the frame window), draws the overlays and writes an uncompressed 32-bit DDS
to data/minimap/ under a name never used before (view_<char>_<n>.dds), so
a texture cached by path can never show an older picture. The map prim shows it 1:1 (one texture px per screen px),
centred on the frame window; the circle's sub-pixel offset is passed to the
module, so the window never moves or resizes at any zoom or position. It is
redrawn when something in it changes, at most every REDRAW_MIN seconds.
Frames are drawn under the map; the map's own round edge does the clipping.

Reads only. Sends nothing to the game; writes only its own files under
data/.
]]

local M = {}

local Mini = {}
Mini.__index = Mini

-- Geometry, in frame units: the frame art is a 300 x 300 box (the mock's
-- viewBox); SIZE px on screen = 300 units at size 300.
M.UNITS = 300
M.CX, M.CY = 150, 150         -- window centre
M.RW = 112                    -- round map window radius
M.HIT_R = 140                 -- frame drag area radius
M.DEFAULT_SIZE = 268          -- 200.96 px map window, the reference map's 200 px circle
M.MIN_SIZE, M.MAX_SIZE = 160, 480
M.DEFAULT_OPACITY = 100
M.DEFAULT_STYLE = 'A'
-- Visible diameter, map px; + goes right. The default (104) shows the map
-- at the reference map's 1.93 screen px per map px at the default size.
M.ZOOMS = {588, 416, 294, 208, 147, 104, 74, 52, 37, 26}
M.DEFAULT_ZOOM = 6
M.ZOOM_PPY = 0.4               -- map px a yalm the zoom steps are written for (scale 2)
M.ZOOM_MIN_PX = 26             -- fewest map px across the window: a picture is never enlarged further
M.PROBE = 60                  -- yalms between the two points that give a map's scale
M.REDRAW_MIN = 1 / 30         -- seconds between map redraws while something moves
M.MAP_RETRY = 0.5             -- seconds between asks while the game's map files are being found
M.CAL_MIN, M.CAL_SPREAD = 6, 8   -- calibration: samples, yalms of spread on each axis
M.CAL_ADOPT = 0.5             -- map px a refit must move a position by before it is used
-- Snapping the fit to the game's whole scale and offsets: how close the
-- fitted values must be (in whole-number units), yalms of spread on each
-- axis, and samples needed for the offsets.
M.CAL_SNAP, M.CAL_SNAP_SPREAD, M.CAL_SNAP_N = 0.3, 20, 12
M.ENTITY_INTERVAL = 0.1       -- seconds between entity scans
M.RANGE = 15                  -- range ring radius, yalms
M.FADE_TIME = 0.25             -- seconds to fade out and in round the game's map
M.REVEAL_FRAMES = 4             -- frames new images stay transparent while their textures load
-- Starting place of the frame: this far from the right and top screen edges.
M.DEFAULT_RIGHT, M.DEFAULT_TOP = 212, 27
M.MAP_CMD_WAIT = 2             -- seconds after /map for the map's menu to open
M.NOMAP_PX_PER_YALM = 1       -- scale when the zone has no map picture
M.DOTS_MAX = 160
M.TRACK_MAX = 96              -- entities re-read every frame (those in or near the window)
M.TRACK_MARGIN = 8            -- map px past the window edge that are still re-read
-- When the server's position for a moving monster arrives, the client
-- writes it into the monster's position for one frame and then puts its own
-- walked position back. A reading further from the last one than a monster
-- can move (SPIKE_SPEED yalms a second over at most SPIKE_DT seconds, plus
-- SPIKE_SLACK) is held for that frame; a jump that is still there on the
-- next reading is a real warp. Positions change about 10 times a second and
-- the server position is about 2 yalms ahead of a walking monster.
M.SPIKE_SPEED, M.SPIKE_SLACK, M.SPIKE_DT = 12, 0.3, 0.25
M.SPIKE_HOLD = 0.15           -- seconds a jump must last to be a warp
M.OPACITY_MIN = 20            -- opacity slider's lowest value, percent
-- Overlay sizes, frame units (the look of the earlier dot, ring, line and
-- arrow textures): dot radius and its dark outline, target ring radius and
-- width, target line width, arrow half length (where the line starts).
M.DOT_R, M.DOT_INK_W = 2.2, 0.6   -- 4.5 px across at the default size, the reference's dot
M.TARGET_R, M.TARGET_W = 7.125, 1.78
M.LINE_W = 2.1
M.ARROW_HALF = 11
M.ARROW_INK_W = 0.45           -- arrow outline width, arrow units
M.SHADOW_W, M.SHADOW_A, M.SHADOW_DY = 7, 0.62, 0   -- inner shadow: width (units), strength, offset down (units)
M.RANGE_W = 1.75              -- range ring width, screen px
M.RANGE_DASHES = 48
M.BUTTON, M.BUTTON_HIT = 29, 12   -- button texture size and click radius, units
M.SLIDE_TIME = 0.25           -- seconds for the A plate slide
M.TEXT_SIZE = 11              -- zone timer font size at size 300, scaled with the frame
-- Zone timer font. Its digits all have one advance width, so HH:MM:SS is
-- the same width for every time. Advance widths and line height as a share
-- of the font size in px (pt * 96 / 72).
M.TEXT_FONT, M.TEXT_FONTS = 'Segoe UI Semibold', {'Segoe UI', 'Arial'}
M.TEXT_DIGIT, M.TEXT_COLON, M.TEXT_LINE = 0.565, 0.27, 1.33
-- Gap from the text box's top to the digits' top (measured in game).
M.TEXT_INK_TOP = 0.44
M.TIME_CELLS = 8              -- HH:MM:SS; a days prefix ("1d ") sits to its left
-- Width of the days prefix ("<d>d "), as a share of the font size in px.
M.TEXT_PREFIX = {d = 0.62, [' '] = 0.27}
M.NATIVE = 'vananav'   -- bin/<NATIVE>.dll, luaopen_<NATIVE>
-- File name carries the renderer version: Windows keeps a loaded DLL in the
-- game process across add-on reloads, so a new build must have a new name.
-- Keep in step with crates/vananav-native/Cargo.toml.
M.NATIVE_FILE = 'vananav-0.1.5'

-- Colours: a, r, g, b
M.COLOURS = {
  -- Dark, saturated colours: teal party, lavender players, dark teal NPCs,
  -- dark pink monsters; darkened
  -- and saturated to a contrast of about 2.5 against the map's parchment.
  party = {255, 7, 134, 170},      -- teal
  player = {255, 114, 103, 243},   -- lavender
  npc = {255, 0, 136, 144},        -- dark teal
  enemy = {255, 218, 52, 150},     -- dark pink
  target = {255, 249, 134, 214},   -- pink
  range = {255, 7, 134, 170},      -- teal, dashed
  dot_ink = {217, 14, 14, 30},     -- dot outline
  arrow = {255, 117, 220, 249},    -- arrow, left half: teal
  arrow2 = {255, 7, 134, 170},     -- arrow, right half: dark teal
  arrow_ink = {190, 14, 14, 30},   -- arrow outline
}
M.TIMER_RGB = {A = {247, 248, 250}, B = {200, 196, 252}}

-- Frame styles: textures and positions (units, top-left of the 300 box).
-- plate: {texture, x, y, w, h}; slide: units the plate slides up to hide
-- (nil: shown / hidden); clip: the bezel's lowest edge (y): while the
-- plate slides, the timer text is shown only when wholly below it;
-- buttons: centre x, y (a style without a button does not show it);
-- timer: text centre on the plate when shown; slider: the opacity
-- slider's panel {x, y, w, h}, its track {x0, x1} and the panel's place
-- below the frame when there is no room left of it {x, y}. Keep in step
-- with tools/addon_assets/make_minimap_frames.ps1.
M.STYLES = {
  A = {
    frame = 'minimap_a_bezel.png',
    shadow = false,           -- a dark inset in the bezel instead of a shadow on the map
    plate = {'minimap_a_timer_tab.png', 80, 217, 140, 70},
    slide = 22,               -- units the plate moves up to hide behind the bezel
    clip = 269,               -- the bezel's flat bottom
    timer = {150, 274},
    timer_fit = 108,          -- widest the timer text may be on the plate, units
    -- On the bezel band at radius 124 (the button's 11.8-unit circle clears
    -- the 112 map window): 36 and 54 degrees below east, mirrored west; no
    -- reset button. Show / hide buttons on the same band: NPCs, players and
    -- monsters down the upper-right side (36, 18 and 0 degrees above east),
    -- the range ring 18 degrees below west.
    buttons = {zoom_in = {250.3, 222.9}, zoom_out = {222.9, 250.3}, opacity = {49.7, 222.9}, timer = {77.1, 250.3},
      npcs = {250.3, 77.1}, players = {267.9, 111.7}, monsters = {274, 150}, range = {32.1, 188.3}},
    slider = {panel = {-84, 210, 116, 26}, track = {-73, 21}, below = {92, 298}},
  },
  B = {
    frame = 'minimap_b_compass.png',
    -- The clock pill sits in front of the ring, on its bottom band.
    plate = {'minimap_b_ring_pill2.png', 100, 251, 100, 50},
    plate_front = true,
    slide = nil,
    timer = {150, 273.5},     -- the digits sit a little under the text's centre
    timer_fit = 82,           -- widest the timer text may be inside the pill (98 wide), units
    -- Every button on one circle of radius 124, 18 degrees apart: zoom in
    -- and out 36 and 54 degrees below east; range ring, opacity and timer
    -- 18, 36 and 54 degrees below west (no reset button); NPCs, players and monsters 63, 45 and
    -- 27 degrees above east (the middle of that quarter).
    buttons = {zoom_in = {250.3, 222.9}, zoom_out = {222.9, 250.3},
      range = {32.1, 188.3}, opacity = {49.7, 222.9}, timer = {77.1, 250.3},
      npcs = {206.3, 39.5}, players = {237.7, 62.3}, monsters = {260.5, 93.7}},
    slider = {panel = {-84, 210, 116, 26}, track = {-73, 21}, below = {92, 298}},
  },
}
M.BUTTONS = {'zoom_in', 'zoom_out', 'timer', 'opacity', 'players', 'monsters', 'npcs', 'range'}
M.BUTTON_TEX = {zoom_in = 'plus', zoom_out = 'minus', timer = 'timer', opacity = 'opacity',
  players = 'players', monsters = 'monsters', npcs = 'npcs', range = 'range'}
-- Show / hide buttons: the saved option each one switches, and the option
-- that shows each kind of dot (party members are always shown).
M.TOGGLES = {players = 'show_players', monsters = 'show_monsters', npcs = 'show_npcs', range = 'show_range'}
M.KIND_SHOW = {player = 'show_players', enemy = 'show_monsters', npc = 'show_npcs'}
M.BUTTON_OFF = {110, 110, 124}   -- tint of a show / hide button that is off
-- Opacity slider parts, units: track height, fill colour {a, r, g, b},
-- thumb size.
M.SLIDER_TRACK_H = 3
M.SLIDER_FILL = {255, 154, 147, 240}
M.SLIDER_THUMB = 14

---------------------------------------------------------------------------
-- Pure parts
---------------------------------------------------------------------------

-- The prim a style's plate is drawn with: behind the frame, or in front.
function M.plate_part(st)
  return st.plate_front and 'plate2' or 'plate'
end

-- Zone timer text: HH:MM:SS, "<d>d HH:MM:SS" from 24 h.
function M.format_timer(secs)
  secs = math.max(0, math.floor(tonumber(secs) or 0))
  local d = math.floor(secs / 86400)
  local h = math.floor(secs / 3600) % 24
  local m = math.floor(secs / 60) % 60
  local s = secs % 60
  if d > 0 then return string.format('%dd %02d:%02d:%02d', d, h, m, s) end
  return string.format('%02d:%02d:%02d', h, m, s)
end

-- Font size and left offset for the timer text, so it always fits.
-- text: the timer text; fs: the font size for the frame size; fit: the
-- widest the text may be, px. -> font size, px from the timer centre to
-- the text's left edge, text width.
-- HH:MM:SS alone keeps its size and is centred. With a days prefix the
-- whole text is centred, and the font shrinks until it fits.
function M.timer_box(text, fs, fit)
  local cells = 6 * M.TEXT_DIGIT + 2 * M.TEXT_COLON
  local prefix = 0
  for i = 1, math.max(0, #text - M.TIME_CELLS) do
    prefix = prefix + (M.TEXT_PREFIX[text:sub(i, i)] or M.TEXT_DIGIT)
  end
  local size = fs
  local w = (cells + prefix) * size * 96 / 72
  if prefix > 0 and fit and w > fit then
    size = math.max(6, math.floor(fs * fit / w))
    w = (cells + prefix) * size * 96 / 72
  end
  return size, w / 2, w
end

-- Zone timer start after an add-on load: keep the saved start when it was
-- saved in this zone by this character, else now.
function M.timer_start(saved, zone, name, now)
  if type(saved) == 'table' and tonumber(saved.zone) == zone and saved.name == name then
    local s = tonumber(saved.start)
    if s and s <= now then return s end
  end
  return now
end

-- Dot kind of a mob. ctx: me (own id), party ({[id] = true}), pets
-- ({[index] = true}). -> 'party' | 'player' | 'npc' | 'enemy' | nil
function M.classify(mob, ctx)
  if type(mob) ~= 'table' or mob.id == ctx.me then return nil end
  if ctx.party[mob.id] or ctx.pets[mob.index] or mob.in_party or mob.in_alliance then return 'party' end
  if mob.spawn_type == 16 then
    if mob.status == 2 or mob.status == 3 or (tonumber(mob.hpp) or 1) <= 0 then return nil end
    -- A monster the client is not being sent keeps the position it last
    -- had: only monsters that are valid targets are shown.
    if mob.valid_target ~= true then return nil end
    return 'enemy'
  end
  if mob.is_npc == false or mob.spawn_type == 1 or mob.spawn_type == 13 then
    -- Like monsters: a player the client is not being sent keeps the last
    -- position it had, so only valid targets are shown.
    if mob.valid_target ~= true then return nil end
    return 'player'
  end
  if mob.valid_target ~= true then return nil end
  if type(mob.name) ~= 'string' or mob.name == '' then return nil end
  return 'npc'
end

-- Smoothstep slide position (0 hidden .. 1 shown) at time t.
function M.slide_at(s, t)
  if not s.from then return s.to end
  local p = (t - s.at) / M.SLIDE_TIME
  if p >= 1 then return s.to end
  if p <= 0 then return s.from end
  p = p * p * (3 - 2 * p)
  return s.from + (s.to - s.from) * p
end

-- Clamp an app value. -> number
local function clamp(v, lo, hi, def)
  v = tonumber(v)
  if not v then return def end
  return math.max(lo, math.min(hi, math.floor(v + 0.5)))
end
M.clamp = clamp

-- App options from t=addon name=minimap. -> {on, style, size, opacity} | nil, err
function M.parse_options(msg)
  if type(msg) ~= 'table' then return nil, 'no message' end
  local style = msg.style or M.DEFAULT_STYLE
  if style ~= 'A' and style ~= 'B' then return nil, 'style must be A or B' end
  return {
    on = msg.on == '1' or msg.on == true,
    style = style,
    size = clamp(msg.size, M.MIN_SIZE, M.MAX_SIZE, M.DEFAULT_SIZE),
    opacity = clamp(msg.opacity, 10, 100, M.DEFAULT_OPACITY),
  }
end

-- 0xAARRGGBB of an {a, r, g, b} colour (the native module's colours).
function M.argb(c)
  return c[1] * 16777216 + c[2] * 65536 + c[3] * 256 + c[4]
end

M.ARGB = {}
for name, c in pairs(M.COLOURS) do M.ARGB[name] = M.argb(c) end

-- Load the native renderer <dir><NATIVE>.dll. loadlib: package.loadlib
-- (tests pass a fake), exists(path) -> bool. -> module | nil, reason
function M.load_native(dir, loadlib, exists)
  local path = dir .. M.NATIVE_FILE .. '.dll'
  if exists and not exists(path) then return nil, 'bin/' .. M.NATIVE_FILE .. '.dll not found' end
  if type(loadlib) ~= 'function' then return nil, 'this Lua cannot load native modules' end
  local ok, open, err = pcall(loadlib, path, 'luaopen_' .. M.NATIVE)
  if not ok then return nil, tostring(open) end
  if type(open) ~= 'function' then
    local why = string.gsub(tostring(err or 'cannot load'), '%s+$', '')
    return nil, why .. ' (bin/' .. M.NATIVE_FILE .. '.dll)'
  end
  local okm, mod = pcall(open)
  if not okm then return nil, 'bin/' .. M.NATIVE_FILE .. '.dll failed to start: ' .. tostring(mod) end
  if type(mod) ~= 'table' or type(mod.render) ~= 'function' or type(mod.load_map) ~= 'function' then
    return nil, 'bin/' .. M.NATIVE_FILE .. '.dll is not the minimap renderer'
  end
  return mod
end

---------------------------------------------------------------------------
-- The overlay
---------------------------------------------------------------------------

-- o: prim, texts, ffxi (windower.ffxi), assets, views (folders with a
--    trailing slash), ffxi_path (the FFXI install: the maps are read from
--    its files), now() (seconds, fine), clock() (Unix seconds),
--    settings() -> the per-character minimap table (created), save(),
--    char() -> name, native (M.load_native's module) | nil, native_err
--    (why it is missing), notice(text) (one chat line), [remove
--    (os.remove)], [screen() -> w, h], [debug]
function M.new(o)
  return setmetatable({
    prim = o.prim, texts = o.texts, ffxi = o.ffxi,
    assets = o.assets, views = o.views, ffxi_path = o.ffxi_path,
    now = o.now, clock = o.clock or os.time,
    settings = o.settings, save = o.save, char = o.char,
    native = o.native, native_err = o.native_err or 'not loaded',
    notice = o.notice or function() end,
    remove = o.remove or os.remove,
    screen = o.screen or function() return nil end,
    debug = o.debug or function() end,
    created = false, shown = false,
    on = false,                -- the app's switch, from settings
    style = nil,               -- style the prims are dressed for
    map_key = nil, map = nil, map_missing = false,
    map_retry = 0,             -- the game's map files are still being found: ask again then
    side = nil,                -- view texture side, px
    ropts = {}, dots_buf = {}, vel_buf = {}, target_t = {}, line_t = {}, range_t = {}, arrow_t = {},
    ents = {}, next_scan = 0,
    px_per_yalm = nil,
    getter = nil,              -- 'index' | 'xyz' (how get_map_data answers)
    timer_start = nil, timer_zone = nil,
    slide = {to = 1},
    drag = nil, press = nil, hover = nil,
    slider_on = false, slider_drag = false,
  }, Mini)
end

local function pname(part) return 'vananav_' .. part end

function Mini:_new_prim(part, tex, w, h)
  local p, n = self.prim, pname(part)
  pcall(p.delete, n)
  p.create(n)
  p.set_fit_to_texture(n, false)
  -- Fully transparent until its texture has had REVEAL_FRAMES frames to
  -- load: a new image draws as a plain white rectangle before that.
  p.set_color(n, 0, 255, 255, 255)
  p.set_visibility(n, false)
  if tex then p.set_texture(n, self.assets .. tex) end
  p.set_size(n, w or 1, h or 1)
end

-- Create every object once, in draw order (later on top).
function Mini:_create()
  if self.created then return end
  self:_new_prim('plate')
  self:_new_prim('frame')
  self:_new_prim('map')
  self:_new_prim('plate2')   -- the plate of a style that shows it in front of the frame
  for _, b in ipairs(M.BUTTONS) do self:_new_prim('btn_' .. b) end
  self:_new_prim('sl_panel', 'minimap_slider.png')
  self:_new_prim('sl_fill')
  local f = M.SLIDER_FILL
  self.prim.set_color(pname('sl_fill'), f[1], f[2], f[3], f[4])
  self:_new_prim('sl_thumb', 'minimap_slider_thumb.png')
  self.text = self.texts.new('', {
    pos = {x = 0, y = 0},
    bg = {visible = false, alpha = 0, red = 0, green = 0, blue = 0},
    flags = {draggable = false, bold = true, italic = false, right = false, bottom = false},
    padding = 0,
    text = {font = M.TEXT_FONT, fonts = M.TEXT_FONTS, size = 11, alpha = 255,
      red = 247, green = 248, blue = 250, stroke = {width = 1, alpha = 64, red = 0, green = 0, blue = 0}},
  })
  self.text:hide()
  self.created = true
  self.reveal = M.REVEAL_FRAMES
end

function Mini:_opts()
  local s = self.settings()
  return {
    on = s.on == true or s.on == 'true',
    style = (s.style == 'B') and 'B' or 'A',
    size = clamp(s.size, M.MIN_SIZE, M.MAX_SIZE, M.DEFAULT_SIZE),
    opacity = clamp(s.opacity, 10, 100, M.DEFAULT_OPACITY),
    zoom = clamp(s.zoom, 1, #M.ZOOMS, M.DEFAULT_ZOOM),
    timer = not (s.timer == false or s.timer == 'false'),
    show_players = not (s.show_players == false or s.show_players == 'false'),
    show_monsters = not (s.show_monsters == false or s.show_monsters == 'false'),
    show_npcs = not (s.show_npcs == false or s.show_npcs == 'false'),
    show_range = not (s.show_range == false or s.show_range == 'false'),
  }
end

-- Frame top-left on screen.
function Mini:_origin(o)
  local s = self.settings()
  local x, y = tonumber(s.x), tonumber(s.y)
  if not x or not y then
    local sw = self.screen()
    x = (type(sw) == 'number' and sw or 1920) - o.size - M.DEFAULT_RIGHT
    y = M.DEFAULT_TOP
  end
  return x, y
end

function Mini:_pos(part, x, y, w, h)
  local n = pname(part)
  self.prim.set_position(n, math.floor(x + 0.5), math.floor(y + 0.5))
  if w then self.prim.set_size(n, math.floor(w + 0.5), math.floor(h + 0.5)) end
end

function Mini:_vis(part, on)
  self.prim.set_visibility(pname(part), on)
end

-- Place the frame, plate, buttons and timer for the current options.
function Mini:_layout(o, t)
  local x, y = self:_origin(o)
  local k = o.size / M.UNITS
  local st = M.STYLES[o.style]
  self.fx, self.fy, self.k, self.o = x, y, k, o
  if self.style ~= o.style then
    self.prim.set_texture(pname('frame'), self.assets .. st.frame)
    self.prim.set_texture(pname(M.plate_part(st)), self.assets .. st.plate[1])
    self:_vis(st.plate_front and 'plate' or 'plate2', false)
    for _, b in ipairs(M.BUTTONS) do
      self.prim.set_texture(pname('btn_' .. b), self.assets .. 'minimap_btn_' .. M.BUTTON_TEX[b] .. '.png')
    end
    local c = M.TIMER_RGB[o.style]
    self.text:color(c[1], c[2], c[3])
    self.style = o.style
    self.reveal = M.REVEAL_FRAMES   -- new textures: transparent until they have loaded
    self.hover = nil
    if not st.slider then self.slider_on, self.slider_drag = false, false end
  end
  local fs = math.max(6, math.floor(M.TEXT_SIZE * k + 0.5))
  if fs ~= self.text_size then
    self.text_size = fs
    self.text_drawn = fs
    self.text:size(fs)
    self.relayout = 4
  end
  self:_apply_opacity(o.opacity)
  self:_pos('frame', x, y, M.UNITS * k, M.UNITS * k)
  for _, b in ipairs(M.BUTTONS) do
    local c = st.buttons[b]
    if c then
      local h = M.BUTTON * k
      self:_pos('btn_' .. b, x + c[1] * k - h / 2, y + c[2] * k - h / 2, h, h)
    end
  end
  self:_place_plate(t)
  self:_place_slider()
end

-- Opacity (percent) of the whole minimap: frame, plate, buttons, the map
-- view (map, dots and marks alike) and the timer text.
function Mini:_apply_opacity(pct)
  local a = math.floor(pct * 2.55 * (self.fade or 1) + 0.5)
  if (self.reveal or 0) > 0 then a = 0 end
  self.alpha = a
  for _, part in ipairs({'frame', 'plate', 'plate2', 'map'}) do self.prim.set_color(pname(part), a, 255, 255, 255) end
  local o = self:_opts()
  for _, b in ipairs(M.BUTTONS) do
    local key = M.TOGGLES[b]
    if key and not o[key] then
      self.prim.set_color(pname('btn_' .. b), a, M.BUTTON_OFF[1], M.BUTTON_OFF[2], M.BUTTON_OFF[3])
    else
      self.prim.set_color(pname('btn_' .. b), a, 255, 255, 255)
    end
  end
  if type(self.text.alpha) == 'function' then self.text:alpha(a) end
  if type(self.text.stroke_alpha) == 'function' then self.text:stroke_alpha(math.floor(64 * a / 255 + 0.5)) end
end

-- Show the buttons of the current style (others hidden).
function Mini:_buttons_vis(on)
  local st = self.o and M.STYLES[self.o.style]
  for _, b in ipairs(M.BUTTONS) do self:_vis('btn_' .. b, on and st ~= nil and st.buttons[b] ~= nil) end
end

-- Opacity slider: panel left of the frame (below it when there is no room
-- on the left), thumb and fill at the current opacity.
function Mini:_slider_rect()
  local st, k = M.STYLES[self.o.style], self.k
  local sl = st.slider
  local p = sl.panel
  local px, py = self.fx + p[1] * k, self.fy + p[2] * k
  local dx, dy = 0, 0
  if px < 0 then
    dx, dy = (sl.below[1] - p[1]) * k, (sl.below[2] - p[2]) * k
  end
  return px + dx, py + dy, p[3] * k, p[4] * k, self.fx + sl.track[1] * k + dx, self.fx + sl.track[2] * k + dx,
    py + dy + p[4] * k / 2
end

-- Slider position (0..1) of an opacity, and back.
function M.slider_frac(pct)
  return math.max(0, math.min(1, (pct - M.OPACITY_MIN) / (100 - M.OPACITY_MIN)))
end
function M.slider_pct(f)
  f = math.max(0, math.min(1, f))
  return math.floor(M.OPACITY_MIN + f * (100 - M.OPACITY_MIN) + 0.5)
end

function Mini:_place_slider()
  local st = self.o and M.STYLES[self.o.style]
  local on = self.shown and self.slider_on and st and st.slider ~= nil
  for _, part in ipairs({'sl_panel', 'sl_fill', 'sl_thumb'}) do self:_vis(part, on and true or false) end
  if not on then return end
  local k = self.k
  local x, y, w, h, t0, t1, cy = self:_slider_rect()
  self:_pos('sl_panel', x, y, w, h)
  local tx = t0 + (t1 - t0) * M.slider_frac(self.o.opacity)
  local th = M.SLIDER_TRACK_H * k
  self:_pos('sl_fill', t0, cy - th / 2, math.max(1, tx - t0), th)
  local s = M.SLIDER_THUMB * k
  self:_pos('sl_thumb', tx - s / 2, cy - s / 2, s, s)
end

-- Mouse x on the slider -> opacity; applied at once, saved on release.
function Mini:_slider_set(mx, save)
  local _, _, _, _, t0, t1 = self:_slider_rect()
  local pct = M.slider_pct((mx - t0) / (t1 - t0))
  local s = self.settings()
  s.opacity = pct
  self.o.opacity = pct
  self:_apply_opacity(pct)
  self:_place_slider()
  if save then
    local ok, err = pcall(self.save)
    if not ok then self.debug('minimap: save failed: ' .. tostring(err)) end
  end
end

function Mini:_on_slider(mx, my)
  if not self.slider_on then return false end
  local x, y, w, h = self:_slider_rect()
  return mx >= x and mx <= x + w and my >= y and my <= y + h
end

-- Plate (A: sliding; B: shown or hidden) and the timer text on it. The
-- text is placed on the plate (same offset at every slide step) before it
-- is shown, and hidden with the plate.
function Mini:_place_plate(t)
  local o, st, k = self.o, M.STYLES[self.o.style], self.k
  local p = st.plate
  local f = st.slide and M.slide_at(self.slide, t) or self.slide.to
  local dy = st.slide and (1 - f) * -st.slide or 0
  local part = M.plate_part(st)
  self:_pos(part, self.fx + p[2] * k, self.fy + (p[3] + dy) * k, p[4] * k, p[5] * k)
  local plate_on
  if st.slide then plate_on = f > 0.001 else plate_on = self.slide.to == 1 end
  plate_on = self.shown and plate_on
  self:_vis(part, plate_on)
  local text_on = plate_on
  if plate_on then
    -- A fixed box, never measured: the HH:MM:SS cells are centred on the
    -- timer centre; a days prefix fills the cells to their left, so the
    -- time itself never moves.
    local text = self.timer_text or ''
    local size, left = M.timer_box(text, self.text_size or M.TEXT_SIZE, (st.timer_fit or 72) * k)
    if size ~= (self.text_drawn or self.text_size) then
      self.text_drawn = size
      self.text:size(size)
    end
    local px = size * 96 / 72
    local h = px * M.TEXT_LINE
    local c = st.timer
    self.text:pos(math.floor(self.fx + c[1] * k - left + 0.5), math.floor(self.fy + (c[2] + dy) * k - h / 2 + 0.5))
    -- Texts draw above every prim, so the text goes behind the bezel by
    -- hiding: while the plate is off its resting place, it shows only when
    -- its top is below the bezel's lowest edge.
    if st.clip and dy ~= 0 then
      local top = c[2] * k - h / 2 + M.TEXT_INK_TOP * px
      local room = math.max(0, top - st.clip * k)
      text_on = -dy * k <= room
    end
  end
  if text_on ~= self.text_on then
    self.text_on = text_on
    if text_on then self.text:show() else self.text:hide() end
  end
  self.plate_moving = st.slide ~= nil and f ~= self.slide.to
end

function Mini:_hide_all()
  if not self.created then return end
  for _, part in ipairs({'plate', 'plate2', 'frame', 'map', 'sl_panel', 'sl_fill', 'sl_thumb'}) do self:_vis(part, false) end
  self.slider_on, self.slider_drag = false, false
  for _, b in ipairs(M.BUTTONS) do self:_vis('btn_' .. b, false) end
  self.text:hide()
  self.text_on = false
  self.shown = false
  self.drag, self.press = nil, nil
end

function Mini:hide()
  self:_hide_all()
end

-- Map position of a mob: map id, x, y (512-px picture) | nil.
function Mini:map_pos(mob)
  local g = self.ffxi.get_map_data
  if type(g) ~= 'function' or type(mob) ~= 'table' then return nil end
  if self.getter ~= 'xyz' and mob.index then
    local ok, id, x, y = pcall(g, mob.index)
    if ok and type(x) == 'number' and type(y) == 'number' then
      self.getter = 'index'
      return id, x, y
    end
  end
  if self.getter ~= 'index' and type(mob.x) == 'number' then
    local ok, id, x, y = pcall(g, mob.x, mob.y, mob.z)
    if ok and type(x) == 'number' and type(y) == 'number' then
      self.getter = 'xyz'
      return id, x, y
    end
  end
  return nil
end

-- Start finding the game's map files (once per game start; the module
-- keeps them while the game runs).
function Mini:_start_maps()
  if not self.native or type(self.native.maps_start) ~= 'function' then return end
  if type(self.ffxi_path) ~= 'string' or self.ffxi_path == '' then return end
  local ok, started, err = pcall(self.native.maps_start, self.ffxi_path)
  if not ok or started == nil then self.debug('minimap: cannot read the game\'s maps: ' .. tostring(ok and err or started)) end
end

-- The zone's map picture from the game's files, when the zone or floor
-- changes. While the module is still finding the files, ask again every
-- MAP_RETRY seconds and show the dots alone meanwhile.
function Mini:_load_map(zone, map_id)
  local key = tostring(zone) .. '_' .. tostring(map_id or 0)
  if key == self.map_key then return end
  local t = self.now()
  if self.map_wait == key and t < self.map_retry then return end
  -- A map whose exact line was found earlier keeps it.
  local known = self.cals and self.cals[key] or nil
  self.map, self.cal = nil, known
  self.px_per_yalm = known and math.abs(known.fit[1][1]) or nil
  local m, err
  if type(self.native.load_game_map) == 'function' then
    m, err = self.native.load_game_map(zone, map_id or 0)
  else
    err = 'the renderer is too old to read the game\'s maps'
  end
  if err == 'scanning' or err == 'not started' then
    if err == 'not started' then self:_start_maps() end
    self.map_key, self.map_missing = nil, true
    self.map_wait, self.map_retry = key, t + M.MAP_RETRY
    return
  end
  self.map_key, self.map_wait = key, nil
  self.map = m or nil
  self.map_missing = self.map == nil
  if self.map_missing then self.debug('minimap: no map picture for ' .. key .. ' (' .. tostring(err) .. ')') end
end

-- Map position calibration for this map: a straight-line fit of the map
-- pixels get_map_data gives against world x and y (player and entities),
-- so positions move in fractions of a map pixel even when get_map_data
-- answers whole pixels. Whole-pixel answers are taken as the pixel's
-- corner (+0.5 to its centre).
function Mini:_cal_add(wx, wy, rx, ry)
  local c = self.cal
  if c then
    local fx, fy = self:_cal_fit()
    if fx then
      local ex = fx[1] * wx + fx[2] - rx
      local ey = fy[1] * wy + fy[2] - ry
      if math.abs(ex) > 1.5 or math.abs(ey) > 1.5 then
        -- Against the game's exact line a sample that disagrees is a bad
        -- reading: leave it out. Against a fitted line it means the line is
        -- not this map's: start again.
        if fx.exact then return end
        c = nil
      end
    end
  end
  if not c then
    c = {n = 0, x = {0, 0, 0, 0}, y = {0, 0, 0, 0}, lo = {wx, wy}, hi = {wx, wy}, int = true}
    self.cal = c
  end
  c.n = c.n + 1
  local function add(t, w, r) t[1] = t[1] + w; t[2] = t[2] + w * w; t[3] = t[3] + w * r; t[4] = t[4] + r end
  add(c.x, wx, rx)
  add(c.y, wy, ry)
  c.lo[1], c.lo[2] = math.min(c.lo[1], wx), math.min(c.lo[2], wy)
  c.hi[1], c.hi[2] = math.max(c.hi[1], wx), math.max(c.hi[2], wy)
  if rx ~= math.floor(rx) or ry ~= math.floor(ry) then c.int = false end
  -- The line in use changes only when the refit moves a position in the
  -- sampled area by more than CAL_ADOPT: positions of still things stay
  -- exactly the same from scan to scan.
  local nx, ny = self:_cal_raw()
  if nx then
    local f = c.fit
    local moved = not f
    -- The game's exact line always replaces a fitted one, and is never
    -- replaced by one.
    if f and f[1].exact and not nx.exact then return end
    if f and nx.exact and (not f[1].exact or f[1][1] ~= nx[1] or f[1][2] ~= nx[2] or f[2][2] ~= ny[2]) then moved = true end
    if f then
      for _, w in ipairs({{c.lo[1], c.lo[2]}, {c.hi[1], c.hi[2]}}) do
        if math.abs((nx[1] - f[1][1]) * w[1] + nx[2] - f[1][2]) > M.CAL_ADOPT
            or math.abs((ny[1] - f[2][1]) * w[2] + ny[2] - f[2][2]) > M.CAL_ADOPT then moved = true end
      end
    end
    if moved then c.fit = {nx, ny} end
    if c.fit and c.fit[1].exact and self.map_key then
      self.cals = self.cals or {}
      self.cals[self.map_key] = c
    end
  end
end

-- -> {a, b} for x, {a, b} for y (map = a * world + b) | nil
function Mini:_cal_fit()
  local f = self.cal and self.cal.fit
  if not f then return nil end
  return f[1], f[2]
end

-- Map px across the window at a zoom step on the current map.
function Mini:_zoom_width(z)
  local d = M.ZOOMS[z]
  if not self.map_missing and self.px_per_yalm then d = math.max(M.ZOOM_MIN_PX, d * self.px_per_yalm / M.ZOOM_PPY) end
  return d
end

-- The game's exact line for this map from two answers of get_map_data for
-- coordinates: the player's spot and one PROBE yalms away on the same map.
-- Tried once a map; nothing changes when the game does not answer that
-- way or the answers do not fit a whole scale and whole offsets.
function Mini:_probe(me, map_id, rx, ry)
  local key = self.map_key
  if not key then return end
  self.probed = self.probed or {}
  if self.probed[key] then return end
  self.probed[key] = true
  local f = self.cal and self.cal.fit
  if f and f[1].exact then return end
  local g = self.ffxi.get_map_data
  if type(g) ~= 'function' or type(me.x) ~= 'number' or type(me.y) ~= 'number' then return end
  if rx ~= math.floor(rx) or ry ~= math.floor(ry) then return end
  local z = tonumber(me.z) or 0
  local ok, id0, x0, y0 = pcall(g, me.x, me.y, z)
  if not ok or id0 ~= map_id or x0 ~= rx or y0 ~= ry then return end
  for _, o in ipairs({{1, 1}, {-1, -1}, {1, -1}, {-1, 1}}) do
    local dx, dy = o[1] * M.PROBE, o[2] * M.PROBE
    local ok1, id1, x1, y1 = pcall(g, me.x + dx, me.y + dy, z)
    if ok1 and id1 == map_id and type(x1) == 'number' and type(y1) == 'number' then
      local kx, ky = (x1 - x0) / dx * 5, -(y1 - y0) / dy * 5
      local k = math.floor((kx + ky) / 2 + 0.5)
      if k >= 1 and math.abs(kx - k) <= M.CAL_SNAP and math.abs(ky - k) <= M.CAL_SNAP then
        local a = k / 5
        local bx = rx - math.floor(a * me.x)
        local by = ry - math.floor(-a * me.y)
        if math.abs(math.floor(a * (me.x + dx) + bx) - x1) <= 1 and math.abs(math.floor(-a * (me.y + dy) + by) - y1) <= 1 then
          local fx = {a, bx - 0.5, exact = true}
          self.cal = {n = 0, x = {0, 0, 0, 0}, y = {0, 0, 0, 0}, lo = {me.x, me.y}, hi = {me.x, me.y}, int = true,
            fit = {fx, {-a, by - 0.5}}}
          self.cals = self.cals or {}
          self.cals[key] = self.cal
          self.px_per_yalm = a
          return
        end
      end
    end
  end
end

-- The least-squares line of the samples so far. -> fx, fy | nil
function Mini:_cal_raw()
  local c = self.cal
  if not c or c.n < M.CAL_MIN or c.hi[1] - c.lo[1] < M.CAL_SPREAD or c.hi[2] - c.lo[2] < M.CAL_SPREAD then return nil end
  local function fit(t)
    local den = c.n * t[2] - t[1] * t[1]
    if den == 0 then return nil end
    local a = (c.n * t[3] - t[1] * t[4]) / den
    return {a, (t[4] - a * t[1]) / c.n}
  end
  local fx, fy = fit(c.x), fit(c.y)
  if not fx or not fy then return nil end
  -- The game's own conversion is map = scale * world / 5 - offset with a
  -- whole scale and whole offsets, the same scale on both axes (y
  -- negated). Once the samples pin the scale down, use exactly that line:
  -- a fitted slope that is slightly off puts the map out of place by
  -- several px away from where the samples were taken.
  local kx, ky = math.abs(fx[1]) * 5, math.abs(fy[1]) * 5
  local k = math.floor((kx + ky) / 2 + 0.5)
  if k >= 1 and math.abs(kx - k) <= M.CAL_SNAP and math.abs(ky - k) <= M.CAL_SNAP
      and c.hi[1] - c.lo[1] >= M.CAL_SNAP_SPREAD and c.hi[2] - c.lo[2] >= M.CAL_SNAP_SPREAD then
    local function exact(t, a)
      local b = (t[4] - a * t[1]) / c.n
      if c.int then
        -- Whole map px answers are the true position rounded down, so the
        -- mean offset sits half a px under the whole offset.
        local whole = math.floor(b + 0.5 + 0.5)
        if c.n >= M.CAL_SNAP_N and math.abs(b + 0.5 - whole) <= M.CAL_SNAP then b = whole - 0.5 end
      end
      return {a, b}
    end
    fx = exact(c.x, (fx[1] < 0 and -k or k) / 5)
    fy = exact(c.y, (fy[1] < 0 and -k or k) / 5)
    fx.exact = true
  end
  return fx, fy
end

-- Continuous map position of a world position with get_map_data's answer
-- (rx, ry). -> x, y
function Mini:_cont(wx, wy, rx, ry)
  local c = self.cal
  local half = (c == nil or c.int) and (rx == math.floor(rx) and ry == math.floor(ry)) and 0.5 or 0
  local fx, fy = self:_cal_fit()
  if fx then
    return fx[1] * wx + fx[2] + half, fy[1] * wy + fy[2] + half
  end
  return rx + half, ry + half
end

-- Scan the mob array: kind and map position of everyone on this floor.
-- mobs: a mob array read earlier (sample), else read now.
function Mini:_scan(me, map_id, mobs)
  local earlier = mobs ~= nil
  local was = self.ent_by_index or {}
  if not mobs then
    local ok, got = pcall(self.ffxi.get_mob_array)
    mobs = ok and got or nil
  end
  if type(mobs) ~= 'table' then return end
  local ctx = {me = me.id, x = me.x, y = me.y, party = {}, pets = {}}
  if me.pet_index then ctx.pets[me.pet_index] = true end
  local pok, party = pcall(self.ffxi.get_party)
  if pok and type(party) == 'table' then
    for _, slot in pairs(party) do
      local m = type(slot) == 'table' and slot.mob
      if type(m) == 'table' and m.id then
        ctx.party[m.id] = true
        if m.pet_index then ctx.pets[m.pet_index] = true end
      end
    end
  end
  local ents = {}
  for _, mob in pairs(mobs) do
    local kind = M.classify(mob, ctx)
    if kind then
      local mx, my
      if self.map_missing and not map_id then
        mx = (mob.x - me.x) * M.NOMAP_PX_PER_YALM + self.vc[1]
        my = -(mob.y - me.y) * M.NOMAP_PX_PER_YALM + self.vc[2]
      else
        -- A calibration sample must pair a world position with the map
        -- position of that same world position. A mob read earlier may
        -- have moved since, so it adds a sample only when it has stood
        -- still since the scan before.
        local id, x, y = self:map_pos(mob)
        local paired = true
        if earlier then
          local o = mob.index and was[mob.index]
          paired = o ~= nil and o.id == mob.id and o.wx == mob.x and o.wy == mob.y
        end
        if id == map_id and x then
          if paired then self:_cal_add(mob.x, mob.y, x, y) end
          ents[#ents + 1] = {kind = kind, index = mob.index, id = mob.id, wx = mob.x, wy = mob.y, rx = x, ry = y}
        end
      end
      if mx then ents[#ents + 1] = {kind = kind, mx = mx, my = my, index = mob.index, id = mob.id} end
    end
  end
  -- Map positions: the calibration fit, the same one the every-frame
  -- update uses, so a dot never switches between two placements.
  local fx = self:_cal_fit()
  -- The range ring's size comes from the game's exact scale only: a fitted
  -- slope changes as samples arrive, and the ring would change size with it.
  if fx and fx.exact then self.px_per_yalm = math.abs(fx[1]) end
  local prev = self.ent_by_index or {}
  local t = self.now()
  for _, e in ipairs(ents) do
    if e.wx then
      local o = e.index and prev[e.index]
      if o and o.id == e.id then e.pos = o.pos end
      local sx, sy = M.despike(e, t, e.wx, e.wy)
      local mx, my = self:_fit_pos(sx, sy)
      if mx then e.mx, e.my = mx, my else e.mx, e.my = self:_cont(e.wx, e.wy, e.rx, e.ry) end
    end
  end
  -- One stable list, ordered by index; each entity keeps its velocity
  -- across scans.
  table.sort(ents, function(a, b) return (a.index or 0) < (b.index or 0) end)
  local by = {}
  for _, e in ipairs(ents) do
    if e.index then by[e.index] = e end
  end
  self.ent_by_index = by
  self.ents = ents
end

-- An entity's position with the client's one-frame server-position
-- writes left out (see SPIKE_SPEED). e.pos keeps the last accepted reading.
-- -> x, y
function M.despike(e, t, x, y)
  local p = e.pos
  if not p then
    e.pos = {x, y, t}
    return x, y
  end
  local function near(q)
    local dx, dy = x - q[1], y - q[2]
    local lim = M.SPIKE_SLACK + M.SPIKE_SPEED * math.min(M.SPIKE_DT, math.max(0, t - q[3]))
    return dx * dx + dy * dy <= lim * lim
  end
  if near(p) then
    p[1], p[2], p[3], p.cand = x, y, t, nil
    return x, y
  end
  -- Away from the last accepted reading: a warp only once readings have
  -- stayed there for SPIKE_HOLD (the same server write can be read twice).
  local c = p.cand
  if c and near(c) then
    if t - c[4] >= M.SPIKE_HOLD then
      p[1], p[2], p[3], p.cand = x, y, t, nil
      return x, y
    end
    c[1], c[2], c[3] = x, y, t
  else
    p.cand = {x, y, t, t}
  end
  return p[1], p[2]
end

-- Map position of a world position from the calibration alone. -> x, y | nil
function Mini:_fit_pos(wx, wy)
  local fx, fy = self:_cal_fit()
  if not fx then return nil end
  local half = self.cal.int and 0.5 or 0
  return fx[1] * wx + fx[2] + half, fy[1] * wy + fy[2] + half
end

-- Every frame: fresh positions of the entities in or near the window (the
-- scan finds them every ENTITY_INTERVAL) and each one's velocity, so dots
-- move every frame like the map.
function Mini:_track(t, map_id, d)
  if self.map_missing or not self.vc then return end
  local get = self.ffxi.get_mob_by_index
  local lim = (d / 2 + M.TRACK_MARGIN) ^ 2
  local vc, n = self.vc, 0
  for _, e in ipairs(self.ents) do
    local dx, dy = e.mx - vc[1], e.my - vc[2]
    if type(get) == 'function' and e.index and dx * dx + dy * dy <= lim and n < M.TRACK_MAX then
      n = n + 1
      local ok, mob = true, e.post
      if self.post_sampling then e.post = nil else ok, mob = pcall(get, e.index) end
      if ok and type(mob) == 'table' and mob.id == e.id and type(mob.x) == 'number' and type(mob.y) == 'number'
          and (mob.x ~= e.wx or mob.y ~= e.wy) then
        local sx, sy = M.despike(e, t, mob.x, mob.y)
        local mx, my = self:_fit_pos(sx, sy)
        if not mx then
          local id, rx, ry = self:map_pos(mob)
          if id == map_id and rx then mx, my = self:_cont(mob.x, mob.y, rx, ry) end
        end
        if mx then
          e.wx, e.wy, e.mx, e.my = mob.x, mob.y, mx, my
          self.dots_dirty = true
        end
      end
    end
  end
end

-- The current target's entity (map position mx, my) | nil.
function Mini:_target()
  local ok, t = pcall(self.ffxi.get_mob_by_target, 't')
  local ti = ok and type(t) == 'table' and t.index or nil
  if not ti then return nil end
  for _, e in ipairs(self.ents) do
    if e.index == ti then return e end
  end
  return nil
end

-- Hand the native module this frame's view (it renders on its own thread
-- and coalesces to the newest request; an unchanged view costs nothing)
-- and show the newest finished view file.
function Mini:_request(d)
  local k, o = self.k, self.o
  local size = 2 * M.RW * k
  local s = size / d
  local vc = self.vc
  local cx, cy = self.fx + M.CX * k, self.fy + M.CY * k
  local ro = self.ropts
  ro.out = self.views .. 'view_' .. tostring(self.char() or 'x')
  ro.size, ro.x, ro.y, ro.zoom = size, vc[1], vc[2], d
  ro.opacity = 1   -- the whole map prim is faded instead (_apply_opacity)
  ro.offx, ro.offy = cx - math.floor(cx + 0.5), cy - math.floor(cy + 0.5)
  ro.max_fps = 1 / M.REDRAW_MIN
  ro.dot_ink, ro.dot_ink_width = M.ARGB.dot_ink, 0   -- dots have no outline
  -- Dots: only those wholly inside the window; sent again after each scan.
  local rmax = M.RW * k
  local dr = M.DOT_R * k
  -- Dots sit at their entity's latest position, never projected ahead:
  -- monster positions arrive in steps, so a projection overshoots and
  -- snaps back.
  if self.dots_dirty or self.dots_k ~= k or self.dots_d ~= d or self.dots_vc ~= vc then
    local buf, vel, n = self.dots_buf, self.vel_buf, 0
    local lim = (rmax - dr) ^ 2
    for _, e in ipairs(self.ents) do
      local dx, dy = (e.mx - vc[1]) * s, (e.my - vc[2]) * s
      local flag = M.KIND_SHOW[e.kind]
      if dx * dx + dy * dy <= lim and n < M.DOTS_MAX and (flag == nil or o[flag]) then
        buf[4 * n + 1], buf[4 * n + 2], buf[4 * n + 3], buf[4 * n + 4] = e.mx, e.my, M.ARGB[e.kind], dr
        vel[2 * n + 1], vel[2 * n + 2] = 0, 0
        n = n + 1
      end
    end
    ro.dots, ro.ndots, ro.dot_vel = buf, n, vel
    self.dots_dirty, self.dots_k, self.dots_d, self.dots_vc = false, k, d, vc
  else
    ro.dots, ro.dot_vel = nil, nil   -- unchanged
  end
  -- Target: ring on its dot (when inside the window) and a solid line from
  -- the arrow's tip to the ring.
  local tg = self:_target()
  ro.target, ro.line = nil, nil
  if tg then
    -- The ring and the line take the target's own dot colour.
    local tcol = M.ARGB[tg.kind] or M.ARGB.target
    local dx, dy = (tg.mx - vc[1]) * s, (tg.my - vc[2]) * s
    local inside = dx * dx + dy * dy <= rmax * rmax
    if inside then
      local t = self.target_t
      t[1], t[2], t[3], t[4], t[5] = tg.mx, tg.my, tcol, M.TARGET_R * k, M.TARGET_W * k
      ro.target = t
    end
    local ln = self.line_t
    ln[1], ln[2], ln[3], ln[4] = vc[1], vc[2], tg.mx, tg.my
    ln[5], ln[6] = tcol, M.LINE_W * k
    -- From the arrow's centre (the arrow is drawn over it) to the ring.
    ln[7], ln[8] = 0, inside and (M.TARGET_R + M.TARGET_W / 2) * k or 0
    ro.line = ln
  end
  -- Range ring, once the map scale is known; hidden when wider than the window.
  local ppy = self.map_missing and M.NOMAP_PX_PER_YALM or self.px_per_yalm
  ro.range = nil
  if o.show_range and ppy and 2 * M.RANGE * ppy * s < 2 * rmax then
    local rg = self.range_t
    rg[1], rg[2], rg[3], rg[4], rg[5], rg[6] = M.RANGE * ppy, M.ARGB.range, M.RANGE_W, M.RANGE_DASHES, vc[1], vc[2]
    ro.range = rg
  end
  local a = self.arrow_t
  a[1], a[2], a[3], a[4], a[5], a[6] = tonumber(self.heading) or 0, k, M.ARGB.arrow, M.ARGB.arrow_ink, vc[1], vc[2]
  a[7], a[8] = M.ARGB.arrow2, M.ARROW_INK_W
  -- A tight, dark shadow all round the inside of the window's edge (the
  -- frame sits above the map), the same all the way round.
  if M.STYLES[o.style].shadow == false then
    ro.shadow_w, ro.shadow_a, ro.shadow_dy = 0, 0, 0
  else
    ro.shadow_w, ro.shadow_a, ro.shadow_dy = M.SHADOW_W * k, M.SHADOW_A, M.SHADOW_DY * k
  end
  ro.arrow = a
  local ok, err = self.native.request(self.map, ro)
  if ok == nil then self.render_err = tostring(err) end
  -- Only a finished file (a new name, complete on disk) is handed over; the
  -- previous texture stays on the prim until then and is never cleared.
  local path, _, _, side = self.native.latest()
  if type(path) == 'string' and path ~= '' and tonumber(side) and side > 0 then
    self.prim.set_texture(pname('map'), path)
    self.side = side
    self.view_on = true
  end
end

-- Map prim: the view texture 1:1, its centre on the frame window's centre.
-- Called every frame and on every drag step.
function Mini:_place_view()
  if not self.side or not self.k then return end
  local k = self.k
  local cx, cy = self.fx + M.CX * k, self.fy + M.CY * k
  local h = self.side / 2
  self:_pos('map', math.floor(cx + 0.5) - h, math.floor(cy + 0.5) - h, self.side, self.side)
  self:_vis('map', self.shown and self.view_on == true)
end

-- Every frame from prerender.
function Mini:frame(t)
  local o = self:_opts()
  -- New images become visible once their textures have loaded.
  if (self.reveal or 0) > 0 then
    self.reveal = self.reveal - 1
    if self.reveal == 0 and self.created then
      for _, part in ipairs({'sl_panel', 'sl_thumb'}) do self.prim.set_color(pname(part), 255, 255, 255, 255) end
      if self.shown then self:_apply_opacity(o.opacity) end
    end
  end
  local info, me = nil, nil
  if o.on then info, me = self:_source() end
  if me and not self.native then
    if not self.noticed then
      self.noticed = true
      self.notice('VanaNav renderer missing — ' .. tostring(self.native_err))
    end
    me = nil
  end
  -- Hidden while the game's own map is open: fades out when it opens and
  -- back in when it closes.
  if me then
    local target = self:_game_map_open(info, t) and 0 or 1
    local f = self.fade or 1
    local dt = math.max(0, t - (self.fade_t or t))
    self.fade_t = t
    if f < target then f = math.min(target, f + dt / M.FADE_TIME) elseif f > target then f = math.max(target, f - dt / M.FADE_TIME) end
    if f ~= self.fade then
      self.fade = f
      if self.shown then self:_apply_opacity(o.opacity) end
    end
    if f <= 0 then me = nil end
  end
  if not me then
    if self.shown then self:_hide_all() end
    return
  end
  self:_create()
  if not self.shown or self.style ~= o.style or not self.o or self.o.size ~= o.size or self.o.opacity ~= o.opacity
      or self.o.timer ~= o.timer then
    if not self.shown then self.slide = {to = o.timer and 1 or 0} end
    self.shown = true
    self:_layout(o, t)
    self:_vis('frame', true)
    self:_buttons_vis(true)
  end
  self.o = o
  -- Zone timer.
  local secs = self:_timer(info.zone)
  local text = M.format_timer(secs)
  if text ~= self.timer_text then
    self.timer_text = text
    self.text:text(text)
    self.relayout = 4    -- re-centre for a few frames: the width is measured after drawing
  end
  if self.plate_moving or (self.relayout or 0) > 0 then
    self.relayout = math.max(0, (self.relayout or 0) - 1)
    self:_place_plate(t)
  end
  -- Player position on the map.
  local map_id, rx, ry = self:map_pos(me)
  self:_load_map(info.zone, map_id)
  -- The map's exact line at once, when the game answers for coordinates.
  if rx and not self.map_missing then self:_probe(me, map_id, rx, ry) end
  -- A zoom step shows the same distance in every zone: the steps are map
  -- px on a map of ZOOM_PPY px a yalm, scaled to this map's own scale once
  -- it is known.
  local d = self:_zoom_width(o.zoom)
  if rx and not self.map_missing then
    if me.x ~= self.last_wx or me.y ~= self.last_wy then
      self.last_wx, self.last_wy = me.x, me.y
      self:_cal_add(me.x, me.y, rx, ry)
    end
    local px, py = self:_cont(me.x, me.y, rx, ry)
    if not self.vc or self.vc[1] ~= px or self.vc[2] ~= py then self.vc = {px, py} end
  elseif not self.vc or self.vc[1] ~= 0 or self.vc[2] ~= 0 then
    self.vc = {0, 0}
  end
  self.heading = me.heading
  -- Entities: read after the game has drawn the frame (sample, from the
  -- postrender event), when every entity holds the position the game
  -- shows; read here only when nothing calls sample.
  local scan_map = (not self.map_missing) and map_id or nil
  self.sample_ctx = {d}
  local scan = false
  if self.post_sampling then
    scan = self.post_mobs ~= nil
  elseif t >= self.next_scan then
    self.next_scan = t + M.ENTITY_INTERVAL
    scan = true
  end
  if scan then
    local ok, err = pcall(self._scan, self, me, scan_map, self.post_mobs)
    if not ok then self.debug('minimap: ' .. tostring(err)) end
    self.post_mobs = nil
    self.dots_dirty = true
  end
  local okt, errt = pcall(self._track, self, t, scan_map, d)
  if not okt then self.debug('minimap: ' .. tostring(errt)) end
  local ok, err = pcall(self._request, self, d)
  if not ok then
    self.render_err = tostring(err)
    self.debug('minimap: ' .. tostring(err))
  end
  self:_place_view()
end

-- After the game has drawn the frame (postrender; set post_sampling =
-- true): read the raw entity positions only, for the next frame to place.
-- Nothing else is called here.
function Mini:sample(t)
  local c = self.sample_ctx
  if not c or not self.shown or self.map_missing or not self.vc then return end
  if t >= self.next_scan then
    self.next_scan = t + M.ENTITY_INTERVAL
    local ok, mobs = pcall(self.ffxi.get_mob_array)
    if ok and type(mobs) == 'table' then self.post_mobs = mobs end
  end
  local get = self.ffxi.get_mob_by_index
  if type(get) ~= 'function' then return end
  local lim = (c[1] / 2 + M.TRACK_MARGIN) ^ 2
  local vc, n = self.vc, 0
  for _, e in ipairs(self.ents) do
    local dx, dy = e.mx - vc[1], e.my - vc[2]
    if e.index and dx * dx + dy * dy <= lim and n < M.TRACK_MAX then
      n = n + 1
      local ok, mob = pcall(get, e.index)
      if ok and type(mob) == 'table' then e.post = mob end
    end
  end
end

-- Unload: remove every object.
function Mini:destroy()
  self:_hide_all()
  if self.created then
    for _, part in ipairs({'plate', 'plate2', 'frame', 'map', 'sl_panel', 'sl_fill', 'sl_thumb'}) do pcall(self.prim.delete, pname(part)) end
    for _, b in ipairs(M.BUTTONS) do pcall(self.prim.delete, pname('btn_' .. b)) end
    pcall(self.text.destroy, self.text)
    self.created = false
  end
  -- The view files are deleted by the native module when the add-on's Lua
  -- state closes.
end

-- What to show: nil when hidden, else the player and its map position.
-- The game's map was opened with /map (map_command notes the command):
-- true from the menu opening until it closes again.
function Mini:map_command(t)
  self.map_cmd_at = t
end

function Mini:_game_map_open(info, t)
  local menu = info.menu_open == true
  if self.map_open then
    if not menu then self.map_open = false end
  elseif self.map_cmd_at then
    if menu then
      self.map_open, self.map_cmd_at = true, nil
    elseif t - self.map_cmd_at > M.MAP_CMD_WAIT then
      self.map_cmd_at = nil
    end
  end
  return self.map_open == true
end

function Mini:_source()
  local okp, info = pcall(self.ffxi.get_info)
  if not okp or type(info) ~= 'table' or not info.logged_in or info.mog_house then return nil end
  local okm, me = pcall(self.ffxi.get_mob_by_target, 'me')
  if not okm or type(me) ~= 'table' or type(me.x) ~= 'number' then return nil end
  return info, me
end

-- Zone timer: start (Unix seconds) for this zone.
function Mini:_timer(zone)
  if self.timer_zone ~= zone or not self.timer_start then
    local s = self.settings()
    local now = self.clock()
    local start = self.timer_zone == nil and M.timer_start(s.zonetime, zone, self.char(), now) or now
    self.timer_start, self.timer_zone = start, zone
    s.zonetime = {zone = zone, name = self.char(), start = start}
    pcall(self.save)
  end
  return self.clock() - self.timer_start
end

-- login and zone change: the timer starts again.
function Mini:reset_timer()
  self.timer_start, self.timer_zone = nil, false
end

-- The button under (mx, my), or nil.
function Mini:_button_at(mx, my)
  local st = M.STYLES[self.o.style]
  local r = M.BUTTON_HIT * self.k
  for _, b in ipairs(M.BUTTONS) do
    local c = st.buttons[b]
    if c then
      local dx, dy = mx - (self.fx + c[1] * self.k), my - (self.fy + c[2] * self.k)
      if dx * dx + dy * dy <= r * r then return b end
    end
  end
  return nil
end

function Mini:_on_frame(mx, my)
  local dx, dy = mx - (self.fx + M.CX * self.k), my - (self.fy + M.CY * self.k)
  return dx * dx + dy * dy <= (M.HIT_R * self.k) ^ 2
end

function Mini:_set(key, value)
  local s = self.settings()
  s[key] = value
  local ok, err = pcall(self.save)
  if not ok then self.debug('minimap: save failed: ' .. tostring(err)) end
end

-- A frame button was clicked.
function Mini:click(b)
  local o = self:_opts()
  if b == 'zoom_in' then
    -- No further in once the picture is at its largest on this map.
    local z = math.min(#M.ZOOMS, o.zoom + 1)
    if self:_zoom_width(z) < self:_zoom_width(o.zoom) then self:_set('zoom', z) end
  elseif b == 'zoom_out' then
    self:_set('zoom', math.max(1, o.zoom - 1))
  elseif b == 'opacity' then
    self.slider_on = not self.slider_on
    self.slider_drag = false
    self:_place_slider()
  elseif b == 'timer' then
    local on = not o.timer
    self:_set('timer', on)
    self.slide = {from = M.slide_at(self.slide, self.now()), to = on and 1 or 0, at = self.now()}
    if not M.STYLES[o.style].slide then self.slide = {to = on and 1 or 0} end
    self.plate_moving = true
  elseif M.TOGGLES[b] then
    self:_set(M.TOGGLES[b], not o[M.TOGGLES[b]])
    self.dots_dirty = true
    self:_apply_opacity(o.opacity)   -- the button's on / off tint
  end
end

-- Windower mouse event. -> true to consume the event
function Mini:mouse(kind, mx, my, delta)
  if not self.shown or not self.o then
    self.drag, self.press = nil, nil
    return false
  end
  -- Opacity slider: its presses, drags and releases never reach the game
  -- or move the frame; a press anywhere else closes it.
  if self.slider_drag then
    if kind == 0 then
      self:_slider_set(mx, false)
      return true
    elseif kind == 2 then
      self.slider_drag = false
      self:_slider_set(mx, true)
      return true
    end
  end
  if self.slider_on and kind == 1 then
    if self:_on_slider(mx, my) then
      self.slider_drag = true
      self:_slider_set(mx, false)
      return true
    end
    if self:_button_at(mx, my) ~= 'opacity' then
      self.slider_on = false
      self:_place_slider()
    end
  end
  if self.slider_on and (kind == 2 or kind == 0) and self:_on_slider(mx, my) then return true end
  if kind == 0 then
    if self.drag then
      self:_set_origin(mx - self.drag[1], my - self.drag[2], false)
      return true
    end
    local b = self:_button_at(mx, my)
    if b ~= self.hover then
      if self.hover then
        self.prim.set_texture(pname('btn_' .. self.hover), self.assets .. 'minimap_btn_' .. M.BUTTON_TEX[self.hover] .. '.png')
      end
      if b then
        self.prim.set_texture(pname('btn_' .. b), self.assets .. 'minimap_btn_' .. M.BUTTON_TEX[b] .. '_hover.png')
      end
      self.hover = b
    end
    return false
  elseif kind == 1 then
    local b = self:_button_at(mx, my)
    if b then
      self.press = b
      return true
    end
    if self:_on_frame(mx, my) then
      self.drag = {mx - self.fx, my - self.fy}
      self.drag_at = self.drag
      return true
    end
  elseif kind == 2 then
    if self.press then
      local b = self:_button_at(mx, my)
      if b == self.press then self:click(b) end
      self.press = nil
      return true
    end
    if self.drag then
      self.drag = nil
      self:_set_origin(mx - self.drag_at[1], my - self.drag_at[2], true)
      return true
    end
  elseif kind == 10 then
    if self:_on_frame(mx, my) and type(delta) == 'number' and delta ~= 0 then
      self:click(delta > 0 and 'zoom_in' or 'zoom_out')
      return true
    end
  end
  return false
end

-- Move the frame: every prim and the timer text in this one pass.
function Mini:_set_origin(x, y, save)
  local s = self.settings()
  s.x, s.y = math.floor(x + 0.5), math.floor(y + 0.5)
  if self.shown and self.o then
    self:_layout(self.o, self.now())
    self:_place_view()
  end
  if save then
    local ok, err = pcall(self.save)
    if not ok then self.debug('minimap: save failed: ' .. tostring(err)) end
  end
end

-- The app's options (t=addon name=minimap). -> ok, err
function Mini:configure(msg)
  local opts, err = M.parse_options(msg)
  if not opts then return false, err end
  local s = self.settings()
  s.on, s.style, s.size = opts.on, opts.style, opts.size
  -- The app sends its opacity on every connect. It replaces the one set
  -- with the slider here only when the app's own value has changed.
  if s.opacity == nil or (s.app_opacity ~= nil and tonumber(s.app_opacity) ~= opts.opacity) then s.opacity = opts.opacity end
  s.app_opacity = opts.opacity
  local ok, e = pcall(self.save)
  if not ok then self.debug('minimap: save failed: ' .. tostring(e)) end
  return true
end

function Mini:status_line()
  if not self.native then return 'VanaNav: renderer missing — ' .. tostring(self.native_err) end
  local o = self:_opts()
  if not o.on then return 'VanaNav: off (switch it on in the app)' end
  if not self.shown then return 'VanaNav: hidden (not in a zone)' end
  local renders, ms, err = self.native.status()
  err = err or self.render_err
  if self.map_missing and type(self.native.maps_status) == 'function' then
    local ok, ms_text = pcall(self.native.maps_status)
    if ok then err = (err and (tostring(err) .. ' | ') or '') .. 'game maps: ' .. tostring(ms_text) end
  end
  return string.format('VanaNav: style %s, zoom %d/%d, %s%s | renderer %s: %d views, %.1f ms each%s', o.style, o.zoom,
    #M.ZOOMS, self.map_missing and 'no map picture for ' or 'map ', tostring(self.map_key), tostring(self.native.version),
    tonumber(renders) or 0, tonumber(ms) or 0, err and (' | last error: ' .. tostring(err)) or '')
end

---------------------------------------------------------------------------
-- Scene tests: the overlay driven by fake windower.prim / texts / ffxi and
-- a fake native module (every request finishes at once).
---------------------------------------------------------------------------
local unpack_ = rawget(_G, 'unpack') or table.unpack

local function copy(t) return t and {unpack_(t)} or nil end

local function fake_native()
  local nat = {version = 'test', reqs = {}}
  local ready, seq = nil, 0
  nat.scanning = false
  function nat.maps_start(path) nat.started = path return true end
  function nat.load_game_map(zone, map)
    if nat.scanning then return nil, 'scanning' end
    if zone == 230 and map == 0 then return {path = 'M/230_0.dds'} end
    return nil, 'no map'
  end
  function nat.request(map, o)
    if o.dots then
      local d = {}
      for i = 1, 4 * (o.ndots or #o.dots / 4) do d[i] = o.dots[i] end
      nat.dots = d
    end
    if o.dots then
      local v = {}
      for i = 1, 2 * (o.ndots or #o.dots / 4) do v[i] = o.dot_vel and o.dot_vel[i] or 0 end
      nat.vel = v
    end
    local r = {map = map, x = o.x, y = o.y, zoom = o.zoom, size = o.size, offx = o.offx, offy = o.offy,
      opacity = o.opacity, out = o.out, dots = nat.dots, vel = nat.vel, target = copy(o.target), line = copy(o.line),
      range = copy(o.range), arrow = copy(o.arrow)}
    nat.last = r
    nat.reqs[#nat.reqs + 1] = r
    seq = seq + 1
    local side, need = 1, math.ceil(o.size) + 2
    while side < need do side = side * 2 end
    ready = {o.out .. '_' .. seq .. '.dds', o.x, o.y, side}
    return true
  end
  function nat.latest()
    if not ready then return nil end
    local r = ready
    ready = nil
    return r[1], r[2], r[3], r[4]
  end
  function nat.status() return #nat.reqs, 1.5, nil end
  return nat
end

local function fake_scene(mobs, store, map_px, sel, native, native_err)
  local prims = {}
  local prim = {}
  for _, f in ipairs({'create', 'delete', 'set_fit_to_texture', 'set_color', 'set_visibility', 'set_texture', 'set_size', 'set_position'}) do
    prim[f] = function(n, ...)
      if f == 'create' then prims[n] = {texlog = {}} elseif f == 'delete' then prims[n] = nil
      elseif prims[n] then
        prims[n][f] = {...}
        if f == 'set_texture' then table.insert(prims[n].texlog, (...)) end
      end
    end
  end
  local text = {s = '', v = false, x = 0, y = 0}
  function text:text(s) self.s = s end
  function text:show() self.v = true end
  function text:hide() self.v = false end
  function text:pos(x, y) self.x, self.y = x, y end
  function text:color() end
  function text:size(n) self.fs = n end
  function text:extents() return #self.s * 7, 18 end
  function text:alpha(a) self.a = a end
  function text:stroke_alpha(a) self.sa = a end
  function text:destroy() end
  local clock = {t = 100}
  local notices = {}
  local ffxi = {
    get_info = function() return {logged_in = true, zone = 230, mog_house = false} end,
    get_mob_by_target = function(w) if w == 'me' then return mobs[1] elseif w == 't' then return sel.t end end,
    get_mob_array = function() return mobs end,
    get_mob_by_index = function(i) return mobs[i] end,
    get_party = function() return {} end,
    get_map_data = function(i) local m = mobs[i]; local x, y = map_px(m.x, m.y); return 0, x, y end,
  }
  local mm = M.new({prim = prim, texts = {new = function() return text end}, ffxi = ffxi,
    assets = 'A/', maps = 'M/', views = 'V/',
    now = function() return clock.t end, clock = function() return 5000 end,
    settings = function() return store end, save = function() end, char = function() return 'T' end,
    native = native, native_err = native_err, notice = function(s) notices[#notices + 1] = s end,
    remove = function() end, screen = function() return 1920, 1080 end})
  return mm, prims, text, clock, notices
end

-- Every visible prim's rectangle and the text position.
local function snapshot(prims, text)
  local out = {}
  for n, p in pairs(prims) do
    if p.set_visibility and p.set_visibility[1] and p.set_position then
      out[n] = {p.set_position[1], p.set_position[2], p.set_size[1], p.set_size[2]}
    end
  end
  if text.v then out.TEXT = {text.x, text.y, 0, 0} end
  return out
end

function M._scene_tests(check)
  -- 0.8 map px per yalm, north up (map y grows southwards).
  local function map_px(x, y) return 256 + 0.8 * x, 256 - 0.8 * y end
  local mobs = {
    [1] = {id = 1, index = 1, x = 12.3, y = -7.6, z = 0, heading = 0.25, name = 'Me', is_npc = false, spawn_type = 13, valid_target = true},
    [2] = {id = 2, index = 2, x = 22.3, y = -7.6, z = 0, name = 'East', is_npc = true, spawn_type = 2, valid_target = true},
    [3] = {id = 3, index = 3, x = 12.3, y = 2.4, z = 0, name = 'North', is_npc = true, spawn_type = 2, valid_target = true},
    [4] = {id = 4, index = 4, x = 4.3, y = -13.6, z = 0, name = 'SouthWest', is_npc = true, spawn_type = 2, valid_target = true},
    [5] = {id = 5, index = 5, x = 72.3, y = 32.4, z = 0, name = 'Far', is_npc = true, spawn_type = 16, claim_id = 0, hpp = 100, valid_target = true},
  }
  -- The game's map files are still being found: dots alone, then the map
  -- once the module has them.
  do
    local nat0 = fake_native()
    nat0.scanning = true
    local st0 = {on = true, x = 500, y = 300, size = 270, opacity = 80}
    local m0, _, _, clk = fake_scene(mobs, st0, map_px, {}, nat0)
    m0.ffxi_path = 'F/'
    m0:frame(clk.t)
    check(m0.map_missing and m0.map_key == nil and m0.map_wait == '230_0', 'scanning: no map yet, asked again later')
    nat0.scanning = false
    clk.t = clk.t + M.MAP_RETRY / 2
    m0:frame(clk.t)
    check(m0.map == nil, 'scanning: not asked again before MAP_RETRY')
    clk.t = clk.t + M.MAP_RETRY
    m0:frame(clk.t)
    check(m0.map and m0.map.path == 'M/230_0.dds' and not m0.map_missing and m0.map_key == '230_0', 'the map once the files are found')
    local nat1 = fake_native()
    function nat1.load_game_map() return nil, 'not started' end
    local m1, _, _, clk1 = fake_scene(mobs, st0, map_px, {}, nat1)
    m1.ffxi_path = 'F/'
    m1:frame(clk1.t)
    check(nat1.started == 'F/', 'not started: the module is asked to find the files')
  end
  local store = {on = true, x = 500, y = 300, size = 270, opacity = 80}
  local sel = {}
  local nat = fake_native()
  local mm, prims, text, clock = fake_scene(mobs, store, map_px, sel, nat)
  local me_x, me_y = map_px(mobs[1].x, mobs[1].y)
  local rects = {}
  for z = 1, #M.ZOOMS do
    store.zoom = z
    for _ = 1, 3 do
      clock.t = clock.t + 0.2
      mm:frame(clock.t)
    end
    local r = nat.last
    check(r and (r.zoom == M.ZOOMS[z] or math.abs(r.zoom - M.ZOOMS[z] * 0.8 / M.ZOOM_PPY) < 1e-9) and math.abs(r.x - me_x) < 1e-6 and math.abs(r.y - me_y) < 1e-6,
      'zoom ' .. z .. ': view centred on the player at the zoom')
    check(r.map and r.map.path == 'M/230_0.dds', 'zoom ' .. z .. ': the zone map')
    check(r.arrow and r.arrow[1] == 0.25 and r.arrow[2] == mm.k and r.arrow[5] == r.x and r.arrow[6] == r.y,
      'zoom ' .. z .. ': arrow on the player, turned to the heading')
    local snap = snapshot(prims, text)
    rects[z] = snap.vananav_map and table.concat(snap.vananav_map, ',') or 'none'
    -- Entities at their world offsets, only those wholly inside the window.
    local s = r.size / r.zoom
    local lim = M.RW * mm.k - M.DOT_R * mm.k - 0.5 * M.DOT_INK_W * mm.k
    local matched, want = 0, {{10, 0}, {0, 10}, {-8, -6}}
    for _, w in ipairs(want) do
      local ex, ey = w[1] * 0.8, -w[2] * 0.8
      local inside = math.sqrt(ex * ex + ey * ey) * s <= lim
      local found = false
      for i = 1, #r.dots, 4 do
        if math.abs(r.dots[i] - r.x - ex) < 1e-6 and math.abs(r.dots[i + 1] - r.y - ey) < 1e-6 then found = true end
      end
      if found == inside then matched = matched + 1 end
    end
    check(matched == #want, 'zoom ' .. z .. ': dots at their world offsets, inside the window only')
  end
  local same = true
  for z = 2, #rects do if rects[z] ~= rects[1] then same = false end end
  check(same and rects[1] ~= 'none', 'map rectangle identical at every zoom: ' .. table.concat(rects, ' | '))
  -- The texture centre sits on the frame window centre (sub-pixel offset sent).
  local m = prims.vananav_map
  local r = nat.last
  local side = m.set_size[1]
  check(math.abs(m.set_position[1] + side / 2 + r.offx - (mm.fx + M.CX * mm.k)) < 1e-6
    and math.abs(m.set_position[2] + side / 2 + r.offy - (mm.fy + M.CY * mm.k)) < 1e-6, 'view centred on the window')
  check(side >= r.size + 2 and m.set_texture[1]:find('^V/view_T_%d+%.dds$') ~= nil, 'map prim shows the newest view file 1:1')
  check(r.opacity == 1 and m.set_color[1] == 204 and prims.vananav_frame.set_color[1] == 204
    and prims.vananav_btn_zoom_in.set_color[1] == 204 and text.a == 204, 'opacity: the whole minimap (map prim, frame, buttons, text)')
  local names, uniq = {}, true
  for _, p in ipairs(m.texlog) do
    if type(p) ~= 'string' or p == '' then uniq = false end
    if names[p] then uniq = false end
    names[p] = true
  end
  check(uniq and #m.texlog >= 3, 'map texture only ever set to finished files, each name once')
  -- Target: solid line from the arrow to the ring, ring on the target.
  store.zoom = 1
  sel.t = mobs[5]
  for _ = 1, 3 do
    clock.t = clock.t + 0.2
    mm:frame(clock.t)
  end
  r = nat.last
  local tx, ty = map_px(mobs[5].x, mobs[5].y)
  check(r.line and r.line[1] == r.x and r.line[2] == r.y and math.abs(r.line[3] - tx) < 1e-6 and math.abs(r.line[4] - ty) < 1e-6
    and r.line[5] ~= M.ARGB.target and r.line[5] == (r.target and r.target[3] or r.line[5]) and r.line[7] == 0, 'target line from the arrow\'s centre to the target, in the target\'s colour')
  check(r.target and math.abs(r.target[1] - tx) < 1e-6 and r.target[4] == M.TARGET_R * mm.k, 'target ring on the target')
  sel.t = nil
  clock.t = clock.t + 0.2
  mm:frame(clock.t)
  check(nat.last.line == nil and nat.last.target == nil, 'no target: no line, no ring')
  -- Walking: the rectangle stays put, the view follows.
  local before_x = nat.last.x
  mobs[1].x = mobs[1].x + 3.1
  clock.t = clock.t + 0.5
  mm:frame(clock.t)
  local snap = snapshot(prims, text)
  check(table.concat(snap.vananav_map, ',') == rects[#rects], 'map rectangle fixed while walking')
  check(math.abs(nat.last.x - before_x - 3.1 * 0.8) < 1e-6, 'view follows the player')

  -- Drag: one mouse move shifts every element (text included) by the delta.
  local before = snapshot(prims, text)
  local fx, fy = mm.fx, mm.fy
  mm:mouse(1, fx + 150 * mm.k, fy + 40 * mm.k)
  mm:mouse(0, fx + 150 * mm.k + 37, fy + 40 * mm.k - 23)
  local after = snapshot(prims, text)
  local moved_ok, count = true, 0
  for n, q0 in pairs(before) do
    local q = after[n]
    count = count + 1
    if not q or q[1] - q0[1] ~= 37 or q[2] - q0[2] ~= -23 or q[3] ~= q0[3] or q[4] ~= q0[4] then moved_ok = false end
  end
  check(moved_ok and count >= 8 and before.TEXT ~= nil and before.vananav_map ~= nil,
    'drag step moves every element (map view and timer text too)')
  mm:mouse(2, fx + 150 * mm.k + 37, fy + 40 * mm.k - 23)

  -- Timer plate slide (A): the text follows the plate at every step.
  store.style = 'A'
  clock.t = clock.t + 1
  mm:frame(clock.t)
  local st = M.STYLES.A
  local function plate_text_offset()
    local p = prims.vananav_plate.set_position
    return text.x - p[1], text.y - p[2]
  end
  local ox0, oy0 = plate_text_offset()
  -- Texts draw above prims: the text must never show over the bezel or
  -- the map (above the bezel's lowest edge) at any slide step.
  local over, steps = false, 0
  local function text_clear()
    local ink = M.TEXT_INK_TOP * mm.text_size * 96 / 72
    if text.v and text.y + ink < mm.fy + st.clip * mm.k - 0.5 then over = true end
    steps = steps + 1
  end
  mm:click('timer')            -- hide
  for _ = 1, 24 do
    clock.t = clock.t + M.SLIDE_TIME / 20
    mm:frame(clock.t)
    text_clear()
  end
  check(not text.v and not prims.vananav_plate.set_visibility[1], 'text hidden with the plate')
  mm:click('timer')            -- show: slides down
  local follow, seen = true, 0
  for _ = 1, 24 do
    clock.t = clock.t + M.SLIDE_TIME / 20
    mm:frame(clock.t)
    text_clear()
    if text.v then
      seen = seen + 1
      local dx, dy = plate_text_offset()
      if math.abs(dx - ox0) > 1 or math.abs(dy - oy0) > 1 then follow = false end
    end
  end
  check(follow and seen >= 2, 'timer text keeps its place on the plate whenever shown (' .. seen .. ' steps seen)')
  check(not over and steps == 48, 'timer text never shown over the bezel or map while the plate slides')
  check(text.v and text.y + M.TEXT_INK_TOP * mm.text_size * 96 / 72 >= mm.fy + st.clip * mm.k - 0.5, 'timer digits shown under the bezel at rest')
  local p = prims.vananav_plate.set_position
  check(math.abs(p[2] - (mm.fy + st.plate[3] * mm.k)) <= 1, 'plate back down after the slide')

  -- Zone timer: a fixed box, never measured: the
  -- text's x is the same for every time; days add cells to the left only.
  do
    local secs = 0
    local natt = fake_native()
    local mmt, _, textt, clockt = fake_scene(mobs, {on = true, size = 300}, map_px, {}, natt)
    local measured = false
    function textt:extents() measured = true; return #self.s * 7, 18 end
    mmt.clock = function() return 5000 + secs end
    local xs = {}
    local function run(n)
      for _ = 1, n do
        clockt.t = clockt.t + 0.25
        secs = secs + 1
        mmt:frame(clockt.t)
        xs[#xs + 1] = textt.x
      end
    end
    run(40)
    local same = true
    for i = 1, #xs do if xs[i] ~= xs[1] then same = false end end
    check(same and not measured, 'timer text x identical for every time, never measured')
    local x0 = xs[1]
    secs = 86400 - 3
    xs = {}
    run(30)
    local x_day = xs[#xs]
    local same2 = true
    for i = 4, #xs do if xs[i] ~= x_day then same2 = false end end
    check(same2 and xs[1] == x0 and x_day < x0, 'with days the whole text is centred, at one place for every time')
  end

  -- Size: frame, buttons, plate and text scale together; the view circle too.
  local function rel(size)
    store.size = size
    clock.t = clock.t + 1
    mm:frame(clock.t)
    local sn = snapshot(prims, text)
    local out = {}
    for _, n in ipairs({'vananav_frame', 'vananav_btn_zoom_in', 'vananav_btn_timer', 'vananav_plate'}) do
      local q = sn[n]
      out[n] = q and {q[1] - mm.fx, q[2] - mm.fy, q[3], q[4]} or nil
    end
    return out, text.fs, nat.last.size
  end
  local small, fs1, c1 = rel(180)
  local big, fs2, c2 = rel(360)
  local scale_ok = true
  for n, q0 in pairs(small) do
    local q = big[n]
    for i = 1, 4 do if not q or math.abs(q[i] - 2 * q0[i]) > 2 then scale_ok = false end end
  end
  check(scale_ok and next(small) ~= nil, 'every part scales with the size')
  check(fs1 and fs2 and fs2 > fs1, 'timer text size scales with the size')
  check(math.abs(c2 - 2 * c1) < 1e-9 and math.abs(c1 - 2 * M.RW * 180 / M.UNITS) < 1e-9, 'view circle is the frame window')

  -- Moving entities: every frame (not only at each scan) the dot moves on,
  -- keeps its place in the list, carries its velocity, and sits at its
  -- world offset from the view centre of the same request.
  do
    local mv = {}
    for i, m0 in pairs(mobs) do local c = {}; for kk, vv in pairs(m0) do c[kk] = vv end; mv[i] = c end
    mv[1].x, mv[1].y = 12.3, -7.6
    local natm = fake_native()
    local storem = {on = true, size = 300, zoom = 1}
    local mmm, _, _, clockm = fake_scene(mv, storem, map_px, {}, natm)
    local mono, placed, slot_same, frames = true, true, true, 0
    local last_x, slot
    for f = 1, 90 do
      mv[2].x = mv[2].x + 0.3          -- 18 yalms a second east
      mv[1].x = mv[1].x + 0.1          -- the player walks too
      clockm.t = clockm.t + 1 / 60
      mmm:frame(clockm.t)
      local r = natm.last
      local e = mmm.ent_by_index and mmm.ent_by_index[2]
      if e and r and r.dots then
        local ex = r.x + (mv[2].x - mv[1].x) * 0.8
        local ey = r.y - (mv[2].y - mv[1].y) * 0.8
        local found
        for i = 1, #r.dots, 4 do
          if math.abs(r.dots[i] - ex) < 1e-6 and math.abs(r.dots[i + 1] - ey) < 1e-6 then found = (i + 3) / 4 end
        end
        if not found then placed = false end
        if f > 10 then
          frames = frames + 1
          if last_x and r.dots[4 * (found or 1) - 3] <= last_x then mono = false end
          if slot and found ~= slot then slot_same = false end
        end
        slot = found
        last_x = found and r.dots[4 * found - 3] or last_x
      end
    end
    check(frames >= 70 and placed, 'every frame: each dot at its entity\'s offset from that request\'s view centre')
    check(mono, 'a moving entity\'s dot moves on every frame, never back')
    check(slot_same, 'dot identity stable across scans (same place in the list)')
    -- A reading that jumps ahead and comes back does not move the dot back.
    local e, xs = {}, {}
    -- Walking 6 yalms a second, read every frame: a one-frame server
    -- position 2.5 yalms off is left out; a turn passes at once; a warp is
    -- taken on the next reading.
    local ok_spike, ok_turn, ok_warp = true, true, true
    local px = 0
    for i = 1, 60 do                -- 2.3 yalms a second, a new position every 0.1 s
      local tt = i / 10
      px = px + 0.23
      local rx = (i % 4 == 0) and px + 2.2 or px
      local ox = M.despike(e, tt, rx, 0)
      if rx ~= px then ox = M.despike(e, tt + 0.03, rx, 0) end      -- the same write, read again
      if math.abs(ox - px) > 0.23 + 1e-9 then ok_spike = false end   -- held at most one step
    end
    for i = 61, 70 do               -- turns back
      px = px - 0.23
      local ox = M.despike(e, i / 10, px, 0)
      if math.abs(ox - px) > 1e-9 then ok_turn = false end
    end
    local w1 = M.despike(e, 7.1, px + 40, 0)
    local w2 = M.despike(e, 7.2, px + 40.1, 0)
    local w3 = M.despike(e, 7.3, px + 40.2, 0)
    if math.abs(w1 - px) > 1e-9 or math.abs(w3 - (px + 40.2)) > 1e-9 then ok_warp = false end
    -- Show / hide buttons: each kind of dot and the range ring.
    do
      local function run(store)
        local natf = fake_native()
        local mmf, _, _, clockf = fake_scene(mv, store, map_px, {}, natf)
        for _ = 1, 3 do clockf.t = clockf.t + 0.2; mmf:frame(clockf.t) end
        local kinds = {}
        local r = natf.last
        for i = 1, #(r.dots or {}) / 4 do
          for name, c in pairs(M.ARGB) do if r.dots[4 * i - 1] == c then kinds[name] = (kinds[name] or 0) + 1 end end
        end
        return kinds, r, mmf, store
      end
      local all, rall = run({on = true, size = 300, zoom = 1})
      local nomon = run({on = true, size = 300, zoom = 1, show_monsters = false})
      local nopl = run({on = true, size = 300, zoom = 1, show_players = false})
      local nonpc = run({on = true, size = 300, zoom = 1, show_npcs = false})
      local _, rnor = run({on = true, size = 300, zoom = 1, show_range = false})
      check((all.enemy or 0) + (all.claimed or 0) > 0 and (nomon.enemy or 0) + (nomon.claimed or 0) == 0
        and nomon.party == all.party and nomon.npc == all.npc, 'monsters hidden, the rest shown (' .. tostring(all.enemy) .. '/' .. tostring(all.claimed) .. '/' .. tostring(all.party) .. '/' .. tostring(all.npc) .. '/' .. tostring(all.player) .. ' -> ' .. tostring(nomon.enemy) .. '/' .. tostring(nomon.claimed) .. '/' .. tostring(nomon.party) .. '/' .. tostring(nomon.npc) .. ')')
      check((nopl.player or 0) == 0 and nopl.party == all.party and nopl.enemy == all.enemy, 'players hidden, party still shown')
      check((nonpc.npc or 0) == 0 and nonpc.enemy == all.enemy, 'NPCs hidden')
      check(rall.range ~= nil and rnor.range == nil, 'range ring hidden')
      local _, _, mmt, st = run({on = true, size = 300, zoom = 1})
      mmt:click('monsters')
      check(st.show_monsters == false, 'show / hide button saves its option')
      mmt:click('monsters')
      check(st.show_monsters == true, 'show / hide button switches back')
      check(rall.dot_ink_width == 0 or rall.dot_ink_width == nil, 'dots have no outline')
    end
    -- The whole minimap fades out, hides, and fades back in.
    do
      local stf = {on = true, size = 300, opacity = 56}
      local mf, pf, _, cf = fake_scene(mv, stf, map_px, {}, fake_native())
      local real = mf.ffxi.get_info
      local menu = false
      mf.ffxi.get_info = function() local i = real(); i.menu_open = menu; return i end
      for _ = 1, 3 do cf.t = cf.t + 0.1; mf:frame(cf.t) end
      local full = math.floor(56 * 2.55 + 0.5)
      check(pf.vananav_frame.set_color[1] == full and mf.shown, 'shown at its saved transparency')
      mf:map_command(cf.t)
      menu = true
      cf.t = cf.t + 0.1; mf:frame(cf.t)
      local mid = pf.vananav_frame.set_color[1]
      check(mf.shown and mid < full and mid > 0, 'fading out (' .. tostring(mid) .. ')')
      for _ = 1, 4 do cf.t = cf.t + 0.1; mf:frame(cf.t) end
      check(not mf.shown, 'hidden once faded out')
      menu = false
      cf.t = cf.t + 0.1; mf:frame(cf.t)
      local back = pf.vananav_frame.set_color[1]
      check(mf.shown and back < full, 'fading back in (' .. tostring(back) .. ')')
      for _ = 1, 4 do cf.t = cf.t + 0.1; mf:frame(cf.t) end
      check(pf.vananav_frame.set_color[1] == full and stf.opacity == 56, 'back at the transparency it had; the saved setting is untouched')
    end
    -- With post_sampling, frame reads no entities; sample does.
    do
      local natp = fake_native()
      local mmp, _, _, clockp = fake_scene(mv, {on = true, size = 300, zoom = 1}, map_px, {}, natp)
      mmp.post_sampling = true
      clockp.t = clockp.t + 1
      mmp:frame(clockp.t)
      local none = #(mmp.ents or {}) == 0
      mmp:sample(clockp.t)
      local held = #(mmp.ents or {}) == 0 and mmp.post_mobs ~= nil
      clockp.t = clockp.t + 1 / 60
      mmp:frame(clockp.t)
      check(none and held and #mmp.ents > 0, 'positions are read after the frame is drawn and placed by the next frame')
    end
    -- Calibration: whole-px answers of the game's line (scale 4: 0.8 px a
    -- yalm, offsets -123 and -287) give back exactly that line.
    do
      local natc = fake_native()
      local mmc = fake_scene(mv, {on = true, size = 300, zoom = 1}, map_px, {}, natc)
      mmc.cal = nil
      local seed = 7
      local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
      for _ = 1, 40 do
        local wx, wy = -150 + 120 * rnd(), -60 + 110 * rnd()
        mmc:_cal_add(wx, wy, math.floor(0.8 * wx + 123), math.floor(-0.8 * wy + 287))
      end
      local fx, fy = mmc:_cal_fit()
      local px, py = mmc:_fit_pos(200, -300)       -- far outside the samples
      check(fx and fx.exact and fx[1] == 0.8 and fy[1] == -0.8 and math.abs(px - (0.8 * 200 + 123)) < 1e-9
        and math.abs(py - (0.8 * 300 + 287)) < 1e-9, 'calibration recovers the game\'s exact line (' .. tostring(px) .. ', ' .. tostring(py) .. ')')
    end
    check(ok_spike, 'a one-frame server position never moves the dot')
    check(ok_turn, 'a monster that turns is followed at once')
    check(ok_warp, 'a warp is taken once it has lasted')
    local v = slot and natm.last.vel and natm.last.vel[2 * slot - 1]
    check(v == 0, 'dots are never projected ahead (velocity ' .. tostring(v) .. ')')
  end

  -- Standing still next to a still monster, with whole-pixel map answers
  -- (the calibration keeps getting samples): every request is the same
  -- view, so nothing is rendered again and nothing moves.
  do
    local function floor_px(x, y) return math.floor(256 + 0.8 * x), math.floor(256 - 0.8 * y) end
    local nats = fake_native()
    local reqs, same = 0, 0
    local real = nats.request
    local prev
    nats.request = function(map, o)
      local key = table.concat({o.x, o.y, o.zoom}, ',')
      if o.dots then
        local t = {}
        for i = 1, 4 * o.ndots do t[i] = o.dots[i] end
        for i = 1, 2 * o.ndots do t[#t + 1] = o.dot_vel[i] end
        key = key .. '|' .. table.concat(t, ',')
      else
        key = key .. '|same dots'
      end
      reqs = reqs + 1
      if prev and (key == prev or key:find('|same dots', 1, true)) then same = same + 1 end
      if o.dots then prev = key end
      return real(map, o)
    end
    local mm_s, _, _, clk = fake_scene(mobs, {on = true, size = 300, zoom = 1}, floor_px, {}, nats)
    for _ = 1, 120 do
      clk.t = clk.t + 1 / 60
      mm_s:frame(clk.t)
    end
    local first = reqs
    same = 0
    for _ = 1, 120 do
      clk.t = clk.t + 1 / 60
      mm_s:frame(clk.t)
    end
    check(reqs - first == 120 and same == 120, 'still player and monsters: the same view every frame (' .. same .. '/120)')
  end

  -- Opacity slider (A): the button opens it, dragging sets the whole
  -- minimap's opacity live (clamped), the release saves, the mouse events
  -- are consumed and never drag the frame; a press elsewhere closes it.
  do
    local nats = fake_native()
    local stores = {on = true, size = 300, opacity = 100, x = 700, y = 300}
    local saves = 0
    local mms, primss, texts_, clocks = fake_scene(mobs, stores, map_px, {}, nats)
    mms.save = function() saves = saves + 1 end
    clocks.t = clocks.t + 0.2
    mms:frame(clocks.t)
    check(primss.vananav_btn_opacity.set_visibility[1] == true, 'A shows the opacity button')
    check(not primss.vananav_sl_panel.set_visibility[1], 'slider closed at first')
    mms:click('opacity')
    check(primss.vananav_sl_panel.set_visibility[1] and primss.vananav_sl_thumb.set_visibility[1], 'button opens the slider')
    local x, y, w, h, t0, t1, cy = mms:_slider_rect()
    check(x + w <= mms.fx + (M.CX - M.RW) * mms.k, 'slider clear of the map')
    local fx0, fy0 = mms.fx, mms.fy
    local s0 = saves
    check(mms:mouse(1, t0 + (t1 - t0) * 0.5, cy) == true, 'press on the slider consumed')
    check(stores.opacity == 60, 'press sets the value (' .. tostring(stores.opacity) .. ')')
    check(mms:mouse(0, t0 + (t1 - t0) * 0.25, cy + 30) == true and stores.opacity == 40, 'drag updates live')
    local a = math.floor(40 * 2.55 + 0.5)
    local all = primss.vananav_frame.set_color[1] == a and primss.vananav_plate.set_color[1] == a
      and primss.vananav_map.set_color[1] == a and primss.vananav_btn_timer.set_color[1] == a and texts_.a == a
    check(all, 'every element\'s alpha follows the slider')
    check(saves == s0, 'not saved while dragging')
    check(mms:mouse(0, t0 - 500, cy) == true and stores.opacity == M.OPACITY_MIN, 'clamped at the low end')
    check(mms:mouse(0, t1 + 500, cy) == true and stores.opacity == 100, 'clamped at the high end')
    check(mms:mouse(2, t0 + (t1 - t0) * 0.75, cy) == true and stores.opacity == 80 and saves == s0 + 1, 'release saves')
    check(mms.fx == fx0 and mms.fy == fy0 and stores.x == 700, 'the slider never drags the frame')
    clocks.t = clocks.t + 0.1
    mms:frame(clocks.t)
    check(primss.vananav_frame.set_color[1] == math.floor(80 * 2.55 + 0.5), 'value kept on the next frame')
    mms:mouse(1, mms.fx + 150 * mms.k, mms.fy + 40 * mms.k)
    check(not primss.vananav_sl_panel.set_visibility[1], 'a press elsewhere closes the slider')
    mms:mouse(2, mms.fx + 150 * mms.k, mms.fy + 40 * mms.k)
    mms:click('opacity')
    mms:click('opacity')
    check(not primss.vananav_sl_panel.set_visibility[1], 'the button closes it again')
    -- Style B has the opacity button and its slider too.
    stores.style = 'B'
    clocks.t = clocks.t + 0.1
    mms:frame(clocks.t)
    check(primss.vananav_btn_opacity.set_visibility[1] == true and primss.vananav_btn_range.set_visibility[1] == true,
      'style B has the opacity button')
    mms:click('opacity')
    check(primss.vananav_sl_panel.set_visibility[1] == true, 'style B opens the slider')
    mms:click('opacity')
  end

  -- The map prim never shows before its first finished view, and a frame
  -- with no new view keeps the previous texture.
  do
    local natw = fake_native()
    local held = true
    local real_latest = natw.latest
    natw.latest = function() if held then return nil end return real_latest() end
    local mmw, primsw, _, clockw = fake_scene(mobs, {on = true}, map_px, {}, natw)
    for _ = 1, 3 do
      clockw.t = clockw.t + 0.2
      mmw:frame(clockw.t)
    end
    local mp = primsw.vananav_map
    check(not mp.set_visibility[1] and #mp.texlog == 0, 'map prim hidden until the first view is finished')
    held = false
    clockw.t = clockw.t + 0.2
    mobs[1].x = mobs[1].x + 0.5
    mmw:frame(clockw.t)
    local n1 = #mp.texlog
    check(mp.set_visibility[1] == true and n1 == 1, 'shown with its first view')
    held = true
    mobs[1].x = mobs[1].x + 0.5
    clockw.t = clockw.t + 0.2
    mmw:frame(clockw.t)
    check(#mp.texlog == n1 and mp.set_visibility[1] == true, 'no new view: previous texture kept, never cleared')
  end

  -- No map picture: the view still comes (dots and arrow only, no map).
  local nat2 = fake_native()
  local info_zone = 231
  local mm2, prims2, text2, clock2 = fake_scene(mobs, {on = true}, map_px, {}, nat2)
  mm2.ffxi.get_info = function() return {logged_in = true, zone = info_zone, mog_house = false} end
  clock2.t = clock2.t + 0.2
  mm2:frame(clock2.t)
  check(nat2.last and nat2.last.map == nil and nat2.last.arrow ~= nil and prims2.vananav_map.set_visibility[1],
    'no map picture: dots and arrow alone')
  check(mm2:status_line():find('no map picture for 231_0', 1, true) ~= nil, 'status names the missing picture')

  -- No native module: nothing shown, one chat notice, the reason in status.
  local mm3, prims3, text3, clock3, notices = fake_scene(mobs, {on = true}, map_px, {}, nil, 'bin/vananav.dll not found')
  for _ = 1, 3 do
    clock3.t = clock3.t + 0.2
    mm3:frame(clock3.t)
  end
  check(next(snapshot(prims3, text3)) == nil and not text3.v, 'renderer missing: nothing drawn')
  check(#notices == 1 and notices[1] == 'VanaNav renderer missing — bin/vananav.dll not found', 'renderer missing: one chat notice')
  check(mm3:status_line() == 'VanaNav: renderer missing — bin/vananav.dll not found', 'renderer missing: status line')
end

---------------------------------------------------------------------------
-- Self-tests of the pure parts (no Windower needed): lua lib/minimap.lua
---------------------------------------------------------------------------
local function self_test()
  local pass, fail = 0, 0
  local function check(cond, what)
    if cond then pass = pass + 1 else fail = fail + 1; print('FAIL ' .. what) end
  end
  -- Timer
  check(M.format_timer(0) == '00:00:00', 'timer zero')
  check(M.format_timer(3725) == '01:02:05', 'timer h:m:s')
  check(M.format_timer(86399) == '23:59:59', 'timer just under a day')
  check(M.format_timer(86400 + 2 * 3600 + 43 * 60 + 55) == '1d 02:43:55', 'timer days')
  check(M.format_timer(-5) == '00:00:00', 'timer never negative')
  -- The timer text fits its plate for every length, days included.
  for _, style in ipairs({'A', 'B'}) do
    for _, size in ipairs({160, 268, 300, 480}) do
      local k = size / 300
      local fs = math.max(6, math.floor(M.TEXT_SIZE * k + 0.5))
      local fit = M.STYLES[style].timer_fit * k
      for _, secs in ipairs({0, 86399, 86400, 9 * 86400 + 86399, 10 * 86400, 99 * 86400 + 86399, 100 * 86400, 999 * 86400}) do
        local text = M.format_timer(secs)
        local got, left, w = M.timer_box(text, fs, fit)
        check(w <= fit + 0.5 or got == 6, 'timer fits the plate: ' .. style .. ' ' .. size .. ' ' .. text)
        check(math.abs(left - w / 2) < 0.01, 'timer centred: ' .. text)
        if secs < 86400 then check(got == fs, 'no days: full size ' .. style .. ' ' .. size) end
      end
    end
  end
  check(M.timer_start({zone = 100, name = 'Mira', start = 50}, 100, 'Mira', 80) == 50, 'reload in the same zone keeps the start')
  check(M.timer_start({zone = 100, name = 'Mira', start = 50}, 101, 'Mira', 80) == 80, 'another zone starts again')
  check(M.timer_start({zone = 100, name = 'Tolo', start = 50}, 100, 'Mira', 80) == 80, 'another character starts again')
  check(M.timer_start({zone = 100, name = 'Mira', start = 90}, 100, 'Mira', 80) == 80, 'a start in the future is ignored')
  check(M.timer_start(nil, 100, 'Mira', 80) == 80, 'nothing saved')
  -- Colours for the native module
  check(M.argb({255, 117, 220, 249}) == 0xFF75DCF9, 'argb teal')
  check(M.ARGB.range == 0xFF0786AA and M.ARGB.target == 0xFFF986D6, 'argb table')
  check(M.plate_part(M.STYLES.A) == 'plate' and M.plate_part(M.STYLES.B) == 'plate2', 'A plate behind the frame, B pill in front')
  -- A map's exact line from two coordinate answers, and zoom steps that
  -- show the same distance on every map.
  do
    local function run(scale, offx, offy)
      local nat = fake_native()
      local mp = fake_scene(mobs, {on = true, size = 300, zoom = 6}, map_px, {}, nat)
      local a = scale / 5
      local me = {x = -99.4, y = 23.3, z = 0, index = 1}
      mp.ffxi.get_map_data = function(x, y)
        if y == nil then return 0, math.floor(a * me.x + offx), math.floor(-a * me.y + offy) end
        return 0, math.floor(a * x + offx), math.floor(-a * y + offy)
      end
      mp.map_key, mp.map_missing = 'k' .. scale, false
      mp:_probe(me, 0, math.floor(a * me.x + offx), math.floor(-a * me.y + offy))
      return mp
    end
    local m2 = run(2, 288, 256)
    local px, py = m2:_fit_pos(10, -40)
    check(m2.px_per_yalm == 0.4 and math.abs(px - (0.4 * 10 + 288)) < 1e-9 and math.abs(py - (0.4 * 40 + 256)) < 1e-9,
      'two coordinate answers give the exact line (' .. tostring(px) .. ', ' .. tostring(py) .. ')')
    local m1 = run(1, 312, 248)
    check(m1.px_per_yalm == 0.2, 'scale 1 map: 0.2 px a yalm')
    check(m1:_zoom_width(8) == 26 and m1:_zoom_width(10) == 26 and m2:_zoom_width(10) == 26 and m2:_zoom_width(8) == 52,
      'closest zoom: never fewer than 26 map px across')
    local st1 = m1.settings()
    st1.zoom = 8
    m1:click('zoom_in')
    check(st1.zoom == 8, 'zoom in does nothing once the picture is at its largest')
    check(M.ZOOMS[6] * m1.px_per_yalm / M.ZOOM_PPY == M.ZOOMS[6] / 2 and M.ZOOMS[6] * m2.px_per_yalm / M.ZOOM_PPY == M.ZOOMS[6],
      'a zoom step is the same distance on both maps')
  end
  -- /map: hidden from the menu opening until it closes.
  do
    local mg = fake_scene(mobs, {on = true, size = 300}, map_px, {}, fake_native())
    local info = {menu_open = false}
    check(mg:_game_map_open(info, 1) == false, 'no /map: shown')
    info.menu_open = true
    check(mg:_game_map_open(info, 2) == false, 'another menu: still shown')
    info.menu_open = false
    mg:map_command(3)
    check(mg:_game_map_open(info, 3.1) == false, '/map sent, menu not open yet')
    info.menu_open = true
    check(mg:_game_map_open(info, 3.3) == true, 'map open: hidden')
    check(mg:_game_map_open(info, 9) == true, 'still hidden while it stays open')
    info.menu_open = false
    check(mg:_game_map_open(info, 9.1) == false, 'map closed: shown again')
    -- The exact line is kept: a bad sample neither restarts it nor replaces it.
    local mc = fake_scene(mobs, {on = true, size = 300}, map_px, {}, fake_native())
    mc.cal = nil
    local seed = 3
    local function rnd() seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 end
    for _ = 1, 40 do
      local wx, wy = -150 + 120 * rnd(), -60 + 110 * rnd()
      mc:_cal_add(wx, wy, math.floor(0.8 * wx + 123), math.floor(-0.8 * wy + 287))
    end
    local f1 = mc:_cal_fit()
    mc:_cal_add(-100, 0, math.floor(0.8 * -100 + 123) + 5, 287)     -- 5 px off
    local f2 = mc:_cal_fit()
    check(f1 and f1.exact and f2 == f1, 'a bad sample leaves the exact line alone')
    mc.map_key = '151_1'
    mc:_cal_add(-90, 10, math.floor(0.8 * -90 + 123), math.floor(-0.8 * 10 + 287))
    mc:_load_map(151, 2)
    local away = mc.cal
    mc:_load_map(151, 1)
    check(away == nil and mc.cal ~= nil and mc:_cal_fit() == f1 and mc.px_per_yalm == 0.8, 'a map seen before keeps its exact line')
  end
  -- The slider's opacity survives the app's message on connect.
  do
    local st = {on = true, size = 300}
    local mmo = fake_scene(mobs, st, map_px, {}, fake_native())
    mmo:configure({on = '1', style = 'A', size = '300', opacity = '100'})
    st.opacity = 56                                   -- set with the slider
    mmo:configure({on = '1', style = 'A', size = '300', opacity = '100'})
    check(st.opacity == 56, 'the app repeating its opacity keeps the slider\'s value')
    mmo:configure({on = '1', style = 'A', size = '300', opacity = '80'})
    check(st.opacity == 80, 'a new opacity from the app is used')
  end
  -- Loading the native module
  local mod = {render = function() end, request = function() end, latest = function() end, load_map = function() end}
  local got, why = M.load_native('B/', function(p, f) return function() return mod end end, function() return true end)
  check(got == mod and why == nil, 'native module loaded')
  got, why = M.load_native('B/', nil, function() return false end)
  check(got == nil and why == 'bin/' .. M.NATIVE_FILE .. '.dll not found', 'missing dll: ' .. tostring(why))
  got, why = M.load_native('B/', function(p, f) return nil, 'The specified module could not be found.\r\n', 'open' end, function() return true end)
  check(got == nil and why == 'The specified module could not be found. (bin/' .. M.NATIVE_FILE .. '.dll)', 'load failure: ' .. tostring(why))
  local asked
  M.load_native('B/', function(p, f) asked = {p, f}; return nil, 'x' end, function() return true end)
  check(asked and asked[1] == 'B/' .. M.NATIVE_FILE .. '.dll' and asked[2] == 'luaopen_vananav', 'path and entry point')
  got, why = M.load_native('B/', function() return function() error('boom') end end, function() return true end)
  check(got == nil and string.find(why, 'failed to start', 1, true) ~= nil, 'start failure')
  got, why = M.load_native('B/', function() return function() return {} end end, function() return true end)
  check(got == nil and string.find(why, 'not the minimap renderer', 1, true) ~= nil, 'wrong module')
  got, why = M.load_native('B/', nil, nil)
  check(got == nil and why == 'this Lua cannot load native modules', 'no loadlib')
  -- Classes
  local ctx = {me = 1, party = {[2] = true}, pets = {[50] = true}}
  check(M.classify({id = 1}, ctx) == nil, 'self: no dot')
  check(M.classify({id = 2, valid_target = true}, ctx) == 'party', 'party member')
  check(M.classify({id = 3, index = 50, is_npc = true, valid_target = true}, ctx) == 'party', 'party pet')
  check(M.classify({id = 4, in_alliance = true, valid_target = true}, ctx) == 'party', 'alliance member')
  check(M.classify({id = 5, is_npc = false, spawn_type = 1, valid_target = true}, ctx) == 'player', 'other player')
  check(M.classify({id = 6, is_npc = true, spawn_type = 2, name = 'Door', valid_target = true}, ctx) == 'npc', 'npc')
  check(M.classify({id = 7, is_npc = true, spawn_type = 16, claim_id = 0, hpp = 100, valid_target = true}, ctx) == 'enemy', 'unclaimed enemy')
  check(M.classify({id = 8, is_npc = true, spawn_type = 16, claim_id = 99, hpp = 50, valid_target = true}, ctx) == 'enemy', 'claimed enemy: the same as any enemy')
  check(M.classify({id = 9, is_npc = true, spawn_type = 16, hpp = 0, status = 3, valid_target = true}, ctx) == nil, 'dead enemy')
  check(M.classify({id = 10, is_npc = true, spawn_type = 2, name = 'Hidden', valid_target = false}, ctx) == nil, 'not targetable')
  local near = {me = 1, x = 10, y = 10, party = {}, pets = {}}
  check(M.classify({id = 11, is_npc = true, spawn_type = 16, hpp = 100, valid_target = false, x = 12, y = 12}, near) == nil,
    'a monster that is not a valid target is a remembered position: not shown')
  check(M.classify({id = 11, is_npc = true, spawn_type = 16, hpp = 100, valid_target = true, x = 90, y = 10}, near) == 'enemy',
    'a valid target is shown at any distance')
  check(M.classify({id = 12, is_npc = false, spawn_type = 1, valid_target = false}, ctx) == nil, 'a player that is not a valid target is a remembered position: not shown')
  check(M.classify({id = 12, is_npc = false, spawn_type = 1, valid_target = true}, ctx) == 'player', 'a player that is a valid target is shown')
  -- Options
  local opt = M.parse_options({on = '1', style = 'B', size = '9999', opacity = '75'})
  check(opt and opt.on and opt.style == 'B' and opt.size == M.MAX_SIZE and opt.opacity == 75, 'options clamped')
  check(M.parse_options({style = 'C'}) == nil, 'unknown style refused')
  opt = M.parse_options({})
  check(opt.on == false and opt.style == 'A' and opt.size == M.DEFAULT_SIZE, 'defaults')
  -- Slide
  local s = {from = 0, to = 1, at = 10}
  check(M.slide_at(s, 10) == 0 and M.slide_at(s, 10 + M.SLIDE_TIME) == 1, 'slide ends')
  local mid = M.slide_at(s, 10 + M.SLIDE_TIME / 2)
  check(mid > 0.45 and mid < 0.55, 'slide midway')
  check(M.slide_at({to = 0}, 3) == 0, 'no slide: resting value')
  -- Buttons sit on the frame: their circle (13 of 32 texture px) clears
  -- the map window.
  for name, st in pairs(M.STYLES) do
    for _, b in ipairs(M.BUTTONS) do
      local bc = st.buttons[b]
      if bc then
        local r = math.sqrt((bc[1] - M.CX) ^ 2 + (bc[2] - M.CY) ^ 2)
        check(r - M.BUTTON * 13 / 32 >= M.RW, 'style ' .. name .. ' button ' .. b .. ' clear of the map')
      end
    end
  end
  check(M.STYLES.A.buttons.opacity and M.STYLES.B.buttons.opacity, 'opacity button on both styles')
  check(M.STYLES.A.buttons.reset == nil and M.STYLES.B.buttons.reset == nil, 'no reset button on either style')
  local ok_arc = true
  for _, b in ipairs({'npcs', 'players', 'monsters'}) do
    local q = M.STYLES.A.buttons[b]
    if not (q[1] > M.CX + 90 and q[2] <= M.CY and math.abs(math.sqrt((q[1] - M.CX) ^ 2 + (q[2] - M.CY) ^ 2) - 124) < 0.2) then ok_arc = false end
  end
  check(ok_arc, 'A show / hide buttons down the upper-right side, on the bezel band')
  check(M.DEFAULT_SIZE >= M.MIN_SIZE and M.DEFAULT_SIZE <= M.MAX_SIZE, 'default size in range')
  -- Defaults reproduce the reference map: a 200 px circle at 1.93 screen
  -- px per map px with 4.5 px dots.
  local circle = 2 * M.RW * M.DEFAULT_SIZE / M.UNITS
  check(math.abs(circle - 200) < 1.5, 'default map window ~200 px (' .. circle .. ')')
  check(math.abs(circle / M.ZOOMS[M.DEFAULT_ZOOM] - 1.93) < 0.02, 'default scale 1.93 screen px per map px')
  local dot = 2 * (M.DOT_R + M.DOT_INK_W / 2) * M.DEFAULT_SIZE / M.UNITS
  check(dot > 4 and dot < 5, 'default dot ' .. dot .. ' px across')
  -- Opacity slider mapping.
  check(M.slider_pct(0) == M.OPACITY_MIN and M.slider_pct(1) == 100 and M.slider_pct(-3) == M.OPACITY_MIN
    and M.slider_pct(7) == 100, 'slider maps and clamps')
  check(M.slider_frac(100) == 1 and M.slider_frac(M.OPACITY_MIN) == 0 and M.slider_frac(10) == 0, 'slider position')
  M._scene_tests(check)
  print(string.format('minimap.lua self-test: %d passed, %d failed', pass, fail))
  return fail == 0
end

M.self_test = self_test

-- Run the self-tests when executed directly by a plain Lua interpreter.
-- Inside Windower (dofile from elixir.lua) this never runs.
local function run_as_script()
  if rawget(_G, 'windower') then return false end
  local a = rawget(_G, 'arg')
  return type(a) == 'table' and type(a[0]) == 'string' and string.find(a[0], 'minimap%.lua$') ~= nil
end

if run_as_script() then
  os.exit(self_test() and 0 or 1)
end

return M
