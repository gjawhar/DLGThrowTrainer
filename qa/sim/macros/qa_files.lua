-- What Ethos's file calls really return (QA macro for the FrSky simulator).
-- Prints "QA file ..." lines. Works in its own folder with made-up text.
local function show(...)
  local n, t = select("#", ...), {}
  for i = 1, n do
    local v = select(i, ...)
    if type(v) == "table" then
      local k = {}
      for a, b in pairs(v) do k[#k + 1] = tostring(a) .. "=" .. tostring(b) end
      table.sort(k); v = "{" .. table.concat(k, " ") .. "}"
    end
    t[i] = type(v) == "userdata" and "userdata" or tostring(v)
  end
  return n .. " value(s): " .. table.concat(t, " | ")
end
local function try(name, fn) print("QA file " .. name .. ": " .. show(pcall(fn))) end
local D = "/scripts/ThrowTrn/Files/"
local function put(p, s) local f = io.open(D .. p, "w"); f:write(s); f:close() end
local function get(p)
  local f = io.open(D .. p, "r"); if not f then return "(can't open)" end
  local s = f:read(100); f:close(); return tostring(s)
end
try("version", function() local v = system.getVersion(); return v.board, v.major, v.minor, v.revision end)
for _, n in ipairs({ "stat", "rename", "remove", "mkdir", "time" }) do print("QA file os." .. n .. " is " .. type(os[n])) end
for _, n in ipairs({ "open", "close", "read", "write" }) do print("QA file io." .. n .. " is " .. type(io[n])) end
put("a.txt", "AAA"); put("b.txt", "BBBBB")
try("write returns", function() local f = io.open(D .. "w.txt", "w"); return f:write("xy") end)
try("close returns", function() local f = io.open(D .. "w.txt", "w"); f:write("xy"); return f:close() end)
try("append", function() local f = io.open(D .. "w.txt", "a"); f:write("z"); f:close(); return get("w.txt") end)
try("read at end", function() local f = io.open(D .. "w.txt", "r"); f:read(100); return f:read(100) end)
try("read empty file", function() put("e.txt", ""); local f = io.open(D .. "e.txt", "r"); return f:read(100) end)
try("write on a read handle", function() local f = io.open(D .. "w.txt", "r"); return f:write("q") end)
try("write after close", function() local f = io.open(D .. "w.txt", "a"); f:close(); return f:write("q") end)
try("open missing r", function() return io.open(D .. "none.txt", "r") end)
try("open w in a missing folder", function() return io.open(D .. "nodir/x.txt", "w") end)
try("open a in a missing folder", function() return io.open(D .. "nodir/x.txt", "a") end)
try("stat file", function() return os.stat(D .. "a.txt") end)
try("stat missing", function() return os.stat(D .. "none.txt") end)
try("stat missing folder", function() return os.stat(D .. "nodir/x.txt") end)
try("rename to a new name", function() return os.rename(D .. "a.txt", D .. "c.txt") end)
try("  then", function() return get("a.txt"), get("c.txt") end)
try("rename onto an existing file", function() return os.rename(D .. "b.txt", D .. "c.txt") end)
try("  then", function() return get("b.txt"), get("c.txt") end)
try("rename a missing file", function() return os.rename(D .. "none.txt", D .. "d.txt") end)
try("rename while the file is open", function() put("o.txt", "O"); local f = io.open(D .. "o.txt", "r"); local a, b = os.rename(D .. "o.txt", D .. "o2.txt"); f:close(); return a, b end)
try("remove a file", function() return os.remove(D .. "c.txt") end)
try("  then", function() return get("c.txt") end)
try("remove a missing file", function() return os.remove(D .. "none.txt") end)
try("mkdir", function() return os.mkdir(D .. "dir.csv") end)
try("a folder in a file's place: stat", function() return os.stat(D .. "dir.csv") end)
try("a folder in a file's place: open r", function() return io.open(D .. "dir.csv", "r") end)
try("a folder in a file's place: read", function() local f = io.open(D .. "dir.csv", "r"); return f:read(10) end)
try("replace io.open", function() local o = io.open; io.open = function() return nil, "patched" end; local a, b = io.open("x"); io.open = o; return a, b end)
print("QA file done")
