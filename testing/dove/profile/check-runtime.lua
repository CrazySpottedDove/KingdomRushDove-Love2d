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
do
    local key = {}
    local t = setmetatable({[0]=false, 7, [9]=value(2), [key]=hooked, removed=5}, {__index={x=9}})
    t.removed = nil
    t.self = t
    assert(pin(t))
    local copy, keys, values = table.clone(t), table.keys(t), table.collect(t)
    assert(unpin(t) and not gc.isPinned(copy))
    collectgarbage()
    assert(getmetatable(copy) == nil and copy.self == t and copy[key] == hooked)
    local i = 0
    for k, v in pairs(t) do
        i = i+1
        assert(rawequal(keys[i], k) and rawequal(values[i], v) and rawequal(copy[k], v))
    end
    assert(i == 5 and #keys == i and #values == i and table.nkeys(copy) == i)
    assert(#table.keys({}) == 0 and #table.collect({}) == 0 and table.nkeys({}) == 0)
end
local _, start = gc.status()
gc.collect()
local active, last = gc.status()
assert(not active and last == start+1 and gc.count() > 0)
collectgarbage()
assert(select(2, gc.status()) == last+1)
last = last+1
repeat until gc.step(1)
assert(select(2, gc.status()) == last+1)

if jit.dovegc then
    jit.dovestats(true)
    gc.collect()
    local before = select(12, jit.dovegc())
    collectgarbage()
    assert(select(12, jit.dovegc()) == before, "Idle full GC ran a redundant sweep")
    jit.dovestats(false)
end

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

-- Check detachment, overlapping owners, and first writes after detachment.
local function permanent()
    local shared = {child = {}, value = vec(7, 9), label = ""}
    local first, second = {shared}, {shared}
    local weak = setmetatable({shared, first, second}, {__mode = "v"})
    for i = 1, 512 do shared["atlas:" .. i] = {i} end
    twice()
    assert(pin(first) and pin(second))
    twice()
    if jit.dovepins then
        local tables, dirty, refs, detached, swept, strings = jit.dovepins()
        assert(tables == 516 and dirty == 0 and detached >= tables)
        twice()
        local _, _, r, d, s, h = jit.dovepins()
        assert(r == refs and d == detached and s == swept and h == strings)
    end
    assert(unpin(first))
    first = nil
    twice()
    assert(not weak[2] and shared.value.y == 9)
    if jit.dovepins then
        local tables, dirty, refs, _, swept = jit.dovepins()
        assert(tables == 515 and dirty == 0)
        local _, _, capacity, _, buckets, chains = jit.dovesweep()
        repeat until gc.step(1)
        local _, _, _, _, visited, active = jit.dovesweep()
        assert(visited - buckets == capacity)
        assert(active > chains and active - chains < capacity)
        local _, _, r, _, s = jit.dovepins()
        assert(r == refs and s == swept)
    end
    shared.child.new = {v = 77}
    twice()
    assert(shared.child.new.v == 77)
    if jit.dovepins then
        local tables, dirty, refs = jit.dovepins()
        assert(tables == 515 and dirty == 1)
        gc.collect()
        assert(select(3, jit.dovepins()) == refs + 1)
    end
    -- Force string table growth and shrinking while static keys are interned.
    local strings = {}
    for i = 1, 16384 do strings[i] = "temporary:" .. i end
    strings = nil
    twice()
    for i = 1, 512 do assert(shared["atlas:" .. i][1] == i) end
    assert(unpin(second))
    if jit.dovepins then assert(jit.dovepins() == 0) end
    return weak
end
local released = permanent()
twice()
assert(not next(released))

-- Mutate a detached table during marking, then cancel marking with full GC.
local function interrupt()
    local root = {nested = {}}
    assert(pin(root))
    twice()
    assert(not gc.step() and gc.status())
    root.nested.v = {11}
    twice()
    assert(root.nested.v[1] == 11)
    setmetatable(root, {__index = {n = 9}})
    repeat until gc.step(1)
    twice()
    assert(root.n == 9 and unpin(root))
end
interrupt()

-- Transfer a dirty table twice. The old values must stay alive until the
-- last unpin, even if a finalizer is registered after detachment.
local function ownership()
    local count = 0
    local function finish() count = count + 1 end
    local shared = {ffi.gc(ffi.new("int[1]"), finish), ffi.new("int[1]")}
    local a, b, c = {shared}, {shared}, {shared}
    assert(pin(a) and pin(b) and pin(c))
    twice()
    ffi.gc(shared[2], finish)
    shared[1], shared[2] = {42}, nil
    twice()
    assert(unpin(a))
    twice()
    assert(unpin(b))
    twice()
    assert(count == 0 and shared[1][1] == 42)
    assert(unpin(c))
    return function() return count end
end
local finalized = ownership()
twice()
assert(finalized() == 2)

-- All userdata live, then garbage at the head and deep in the list.
local function separation()
    local live, order, revived = {}, {}, nil
    local function make(i)
        local u = newproxy(true)
        getmetatable(u).__gc = function(self)
            order[#order + 1] = i
            if i == 1 then revived = self end
        end
        return u
    end
    for i = 1, 128 do live[i] = make(i) end
    twice()
    local inspect = jit.dovesweep
    if inspect then jit.dovestats(true) end
    local checks = inspect and select(4, inspect())
    repeat until gc.step(1)
    if inspect then assert(select(4, inspect()) == checks) end
    assert(#order == 0)
    live[128] = nil
    repeat until gc.step(1)
    assert(#order == 1 and order[1] == 128)
    if inspect then assert(select(4, inspect()) == checks + 1) end
    live[1], live[66] = nil, nil
    repeat until gc.step(1)
    assert(order[2] == 66 and order[3] == 1 and revived)
    revived = nil
    twice()
    assert(#order == 3)
    -- Allocate during marking, then interrupt it with a full collection.
    assert(not gc.step() and gc.status())
    live[129] = make(129)
    live[130] = make(130)
    live[129] = nil
    twice()
    assert(#order == 4 and order[4] == 129)
    live = nil
    twice()
    assert(#order == 130)
end
separation()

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
