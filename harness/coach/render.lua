-- The screens the approved mock-up didn't show, plus the question, as lists of
-- drawing calls for render.py.
local W0, H0 = ...
W, H = W0, H0
local shots, OPS = {}, nil
for _, k in ipairs({ "drawText", "drawFilledRectangle", "drawRectangle", "drawLine", "color", "font" }) do
  local real = lcd[k]
  lcd[k] = function(...) if OPS then OPS[#OPS + 1] = { k, ... } end return real(...) end
end
lcd.getTextSize = function(t) return pywidth(tostring(t), FONTNOW or 1) end
local setfont = lcd.font
lcd.font = function(f) FONTNOW = f; return setfont(f) end
local function shot(name) OPS = {}; R.paint(WG); shots[#shots + 1] = { name, OPS }; OPS = nil end
local function fresh(day)
  FS.files, FS.fault, SIM = {}, nil, freshSim()
  season(60, "own"); put("imported.csv", "x\n")
  put("coach.csv", "mode," .. (day or "tt") .. "\nunits,ft\ntheme,2\nday," .. (day and os.date("%Y%m%d", NOW) or "20200101") .. "\n")
end
fresh(); powerOn(); settle(); shot("The question, first power-up of the day")
fresh("tt"); powerOn(); settle(); launch(120); SIM.alt = 420; tick(8); HOST.requestSwitch("nf"); tick(1)
shot("Switching while the glider is in the air")
fresh("nf"); FS.fault = function(p, m) if p:find("nf_flights") and m == "r" then return "open" end end
powerOn(); tick(40); shot("Nice Flight! can't read its flights")
fresh("tt"); FS.fault = function(p, m) if p:find("tt_launches") and m == "r" then return "open" end end
powerOn(); tick(40); shot("Throw Trainer can't read its throws")
fresh("tt"); powerOn(); settle(); launch(118); land(); SIM.rud = 4; SIM.fm = 2; SIM.mom = 100; tick(8); shot("A setup change is sensed")
SIM.mom = -100; launch(131); land(); tick(8); shot("The next throw marks it, earlier bars go grey")
FS.files, FS.fault, SIM = {}, nil, freshSim()
season(60, "old"); FS.fault = function(p, m) if p:find("ThrowTrn/Files/launches") and m ~= "stat" then return "open" end end
powerOn(); tick(40); shot("First start: old throws can't be copied yet")
return shots
