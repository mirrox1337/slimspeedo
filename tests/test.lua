-- lua test.lua <mod folder> : drives the speedometer in a stub car and checks what the slim bar draws
local dir = arg[1]
local now, speed, drawn, kept, cfg = 0, 0, {}, {}, nil
local car, me = {}, {}
acts = {}
eng, bod = 1000, 1000
local N = {
  ["PLAYER::PLAYER_PED_ID"] = function() return me end,
  ["PED::GET_VEHICLE_PED_IS_USING"] = function() return car end,
  ["ENTITY::GET_ENTITY_SPEED"] = function() return speed end,
  ["PAD::GET_CONTROL_NORMAL"] = function(_, id) assert(id == 71) return pedal end,
  ["ENTITY::GET_ENTITY_COORDS"] = function() posy = (posy or 0) + (back and -1 or 1) * speed * 0.02 return {x = 0, y = posy, z = 0} end,
  ["ENTITY::GET_ENTITY_HEADING"] = function() facing = (facing or 0) + (turning or 0) * 0.02 return facing % (2 * math.pi) end,
  ["CLOCK::GET_CLOCK_HOURS"] = function() return 22 end,
  ["GRAPHICS::_GET_ASPECT_RATIO"] = function() return 3440 / 1440 end,
  ["VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED"] = function() return 60 end,
  ["VEHICLE::GET_VEHICLE_ENGINE_HEALTH"] = function() return eng end, ["VEHICLE::GET_VEHICLE_BODY_HEALTH"] = function() return bod end,
}
local frame
vh = {
  native = function(name, ...) local f = N[name] if not f then error("no " .. name) end return f(...) end,
  settings = function(list) cfg = {} for _, o in ipairs(list) do cfg[o.key] = o.default end return cfg end,
  store = {get = function(k, d) return kept[k] == nil and d or kept[k] end, set = function(k, v) kept[k] = v end},
  ticks = function() return now end, game_time = function() return now end, log = function() end, notify = function() end,
  model_key = function() return 42 end, model_name = function() return "banshee" end,
  key_pressed = function(k) local hit = key == k key = nil return hit end,
  page = function() return setmetatable({action = function(_, label, fn) acts[label] = fn end}, {__index = function() return function() end end}) end, pad = function() end,
  on_frame = function(fn) frame = fn end, texture = function(name) return name end, text_width = function() return 0 end,
  draw = {
    rect = function(x, y, w, h, c) drawn[#drawn + 1] = {"rect", x, y, w, h, c} end,
    text = function(t, x, y, size, c, align, font) drawn[#drawn + 1] = {"text", x, y, size, c, align or 0, t, font or 0} end,
    image = function(name) drawn[#drawn + 1] = {"image", name} end,
    poly = function(p, c) drawn[#drawn + 1] = {"poly", c, p} end,
  },
}
package.path = dir .. "/?.lua;" .. package.path
dofile(dir .. "/main.lua")
local n = 0
local function check(what, ok) n = n + 1 if not ok then error("FAILED: " .. what, 2) end end
local function run(ms) for _ = 1, ms / 20 do now = now + 20 drawn = {} frame() end end
local function count(kind) local k = 0 for _, d in ipairs(drawn) do if d[1] == kind then k = k + 1 end end return k end
local function said(pat) for _, d in ipairs(drawn) do if d[1] == "text" and tostring(d[7]):find(pat) then return d end end end

local function polys() local t = {} for _, d in ipairs(drawn) do if d[1] == "poly" then t[#t + 1] = d end end return t end
local function bounds(p) local x1, y1, x2, y2 = 1, 1, 0, 0
  for i = 1, #p, 2 do x1, x2, y1, y2 = math.min(x1, p[i]), math.max(x2, p[i]), math.min(y1, p[i + 1]), math.max(y2, p[i + 1]) end
  return x1, y1, x2, y2 end

local function dump(path)
  local f = io.open(path or "/dev/null", "w")
  for _, d in ipairs(drawn) do
    if d[1] == "poly" then f:write("poly\t", d[2], "\t", table.concat(d[3], " "), "\n") else f:write(table.concat(d, "\t"), "\n") end
  end
  f:close()
end

speed = 30 run(3000)
check("the boost animation is off until it is turned on", cfg.boost == false and cfg.style == nil)
cfg.boost = true
cfg.raise = "0 %" run(1000)
check("the slim bar is shapes and text only", count("image") == 0 and count("poly") == 4)
local x1, y1, x2, y2 = bounds(polys()[3][3])
check("the pill is centred, thin, narrow and on the bottom edge", math.abs((x1 + x2) / 2 - 0.5) < 0.001 and y2 - y1 < 0.04 and x2 - x1 < 0.15 and y2 > 0.97 and y2 <= 1)
check("its corners are round: under 64 points", #polys()[3][3] / 2 <= 64 and #polys()[3][3] / 2 >= 12)
check("it shows the speed, the unit and the compass", said("^108$") and said("km/h") and said("^4$") and not said("^N$"))
check("closed: no panel, and the vehicle is named", not said("TRIP"))
cfg.warn = "90" run(40) check("over the warning the number is red", said("^108$")[5] >> 8 == 0xFF3C30)
cfg.warn = "Off" key = "F7" run(600)
check("the key opens the panel on the trip page", count("poly") == 11 and said("TRIP") and said("DISTANCE") and said("Banshee"))
local _, py1, _, py2 = bounds(polys()[6][3])
check("the panel sits above the pill", py2 < y1 and py1 > 0.8)
key = "F7" run(300) check("again: the next page", said("LAST / BEST") and said("1/4 MI") and said("BEST"))
key = "F7" run(300) check("again: the vehicle page", said("VEHICLE") and said("ODOMETER"))
check("whole health counted to 1000", said("^100 %%$"))
eng, bod = 0, 0 run(400) check("two noughts: the game does not tell, so a dash and no 0 %", said("^–$") and not said("^0 %%$"))
eng, bod = 0.5, 750 run(400) check("health as a share of 1, or counted to 1000", said("^50 %%$") and said("^75 %%$"))
eng, bod = 1000, 1000
key = "F7" run(600) check("again: closed", count("poly") == 4 and not said("VEHICLE"))
cfg.key = "Off" key = "F7" run(300) check("the key can be turned off", count("poly") == 4)
cfg.raise = "15 %" run(40) check("Raise lifts it", select(4, bounds(polys()[3][3])) < 0.86)
cfg.raise = "0 %" run(40)
local glass = polys()[3][2] & 0xFF
acts["High beams"]() run(40) check("a chip shows what is switched on", count("poly") == 7 and said("BEAM"))
acts["High beams"]() run(40) check("and goes when it is off", count("poly") == 4 and not said("BEAM"))
speed = 0 run(8000) check("standing still, the bar goes faint", (polys()[3][2] & 0xFF) < glass * 0.7)
speed = 30 run(3000) check("and comes back when moving", (polys()[3][2] & 0xFF) == glass)
speed = 45 run(3000) check("a new top speed is not announced", not said("NEW"))
speed = 5 run(3000) check("slow: first gear", said("^1$"))
local function widest(alpha) local w = 0 for _, d in ipairs(drawn) do if d[1] == "rect" and d[5] < 0.002 and d[6] & 0xFF == alpha then w = math.max(w, d[4]) end end return w end
local early = widest(191)
speed = 6 run(3000) check("the rev line fills through the gear", said("^1$") and (widest(191) > early * 1.5 or widest(255) > early))
speed = 6.8 run(3000) check("and falls back at the shift", said("^2$") and widest(191) < widest(36) * 0.5)
speed = 6 run(3000) check("just under the shift point it holds the gear", said("^2$"))
speed = 5 run(3000) check("well under it, it shifts down", said("^1$"))
speed = 58 run(3000) check("near the top speed: sixth gear", said("^6$"))
speed, back = 5, true run(3000) check("backwards: R, in red", said("^R$") and said("^R$")[5] >> 8 == 0xFF3C30)
speed, back = 0, false run(1000) check("standing: N", said("^N$"))
speed = 30 run(3000)
local function centre() local x1, _, x2 = bounds(polys()[3][3]) return (x1 + x2) / 2 end
turning = 0.3 run(1500) check("in a corner the bar sways sideways", math.abs(centre() - 0.5) > 0.001)
turning, facing = 0, 0 run(2000) check("and comes back on the straight", math.abs(centre() - 0.5) < 0.0005)
local calm = count("rect")
local function pull(ms, by) for _ = 1, ms / 20 do speed = speed + (by or 0.16) run(20) end end  -- 8 m/s2, 0.8 g
speed = 10 run(1000) pull(600, 0.1)
check("ordinary acceleration, half a g, shows nothing", count("poly") == 4 and count("rect") == calm)
speed = 10 run(1500) pull(600)
check("pulling hard: an aura, streaks and a bigger number", count("poly") == 6 and count("rect") >= calm + 12 and said("^%d+$")[4] > 0.62 * 37 / 1440)
dump(arg[3])
run(1500) check("it settles when the pull ends", count("poly") == 4 and count("rect") == calm)
cfg.boost = false pull(600) check("the animation can be turned off", count("poly") == 4)
cfg.boost = true
-- with the accelerator known
pedal = 1 speed = 10 run(1500) pull(600, 0.1)
check("pedal floored and half a g: boost", count("poly") >= 6)
pedal = 0 speed = 10 run(1500) pull(400)
check("no pedal: no boost, however hard it pulls", count("poly") == 4)
pedal = 0.2 speed = 12.5 run(3000) local light = said("^%d$")[7]
pedal = 1 run(3000) check("a floored pedal holds a lower gear than a light foot", tonumber(said("^%d$")[7]) < tonumber(light))
pedal = 0.6 speed = 0 run(1500) check("standing still, the pedal moves the rev line", said("^N$") and widest(191) > 0)
pedal = 0 speed = 10 run(1000) pull(3000, 0.12) pedal = 1 pull(1500, 0.1)
check("a pedal reading that does not follow the vehicle is dropped", count("poly") == 4)
pedal = nil speed = 40 run(3000)
local function reds() local k = 0 for _, d in ipairs(drawn) do if d[1] == "rect" and d[6] >> 8 == 0xFF3C30 then k = k + 1 end end return k end
check("cruising: nothing red", reds() == 0)
for _ = 1, 30 do speed = speed - 0.2 run(20) end
check("braking hard: a red rim, a red row, and the lost bars still faintly lit", count("poly") == 5 and reds() > 10)
dump(arg[4])
run(3000) check("it settles after braking", count("poly") == 4 and reds() == 0)
speed = 30 run(3000)
local function lit() local k = 0 for _, d in ipairs(drawn) do if d[1] == "rect" and d[6] >> 8 == 0x5FE3D6 and d[6] & 0xFF > 120 then k = k + 1 end end return k end
local steady = lit()
cfg.show = false run(1000) cfg.show = true
local woke = 0 for _ = 1, 45 do run(20) woke = math.max(woke, lit()) end
check("on appearing the bars sweep up", woke > steady + 8)
run(1500) check("and come back to the speed", lit() == steady)
speed = 5 run(60) check("a new gear rises into the tile, faint at first", said("^1$")[5] & 0xFF < 200)
run(400) check("and settles", said("^1$")[5] & 0xFF == 0xFF)
speed = 30 run(3000)
cfg.key, key = "F7", "F7" run(140)
check("the panel's tiles come one after another", said("DISTANCE") == nil or not said("TOP SPEED"))
run(700) check("until all four are there", said("DISTANCE") and said("TOP SPEED"))
dump(arg[2])
-- ---- the real gear, from a made-up memory laid out as the game's ----
local BASE, POOL, STORAGE, FLAGS, IDX, STO, GEARBOX, ENGINE = 0x140000000, 0x20000000, 0x30000000, 0x31000000, 0x32000000, 0x33000000, 0x34000000, 0x35000000
local mem = {}
local function put(at, bytes) for i = 1, #bytes do mem[at + i - 1] = bytes:sub(i, i) end end
vh.game_base = function() return BASE end
vh.mem_read = function(at, len) local t = {} for i = 0, len - 1 do t[#t + 1] = mem[at + i] or error("not readable") end return table.concat(t) end
local ID, STRIDE, COLS = 0x40005, 0x400, 0x20
put(BASE + 0x0ABBE7C0 + 16, string.pack("<I8", POOL))
put(POOL, string.pack("<I8I4I4", STORAGE, STRIDE, 8)) put(POOL + 0x28, string.pack("<I8I4", FLAGS, 1))
put(FLAGS, string.pack("<I4I4I4I4I4I4I4I4", 1, 0, 1, 1, 0, 0, 0, 0))  -- slots 0, 2 and 3 are live
local function place(slot, x, y, z, id) put(STORAGE + slot * STRIDE + 0x70, string.pack("<fffhh", x % 32, y % 32, z, x // 32, y // 32)) put(STORAGE + slot * STRIDE + 0x9C, string.pack("<I4", id)) end
place(0, 500, 500, 0, 0x40001) place(1, 0, posy, 0, 0x40002) place(2, 9000, 9000, 0, 0x40003)
put(BASE + 0x0ABBDFE4, string.pack("<I4", COLS)) put(BASE + 0x0ABBDFF0, string.pack("<I8", IDX)) put(BASE + 0x0ABBE000, string.pack("<I8", STO))
put(IDX + ((ID & 0x1FFFF) * COLS + 0x10) * 2, string.pack("<I2", 3)) put(IDX + ((ID & 0x1FFFF) * COLS + 0x12) * 2, string.pack("<I2", 1))
put(STO + 0x10 * 16, string.pack("<I8I8", GEARBOX, 0x108)) put(STO + 0x12 * 16, string.pack("<I8I8", ENGINE, 0x218))
local function drive(g, rpm) put(GEARBOX + 3 * 0x108 + 0xC8, string.pack("<f", 6000)) put(GEARBOX + 3 * 0x108 + 0xE0, string.pack("<i4", g))
  put(ENGINE + 0x218 + 0x12C, string.pack("<f", rpm * 2 * math.pi / 60)) end
local track = N["ENTITY::GET_ENTITY_COORDS"]
N["ENTITY::GET_ENTITY_COORDS"] = function(...) local at = track(...) place(3, at.x, at.y, at.z, ID) return at end  -- the vehicle moves in memory too
pedal = nil speed = 30 drive(2, 3000) run(12000)  -- past the back-off of the searches that failed above
check("the game's own gear is shown, not the estimate's fourth", said("^2$") and not said("^4$"))
check("the rev line follows the engine: half the redline", math.abs(widest(191) / widest(36) - 0.5) < 0.05)
drive(5, 5800) run(200) check("it follows a shift at once, and the revs go red near the redline", said("^5$") and widest(255) > widest(36) * 0.9)
drive(0, 2000) run(200) check("gear 0 is reverse", said("^R$"))
speed = 0 drive(1, 800) run(1500) check("standing at idle it shows N", said("^N$"))
speed = 30 drive(77, 3000) run(3000) check("a gear out of reason falls back to the estimate", said("^4$"))
drive(3, 3000) cfg.real = false run(1500) check("the setting turns the reading off", said("^4$"))
cfg.real = true run(1500) check("and on again", said("^3$"))
speed = 10 drive(2, 5400) run(1500) local still = count("poly")  -- the panel is open here: count from what stands
pull(600, 0.1) check("high revs and half a g: boost", count("poly") >= still + 2)
speed = 10 drive(2, 2400) run(1500) pull(600)
check("low revs: no boost, however hard it pulls", count("poly") == still)
speed = 20 drive(3, 5700) run(2500) check("high revs without a pull: no boost", count("poly") == still)
speed = 30 drive(3, 3000) run(3000)
mem[GEARBOX + 3 * 0x108 + 0xE0] = nil run(1500) check("memory that cannot be read falls back too", said("^4$"))
cfg.unit = "mph" speed = 30 run(3000)
check("mph: 30 m/s reads 67 mph", said("^67$") and said("^mph$") and not said("^108$") and not said("^km/h$"))
cfg.warn = "50" run(40) check("mph: the warning is in mph too", said("^67$")[5] >> 8 == 0xFF3C30)
cfg.warn = "70" run(40) check("mph: under the warning it is not red", said("^67$")[5] >> 8 ~= 0xFF3C30)
cfg.warn = "Off" cfg.unit = "km/h" run(3000) check("and back to km/h", said("^108$") and said("^km/h$"))
print(n .. " checks passed")
