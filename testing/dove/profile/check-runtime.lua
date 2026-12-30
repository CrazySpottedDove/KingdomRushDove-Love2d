-- Run with the embedded LuaJIT CLI in either profile.
local ffi = require("ffi")
local pin, unpin = assert(table.gcpin), assert(table.gcunpin)
local clone = assert(table.clonetree)
local function fallback(v)
    if type(v) == "cdata" then return ffi.new(ffi.typeof(v), v) end
    return { v = v.v }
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
        data = ffi.new("int[1]", 17)
    }
    src.self = src
    local refs = setmetatable({src, key, shared}, {__mode = "v"})
    return pin(src, shared), refs
end

local function graph()
    local handle, refs = snapshot()
    twice()
    local root, key, old = refs[1], refs[2], refs[3]
    assert(root and key and old and root[key] == old and root.self == root)
    assert(root.weak[1] == nil and root.f() == 5 and root.mt.default == 42 and root.data[0] == 17)
    local shared = root.inner
    local handle2 = pin(shared)
    root[key] = nil
    root[0] = nil
    root.self = nil
    local new = {v = 77}
    shared.box = new
    local copy = clone(root, fallback)
    assert(copy.data[0] == 17 and copy.mt.v == 9 and copy.inner.box.v == 77)
    copy.data[0] = 23
    assert(root.data[0] == 17)
    twice()
    assert(refs[3] and root.inner.box == new)
    assert(unpin(handle) and not unpin(handle))
    twice()
    assert(shared.box.v == 77 and unpin(handle2))
    return refs
end

local refs = graph()
twice()
assert(not refs[1] and not refs[2] and not refs[3])
assert(not pcall(pin) and not pcall(pin, {}, 1) and not unpin({}))

local function store(t, i)
    t.v = {i, "string" .. i}
end
jit.opt.start("hotloop=3", "hotexit=3")
local inputs = {}
for i = 1, 4096 do inputs[i] = {v = {}} end
local handle = pin(inputs)
for i = 1, #inputs do store(inputs[i], i) end
twice()
for i = 1, #inputs do
    local v = inputs[i].v
    assert(v[1] == i and v[2] == "string" .. i)
end
assert(unpin(handle))

collectgarbage("setstepmul", 1)
for i = 1, 500 do
    collectgarbage("step", 1)
    local t = {nested = {}, a = 0}
    local id = pin(t)
    collectgarbage("step", 1)
    rawset(t.nested, i, {a = i})
    table.insert(t, {i})
    setmetatable(t, {__index = {k = i}})
    collectgarbage("step", 1)
    if i % 13 == 0 then twice() end
    assert(unpin(id))
    assert(t.nested[i].a == i and t[1][1] == i and t.k == i)
end

local clean = {inner = {k = 1}, dirty = {}}
twice()
if jit.dovetag then
    jit.dovestats(true)
    jit.dovetag(clean, true)
    jit.dovetag(clean.inner, true)
    jit.dovetag(clean.dirty, true)
end
local token = pin(clean)
if jit.dovescan then
    local _, _, n = jit.dovescan(true)
    twice()
    local _, _, after = jit.dovescan()
    assert(after == n)
    clean.dirty.child = {123}
    twice()
    local _, _, mutated = jit.dovescan()
    assert(mutated == after + 2 and clean.dirty.child[1] == 123)
    assert(unpin(token))
    twice()
    local _, _, restored = jit.dovescan(false)
    assert(restored == mutated + 6)
else
    assert(unpin(token))
end
pin({remain = true}) -- VM close must release outstanding pins.
print("Template pinning, mutation, release and cloning OK")
