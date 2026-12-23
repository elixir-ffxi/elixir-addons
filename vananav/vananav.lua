--[[
VanaNav: a round, north-up minimap of the zone around you.

Party members, players, NPCs and monsters are dots; your target is marked;
a zone timer runs under it. The map pictures are read from the game's own
files. Drag it to move it, scroll over it to zoom, and use its buttons for
what it shows. What you set is kept per character in data/char_<name>.xml.

The pictures are drawn by bin/vananav-<version>.dll on its own thread
(it only computes pictures and writes them under data/minimap/). Without
that file nothing is shown. It never writes game memory.

In game: //vananav on | off | style a | style b | size <px> | reset | status | help
]]

_addon.name = 'VanaNav'
_addon.author = 'Rob Shelnutt'
_addon.version = '1.0.0'
_addon.commands = {'vananav', 'vnav'}

local config = require('config')
local texts = require('texts')
local socket = require('socket')
local Minimap = dofile(windower.addon_path .. 'lib/minimap.lua')

local now = socket.gettime

local function say(text)
  text = tostring(text)
  if text:sub(1, 7) ~= 'VanaNav' then text = 'VanaNav: ' .. text end
  windower.add_to_chat(207, windower.to_shift_jis(text))
end

-- Each character keeps its own file: every client writes its file whole, so
-- a shared one would put back the other characters' old values.
local char = nil
local sets = {}
local no_char = {}
local function refresh_char()
  local p = windower.ffxi.get_player()
  local name = p and p.name and windower.from_shift_jis(p.name) or nil
  if name and name ~= '' then char = name end
end
local function settings()
  if not char then return no_char end
  local key = string.lower(char):gsub('[^%w_%-]', '_')
  if not sets[key] then sets[key] = config.load('data/char_' .. key .. '.xml', {on = true}) end
  return sets[key]
end
local function save()
  if char then config.save(settings(), 'all') end
end

local function ensure_dir(path)
  if windower.dir_exists and not windower.dir_exists(path) then pcall(windower.create_dir, path) end
end
ensure_dir(windower.addon_path .. 'data/')
ensure_dir(windower.addon_path .. 'data/minimap/')

local native, native_err = Minimap.load_native(windower.addon_path .. 'bin/',
  type(package) == 'table' and package.loadlib or nil, windower.file_exists)

local function screen()
  local ws = windower.get_windower_settings()
  if type(ws) ~= 'table' then return nil end
  return ws.ui_x_res, ws.ui_y_res
end

local minimap = Minimap.new({
  prim = windower.prim,
  texts = texts,
  ffxi = windower.ffxi,
  assets = windower.addon_path .. 'assets/',
  ffxi_path = windower.ffxi_path,
  views = windower.addon_path .. 'data/minimap/',
  native = native,
  native_err = native_err,
  notice = say,
  now = now,
  clock = os.time,
  settings = settings,
  save = save,
  char = function() return char end,
  screen = screen,
})
-- The map pictures come from the game's own files: start finding them now.
pcall(minimap._start_maps, minimap)

windower.register_event('load', function()
  refresh_char()
  if not native then say('the renderer is missing, nothing is shown: ' .. tostring(native_err)) end
end)

windower.register_event('login', function()
  refresh_char()
  minimap:reset_timer()   -- a login starts the zone timer again
end)

windower.register_event('logout', function()
  pcall(minimap.hide, minimap)
  char = nil
end)

windower.register_event('zone change', function()
  minimap:reset_timer()
  refresh_char()
end)

windower.register_event('unload', function() pcall(minimap.destroy, minimap) end)

-- /map opens the game's own map: the minimap hides while it is open.
windower.register_event('outgoing text', function(original)
  local cmd = type(original) == 'string' and original:lower():match('^%s*/(%a+)') or nil
  if cmd == 'map' then minimap:map_command(now()) end
end)

windower.register_event('mouse', function(kind, x, y, delta, blocked)
  if blocked then return end
  local ok, used = pcall(minimap.mouse, minimap, kind, x, y, delta)
  if ok and used then return true end
end)

-- Entity positions are read after the game has drawn the frame, when they
-- hold the positions the game shows.
minimap.post_sampling = true
windower.register_event('postrender', function()
  pcall(minimap.sample, minimap, now())
end)

local next_char = 0
windower.register_event('prerender', function()
  local t = now()
  if t >= next_char then
    next_char = t + 0.5
    pcall(refresh_char)
  end
  if not pcall(minimap.frame, minimap, t) then pcall(minimap.hide, minimap) end
end)

local HELP = '//vananav on | off | style a | style b | size <' .. Minimap.MIN_SIZE .. '-' .. Minimap.MAX_SIZE
  .. '> | reset | status (drag to move, scroll to zoom)'

windower.register_event('addon command', function(cmd, arg)
  cmd = type(cmd) == 'string' and cmd:lower() or 'help'
  if cmd == 'help' then return say(HELP) end
  refresh_char()
  if not char then return say('log in first') end
  local s = settings()
  if cmd == 'on' or cmd == 'off' then
    s.on = cmd == 'on'
    save()
    say(cmd)
  elseif cmd == 'style' then
    local style = type(arg) == 'string' and arg:upper() or ''
    if style ~= 'A' and style ~= 'B' then return say('style a or style b') end
    s.style = style
    save()
    say('style ' .. style)
  elseif cmd == 'size' then
    local size = tonumber(arg)
    if not size then return say('size <' .. Minimap.MIN_SIZE .. '-' .. Minimap.MAX_SIZE .. '> in pixels') end
    s.size = Minimap.clamp(size, Minimap.MIN_SIZE, Minimap.MAX_SIZE, Minimap.DEFAULT_SIZE)
    save()
    say('size ' .. s.size .. ' px')
  elseif cmd == 'reset' then
    local sw = screen()
    minimap:_set('x', (type(sw) == 'number' and sw or 1920) - minimap:_opts().size - Minimap.DEFAULT_RIGHT)
    minimap:_set('y', Minimap.DEFAULT_TOP)
    if minimap.shown and minimap.o then minimap:_layout(minimap.o, now()) end
    say('back at its default place')
  elseif cmd == 'status' then
    if native and not minimap:_opts().on then return say('off (//vananav on)') end
    say(minimap:status_line())
  else
    say(HELP)
  end
end)
