-- The question of the day: which of the two modes this screen should show.
-- Loaded only on a day it is still to be answered, and let go after that.
-- Spec: the approved mock-up (first screen).

local host = ...
local ask = { dirty = true }

local TILES = {
  { mode = "tt", key = 1, lines = { "Launch heights", "Average of each set", "Setup changes" } },
  { mode = "nf", key = 3, lines = { "Flight time and max", "Recap after a good one", "Badges and records" } },
}
local FONTS = { mid = { "FONT_L", "FONT_STD", "FONT_S" }, std = { "FONT_STD", "FONT_M", "FONT_S" },
                small = { "FONT_S" }, tiny = { "FONT_XS", "FONT_S" } }
local sel = host.mode() == "nf" and 2 or 1
local rects = {}
local EVT_TOUCH_CAT = rawget(_G, "EVT_TOUCH") or 1
local TOUCH_END_VAL = rawget(_G, "TOUCH_END") or 16641

local function font(size)
  for _, name in ipairs(FONTS[size]) do
    local f = rawget(_G, name)
    if f ~= nil and pcall(lcd.font, f) then break end
  end
  local _, th = lcd.getTextSize("8")
  return math.ceil(th)
end

-- A smaller cell never asks: it opens the mode used last.
function ask.fits(w, h) return w >= 440 and h >= 240 end

function ask.paint(w, h, draw, last)
  ask.dirty = false
  local p, m = draw.palette(), draw.metrics(w, h)
  local text, right = draw.textAt, nil
  function right(x, y, t) text(x - lcd.getTextSize(t), y, t) end
  draw.clear(w, h, p)

  local th, pad = m.th, m.pad
  local rowH, kw = th + 4 + pad * 2, math.floor(w / 4)
  rects = {}
  for i = 1, 4 do
    local x = (i - 1) * kw
    local on = i == 1 or i == 3
    if on then
      lcd.color(p.line)
      lcd.drawRectangle(x + 2, 0, kw - 4, rowH - pad, 1)
      font("tiny")
      text(x + 6, 2, "FS" .. i)
      rects[#rects + 1] = { x = x, y = 0, w = kw, h = rowH, tile = (i + 1) / 2 }
    end
    font("small")
    lcd.color(on and p.dim or p.line)
    local t = on and "PICK" or "--"
    text(x + math.floor((kw - lcd.getTextSize(t)) / 2), pad, t)
  end

  local x0 = pad * 3
  local midH = font("mid")
  local y = rowH + 10
  local title = "What should this screen show today?"
  if lcd.getTextSize(title) > w - x0 * 2 then font("std") end
  lcd.color(p.text)
  text(x0, y, title, w - x0 * 2)
  y = y + midH + 18

  local notes = { "Launch without picking and it opens the last one you used.",
                  "Both record every throw. Switch later with CFG." }
  local noteSize = "small"
  local noteH = font(noteSize)
  if lcd.getTextSize(notes[1]) > w - x0 * 2 then noteSize = "tiny"; noteH = font(noteSize) end
  local notesY = h - (noteH + 6) * 2 - 8
  local tileH = notesY - 14 - y
  local gap = pad * 3
  local tw = math.floor((w - x0 * 2 - gap) / 2)
  local lineH = math.min(36, math.floor((tileH - midH - 24) / 3))
  local lineFont = (font("std") <= lineH) and "std" or "tiny"
  for i, t in ipairs(TILES) do
    local x = x0 + (i - 1) * (tw + gap)
    lcd.color(i == sel and p.text or p.line)
    lcd.drawRectangle(x, y, tw, tileH, i == sel and 3 or 1)
    font("mid")
    lcd.color(p.text)
    text(x + 16, y + 14, host.name(t.mode), tw - 20)
    if t.mode == last and not host.asksFirstTime() then
      font("tiny")
      lcd.color(p.dim)
      right(x + tw - 16, y + 21, "LAST TIME")
    end
    font(lineFont)
    lcd.color(p.dim)
    for j, l in ipairs(t.lines) do text(x + 16, y + 14 + midH + 10 + (j - 1) * lineH, l, tw - 24) end
    rects[#rects + 1] = { x = x, y = y, w = tw, h = tileH, tile = i }
  end

  font(noteSize)
  lcd.color(p.dim)
  text(x0, notesY, notes[1], w - x0 * 2)
  text(x0, notesY + noteH + 6, notes[2], w - x0 * 2)
end

local function pick(i) host.answer(TILES[i].mode) end

function ask.press(fs)
  for i, t in ipairs(TILES) do if t.key == fs then pick(i) end end
end

function ask.event(value, x, y, category)
  if category == EVT_TOUCH_CAT then
    if value == TOUCH_END_VAL then
      for _, r in ipairs(rects) do
        if x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h then pick(r.tile) break end
      end
    end
    return true
  end
  if value == KEY_ROTARY_RIGHT or value == KEY_ROTARY_LEFT then
    sel = 3 - sel
    ask.dirty = true
    lcd.invalidate()
    return true
  end
  if value == KEY_ENTER_BREAK then pick(sel) return true end
  return false                              -- RTN is Ethos's
end

return ask
