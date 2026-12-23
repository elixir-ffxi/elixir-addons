--[[
Stratagem counter (add-on v0.6.120): shown while this character's main or
support job is Scholar and the app's Add-ons "Strategist" switch is
on (t=addon name=strat on=1; on until the app says otherwise).

  (charges)(book)(recharge)

  left pill    one segment per stratagem charge the character can hold (1-5);
               the ones it has now are lit, nearest the book last to go
  book         an open book on a disc in the colour of the active Arts:
               white on blue-violet for Light Arts / Addendum: White, violet for Dark Arts /
               Addendum: Black, grey with neither
  right pill   a bar that fills while the next charge comes back, and the
               time left to it ("23s", "1:20"); "Full" with every charge held

Charges (M.tier, M.count): the Scholar level gives how many charges are held
and how long one takes to come back; the stratagems' shared recast
(windower.ffxi.get_ability_recasts()[231]) is the time until all are back.

  level 10: 1 charge, 240 s    30: 2, 120 s    50: 3, 80 s    70: 4, 60 s
  level 90: 5, 48 s            550 job points spent (main job): 5, 33 s

Drawing (Windower 4): windower.prim images from assets/strat_*.png, made by
tools/addon_assets/stratbox/build.py (keep M.PARTS and the positions below in
step with it and with strat.html), and one Windower texts object for the
time. Every image is drawn at its own size; only the bar's middle piece is
stretched. New images stay transparent for REVEAL_FRAMES frames while their
textures load.

Drag it with the left mouse button; the position (top-left of the left
pill's box) is saved per character (data/char_<name>.xml, strat x, y).

Reads only; never sends anything to the game.
]]

local M = {}

local Box = {}
Box.__index = Box

M.W, M.H = 240, 48          -- the counter, without its shadow
M.DEFAULT_X, M.DEFAULT_Y = 600, 200
M.REVEAL_FRAMES = 4
M.FADE = 0.2               -- seconds for a charge's segment to fade in or out
M.RECAST = 231              -- the stratagems' shared recast id
M.LIGHT = {[358] = true, [401] = true}   -- Light Arts, Addendum: White
M.DARK = {[359] = true, [402] = true}    -- Dark Arts, Addendum: Black
M.JP_GIFT = 550
M.TABULA = 377              -- Tabula Rasa: stratagems cost no charge while it lasts
-- Tabula Rasa's look: a smoke aura behind the whole counter, AURA_N looping
-- frames (AURA_W by AURA_H in an AURA_CW by AURA_CH canvas, centred on the
-- book) shown one at a time over AURA_LOOP seconds and tinted per Arts, and a glow
-- on the lit segments that pulses every PULSE seconds.
M.AURA_N, M.AURA_LOOP, M.AURA_FADE, M.PULSE = 48, 2.4, 0.5, 1.2
M.AURA_W, M.AURA_H, M.AURA_CW, M.AURA_CH = 256, 128, 256, 128
M.AURA_TINT = {light = {170, 225, 255}, dark = {170, 110, 255}, none = {200, 208, 226}}
M.HOT_PAD = 12              -- the margin round a pulsing segment's image (build.py)
M.TEXT_RGB = {247, 248, 250}
M.FULL_RGB = M.TEXT_RGB
M.INFINITY = '\226\136\158' -- the infinity sign (UTF-8), shown for the time under Tabula Rasa
-- The time's font size, and the infinity sign's: it is a low, small glyph, so it
-- is drawn larger and INFINITY_DY higher to weigh the same as the time.
M.TEXT_SIZE, M.INFINITY_SIZE, M.INFINITY_DY = 11, 16, -9
-- The time's drop shadow: black copies under it, this far right and down.
-- Each has its own opacity and an outline `spread` thick; the wide faint ones
-- under the narrow one make a soft edge. Widest first.
M.SHADOW_DX, M.SHADOW_DY = 1, 1
M.SHADOW = {{alpha = 28, spread = 3}, {alpha = 40, spread = 2}, {alpha = 55, spread = 1}, {alpha = 200, spread = 0}}

-- From build.py: the picture's size, its canvas, and the margin round it.
M.PARTS = {
  frame = {w = 272, h = 80, cw = 512, ch = 128, pad = 16},
  book = {w = 52, h = 52, cw = 64, ch = 64, pad = 2},
  seg = {
    {w = 94, h = 22, cw = 128, ch = 32, pad = 6},
    {w = 51, h = 22, cw = 64, ch = 32, pad = 6},
    {w = 37, h = 22, cw = 64, ch = 32, pad = 6},
    {w = 30, h = 22, cw = 32, ch = 32, pad = 6},
    {w = 26, h = 22, cw = 32, ch = 32, pad = 6},
  },
  hot = {
    {w = 106, h = 34, cw = 128, ch = 64, pad = 12},
    {w = 63, h = 34, cw = 64, ch = 64, pad = 12},
    {w = 49, h = 34, cw = 64, ch = 64, pad = 12},
    {w = 42, h = 34, cw = 64, ch = 64, pad = 12},
    {w = 38, h = 34, cw = 64, ch = 64, pad = 12},
  },
}
-- Positions inside the counter (strat.html). The book's ring is centred on
-- the pills, which run in under it. The book image is the size of the ring:
-- for Light Arts it paints the ring white, otherwise it leaves it showing.
M.BOOK_X, M.BOOK_Y = 96, 0
M.SEG_X, M.SEG_Y, M.SEG_GAP = 10, 19, 3
-- The bar's images carry its glow: GLOW pixels round the bar on every side.
-- Each end image holds CAP pixels of bar; the middle strip stretches between.
M.BAR_X, M.BAR_Y, M.BAR_W, M.BAR_H, M.CAP, M.GLOW = 148, 20, 80, 8, 6, 6
M.BAR_END_W, M.BAR_TEX_H, M.BAR_MID_W = 16, 32, 4
-- The bar's pulsing glow, cut the same way with HOT_PAD round it.
M.HBAR_END_W, M.HBAR_TEX_H = 32, 32
-- The time sits above the book, centred on it: TEXT_CX is the centre line.
M.TEXT_CX, M.TEXT_Y, M.TEXT_CHAR_W = 120, -26, 8

-- Charges held and seconds per charge for a Scholar level and the job
-- points spent on Scholar (0 for a support job). -> max, per (0, 0 below 10)
function M.tier(level, jp)
  level = tonumber(level) or 0
  if level < 10 then return 0, 0 end
  if level >= 90 then
    if (tonumber(jp) or 0) >= M.JP_GIFT then return 5, 33 end
    return 5, 48
  end
  if level >= 70 then return 4, 60 end
  if level >= 50 then return 3, 80 end
  if level >= 30 then return 2, 120 end
  return 1, 240
end

-- Charges in hand and the seconds until the next one. -> have, next (0 when full)
function M.count(max, per, recast)
  recast = tonumber(recast) or 0
  if max <= 0 or per <= 0 then return 0, 0 end
  if recast <= 0 then return max, 0 end
  local used = math.min(max, math.ceil(recast / per))
  local left = recast % per
  if left == 0 then left = per end
  return max - used, left
end

-- Whether Tabula Rasa is among the character's buff ids.
function M.tabula(buffs)
  if type(buffs) ~= 'table' then return false end
  for _, b in pairs(buffs) do
    if b == M.TABULA then return true end
  end
  return false
end

-- 'light' | 'dark' | 'none' from the character's buff ids.
function M.arts(buffs)
  if type(buffs) ~= 'table' then return 'none' end
  for _, b in pairs(buffs) do
    if M.LIGHT[b] then return 'light' end
    if M.DARK[b] then return 'dark' end
  end
  return 'none'
end

-- What to show for a player record and its ability recasts, or nil when the
-- character is not a Scholar. -> {max, have, next, per, arts, tabula}
function M.view(player, recasts)
  if type(player) ~= 'table' then return nil end
  local level, jp
  if player.main_job == 'SCH' then
    level = player.main_job_level
    local jpt = type(player.job_points) == 'table' and player.job_points.sch
    jp = type(jpt) == 'table' and jpt.jp_spent or 0
  elseif player.sub_job == 'SCH' then
    level, jp = player.sub_job_level, 0
  else
    return nil
  end
  local max, per = M.tier(level, jp)
  if max == 0 then return nil end
  local have, next_in = M.count(max, per, type(recasts) == 'table' and recasts[M.RECAST] or 0)
  return {max = max, have = have, next = next_in, per = per, arts = M.arts(player.buffs), tabula = M.tabula(player.buffs)}
end

-- "23s" under a minute, "1:20" from a minute, "Full" at 0.
function M.time_text(s)
  if s <= 0 then return 'Full' end
  s = math.ceil(s)
  if s < 60 then return s .. 's' end
  return string.format('%d:%02d', math.floor(s / 60), s % 60)
end

-- The time's left edge for a text of this many characters, drawn `width`
-- pixels wide (nil or 0 until Windower has measured it: then an estimate).
function M.text_x(chars, width)
  if not width or width <= 0 then width = chars * M.TEXT_CHAR_W end
  return M.TEXT_CX - math.floor(width / 2 + 0.5)
end

-- A lit segment's next opacity (0-255): `cur` moved toward lit or unlit by
-- `dt` seconds of a FADE-long fade. cur nil: straight to the end value.
function M.fade(cur, lit, dt)
  local to = lit and 255 or 0
  if not cur then return to end
  local step = 255 * math.max(0, dt or 0) / M.FADE
  if cur < to then return math.min(to, cur + step) end
  return math.max(to, cur - step)
end

-- The aura's frame (1..AURA_N) at `t` seconds. One frame is shown at a time:
-- two part-clear frames blended over each other dim between frames.
function M.aura_frame(t)
  return math.floor((t % M.AURA_LOOP) / M.AURA_LOOP * M.AURA_N) % M.AURA_N + 1
end

-- The pulsing glow's strength (0..1) at `t` seconds.
function M.pulse(t)
  return 0.5 - 0.5 * math.cos(2 * math.pi * t / M.PULSE)
end

-- The bar's width in pixels for the part of a charge that is back (0..1):
-- 0 hides it.
function M.bar_width(part)
  part = math.max(0, math.min(1, part))
  return math.floor(M.BAR_W * part + 0.5)
end

-- Drawn in this order. aura1-N are the Tabula Rasa smoke, behind everything.
-- off1-5 are the unlit segments, always there; seg1-5 are the lit ones on
-- top, faded in and out by their opacity; hot1-5 are their pulsing glow.
local NAMES = {}
for i = 1, M.AURA_N do NAMES[#NAMES + 1] = 'aura' .. i end
for _, n in ipairs({'frame', 'book', 'off1', 'off2', 'off3', 'off4', 'off5', 'seg1', 'seg2', 'seg3', 'seg4', 'seg5',
  'hot1', 'hot2', 'hot3', 'hot4', 'hot5', 'bar_l', 'bar_m', 'bar_r', 'hbar_l', 'hbar_m', 'hbar_r'}) do NAMES[#NAMES + 1] = n end
local function pname(n) return 'elixir_strat_' .. n end

-- o: prim (windower.prim), texts (the texts lib), assets (folder path with a
--    trailing slash), source() -> nil | M.view()'s table,
--    [get_pos() -> x, y], [save_pos(x, y)], [screen() -> width, height], [debug]
function M.new(o)
  return setmetatable({
    prim = o.prim,
    texts = o.texts,
    assets = o.assets,
    source = o.source,
    get_pos = o.get_pos or function() return nil end,
    save_pos = o.save_pos or function() end,
    screen = o.screen or function() return nil end,
    debug = o.debug or function() end,
    clock = o.clock or os.clock,
    made = false,
    shown = false,
    x = nil, y = nil,
    tex = {},         -- prim -> the texture it has
    vis = {},         -- prim -> shown
    hold = {},        -- prim -> frames left before it may be opaque
    alpha = {},       -- prim -> the opacity it should have (0-255)
    tint = {},        -- prim -> {r, g, b}, white when absent
    col = {},         -- prim -> the colour it was last given
    aura = 0,         -- the aura's strength (0-255), faded in and out
    fade_max = nil, last = nil,
    text = nil, text_value = nil, text_rgb = nil,
    drag = nil,
  }, Box)
end

function Box:_make()
  if self.made then return end
  local p = self.prim
  for _, n in ipairs(NAMES) do
    pcall(p.delete, pname(n))
    p.create(pname(n))
    p.set_fit_to_texture(pname(n), false)
    p.set_color(pname(n), 0, 255, 255, 255)
    p.set_visibility(pname(n), false)
  end
  local function face(r, g, b, a, stroke, stroke_a)
    return {
      pos = {x = 0, y = 0},
      bg = {visible = false, alpha = 0, red = 0, green = 0, blue = 0},
      flags = {draggable = false, bold = false, italic = false, right = false, bottom = false},
      padding = 0,
      text = {
        font = 'Segoe UI', fonts = {'Segoe UI', 'Arial'}, size = M.TEXT_SIZE,
        alpha = a, red = r, green = g, blue = b,
        stroke = {width = stroke, alpha = stroke_a, red = 0, green = 0, blue = 0},
      },
    }
  end
  -- the shadow is made first, so it is drawn under the time
  self.shadow = {}
  for i, l in ipairs(M.SHADOW) do
    self.shadow[i] = self.texts.new('', face(0, 0, 0, l.alpha, l.spread, l.alpha))
    self.shadow[i]:hide()
  end
  self.text = self.texts.new('', face(M.TEXT_RGB[1], M.TEXT_RGB[2], M.TEXT_RGB[3], 255, 1, 48))
  self.text:hide()
  self.made = true
end

-- A prim's texture and size; it is held transparent while a new texture loads.
function Box:_texture(n, file, w, h)
  if self.tex[n] == file then return end
  self.tex[n] = file
  self.prim.set_texture(pname(n), self.assets .. file)
  self.prim.set_size(pname(n), w, h)
  self.prim.set_color(pname(n), 0, 255, 255, 255)
  self.col[n] = nil
  self.hold[n] = M.REVEAL_FRAMES
end

function Box:_show(n, on)
  if self.vis[n] == on then return end
  self.vis[n] = on
  self.prim.set_visibility(pname(n), on)
end

function Box:_place_from_settings()
  local x, y = self.get_pos()
  x, y = tonumber(x) or M.DEFAULT_X, tonumber(y) or M.DEFAULT_Y
  local sw, sh = self.screen()
  if type(sw) == 'number' and type(sh) == 'number' then
    x = math.max(0, math.min(x, sw - M.W))
    y = math.max(0, math.min(y, sh - M.H))
  end
  self.x, self.y = math.floor(x + 0.5), math.floor(y + 0.5)
end

function Box:_draw(v)
  local p, x, y = self.prim, self.x, self.y
  local arts = (v.arts == 'light' or v.arts == 'dark') and v.arts or 'none'
  local P = M.PARTS
  self:_texture('frame', 'strat_frame.png', P.frame.cw, P.frame.ch)
  p.set_position(pname('frame'), x - P.frame.pad, y - P.frame.pad)
  self:_show('frame', true)
  self:_texture('book', 'strat_book_' .. arts .. '.png', P.book.cw, P.book.ch)
  p.set_position(pname('book'), x + M.BOOK_X - P.book.pad, y + M.BOOK_Y - P.book.pad)
  self:_show('book', true)
  local max = math.max(1, math.min(5, v.max))
  local s = P.seg[max]
  local step = s.w - 2 * s.pad + M.SEG_GAP
  -- no fade when the counter appears or the number of segments changes
  local now = self.clock()
  local dt = self.last and (now - self.last) or 0
  self.last = now
  local snap = self.fade_max ~= max
  self.fade_max = max
  for i = 1, 5 do
    local n, o = 'seg' .. i, 'off' .. i
    if i <= max then
      local sx, sy = x + M.SEG_X + (i - 1) * step - s.pad, y + M.SEG_Y - s.pad
      self:_texture(o, 'strat_seg_' .. max .. '_off.png', s.cw, s.ch)
      self:_texture(n, 'strat_seg_' .. max .. '_' .. arts .. '.png', s.cw, s.ch)
      p.set_position(pname(o), sx, sy)
      p.set_position(pname(n), sx, sy)
      self.alpha[n] = M.fade(not snap and self.alpha[n] or nil, i > max - v.have, dt)
      self:_show(o, true)
      self:_show(n, true)
    else
      self.alpha[n] = nil
      self:_show(o, false)
      self:_show(n, false)
    end
  end
  -- Tabula Rasa: the aura and the pulsing glow come in and go out together
  local tint = M.AURA_TINT[arts]
  self.aura = snap and (v.tabula and 255 or 0) or M.fade(self.aura, v.tabula, dt * M.FADE / M.AURA_FADE)
  local on = self.aura > 0
  local fa = M.aura_frame(now)
  for i = 1, M.AURA_N do
    local n = 'aura' .. i
    if on then
      self:_texture(n, string.format('strat_aura_%02d.png', i - 1), M.AURA_CW, M.AURA_CH)
      p.set_position(pname(n), x + M.BOOK_X + 24 - M.AURA_W / 2, y + M.BOOK_Y + 24 - M.AURA_H / 2)
      self.alpha[n] = i == fa and self.aura or 0
      self.tint[n] = tint
    else
      self.alpha[n] = nil
    end
    self:_show(n, on)
  end
  local h = P.hot[max]
  local glow = M.pulse(now) * self.aura / 255
  for i = 1, 5 do
    local n = 'hot' .. i
    local show = on and i <= max
    if show then
      self:_texture(n, 'strat_hot_' .. max .. '_' .. arts .. '.png', h.cw, h.ch)
      p.set_position(pname(n), x + M.SEG_X + (i - 1) * step - h.pad, y + M.SEG_Y - h.pad)
      self.alpha[n] = glow * (self.alpha['seg' .. i] or 0)
    else
      self.alpha[n] = nil
    end
    self:_show(n, show)
  end
  local part = v.next > 0 and v.per > 0 and (1 - v.next / v.per) or (v.next <= 0 and 1 or 0)
  local w = M.bar_width(part)
  if w > 0 then
    local bx, by = x + M.BAR_X, y + M.BAR_Y
    self:_texture('bar_l', 'strat_bar_' .. arts .. '_l.png', M.BAR_END_W, M.BAR_TEX_H)
    self:_texture('bar_m', 'strat_bar_' .. arts .. '_m.png', M.BAR_MID_W, M.BAR_TEX_H)
    self:_texture('bar_r', 'strat_bar_' .. arts .. '_r.png', M.BAR_END_W, M.BAR_TEX_H)
    -- narrower than its two round ends: the ends are squeezed to fit
    local f = math.min(1, w / (2 * M.CAP))
    p.set_size(pname('bar_l'), M.BAR_END_W * f, M.BAR_TEX_H)
    p.set_size(pname('bar_r'), M.BAR_END_W * f, M.BAR_TEX_H)
    p.set_position(pname('bar_l'), bx - M.GLOW * f, by - M.GLOW)
    p.set_position(pname('bar_m'), bx + M.CAP, by - M.GLOW)
    p.set_size(pname('bar_m'), math.max(0, w - 2 * M.CAP), M.BAR_TEX_H)
    p.set_position(pname('bar_r'), bx + w - M.CAP * f, by - M.GLOW)
    self:_show('bar_l', true)
    self:_show('bar_m', w > 2 * M.CAP)
    self:_show('bar_r', true)
    -- its pulsing glow, over it
    if on then
      self:_texture('hbar_l', 'strat_hbar_' .. arts .. '_l.png', M.HBAR_END_W, M.HBAR_TEX_H)
      self:_texture('hbar_m', 'strat_hbar_' .. arts .. '_m.png', M.BAR_MID_W, M.HBAR_TEX_H)
      self:_texture('hbar_r', 'strat_hbar_' .. arts .. '_r.png', M.HBAR_END_W, M.HBAR_TEX_H)
      p.set_size(pname('hbar_l'), M.HBAR_END_W * f, M.HBAR_TEX_H)
      p.set_size(pname('hbar_r'), M.HBAR_END_W * f, M.HBAR_TEX_H)
      p.set_position(pname('hbar_l'), bx - M.HOT_PAD * f, by - M.HOT_PAD)
      p.set_position(pname('hbar_m'), bx + M.CAP, by - M.HOT_PAD)
      p.set_size(pname('hbar_m'), math.max(0, w - 2 * M.CAP), M.HBAR_TEX_H)
      p.set_position(pname('hbar_r'), bx + w - M.CAP * f, by - M.HOT_PAD)
      self.alpha.hbar_l, self.alpha.hbar_m, self.alpha.hbar_r = glow * 255, glow * 255, glow * 255
    else
      self.alpha.hbar_l, self.alpha.hbar_m, self.alpha.hbar_r = nil, nil, nil
    end
    self:_show('hbar_l', on)
    self:_show('hbar_m', on and w > 2 * M.CAP)
    self:_show('hbar_r', on)
  else
    self.alpha.hbar_l, self.alpha.hbar_m, self.alpha.hbar_r = nil, nil, nil
    self:_show('hbar_l', false)
    self:_show('hbar_m', false)
    self:_show('hbar_r', false)
    self:_show('bar_l', false)
    self:_show('bar_m', false)
    self:_show('bar_r', false)
  end
  local txt = v.tabula and M.INFINITY or M.time_text(v.next)
  if txt ~= self.text_value then
    self.text_value = txt
    local size = txt == M.INFINITY and M.INFINITY_SIZE or M.TEXT_SIZE
    for _, t in ipairs(self.shadow) do
      t:size(size)
      t:text(txt)
    end
    self.text:size(size)
    self.text:text(txt)
  end
  local rgb = v.next > 0 and M.TEXT_RGB or M.FULL_RGB
  if rgb ~= self.text_rgb then
    self.text_rgb = rgb
    self.text:color(rgb[1], rgb[2], rgb[3])
  end
  local ok, tw = pcall(self.text.extents, self.text)
  local tx, ty = x + M.text_x(#txt, ok and tw or nil), y + M.TEXT_Y + (txt == M.INFINITY and M.INFINITY_DY or 0)
  for _, t in ipairs(self.shadow) do
    t:pos(tx + M.SHADOW_DX, ty + M.SHADOW_DY)
    t:show()
  end
  self.text:pos(tx, ty)
  self.text:show()
end

function Box:_hide_all()
  if self.made then
    for _, n in ipairs(NAMES) do self:_show(n, false) end
    for _, t in ipairs(self.shadow) do t:hide() end
    self.text:hide()
  end
  self.shown = false
  self.fade_max, self.last = nil, nil
  self.drag = nil
end

-- Every frame from prerender.
function Box:frame()
  local v = self.source()
  if type(v) ~= 'table' then
    if self.shown then self:_hide_all() end
    return
  end
  self:_make()
  if not self.shown then self:_place_from_settings() end
  self.shown = true
  self:_draw(v)
  for n, left in pairs(self.hold) do
    if left <= 1 then
      self.hold[n] = nil
      if not self.alpha[n] then self.prim.set_color(pname(n), 255, 255, 255, 255) end
    else
      self.hold[n] = left - 1
    end
  end
  for n, a in pairs(self.alpha) do
    a = math.floor(a + 0.5)
    local t = self.tint[n]
    local key = t and (a .. ':' .. t[1] .. ':' .. t[2] .. ':' .. t[3]) or a
    if not self.hold[n] and self.col[n] ~= key then
      self.col[n] = key
      if t then self.prim.set_color(pname(n), a, t[1], t[2], t[3])
      else self.prim.set_color(pname(n), a, 255, 255, 255) end
    end
  end
end

function Box:hide() self:_hide_all() end

-- Unload: remove every object.
function Box:destroy()
  self:_hide_all()
  if not self.made then return end
  for _, n in ipairs(NAMES) do pcall(self.prim.delete, pname(n)) end
  for _, t in ipairs(self.shadow) do pcall(t.destroy, t) end
  pcall(self.text.destroy, self.text)
  self.made, self.tex, self.vis, self.hold, self.alpha, self.col, self.tint, self.aura = false, {}, {}, {}, {}, {}, {}, 0
  self.text, self.shadow, self.text_value, self.text_rgb = nil, nil, nil, nil
end

-- Back to the default place (the console's reset).
function Box:reset_pos()
  self.x, self.y = M.DEFAULT_X, M.DEFAULT_Y
  pcall(self.save_pos, self.x, self.y)
end

-- Windower mouse event. -> true to consume the event
function Box:mouse(kind, mx, my)
  if not self.shown then
    self.drag = nil
    return false
  end
  if kind == 0 then
    if not self.drag then return false end
    self.x, self.y = mx - self.drag.dx, my - self.drag.dy
    return true
  elseif kind == 1 then
    if mx >= self.x and mx <= self.x + M.W and my >= self.y and my <= self.y + M.H then
      self.drag = {dx = mx - self.x, dy = my - self.y}
      return true
    end
  elseif kind == 2 then
    if not self.drag then return false end
    self.drag = nil
    local ok, err = pcall(self.save_pos, self.x, self.y)
    if not ok then self.debug('stratagem counter: save failed: ' .. tostring(err)) end
    return true
  end
  return false
end

function Box:status_line()
  local v = self.source()
  if type(v) ~= 'table' then return 'stratagems: not shown' end
  return string.format('stratagems: %d of %d, next %s, %s arts', v.have, v.max, M.time_text(v.next), v.arts)
end

local function self_test()
  local pass, fail = 0, 0
  local function check(cond, what)
    if cond then pass = pass + 1 else fail = fail + 1; print('FAIL ' .. what) end
  end
  local function tier(l, jp) local a, b = M.tier(l, jp); return a .. '/' .. b end
  check(tier(9) == '0/0' and tier(10) == '1/240' and tier(29) == '1/240' and tier(30) == '2/120' and tier(49) == '2/120',
    'levels 10 and 30')
  check(tier(50) == '3/80' and tier(70) == '4/60' and tier(89) == '4/60' and tier(90) == '5/48' and tier(99, 549) == '5/48',
    'levels 50, 70 and 90')
  check(tier(99, 550) == '5/33' and tier(99, 2100) == '5/33' and tier(75, 550) == '4/60', '550 job points: 33 s, at 90 and over only')
  local function count(max, per, r) local a, b = M.count(max, per, r); return a .. '/' .. b end
  check(count(5, 33, 0) == '5/0' and count(5, 33, 1) == '4/1' and count(5, 33, 33) == '4/33' and count(5, 33, 34) == '3/1',
    'charges from the shared recast')
  check(count(5, 33, 165) == '0/33' and count(5, 33, 150) == '0/18' and count(2, 120, 500) == '0/20' and count(0, 0, 10) == '0/0',
    'none left; a recast longer than every charge still gives none')
  check(M.arts({1, 358}) == 'light' and M.arts({401}) == 'light' and M.arts({359}) == 'dark' and M.arts({402, 5}) == 'dark'
    and M.arts({1, 2}) == 'none' and M.arts(nil) == 'none', 'arts from the buffs')
  check(M.time_text(0) == 'Full' and M.time_text(0.2) == '1s' and M.time_text(23) == '23s' and M.time_text(60) == '1:00'
    and M.time_text(239.5) == '4:00', 'time text')
  check(M.bar_width(0) == 0 and M.bar_width(0.01) == 1 and M.bar_width(0.5) == 40 and M.bar_width(1) == M.BAR_W and M.bar_width(2) == M.BAR_W,
    'bar width')
  local v = M.view({main_job = 'SCH', main_job_level = 99, sub_job = 'RDM', job_points = {sch = {jp_spent = 2100}}, buffs = {359}}, {[231] = 40})
  check(v and v.max == 5 and v.have == 3 and v.next == 7 and v.per == 33 and v.arts == 'dark', 'a main job Scholar')
  v = M.view({main_job = 'RDM', main_job_level = 99, sub_job = 'SCH', sub_job_level = 49, job_points = {sch = {jp_spent = 2100}}, buffs = {}}, {})
  check(v and v.max == 2 and v.have == 2 and v.next == 0 and v.per == 120 and v.arts == 'none', 'a support job Scholar: its own level, no job points')
  check(M.view({main_job = 'WAR', sub_job = 'SAM'}, {}) == nil and M.view(nil, {}) == nil
    and M.view({main_job = 'SCH', main_job_level = 5}, {}) == nil, 'not a Scholar, or below level 10: nothing')
  -- drawing with fake Windower objects
  local prims = {}
  local prim = {
    create = function(n) prims[n] = {vis = false, a = 255} end,
    delete = function(n) prims[n] = nil end,
    set_fit_to_texture = function() end,
    set_color = function(n, a) prims[n].a = a end,
    set_visibility = function(n, on) prims[n].vis = on end,
    set_texture = function(n, t) prims[n].tex = t end,
    set_size = function(n, w, h) prims[n].w, prims[n].h = w, h end,
    set_position = function(n, x, y) prims[n].x, prims[n].y = x, y end,
  }
  local text = {txt = '', vis = false}
  function text:text(s) self.txt = s end
  function text:size(n) self.sz = n end
  function text:show() self.vis = true end
  function text:hide() self.vis = false end
  function text:pos(x, y) self.x, self.y = x, y end
  function text:extents() return 40, 12 end
  function text:color(r) self.r = r end
  function text:destroy() self.gone = true end
  local view, saved
  local now = 0
  local b = M.new({prim = prim, texts = {new = function() return text end}, assets = 'a/', source = function() return view end,
    clock = function() return now end, get_pos = function() return 100, 200 end, save_pos = function(x, y) saved = x .. ',' .. y end})
  b:frame()
  check(not b.shown and next(prims) == nil, 'not a Scholar: nothing made')
  view = {max = 5, have = 3, next = 7, per = 33, arts = 'dark'}
  b:frame()
  local function P(n) return prims[pname(n)] end
  check(b.shown and P('frame').vis and P('frame').x == 100 - 16 and P('frame').y == 200 - 16 and P('frame').a == 0, 'shown at the saved place, transparent while loading')
  check(P('book').tex == 'a/strat_book_dark.png' and P('book').x == 100 + M.BOOK_X - 2, 'the book in the Arts colour')
  check(P('off1').tex == 'a/strat_seg_5_off.png' and P('off5').tex == 'a/strat_seg_5_off.png' and P('off5').vis and P('seg1').tex == 'a/strat_seg_5_dark.png'
    and P('seg5').tex == 'a/strat_seg_5_dark.png' and b.alpha.seg2 == 0 and b.alpha.seg3 == 255, 'three of five lit, nearest the book, over five unlit')
  check(P('seg1').x == 100 + 10 - 6 and P('seg2').x == 100 + 10 + 17 - 6 and P('seg5').x == 100 + 10 + 68 - 6 and P('seg1').y == 200 + M.SEG_Y - 6 and P('off2').x == P('seg2').x, 'segments side by side')
  check(P('bar_l').vis and P('bar_m').w == M.bar_width(1 - 7 / 33) - 2 * M.CAP and P('bar_r').x == 100 + M.BAR_X + M.bar_width(1 - 7 / 33) - M.CAP, 'the bar: how much of the next charge is back')
  check(text.txt == '7s' and text.vis and text.x == 100 + M.TEXT_CX - 20 and M.text_x(3) == M.TEXT_CX - 12 and M.text_x(3, 0) == M.TEXT_CX - 12, 'the time to the next charge, centred above the book')
  for _ = 1, M.REVEAL_FRAMES do b:frame() end
  check(P('frame').a == 255 and P('seg3').a == 255 and P('off1').a == 255 and P('seg2').a == 0, 'opaque once loaded; the lit image of an unlit segment stays clear')
  check(M.fade(nil, true, 0) == 255 and M.fade(nil, false, 9) == 0 and M.fade(0, true, M.FADE / 2) == 127.5 and M.fade(255, false, M.FADE / 2) == 127.5
    and M.fade(200, true, 9) == 255 and M.fade(50, false, 9) == 0, 'fade steps')
  view = {max = 5, have = 2, next = 30, per = 33, arts = 'dark'}
  now = now + M.FADE / 2
  b:frame()
  check(P('seg3').a == 128 and P('seg4').a == 255, 'a spent charge fades out')
  now = now + M.FADE
  b:frame()
  check(P('seg3').a == 0, 'and is gone after the fade')
  view = {max = 5, have = 3, next = 7, per = 33, arts = 'dark'}
  now = now + M.FADE / 2
  b:frame()
  check(math.abs(P('seg3').a - 128) <= 1, 'a charge that is back fades in')
  -- Tabula Rasa
  check(M.tabula({358, 377}) and not M.tabula({358}) and not M.tabula(nil), 'Tabula Rasa among the buffs')
  check(M.aura_frame(0) == 1 and M.aura_frame(M.AURA_LOOP - 0.001) == M.AURA_N and M.aura_frame(M.AURA_LOOP) == 1
    and M.aura_frame(2.5 / M.AURA_N * M.AURA_LOOP) == 3, 'aura: one frame at a time, round the loop')
  check(M.pulse(0) == 0 and math.abs(M.pulse(M.PULSE / 2) - 1) < 1e-9, 'the glow pulses')
  check(not P('aura1').vis and not P('hot3').vis, 'no aura or pulsing glow without Tabula Rasa')
  view = {max = 5, have = 5, next = 0, per = 33, arts = 'dark', tabula = true}
  now = 10 * M.AURA_LOOP + M.PULSE / 2
  b:frame()
  now = now + M.AURA_FADE
  for _ = 1, M.REVEAL_FRAMES + 1 do b:frame() end
  local fa = M.aura_frame(now)
  check(b.aura == 255 and P('aura' .. fa).vis and P('aura' .. fa).tex == string.format('a/strat_aura_%02d.png', fa - 1) and P('aura' .. fa).a > 0
    and P('aura' .. fa).x == 100 + M.BOOK_X + 24 - 128 and P('aura' .. fa).y == 200 + M.BOOK_Y + 24 - 64, 'Tabula Rasa: the aura fades in behind the counter')
  now = 10 * M.AURA_LOOP + 2.5 / M.AURA_N * M.AURA_LOOP
  b:frame()
  check(P('aura3').a == 255 and P('aura2').a == 0 and P('aura4').a == 0, 'only the one frame shows')
  check(P('hbar_l').vis and P('hbar_l').tex == 'a/strat_hbar_dark_l.png' and P('hbar_l').x == P('bar_l').x + M.GLOW - M.HOT_PAD and P('hbar_r').x == P('bar_r').x and P('hbar_m').w == P('bar_m').w, 'the bar glows with them')
  check(text.txt == M.INFINITY and text.sz == M.INFINITY_SIZE and text.y == 200 + M.TEXT_Y + M.INFINITY_DY, 'the time reads as the infinity sign, larger and higher')
  check(P('hot5').vis and P('hot5').tex == 'a/strat_hot_5_dark.png' and P('hot5').x == P('seg5').x - 6 and P('hot5').a > 0, 'and the lit segments glow')
  view = {max = 5, have = 5, next = 0, per = 33, arts = 'dark'}
  now = now + M.AURA_FADE
  b:frame()
  b:frame()
  check(b.aura == 0 and not P('aura' .. fa).vis and not P('hot5').vis and not P('hbar_l').vis, 'both go when it ends')
  view = {max = 2, have = 2, next = 0, per = 120, arts = 'light'}
  b:frame()
  check(P('seg1').tex == 'a/strat_seg_2_light.png' and P('seg2').vis and not P('seg3').vis and not P('seg5').vis and not P('off3').vis and b.alpha.seg1 == 255, 'two charges: two wide segments, no fade on a new layout')
  check(text.txt == 'Full' and P('bar_m').w == M.BAR_W - 2 * M.CAP and P('book').tex == 'a/strat_book_light.png' and P('book').a == 0, 'full; a changed image loads transparent')
  view = {max = 1, have = 0, next = 240, per = 240, arts = 'none'}
  b:frame()
  check(not P('bar_l').vis and not P('bar_m').vis and P('off1').tex == 'a/strat_seg_1_off.png' and b.alpha.seg1 == 0 and text.txt == '4:00', 'just used: an empty bar')
  view = {max = 1, have = 0, next = 240 - 240 * 6 / 80, per = 240, arts = 'light'}
  b:frame()
  check(P('bar_l').vis and not P('bar_m').vis and P('bar_l').w == M.BAR_END_W / 2 and P('bar_l').x == 100 + M.BAR_X - M.GLOW / 2 and P('bar_r').x == 100 + M.BAR_X + 6 - M.CAP / 2, 'a bar narrower than its round ends is squeezed, not held wide')
  view = {max = 1, have = 0, next = 240, per = 240, arts = 'none'}
  b:frame()
  check(b:mouse(1, 110, 210) and b:mouse(0, 150, 260) and b.x == 140 and b:mouse(2, 150, 260) and saved == '140,250', 'drag and save')
  check(not b:mouse(1, 10, 10), 'a click elsewhere is not taken')
  check(b:status_line() == 'stratagems: 0 of 1, next 4:00, none arts', 'status line')
  view = nil
  b:frame()
  check(not b.shown and not P('frame').vis and not text.vis, 'hidden again')
  b:destroy()
  check(next(prims) == nil and text.gone, 'destroy removes every object')
  print(string.format('stratbox.lua self-test: %d passed, %d failed', pass, fail))
  return fail == 0
end

M.self_test = self_test

local function run_as_script()
  if rawget(_G, 'windower') then return false end
  local a = rawget(_G, 'arg')
  return type(a) == 'table' and type(a[0]) == 'string' and string.find(a[0], 'stratbox%.lua$') ~= nil
end

if run_as_script() then
  os.exit(self_test() and 0 or 1)
end

return M
