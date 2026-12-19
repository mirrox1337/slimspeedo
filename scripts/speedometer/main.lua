-- Speedometer for ViceMenu (Lua API 2). Written from scratch against ViceHook's documented API.
local cfg = vh.settings({
  {key = "show", label = "Show the speedometer", default = true},
  {key = "key", label = "Open the panel", default = "F7", options = {"F6", "F7", "F8", "J", "K", "Off"}},
  {key = "real", label = "Read the game's own gear and revs", default = true},
  {key = "boost", label = "Animate hard acceleration and braking", default = false},
  {key = "unit", label = "Units", default = "km/h", options = {"km/h", "mph"}},
  {key = "knots", label = "Knots in boats", default = true},
  {key = "pad", label = "Next page on a pad", default = "RB + D-pad down", options = {"RB + D-pad down", "LB + RB", "Both sticks in", "Off"}},
  {key = "warn", label = "Speed warning", default = "Off", options = {"Off", "50", "70", "90", "110", "130", "160", "200"}},
  {key = "raise", label = "Raise", default = "0 %", options = {"0 %", "5 %", "10 %", "15 %", "20 %", "25 %", "30 %", "40 %"}},
  {key = "size", label = "Size", default = "100 %", options = {"80 %", "100 %", "125 %", "150 %"}},
  {key = "look", label = "Colours", default = "Follow the time of day", options = {"Follow the time of day", "Light", "Dark"}},
})

-- The top of the speed row: the first of these the vehicle's top speed fits under.
local DIALS = {40, 80, 120, 160, 200, 240, 320, 400, 800, 1200, 2000}
local RADIUS = {["80 %"] = 98, ["100 %"] = 122, ["125 %"] = 152, ["150 %"] = 184}  -- the sizes, as 122 is 100 %
local HEIGHTS = {720, 768, 800, 900, 1050, 1080, 1200, 1440, 1600, 2160}
local UNITS = {  -- sprints: the speeds timed from a standstill; braking is measured from the first
  ["km/h"] = {name = "km/h", speed = 3.6, sprints = {100, 200}, far = 0.001, far_name = "km", high = 1, high_name = "m"},
  ["mph"] = {name = "mph", speed = 2.236936, sprints = {60, 120}, far = 0.000621371, far_name = "mi", high = 3.28084, high_name = "ft"},
  ["kn"] = {name = "kn", speed = 1.943844, sprints = {30, 60}, far = 0.000539957, far_name = "nmi", high = 1, high_name = "m"},
}
local QUARTER = 402.336  -- metres in a quarter mile
local LIGHT = {name = "light", ink = 0x26282CFF, dim = 0x54544FFF, track = 0x96938CFF, accent = 0x0B6670FF}
local DARK = {name = "dark", ink = 0xF4F3F7FF, dim = 0xBDBAC6FF, track = 0x191722FF, accent = 0x5FE3D6FF}
local RED, AMBER = 0xFF3C30FF, 0xFFBE3CFF
local GRAVITY = 9.81

local clock, clock_at = -1, 0  -- the game's clock stops in the pause menu
local s = {on = {}}            -- everything about the vehicle the player is in

-- The game may lack a native this can do without. An error would turn the whole mod off, so that native is given up.
local missing = {}
local function try(default, name, ...)
  if missing[name] then return default end
  local ok, value = pcall(vh.native, name, ...)
  if ok then return value end
  missing[name] = true
  vh.log("goes on without " .. name .. ": " .. tostring(value))
  return default
end

-- ---- controls -------------------------------------------------------------------------------------------------

local CONTROLS = {
  {"beam", "High beams", function(v, x) try(nil, "VEHICLE::SET_VEHICLE_FULLBEAM", v, x) end},
  -- Whether the two flags are (side, on) or (left, right) is not documented: these two calls end right for both.
  {"hazard", "Hazard lights", function(v, x)
    try(nil, "VEHICLE::SET_VEHICLE_INDICATOR_LIGHTS", v, not x, x)
    try(nil, "VEHICLE::SET_VEHICLE_INDICATOR_LIGHTS", v, x, x)
  end},
  {"windows", "Windows", function(v, x)
    if x then return try(nil, "VEHICLE::ROLL_DOWN_WINDOWS", v) end
    for i = 0, 3 do try(nil, "VEHICLE::ROLL_UP_WINDOW", v, i) end
  end},
}
for _, d in ipairs({{"hood", "Hood", 4}, {"trunk", "Trunk", 5}}) do
  CONTROLS[#CONTROLS + 1] = {d[1], d[2], function(v, x)
    if x then try(nil, "VEHICLE::SET_VEHICLE_DOOR_OPEN", v, d[3], false, false)
    else try(nil, "VEHICLE::SET_VEHICLE_DOOR_SHUT", v, d[3], false) end
  end}
end

local function vehicle()
  return vh.native("PED::GET_VEHICLE_PED_IS_USING", vh.native("PLAYER::PLAYER_PED_ID"), false)
end

-- ---- records, kept per model ----------------------------------------------------------------------------------

local function save()
  if s.dirty then vh.store.set("model:" .. s.model, s.best) end
  s.dirty = false
end

local function enter(v)
  save()
  s = {car = v, on = {}, shown = 0, trip = 0, moving = 0, gx = 0, gy = 0, climb = 0, engine = 1, body = 1, flat = 0,
    fade = 0, last = {}, saved_at = vh.ticks(), slow_at = -1000}
  if not v then return end
  local key = vh.model_key(v)
  s.model = tostring(key)
  -- top in m/s, odo in metres, and the best of each test by its name: seconds, or metres for braking
  s.best = vh.store.get("model:" .. s.model, {top = 0, odo = 0, tests = {}})
  local name = (vh.model_name(key) or "Vehicle"):gsub("_", " ")
  s.name = (name:sub(1, 1):upper() .. name:sub(2)):sub(1, 18)
  s.boat = try(false, "VEHICLE::IS_THIS_MODEL_A_BOAT", try(0, "ENTITY::GET_ENTITY_MODEL", v))
  local limit = try(60, "VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED", v)
  s.limit = limit > 1 and limit < 600 and limit or 60  -- also catches nan
end

local function units() return UNITS[s.boat and cfg.knots and "kn" or cfg.unit] end

local PAGES = 3
local shown_page = vh.store.get("page", 1)
local page = vh.page("Speedometer")
for _, c in ipairs(CONTROLS) do
  page:action(c[2], function()
    local v = vehicle()
    if not v then return vh.notify("You are not in a vehicle") end
    if v ~= s.car then enter(v) end
    s.on[c[1]] = not s.on[c[1]]
    c[3](v, s.on[c[1]])
  end)
end
local function next_page()
  shown_page = shown_page % PAGES + 1
  vh.store.set("page", shown_page)
end
-- The panel: closed, then each page in turn, then closed again.
local open, grow, grow_at = false, 0, 0
local still_at, dim, dim_at = 0, 1, 0  -- the slim bar goes faint while the vehicle stands
local function expand()
  if not open then open, shown_page = true, 1
  elseif shown_page < PAGES then next_page()
  else open = false end
end
page:action("Panel: open, next page, close", expand)
local function read_key()
  if cfg.key == "Off" or not cfg.show then return end
  local ok, pressed = pcall(vh.key_pressed, cfg.key)
  if ok and pressed then expand() end
end
local PADS = {["RB + D-pad down"] = {"rb", "down"}, ["Both sticks in"] = {"ls", "rs"}, ["LB + RB"] = {"lb", "rb"}}
local pad_was = false
local function read_pad()
  local pad, keys = vh.pad(), PADS[cfg.pad]
  local down = pad and keys and pad[keys[1]] and pad[keys[2]] or false
  if down and not pad_was and cfg.show then expand() end
  pad_was = down
end
page:action("Reset the trip", function() s.trip, s.moving = 0, 0 end)
page:action("Forget this vehicle's records", function()
  if not s.car then return vh.notify("You are not in a vehicle") end
  s.best, s.dirty, s.last, s.run, s.brake = {top = 0, odo = 0, tests = {}}, true, {}, nil, nil
  save()
end)
page:info("Set your own key: highlight a row and press Home")

-- ---- measuring ------------------------------------------------------------------------------------------------

local function result(test, label, value, suffix)
  local best = s.best.tests[test]
  s.last[test] = value
  if best and value >= best then return end
  s.best.tests[test], s.dirty = value, true  -- kept quietly: the records page shows it
end

-- The tests run by themselves: timed from a standstill, and the braking distance back to one.
local function test(speed, unit, step)
  if s.unit ~= unit then s.unit, s.run, s.brake = unit, nil, nil end

  if speed < 0.5 then s.run = {from = clock, far = 0, peak = 0, done = {}}
  elseif s.run then
    local run = s.run
    run.far, run.peak = run.far + step, math.max(run.peak, speed)
    local time = (clock - run.from) / 1000
    local function reached(name, label, yes)
      if yes and not run.done[name] then run.done[name] = true result(name, label, time, "s") end
    end
    for _, v in ipairs(unit.sprints) do reached("0-" .. v .. unit.name, "0–" .. v, speed * unit.speed >= v) end
    reached("quarter", "1/4 mile", run.far >= QUARTER)
    if speed < run.peak * 0.85 then s.run = nil end  -- braked: no longer one clean run
  end

  local from = unit.sprints[1] / unit.speed
  if speed >= from then s.brake = {far = 0, low = speed}
  elseif s.brake then
    local brake = s.brake
    brake.far, brake.low = brake.far + step, math.min(brake.low, speed)
    if speed > brake.low + 1 then s.brake = nil  -- sped up again
    elseif speed < 0.5 then
      s.brake = nil
      -- Shorter than at 2 g is a crash, not braking.
      if brake.far > from * from / (4 * GRAVITY) then result("brake" .. unit.name, "braking", brake.far, "m") end
    end
  end
end

-- The game gives scripts no gear, so this is worked out from the speed and the vehicle's own top speed:
-- shortcut: an estimate, not the gearbox; replace it if ViceHook ever offers the real gear.
-- Slow vehicles get fewer gears. Gear i of n ends at shift_at(i, n) of the top speed: short low gears, long high ones.
local function gears_for(limit) return limit < 35 and 4 or limit < 50 and 5 or 6 end
local function shift_at(i, n) return (i / n) ^ 1.25 end
local DOWN = 0.88  -- it shifts down a little below where it shifted up, so it does not flicker at the edge
-- With the pedal known it behaves as an automatic does: a light foot shifts up early, a floored one holds the gear.
local function early(pedal) return 0.7 + 0.3 * (pedal or 1) end
local function gear_of(speed, limit, reverse, was, pedal)
  if speed < 0.5 then return "N" elseif reverse then return "R" end
  local n, part = gears_for(limit), speed / limit / early(pedal)
  local g = math.min(n, tonumber(was) or 1)
  while g < n and part >= shift_at(g, n) do g = g + 1 end
  while g > 1 and part < shift_at(g - 1, n) * DOWN do g = g - 1 end
  return tostring(g)
end
-- How far through its gear the vehicle is, 0 to 1: the same estimate, read as engine revs.
local function revs_of(speed, limit, now_gear, pedal)
  local n, g = gears_for(limit), tonumber(now_gear)
  if now_gear == "N" then return pedal or 0 end  -- standing still, the pedal revs the engine
  if not g then return math.min(1, speed / (0.15 * limit)) end
  local low = g > 1 and shift_at(g - 1, n) * DOWN * 0.8 or 0  -- a gear never starts from empty revs
  return math.max(0, math.min(1, (speed / limit / early(pedal) - low) / (shift_at(g, n) - low)))
end
-- The accelerator, 0 to 1, if the game tells: control 71 is "vehicle accelerate" in this engine's earlier games.
-- shortcut: the number is carried over from those games, so it is checked against what the vehicle does (see doubt).
local doubt = 0
local function pedal_now()
  if doubt > 120 then return nil end
  local v = try(nil, "PAD::GET_CONTROL_NORMAL", 0, 71)
  return type(v) == "number" and v == v and math.max(0, math.min(1, v)) or nil
end
-- ---- the real gear and engine speed, read from the game's memory -------------------------------------------------
-- Where they lie in game build 1.0.2.1 was learned from Evail's DriveHUD (github.com/evaildev/vodka-evail, GPL-3.0),
-- whose author found them by test drives. Only the places are taken from it; this reading is written for ViceHook.
-- The vehicle is found in the game's vehicle pool by where it is; its gearbox and engine are rows in two of the
-- game's component tables. Everything is read only, each address is checked first, and whatever does not look
-- right gives nil, so that the estimate above takes over.
local POOLS, COLS, INDEX, STORE = 0x0ABBE7C0, 0x0ABBDFE4, 0x0ABBDFF0, 0x0ABBE000  -- from the game's base
local real = {retry_at = 0, wait = 500}
local function rd(format, at, bytes)
  if at < 0x10000 or at >= 0x7FFFFFFF0000 then return nil end
  local ok, got = pcall(vh.mem_read, at, bytes)
  if ok and type(got) == "string" and #got == bytes then return string.unpack(format, got) end
end
local function pointer(at) local p = rd("<I8", at, 8) return p and p >= 0x10000 and p < 0x7FFFFFFF0000 and p % 8 == 0 and p or nil end
-- Where an entity stands: three floats and the 32 m cell they count from.
local function stands(ent)
  local x, y, z, cx, cy = rd("<fffhh", ent + 0x70, 16)
  if x then return x + 32 * cx, y + 32 * cy, z end
end
local function near(ent, at, reach)
  local x, y, z = stands(ent)
  return x and math.abs(x - at.x) < reach and math.abs(y - at.y) < reach and math.abs(z - at.z) < reach
end
local function find_vehicle(at)
  local ok, base = pcall(vh.game_base)
  if not ok or type(base) ~= "number" then return nil, "no game base" end
  local pool = pointer(base + POOLS + 8 * 2)  -- entity type 2 is vehicles
  if not pool then return nil, "no vehicle pool" end
  local storage, flags = pointer(pool), pointer(pool + 0x28)
  local stride, cap, mask = rd("<I4", pool + 8, 4), rd("<I4", pool + 12, 4), rd("<I4", pool + 0x30, 4)
  if not (storage and flags and stride and cap and mask) or stride == 0 or stride > 0x10000 then return nil, "the pool reads wrong" end
  for i = 0, math.min(cap, 1024) - 1 do
    local f = rd("<I4", flags + 4 * i, 4)
    local ent = storage + i * stride
    if f and mask & ~f == 0 and near(ent, at, 2) then
      local id = rd("<I4", ent + 0x9C, 4)
      if id and id & 0x3E0000 == 0x40000 then return ent, id, base end
    end
  end
  return nil, "the vehicle is not in the pool"
end
local function component(base, id, cols, slot)
  local index, store = pointer(base + INDEX), pointer(base + STORE)
  if not index or not store then return nil end
  local row = rd("<I2", index + ((id & 0x1FFFF) * cols + slot) * 2, 2)
  local rows, size = pointer(store + slot * 16), rd("<I8", store + slot * 16 + 8, 8)
  if row and row ~= 0xFFFF and rows and size and size > 0 and size <= 0x100000 then return rows + row * size, size end
end
-- The gear (0 is reverse), the revs as a part of the redline, or nil.
local function drivetrain(at, now)
  if cfg.real == false or real.off then return nil end
  if not real.ent or now - real.checked > 1000 then  -- once a second: is it still this vehicle?
    if not real.ent or not near(real.ent, at, 6) then
      real.ent = nil
      if now < real.retry_at then return nil end
      local ent, id, base = find_vehicle(at)  -- without a vehicle, id is why
      if not ent then
        real.wait = math.min(10000, real.wait * 2)  -- a search is a thousand reads: ask less and less often
        real.retry_at = now + real.wait
        if real.said ~= id then real.said = id vh.log("real gear: " .. tostring(id)) end
        return nil
      end
      real.wait = 500
      local cols = rd("<I4", base + COLS, 4)
      if not cols or cols < 0x1D or cols > 256 then real.off = true vh.log("real gear: the component tables read wrong") return nil end
      local gearbox, gsize = component(base, id, cols, 0x10)
      local engine, esize = component(base, id, cols, 0x12)
      real.ent, real.gearbox, real.engine = ent, nil, nil
      if gearbox and engine and gsize >= 0xE4 and esize >= 0x130 then real.gearbox, real.engine = gearbox, engine end
      if real.said ~= "found" then real.said = "found" vh.log("real gear: reading the game's own gear and revs") end
    end
    real.checked = now
  end
  if not real.gearbox then return nil end  -- a bicycle, a boat, an aircraft
  local g, redline, spin = rd("<i4", real.gearbox + 0xE0, 4), rd("<f", real.gearbox + 0xC8, 4), rd("<f", real.engine + 0x12C, 4)
  if not (g and redline and spin) then return nil end
  local rpm = spin * 60 / (2 * math.pi)
  if g < 0 or g > 12 or redline ~= redline or redline < 1000 or redline > 20000 or rpm ~= rpm or rpm < 0 or rpm > 30000 then return nil end
  return g, math.min(1, rpm / redline)
end

local kick_at = -1e9  -- when it last shifted up under boost
local gear, gear_at = "N", 0
local peak, brake = 0, 0  -- the bar the speed last reached, sinking slowly; and 0 to 1, how hard the vehicle brakes
local sweep_at, page_at, page_was = -1e9, -1e9, nil  -- when the bar appeared, and when the panel last changed page
local boost, boost_at = 0, 0  -- 0 to 1: how hard the vehicle is pulling forwards right now

local health_logged = false
local function measure(v, now, dt)
  local speed = vh.native("ENTITY::GET_ENTITY_SPEED", v)
  if speed ~= speed then return end
  local heading = try(0, "ENTITY::GET_ENTITY_HEADING", v)
  local at = try({x = 0, y = 0, z = 0}, "ENTITY::GET_ENTITY_COORDS", v, true)
  local z = at.z
  -- Backwards is moving against the way the vehicle points: north is +y and headings grow counter-clockwise.
  local was = s.at or at
  local back = (at.x - was.x) * -math.sin(heading) + (at.y - was.y) * math.cos(heading) < 0
  s.at = at
  s.pedal = pedal_now()
  -- pulling hard with the pedal reading "released" means the reading is not the pedal: after two seconds of that, drop it
  if s.pedal and s.pedal < 0.1 and (s.gy or 0) > 0.5 and speed > 3 then
    doubt = doubt + 1
    if doubt > 120 then vh.log("control 71 does not follow the acceleration: going on without the pedal") end
  end
  local now_gear = gear_of(speed, s.limit or 60, back, gear, s.pedal)
  local g, revs = drivetrain(at, now)
  s.revs = revs  -- nil: the rev line goes by the estimate
  if g then now_gear = speed < 0.5 and (revs or 0) < 0.3 and "N" or g == 0 and "R" or tostring(g) end
  if now_gear ~= gear then
    if boost > 0.3 and (tonumber(now_gear) or 0) > (tonumber(gear) or 9) then kick_at = now end
    gear, gear_at = now_gear, now
  end

  if dt > 0 and s.speed then
    local turn = (heading - s.heading + math.pi) % (2 * math.pi) - math.pi
    local ease, step = math.min(1, dt * 8), speed * dt
    local function g(old, new) return old + (math.max(-3, math.min(3, new / GRAVITY)) - old) * ease end
    s.gx, s.gy = g(s.gx, -speed * turn / dt), g(s.gy, (speed - s.speed) / dt)
    s.climb = s.climb + ((z - s.z) / dt - s.climb) * math.min(1, dt * 4)
    s.trip, s.best.odo = s.trip + step, s.best.odo + step
    if speed > 0.5 then s.moving, s.dirty = s.moving + dt, true end
    if speed - s.speed > 5 * GRAVITY * dt then s.run = nil end  -- thrown or moved by a script, not driven
    test(speed, units(), step)
  end
  s.shown = s.shown + (speed - s.shown) * math.min(1, dt * 12)
  s.speed, s.heading, s.z = speed, heading, z

  s.limit = math.max(s.limit, speed)
  if speed > s.best.top then s.best.top, s.dirty = speed, true end

  if now - s.slow_at >= 250 then  -- what need not be asked every frame
    s.slow_at = now
    -- This game was seen answering 0 for an unharmed car. Earlier games of the engine count health to 1000, so a
    -- reading up to 1 is taken as a share of 1, and two noughts at once as "the game does not tell".
    local function health(name)
      local raw = tonumber(try(1000, "VEHICLE::GET_VEHICLE_" .. name .. "_HEALTH", v)) or 0
      return math.max(0, math.min(1, raw > 1.5 and raw / 1000 or raw)), raw
    end
    local engine, raw_engine = health("ENGINE")
    local body, raw_body = health("BODY")
    if not health_logged then
      health_logged = true
      vh.log("health reads: engine " .. tostring(raw_engine) .. ", body " .. tostring(raw_body))
    end
    if engine == 0 and body == 0 then engine, body = nil, nil end
    s.engine, s.body, s.flat = engine, body, 0
    for i = 0, 5 do if try(false, "VEHICLE::IS_VEHICLE_TYRE_BURST", v, i, false) then s.flat = s.flat + 1 end end
    if not try(false, "ENTITY::IS_ENTITY_IN_AIR", v) then s.air_at = nil else s.air_at = s.air_at or now end
    s.height = s.air_at and now - s.air_at > 1500 and try(false, "ENTITY::GET_ENTITY_HEIGHT_ABOVE_GROUND", v, false)
    s.hour = try(12, "CLOCK::GET_CLOCK_HOURS")
  end
  if now - s.saved_at > 30000 then s.saved_at = now save() end
end

-- The trip computer's pages: a title and four rows of a label, a value and, for the tests, the best one.
local function rows(unit)
  local function speed(v) return string.format("%.0f %s", v * unit.speed, unit.name) end
  local function far(v) return string.format("%.1f %s", v * unit.far, unit.far_name) end
  if shown_page == 2 then
    local function row(label, test, format, k)
      local last, best = s.last[test], s.best.tests[test]
      return {label, last and format:format(last * (k or 1)) or "–", best and format:format(best * (k or 1)) or "–"}
    end
    local a, b = unit.sprints[1], unit.sprints[2]
    return "Last / best", {row("0–" .. a, "0-" .. a .. unit.name, "%.2f"), row("0–" .. b, "0-" .. b .. unit.name, "%.2f"),
      row("1/4 mi", "quarter", "%.2f"), row(a .. "–0", "brake" .. unit.name, "%.0f " .. unit.high_name, unit.high)}
  elseif shown_page == 3 then
    local function percent(v) return v and string.format("%.0f %%", v * 100) or "–" end
    return "Vehicle", {{"Engine", percent(s.engine)}, {"Body", percent(s.body)},
      {"Tyres", s.flat == 0 and "OK" or s.flat .. " flat"}, {"Odometer", far(s.best.odo)}}
  end
  local average = {"Average", speed(s.moving > 0 and s.trip / s.moving or 0)}
  if s.height then
    return "Flight", {{"Height", string.format("%.0f %s", s.height * unit.high, unit.high_name)},
      {"Climb", string.format("%+.0f %s/s", s.climb * unit.high, unit.high_name)}, average, {"Trip", far(s.trip)}}
  end
  return "Trip", {{"Distance", far(s.trip)}, {"Time", string.format("%d:%02d", s.moving // 60, s.moving // 1 % 60)},
    average, {"Top speed", speed(s.best.top)}}
end

-- ---- drawing --------------------------------------------------------------------------------------------------
-- Boxes, rounded shapes and text only: no pictures, so it looks the same where ViceHook draws smoothly (Windows) and
-- where it does not (Wine).

-- The window's height in pixels, which no function gives. Text is never drawn under 6 pixels, so the size at which a
-- text starts to grow tells it: at 6 pixels where sizes are exact (Windows), at 6.5 where they are rounded (Wine).
local function window_height()
  local function width(size) return vh.text_width("MW0amxkdMW0amxkdMW0amxkd", size) end
  local least, low, high = width(0.0001), 0.0001, 0.02
  if least <= 0 or width(high) <= least then return nil end
  for _ = 1, 24 do
    local mid = (low + high) / 2
    if width(mid) > least * 1.00002 then high = mid else low = mid end
  end
  local rounded = math.abs(width(high * 1.06) - width(high * 1.01)) < least * 0.001
  local height = (rounded and 6.5 or 6) / high
  for _, known in ipairs(HEIGHTS) do if math.abs(height / known - 1) < 0.015 then return known end end
  return math.floor(height + 0.5)
end
local window, window_at = nil, -math.huge

local function round(x) return math.floor(x + 0.5) end

local function draw(now)
  local aspect = try(16 / 9, "GRAPHICS::_GET_ASPECT_RATIO")
  if not (aspect > 1 and aspect < 6) then aspect = 16 / 9 end
  if now - window_at > 5000 then window, window_at = window_height() or window, now end
  local H = window or 1440
  local W = round(H * aspect)
  local unit, margin = units(), round(H / 72)
  local day = cfg.look == "Light" or (cfg.look == "Follow the time of day" and s.hour >= 7 and s.hour < 20)
  local c = day and LIGHT or DARK

  local function tint(color) return color & 0xFFFFFF00 | round((color & 0xFF) * s.fade) end
  local function text(str, x, y, size, color, align, font) vh.draw.text(str, x / W, y / H, size / H, tint(color), align, font) end

  local speed, top = s.shown * unit.speed, s.limit * unit.speed
  local max = DIALS[#DIALS]
  for i = #DIALS, 1, -1 do if top <= DIALS[i] then max = DIALS[i] end end
  local part = math.min(speed / max, 1)
  local warn = tonumber(cfg.warn)
  local over = warn and speed > warn

  local function slim()
    -- A glass pill on the bottom edge, centred, in the manner of the game's own HUD: translucent, a light rim, white
    -- condensed type. Shapes and text only. A key opens a panel above it with the trip computer's pages.
    local k = RADIUS[cfg.size] / 122 * H / 1440
    local w, h, line = round(440 * k), round(46 * k), math.max(2, round(4 * k))
    local x0 = (W - w) // 2
    local y0 = H - margin - h - round(H * tonumber(cfg.raise:match("%d+")) / 100)
    y0 = y0 + round((1 - s.fade / math.max(dim, 0.01)) * h * 0.6)  -- it slides up into place as it appears
    if cfg.boost and not open then  -- it sways a few pixels with the forces on the vehicle: sideways in corners, down under power
      local function g(v) return math.max(-1, math.min(1, v)) end
      x0 = x0 - round(g(s.gx) * 9 * k)
      y0 = y0 + round(g(s.gy) * 3 * k)
    end
    local glass, rim = day and 0xF4F3F7CC or 0x14161CA6, day and 0x00000030 or 0xFFFFFF38  -- light glass is denser: dark text needs it
    local function fade(color, a) return color & 0xFFFFFF00 | round((color & 0xFF) * a) end
    local function pill(x, y, pw, ph, rad, color)  -- a box with round corners
      local p = {}
      rad = math.max(1, math.min(rad, pw // 2, ph // 2))  -- a corner wider than the box folds the outline over itself
      for corner = 0, 3 do
        local ox = (corner == 0 or corner == 3) and x + pw - rad or x + rad
        local oy = corner < 2 and y + ph - rad or y + rad
        for i = 0, 6 do
          local a = (corner + i / 6) * math.pi / 2
          p[#p + 1], p[#p + 2] = (ox + math.cos(a) * rad) / W, (oy + math.sin(a) * rad) / H
        end
      end
      vh.draw.poly(p, tint(color))
    end
    local function plate(x, y, pw, ph, rad, a)
      pill(x - 2, y + 3, pw + 4, ph + 2, rad + 2, fade(0x00000034, a))  -- a soft shadow: the card floats
      pill(x - 1, y - 1, pw + 2, ph + 2, rad + 1, fade(rim, a))
      pill(x, y, pw, ph, rad, fade(glass, a))
      -- a highlight along the upper edge, as on glass
      if ph > 4 then vh.draw.rect((x + rad) / W, (y + 1) / H, (pw - 2 * rad) / W, 1 / H, tint(fade(day and 0xFFFFFF70 or 0xFFFFFF2E, a))) end
    end
    local function box(x, y, bw, bh, color) vh.draw.rect(x / W, y / H, bw / W, bh / H, tint(color)) end

    -- Boosting is the engine working hard while the vehicle really pulls: revs over 55 % of the redline and 0.3 g,
    -- full at 85 % and 0.65 g. Without the engine's revs it goes by the pedal, and without that by the pull alone,
    -- which then has to be stronger: 0.55 g to 0.9 g.
    local want = 0
    if cfg.boost and s.speed > 3 then
      if s.revs then  -- the engine itself: high in its revs while the vehicle really pulls
        want = math.max(0, math.min(1, (s.revs - 0.55) / 0.3)) * math.max(0, math.min(1, (s.gy - 0.3) / 0.35))
      elseif s.pedal then want = s.pedal > 0.85 and math.max(0, math.min(1, (s.gy - 0.3) / 0.4)) or 0
      else want = math.max(0, math.min(1, (s.gy - 0.55) / 0.35)) end
    end
    boost = boost + (want - boost) * math.min(1, math.max(0, now - boost_at) / (want > boost and 120 or 350))
    local dt = math.max(0, now - boost_at)
    if dt > 500 then sweep_at = now end  -- not drawn for a while: it has just appeared
    local braking = cfg.boost and s.speed > 3 and math.max(0, math.min(1, (-s.gy - 0.6) / 0.4)) or 0
    brake = brake + (braking - brake) * math.min(1, dt / 150)
    boost_at = now
    local pulse = 0.75 + 0.25 * math.sin(now / 70)
    if boost > 0.03 then
      -- an aura around the pill, and streaks that fly out from both ends
      for ring = 2, 1, -1 do
        local d = round(3 * k * ring)
        pill(x0 - d, y0 - d, w + 2 * d, h + 2 * d, h // 2 + d, fade(c.accent, 0.16 * boost * pulse))
      end
      -- more streaks, faster and longer, the harder it pulls and the faster it goes
      local many, rush = 4 + round(6 * boost), 1 + part
      for i = 0, many - 1 do
        local t = (now / 420 * rush + i / many) % 1
        local len, far = round((14 + 40 * boost * rush) * k), round((8 + 130 * t * boost) * k)
        local y = y0 + round(h * (0.15 + 0.7 * (i * 0.618 % 1)))  -- scattered over the height, not in a stair
        local color = fade(i % 2 == 0 and c.accent or c.ink, 0.6 * boost * (1 - t))
        box(x0 - far - len, y, len, math.max(1, round(2 * k)), color)
        box(x0 + w + far, y, len, math.max(1, round(2 * k)), color)
      end
    end
    if brake > 0.03 then
      local d = round(3 * k)
      pill(x0 - d, y0 - d, w + 2 * d, h + 2 * d, h // 2 + d, fade(RED, 0.3 * brake))
    end
    local kick = (now - kick_at) / 380
    if kick < 1 then  -- shifting up under boost throws a ring outwards
      local d = round((4 + 26 * kick) * k)
      pill(x0 - d, y0 - d, w + 2 * d, h + 2 * d, h // 2 + d, fade(c.ink, 0.28 * (1 - kick)))
    end
    plate(x0, y0, w, h, h // 2, 1)
    -- left: the number and its unit. middle: the speed as a row of segments. right: the heading, or a warning.
    local mid = y0 + h // 2
    local big = round((0.62 + 0.07 * boost * pulse) * h)  -- the number swells a little
    text(tostring(round(speed)), x0 + round(0.175 * w), mid - round(0.56 * big), big, over and RED or boost > 0.5 and c.accent or c.ink, 2, 2)
    text(unit.name, x0 + round(0.19 * w), mid - round(0.06 * h), round(0.34 * h), c.dim, 0, 4)
    local SEGMENTS = 32
    local from, span = x0 + round(0.33 * w), round(0.5 * w)
    local pitch = span // SEGMENTS
    local sw, sh = math.max(2, pitch - math.max(1, round(2 * k))), round(0.3 * h)
    local lit = math.floor(part * SEGMENTS + 0.5)
    local hot = (over or part > 0.87) and RED or part > 0.62 and AMBER or c.accent
    if brake > 0.3 then hot = RED end  -- hard braking turns the row red, like brake lights
    local halo = math.max(1, round(2 * k))
    if lit > 0 then box(from - halo, mid - sh // 2 - halo, (lit - 1) * pitch + sw + 2 * halo, sh + 2 * halo, fade(hot, 0.2 + 0.3 * boost * pulse)) end  -- a glow
    -- on appearing the bars run up to the top and back once, as a dashboard does when it wakes
    local t = (now - sweep_at) / 900
    local sweep = t < 1 and round(SEGMENTS * (1 - math.abs(2 * t - 1))) or 0
    if sweep > lit then lit = sweep end
    local redline = part > 0.92 and now % 240 < 120  -- at the very top the last bars blink
    peak = math.max(lit, peak - dt / 140)  -- the bars just lost stay faintly lit and drain away
    local wave = boost > 0.03 and lit > 1 and math.floor(now / 28) % (lit + 4) or -9  -- a bright wave runs up the lit bars
    for i = 1, SEGMENTS do
      local tall = i % 8 == 0 and sh + round(0.1 * h) or sh  -- every quarter stands a little taller
      local near = i < lit and math.abs(i - wave) <= 1
      if near then tall = tall + round(0.12 * h * boost) end
      if redline and i > 0.87 * SEGMENTS then near = i <= lit end
      box(from + (i - 1) * pitch, mid - tall // 2, sw, tall, (i == lit or near) and c.ink or i < lit and fade(hot, 0.5 + 0.5 * i / lit)  -- brighter towards the head
        or i <= peak and fade(hot, 0.45) or fade(c.ink, day and 0.24 or 0.16))
    end
    -- a hairline over the row fills through each gear and falls back at the shift, as revs do
    local revs = s.revs or revs_of(s.speed, s.limit, gear, s.pedal)
    local ry, rh = mid - sh // 2 - round(0.13 * h), math.max(1, round(1.5 * k))
    box(from, ry, SEGMENTS * pitch - (pitch - sw), rh, fade(c.ink, 0.14))
    box(from, ry, round((SEGMENTS * pitch - (pitch - sw)) * revs), rh, revs > 0.92 and RED or revs > 0.8 and AMBER or fade(c.ink, 0.75))
    local function mark(v, color)  -- a dot under the row: this vehicle's best, and the warning speed
      if v > 0 and v <= max then box(from + round(span * v / max) - line // 2, mid + sh // 2 + line, line, line, color) end
    end
    mark(s.best.top * unit.speed, AMBER)
    if warn then mark(warn, RED) end
    -- right: the gear in a tile that lights up for a moment at each shift
    -- (the engine and tyre warnings are on the panel's Vehicle page: here they hid the gear)
    local gx, gw, gh = x0 + w - round(0.09 * w), round(0.7 * h), round(0.7 * h)
    local fresh = now - gear_at < 250
    pill(gx - gw // 2, mid - gh // 2, gw, gh, round(0.22 * h), fresh and fade(hot, 0.85) or fade(c.ink, 0.1))
    local shift = math.min(1, (now - gear_at) / 160)  -- the new gear rises into the tile
    text(gear, gx, mid - round(0.3 * h) + round((1 - shift) * 0.22 * h), round(0.5 * h),
      fade(gear == "R" and not fresh and RED or gear == "N" and c.dim or c.ink, shift), 1, 2)

    -- what is switched on, as small chips above the right end; the hazards blink
    local cx2, chip = x0 + w - h // 2, round(0.5 * h)
    for _, ctl in ipairs(CONTROLS) do
      if s.on[ctl[1]] and grow < 0.02 then
        local label = ctl[1]:upper()
        local cw = round(#label * 0.3 * chip + 0.7 * chip)
        local blink = ctl[1] == "hazard" and now % 800 < 400
        plate(cx2 - cw, y0 - chip - round(6 * k), cw, chip, chip // 2, 1)
        text(label, cx2 - cw // 2, y0 - chip - round(6 * k) + round(0.2 * chip), round(0.52 * chip), ctl[1] == "hazard" and (blink and AMBER or c.dim) or c.accent, 1, 2)
        cx2 = cx2 - cw - round(6 * k)
      end
    end

    grow = grow + ((open and 1 or 0) - grow) * math.min(1, math.max(0, now - grow_at) / 90)
    grow_at = now
    if grow < 0.02 then page_was = nil return end
    -- the panel: a card of four tiles, each a small label over a large value
    local title, list = rows(unit)
    local pad, gap, head, tile = round(14 * k), round(8 * k), round(30 * k), round(58 * k)
    local ph = round((pad + head + 2 * tile + gap + pad) * grow)
    local py = y0 - round(10 * k) - ph
    plate(x0, py, w, ph, round(20 * k), grow)
    if grow < 0.9 then return end  -- the words come once it is open
    text(s.name, x0 + pad + round(4 * k), py + pad, round(0.6 * head), c.ink, 0, 2)
    text(title:upper(), x0 + w - pad - round(4 * k), py + pad + round(0.1 * head), round(0.44 * head), c.accent, 2, 4)
    local dx = x0 + w // 2 - round((16 + 6 * (PAGES - 1) + 6 * (PAGES - 1)) * k) // 2
    for i = 1, PAGES do
      local dw = round((i == shown_page and 16 or 6) * k)
      box(dx, py + pad + round(0.3 * head), dw, math.max(2, round(4 * k)), i == shown_page and c.accent or fade(c.ink, 0.25))
      dx = dx + dw + round(6 * k)
    end
    local tw = (w - 2 * pad - gap) // 2
    if page_was ~= shown_page then page_was, page_at = shown_page, now end
    for i, r in ipairs(list) do
      -- on opening and at each new page the tiles come one after another, rising a little
      local a = math.max(0, math.min(1, (now - page_at - 60 * (i - 1)) / 180))
      local tx = x0 + pad + ((i - 1) % 2) * (tw + gap)
      local tyy = py + pad + head + ((i - 1) // 2) * (tile + gap) + round((1 - a) * 0.15 * tile)
      if a > 0 then
        pill(tx, tyy, tw, tile, round(12 * k), fade(c.ink, 0.07 * a))
        text(r[1]:upper(), tx + round(12 * k), tyy + round(0.14 * tile), round(0.22 * tile), fade(c.dim, a), 0, 4)
        text(r[2], tx + round(12 * k), tyy + round(0.42 * tile), round(0.44 * tile), fade(c.ink, a), 0, 2)
        if r[3] then
          text("BEST", tx + tw - round(12 * k), tyy + round(0.14 * tile), round(0.22 * tile), fade(c.dim, a), 2, 4)
          text(r[3], tx + tw - round(12 * k), tyy + round(0.48 * tile), round(0.34 * tile), fade(c.accent, a), 2, 2)
        end
      end
    end
  end
  if speed > 1 or open or over then still_at = now end
  dim = dim + ((now - still_at > 4000 and 0.5 or 1) - dim) * math.min(1, math.max(0, now - dim_at) / 400)
  dim_at = now
  local full = s.fade
  s.fade = full * dim
  slim()
  s.fade = full
end

vh.on_frame(function()
  local v = vehicle()
  local leaving = not v and s.speed and s.fade > 0  -- out of it: what was last measured fades away
  if v ~= s.car and not leaving then enter(v) end
  if not v and not leaving then return end

  local t, now = vh.game_time(), vh.ticks()
  local dt = clock >= 0 and math.max(0, math.min(0.1, (t - clock) / 1000)) or 0
  if t ~= clock then clock, clock_at = t, now end
  if now - clock_at > 300 then return save() end
  if leaving then
    save()
    s.fade = s.fade - dt * 4
  else
    measure(v, now, dt)
    s.fade = math.min(1, s.fade + dt * 4)
    read_pad()
    read_key()
  end
  if cfg.show and s.speed and s.fade > 0 and not try(false, "CAM::IS_SCREEN_FADED_OUT") then draw(now) end
end)
