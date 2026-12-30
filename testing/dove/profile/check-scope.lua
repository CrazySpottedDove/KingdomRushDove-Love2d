-- Run with the Dev LuaJIT CLI. No game data or graphics device required.
local ffi = require("ffi")
local tag, scan = assert(jit.dovetag), assert(jit.dovescan)
local clone = assert(table.clonetree)
local function fallback(t)
    if type(t) == "cdata" then return t:clone() end
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = fallback(v) end
    return out
end

local weak = setmetatable({}, {__mode = "v"})
local function transient()
    local t = {}
    assert(not tag(t, true))
    weak[1] = t
end
transient()
collectgarbage()
assert(not weak[1])

local strong = {1, 2, 3}
local kv = setmetatable({1, 2, 3}, {__mode = "kv"})
jit.dovestats(true)
assert(not tag(strong, true))
collectgarbage()
local _, _, n, slots = scan(true)
collectgarbage()
local _, _, n1, slots1 = scan()
assert(n1 == n + 1 and slots1 > slots)
assert(tag(strong, false) and not tag(strong))
tag(kv, true)
collectgarbage()
local _, _, n2, slots2 = scan(false)
assert(n2 == n1 + 2 and slots2 == slots1 and tag(kv, false))

local vec = ffi.metatype("struct { double x, y; }", {
    __index = {clone = function(t) return ffi.new(ffi.typeof(t), t.x, t.y) end}
})
local shared, key = {v = vec(1, 2)}, {}
local src = {shared, [0] = shared, [11] = false, [key] = shared, named = shared,
             mt = setmetatable({answer = 42}, {}), fn = fallback}
tag(src, true)
local function stressed(t)
    collectgarbage("collect")
    return fallback(t)
end
for i = 1, 1000 do
    local dst = clone(src, i == 1 and stressed or fallback)
    assert(not tag(dst) and tag(src) and dst.fn == fallback)
    assert(dst[11] == false and dst.mt.answer == 42 and not getmetatable(dst.mt))
    assert(dst[0] ~= dst.named and dst[1] ~= dst[key] and dst[1] ~= shared)
    dst.named.v.x = 5
    assert(dst[0].v.x == 1 and dst[key].v.x == 1 and shared.v.x == 1)
    for j = 1, 60 do dst[j] = j end
    assert(dst[key].v.y == 2)
end
local cycle = {}
cycle.next = cycle
assert(not pcall(clone, cycle, fallback))
assert(not pcall(clone, src, function() error("callback") end))
local stop = jit.doveclock()
assert(jit.dovestats(false) > 0 and stop > 0)

-- Exhaust a small cache with independent bytecode prototypes.
jit.flush()
jit.opt.start("maxtrace=8", "hotloop=2")
jit.dovestats(true)
local limit, code, roots, sides, stitched = jit.dovetraces()
local compiled, _, flushed = select(7, jit.dovestats())
for i = 1, 96 do
    assert(loadstring("local n=0 for j=1,20 do n=n+j end return n+" .. i))()
end
local done, _, count = select(7, jit.dovestats(false))
local l, c, r, s, t = jit.dovetraces()
assert(l > limit and c == code and count - flushed == l - limit)
assert(done - compiled == r - roots + s - sides + t - stitched)
print("Dev GC labels, template cloning and trace counters OK")
