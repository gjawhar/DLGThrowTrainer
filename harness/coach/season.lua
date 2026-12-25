-- A season of made-up data for one plane and a few others: n throws and n
-- flights, a full trouble log. where = "own" puts it under DLG Coach's names,
-- "old" under today's two apps' names.
function season(n, where)
  local function tt(name, t) if where == "own" then put("tt_" .. name, t) else old("ThrowTrn", name, t) end end
  local function nf(name, t) if where == "own" then put("nf_" .. name, t) else old("NiceFlt", name, t) end end
  if n == 0 then return end
  math.randomseed(7)
  local diag, L, E, F, B = {}, {}, {}, {}, {}
  for i = 1, 340 do diag[i] = (T0 - 400000 + i * 60) .. ",G1,throw,h=100.0 ft grp=3 age=120ms via=fm" end
  tt("diag.csv", table.concat(diag, "\n") .. "\n"); nf("diag.csv", table.concat(diag, "\n") .. "\n")
  tt("gliders.csv", "G1,0|1,Bull Nose\nG2,0|2,Whip Tail\n")
  tt("config.csv", "G1,floor,40\nG2,floor,55\n")
  local grp, t = 1, T0 - n * 3600
  for i = 1, n do
    t = t + 3000
    if i % 11 == 0 then
      grp = grp + 1
      local kind = ({ "power", "change", "setup" })[math.random(3)]
      E[#E + 1] = string.format("%d,G1,%s,%d,%s,", t - 5, kind, grp, kind == "setup" and "2,-1,,," or ",,,,")
    end
    L[#L + 1] = string.format("%d,G1,%d,ft,%d,ok,", t, math.random(80, 190), grp)
    if i % 10 == 0 then L[#L + 1] = string.format("%d,G2,%d,ft,1,ok,", t + 60, math.random(80, 190)) end
    local nice = i % 3 == 0
    F[#F + 1] = string.format("%d,%s,ft,%d,%d,%d,20,2,90,%d,0:0|11:170|140:120|420:506|764:0,%s,", t + 200,
      ({ "Bull Nose", "Whip Tail", "Storm Zen" })[i % 3 + 1], math.random(80, 110), math.random(90, 800), math.random(30, 900),
      nice and 1 or 0, i % 9 == 0 and "peak.first.400.506.;dur.first.5.764." or "")
    if i % 6 == 0 then B[#B + 1] = string.format("ft,save,rep,50,%d,%d,Bull Nose,52/330,", math.random(20, 59), t) end
  end
  tt("launches.csv", table.concat(L, "\n") .. "\n"); tt("events.csv", table.concat(E, "\n") .. "\n")
  nf("flights.csv", table.concat(F, "\n") .. "\n")
  nf("badges.csv", string.format("ft,peak,first,400,506,%d,Bull Nose,,\nft,rech,rec,832,832,%d,Whip Tail,,\nft,dur,first,5,764,%d,Bull Nose,,\n", T0 - 10 ^ 6, T0 - 10 ^ 6, T0 - 10 ^ 6):gsub("%.0", "") .. table.concat(B, "\n") .. "\n")
  nf("config.csv", "*,units,ft\n*,climb,50\nWhip Tail,rxSensor,ADC2\n")
end
