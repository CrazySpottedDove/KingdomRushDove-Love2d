-- Run with the embedded LuaJIT CLI, both with and without -joff.
-- Grow the intern table while only a pin keeps the initial keys alive.
local gc = require "gc"
local new = require "table.new"
local function check(t, p, n)
    for i = 1, n do assert(t[p .. i] == "value\0" .. i) end
end
local function make(p, n)
    local t = new(0, n)
    for i = 1, n do t[p .. i] = "value\0" .. i end
    return t
end
local _, cycles = gc.status()
local weak = setmetatable({}, {__mode="v"})
do
    local a = make("pin:", 8192)
    weak[1] = a
    assert(gc.pin(a))
    assert(gc.isPinned(a))
end
for r = 1, 8 do
    local n = 8192 + (r % 4) * 4096
    local p = "temp:" .. r .. ":"
    local b = make(p, n)
    gc.step(0)
    check(weak[1], "pin:", 8192)
    check(b, p, n)
    if r == 4 then
        assert(gc.unpin(weak[1]))
        assert(gc.pin(weak[1]))
    end
end
assert(select(2, gc.status()) > cycles)
gc.collect()
check(weak[1], "pin:", 8192)
assert(gc.unpin(weak[1]))
gc.collect()
gc.collect()
assert(weak[1] == nil)
print("pass", jit.version, jit.arch)
