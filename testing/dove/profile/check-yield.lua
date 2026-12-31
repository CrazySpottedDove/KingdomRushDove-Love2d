-- Run with the embedded LuaJIT CLI, with the JIT enabled.
local traceinfo = require("jit.util").traceinfo
local create, resume, yield = coroutine.create, coroutine.resume, coroutine.yield
local limit = 128
jit.opt.start("hotloop=2", "hotexit=2", "maxtrace=" .. limit)
assert(jit.status())

-- Different closures of one prototype must continue with their own upvalues.
local function actor(step)
    local yield = coroutine.yield
    return function(t, n)
        for i = 1, n do
            if t.kind == 1 then
                t.x = t.x + 1
            elseif t.kind == 2 then
                t.x = t.x + 2
            else
                t.x = t.x + 3
            end
            yield()
            t.y = t.y + step
        end
        return t.x, t.y
    end
end

-- Ignore blacklisted stitches, which point back to themselves.
local function shared(exclude)
    local seen = {}
    for i = 1, limit do
        local desc = traceinfo(i)
        if desc and desc.linktype == "stitch" and desc.link ~= 0 and desc.link ~= i then
            local prev = seen[desc.link]
            if prev and desc.link ~= exclude then return desc.link, prev, i end
            seen[desc.link] = i
        end
    end
end

-- A second prototype with identical bytecode and a different caller frame.
local alternate = assert(loadstring(string.dump(actor)))
local function wrapped(f)
    return function(t, n, ...)
        local extra = ...
        local x, y = f(t, n)
        assert(extra == 1)
        return x, y
    end
end

local function fixed()
    local actors, ticks = {}, 320
    for j = 1, 12 do
        local f = (j <= 6 and actor or alternate)(j)
        local run = j % 2 == 0 and wrapped(f) or f
        actors[j] = {kind = j % 3 + 1, x = 0, y = 0, fn = f, co = create(run)}
    end
    local fn, other = actors[1].fn, actors[7].fn
    local remaining
    for i = 1, ticks do
        for j, t in ipairs(actors) do
            -- Extra resume results are discarded at this call site.
            local ok, err = resume(t.co, t, ticks, i)
            assert(ok, err)
            assert(err == nil and t.x == i * t.kind and t.y == (i - 1) * j)
        end
        if i == 80 then
            collectgarbage()
            local target, a, b = shared()
            assert(target, "no shared yield continuation")
            remaining = assert(shared(target), "different prototypes shared a continuation")
            jit.flush(target)
            assert(traceinfo(a).link == 0 and traceinfo(b).link == 0)
            collectgarbage()
        elseif i == 160 then
            assert(shared(remaining), "continuation was not recorded again")
            jit.off(fn)
            jit.off(other)
            collectgarbage()
        elseif i == 180 then
            jit.on(fn)
            jit.on(other)
        elseif i == 240 then
            jit.flush(fn)
        elseif i == 280 then
            jit.flush()
        else
            collectgarbage("step", 1)
        end
    end
    for j, t in ipairs(actors) do
        local ok, x, y = resume(t.co)
        assert(ok and x == ticks * t.kind and y == ticks * j)
    end
end

-- These calls need ordinary LuaJIT stitching, including MULTRES.
local function exchange(t, ...)
    for i = 1, 80 do
        if t.kind == 1 then t.x = t.x + 2 else t.x = t.x + 3 end
        yield()
        local a, b = yield(i, ...)
        t.x = t.x + a + b
        t.out = {yield()}
    end
end

local function variable()
    jit.flush()
    for j = 1, 4 do
        local t = {kind = j % 2, x = 0}
        local co = create(exchange)
        assert(resume(co, t, j, j + 1))
        for i = 1, 80 do
            local ok, n, a, b = resume(co)
            assert(ok and n == i and a == j and b == j + 1)
            assert(resume(co, 10, 20))
            assert(t.x == i * (33 - t.kind))
            assert(resume(co, j, nil, i))
            assert(t.out[1] == j and t.out[2] == nil and t.out[3] == i)
        end
        assert(coroutine.status(co) == "dead")
    end
    assert(not shared())
end

jit.off(fixed)
jit.off(shared)
jit.off(variable)
jit.flush()
fixed()
variable()
print("yield stitching OK")
