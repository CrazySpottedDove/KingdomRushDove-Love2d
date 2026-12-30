-- Run with the embedded LuaJIT CLI in either profile.
local ffi = require("ffi")
local gc = require("gc")
local pin, unpin = gc.pin, gc.unpin
local clone = assert(table.deepclone)
assert(_G.gc == nil and gc == require("gc"))
local vec = ffi.metatype("struct { double x, y; }", {__clone = true})
local value = ffi.metatype("struct { int n; }", {
    __index = {clone = function(x) return ffi.new(ffi.typeof(x), x.n+1) end}
})
local custom = ffi.metatype("struct { int n; }", {
    __clone = function(x) return x.n+2 end
})
local plain = ffi.metatype("struct { int n; }", {__index = {}})
local inherited = ffi.metatype("struct { int n; }", {
    __index = setmetatable({}, {__index = {}})
})
local object = inherited(3)
assert(clone(object) == object)
local opaque = plain(3)
assert(clone(opaque) == opaque and clone(custom(1)) == 3)
assert(clone(value(4)).n == 5 and clone(false) == false and clone(nil) == nil)
local hooked = setmetatable({v=3}, {__clone=function(t)
    gc.collect()
    return {x=t.v+1}
end})
assert(clone({hooked})[1].x == 4)
assert(not pcall(clone, setmetatable({}, {__clone=function() error("hook") end})))
local _, start = gc.status()
gc.collect()
local active, last = gc.status()
assert(not active and last == start+1 and gc.count() > 0)
collectgarbage()
assert(select(2, gc.status()) == last+1)
last = last+1
repeat until gc.step(1)
assert(select(2, gc.status()) == last+1)

local function twice()
    collectgarbage()
    collectgarbage()
end

local function snapshot()
    local key, shared = {}, { tag = "original" }
    local weak = setmetatable({{}}, {__mode = "v"})
    local up = {n = 5}
    local src = {
        [key] = shared, [0] = shared, weak = weak, inner = { box = shared },
        f = function() return up.n end,
        mt = setmetatable({v = 9}, {__index = {default = 42}}),
        data = vec(17, 5)
    }
    src.self = src
    local refs = setmetatable({src, key, shared}, {__mode = "v"})
    assert(pin(src) and not pin(src) and gc.isPinned(src))
    assert(not gc.isPinned(shared))
    return refs
end

local function graph()
    local refs = snapshot()
    twice()
    local root, key, old = refs[1], refs[2], refs[3]
    assert(root and key and old and root[key] == old and root.self == root)
    assert(root.weak[1] == nil and root.f() == 5 and root.mt.default == 42 and root.data.x == 17)
    local shared = root.inner
    assert(pin(shared))
    root[key] = nil
    root[0] = nil
    root.self = nil
    local new = {v = 77}
    shared.box = new
    local copy = clone(root)
    assert(copy.data.x == 17 and copy.mt.v == 9 and copy.inner.box.v == 77)
    copy.data.x = 23
    assert(root.data.x == 17)
    twice()
    assert(refs[3] and root.inner.box == new)
    assert(unpin(root) and not unpin(root) and not gc.isPinned(root))
    twice()
    assert(shared.box.v == 77 and unpin(shared))
    return refs
end

local refs = graph()
twice()
assert(not refs[1] and not refs[2] and not refs[3])
assert(not pcall(pin) and not pcall(pin, 1) and not unpin({}))

local function store(t, i)
    t.v = {i, "string" .. i}
end
jit.opt.start("hotloop=3", "hotexit=3")
local inputs = {}
for i = 1, 4096 do inputs[i] = {v = {}} end
assert(pin(inputs))
for i = 1, #inputs do store(inputs[i], i) end
twice()
for i = 1, #inputs do
    local v = inputs[i].v
    assert(v[1] == i and v[2] == "string" .. i)
end
assert(unpin(inputs))

collectgarbage("setstepmul", 1)
for i = 1, 500 do
    collectgarbage("step", 1)
    local t = {nested = {}, a = 0}
    assert(pin(t))
    collectgarbage("step", 1)
    rawset(t.nested, i, {a = i})
    table.insert(t, {i})
    setmetatable(t, {__index = {k = i}})
    collectgarbage("step", 1)
    if i % 13 == 0 then twice() end
    assert(unpin(t))
    assert(t.nested[i].a == i and t[1][1] == i and t.k == i)
end

-- Remove both a pending and an in-progress snapshot during propagation.
local more = {inputs[1]}
assert(pin(inputs) and pin(more))
gc.collect()
assert(not gc.step() and gc.status())
assert(unpin(inputs) and unpin(more))
repeat until gc.step(16)
twice()
assert(inputs[4096].v[1] == 4096 and more[1].v[2] == "string1")
for i = 1, 3 do
    assert(pin(inputs))
    gc.collect()
    inputs[1].v = {i}
    assert(pin(more))
    inputs[1].v = {i+1}
    repeat until gc.step(16)
    assert(inputs[1].v[1] == i+1)
    assert(unpin(more) and unpin(inputs))
end

local clean = {inner = {k = 1}, dirty = {}}
twice()
if jit.dovetag then
    jit.dovestats(true)
    jit.dovetag(clean, true)
    jit.dovetag(clean.inner, true)
    jit.dovetag(clean.dirty, true)
end
assert(pin(clean))
if jit.dovescan then
    local _, _, n = jit.dovescan(true)
    twice()
    local _, _, after = jit.dovescan()
    assert(after == n)
    clean.dirty.child = {123}
    twice()
    local _, _, mutated = jit.dovescan()
    assert(mutated == after + 2 and clean.dirty.child[1] == 123)
    assert(unpin(clean))
    twice()
    local _, _, restored = jit.dovescan(false)
    assert(restored == mutated + 6)
else
    assert(unpin(clean))
end
-- Only net growth since the last completed cycle can start idle work.
local function idle()
    local padding = ffi.new("uint8_t[?]", 512*1024)
    local pause = collectgarbage("setpause", 1000)
    gc.collect()
    local _, baseline = gc.status()
    local small = ffi.new("uint8_t[?]", 1024*1024)
    assert(not gc.stepFor(0.1) and not gc.status())
    local large = ffi.new("uint8_t[?]", 2*1024*1024)
    assert(not gc.stepFor(0) and not gc.stepFor(-1) and not gc.stepFor(0/0))
    assert(not gc.status() and select(2, gc.status()) == baseline)
    local before = jit.dovestats and jit.dovestats(true)
    local done = gc.stepFor(0.000001)
    assert(done or gc.status())
    for i = 1, 1000 do
        if done then break end
        done = gc.stepFor(0.001)
    end
    assert(done and not gc.status() and select(2, gc.status()) == baseline+1)
    if before then assert(jit.dovestats() > before) end
    assert(not gc.stepFor(0.1) and not gc.status())
    assert(not gc.step() and gc.status())
    collectgarbage("stop")
    assert(not gc.stepFor(0.1) and gc.status())
    collectgarbage("restart")
    for i = 1, 1000 do
        if gc.stepFor(0.001) then break end
    end
    assert(not gc.status() and select(2, gc.status()) == baseline+2)
    assert(padding[0] == 0 and small[0] == 0 and large[0] == 0)
    collectgarbage("setpause", pause)
end
idle()
pin({remain = true}) -- VM close must release outstanding pins.
print("Template pinning, mutation, release and cloning OK")
