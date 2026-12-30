-- Run with the patched LuaJIT CLI and -joff. Keep automatic GC enabled.
local now = os.clock
if jit.os == "Windows" then
    local ffi = require "ffi"
    ffi.cdef[[
        int __stdcall QueryPerformanceFrequency(int64_t *);
        int __stdcall QueryPerformanceCounter(int64_t *);
    ]]
    local ticks = ffi.new("int64_t[1]")
    assert(ffi.C.QueryPerformanceFrequency(ticks) ~= 0)
    local hz = tonumber(ticks[0])
    now = function()
        ffi.C.QueryPerformanceCounter(ticks)
        return tonumber(ticks[0]) / hz
    end
end

assert(collectgarbage("isrunning"))
print("dynamic pinned garbage us/cycle")
local gc = require "gc"
local new = require "table.new"
local function fill(n, p)
    local t = new(n, 0)
    for i = 1, n do t[i] = p .. i end
    return t
end
local function run(live, pinned, dead)
    local a,b = fill(live, "dyn:"), fill(pinned, "pin:")
    if pinned > 0 then assert(gc.pin(b)) end
    gc.collect()
    gc.collect()
    local time, rounds = 0, 15
    for i = -2, rounds do
        if dead > 0 then fill(dead, "temp:") end
        local active, before = gc.status()
        assert(not active)
        local t0 = now()
        repeat until gc.step(1048576)
        local dt = now() - t0
        assert(select(2, gc.status()) == before + 1)
        if i > 0 then time = time + dt end
    end
    assert(#a == live and #b == pinned)
    if pinned > 0 then assert(gc.unpin(b)) end
    print(live, pinned, dead, time * 1e6 / rounds)
end
run(4000, 0, 0)
run(45000, 0, 0)
run(22500, 22500, 0)
run(3000, 42000, 0)
run(0, 45000, 0)
run(20000, 16000, 9000)
