--[[
Strategist: a stratagem counter for Scholar (main or support job).

A left pill of charge segments, a book in the colour of the active Arts and a
bar that fills as the next charge comes back, with the time above the book.
Under Tabula Rasa the counter smokes and its lit parts pulse. Drag it to move
it; the place is kept per character in data/char_<name>.xml.

In game: //strategist (or //strat) on | off | reset | help
]]

_addon.name = 'Strategist'
_addon.author = 'Rob Shelnutt'
_addon.version = '1.0.0'
_addon.commands = {'strategist', 'strat'}

local config = require('config')
local texts = require('texts')
local StratBox = dofile(windower.addon_path .. 'lib/stratbox.lua')

local function say(text)
  windower.add_to_chat(207, windower.to_shift_jis('Strategist: ' .. tostring(text)))
end

-- Each character keeps its own file: every client writes its file whole, so
-- a shared one would put back the other characters' old values.
local sets = {}
local function settings()
  local p = windower.ffxi.get_player()
  local name = p and p.name and windower.from_shift_jis(p.name) or nil
  if not name or name == '' then return nil end
  local key = string.lower(name):gsub('[^%w_%-]', '_')
  if not sets[key] then sets[key] = config.load('data/char_' .. key .. '.xml', {on = true}) end
  return sets[key]
end

local function is_on(s)
  return s ~= nil and (s.on == true or s.on == 'true')
end

local box = StratBox.new({
  prim = windower.prim,
  texts = texts,
  assets = windower.addon_path .. 'assets/',
  source = function()
    local info = windower.ffxi.get_info()
    if type(info) ~= 'table' or not info.logged_in then return nil end
    if not is_on(settings()) then return nil end
    return StratBox.view(windower.ffxi.get_player(), windower.ffxi.get_ability_recasts())
  end,
  get_pos = function()
    local s = settings()
    if not s then return nil end
    return s.x, s.y
  end,
  save_pos = function(x, y)
    local s = settings()
    if not s then return end
    s.x, s.y = x, y
    config.save(s, 'all')
  end,
  screen = function()
    local ws = windower.get_windower_settings()
    if type(ws) ~= 'table' then return nil end
    return ws.ui_x_res, ws.ui_y_res
  end,
})

windower.register_event('prerender', function()
  if not pcall(box.frame, box) then pcall(box.hide, box) end
end)

windower.register_event('mouse', function(kind, x, y, delta, blocked)
  if blocked then return end
  local ok, used = pcall(box.mouse, box, kind, x, y)
  if ok and used then return true end
end)

windower.register_event('logout', function() pcall(box.hide, box) end)
windower.register_event('unload', function() pcall(box.destroy, box) end)

windower.register_event('addon command', function(cmd)
  cmd = type(cmd) == 'string' and cmd:lower() or 'help'
  local s = settings()
  if cmd == 'on' or cmd == 'off' then
    if not s then return say('log in first') end
    s.on = cmd == 'on'
    config.save(s, 'all')
    say(cmd == 'on' and 'on (shown while Scholar is your main or support job)' or 'off')
  elseif cmd == 'reset' then
    if not s then return say('log in first') end
    box:reset_pos()
    say('back at its default place')
  else
    say('//strategist (or //strat) on | off | reset (drag the counter to move it)')
  end
end)
