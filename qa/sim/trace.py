"""Makes a card's copy of main.lua say which callback Ethos cut off ("Max
instructions count reached") or which one failed, and in what state.

    trace.py <ThrowTrn folder on the card>
"""
import sys

p = sys.argv[1] + "/main.lua"
s = open(p, encoding="utf-8").read()
head = '''local rawpcall = pcall
local function pcall(f, ...)
  local r = table.pack(rawpcall(f, ...))
  if not r[1] then print("QA failed: " .. tostring(r[2])) end
  return table.unpack(r, 1, r.n)
end
'''
tail = '''
local function traced(name, f)
  local was
  return function(...)
    if was then print("QA cut off: " .. name .. " " .. was) end
    local S = core and core.S
    was = not S and "no modules" or (S.load and "loading " .. tostring(S.load.stage) .. (S.load.done and " done" or "") or "steady")
      .. (S.launches and #S.launches > 0 and " with throws" or "")
    local r = table.pack(f(...))
    was = nil
    return table.unpack(r, 1, r.n)
  end
end
widgetCreate, widgetPaint = traced("create", widgetCreate), traced("paint", widgetPaint)
widgetWakeup, widgetEvent = traced("wakeup", widgetWakeup), traced("event", widgetEvent)
'''
mark = "return { init = init }"
assert s.count(mark) == 1
open(p, "w", encoding="utf-8").write(head + s.replace(mark, tail + mark))
