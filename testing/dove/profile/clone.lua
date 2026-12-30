-- Compare identical templates, outside the wave and without timed GC cycles.
local ffi = require("ffi")
local fast = assert(table.deepclone)
local function slow(t)
    if type(t) == "table" then
        local out = {}
        for k, v in pairs(t) do out[k] = slow(v) end
        return out
    elseif type(t) == "cdata" and t.clone then
        return t:clone()
    end
    return t
end
local function quickcopy(t)
    local out = {}
    for k, v in pairs(t) do out[k] = slow(v) end
    return out
end

local fields = {
    vec2 = {"x", "y"},
    nav_path = {"pi", "spi", "ni", "dir"},
    timed = {"duration", "runs", "sprite_id"},
    heading = {"angle"},
    nav_rally = {"pos", "center", "immune_to", "requires_node_nearby", "new"},
    constant_spiked_armor = {"value", "damage_type"}
}

local function equivalent(a, b)
    assert(type(a) == type(b))
    if type(a) == "table" then
        assert(not rawequal(a, b) and getmetatable(a) == getmetatable(b))
        for k, v in pairs(a) do equivalent(v, b[k]) end
        for k in pairs(b) do assert(a[k] ~= nil) end
    elseif type(a) == "cdata" then
        assert(ffi.istype(ffi.typeof(a), b))
        for ct, keys in pairs(fields) do
            if ffi.istype(ct, a) then
                for _, k in ipairs(keys) do equivalent(a[k], b[k]) end
                return
            end
        end
        error("unverified cdata type " .. tostring(ffi.typeof(a)))
    else
        assert(rawequal(a, b) or a ~= a and b ~= b)
    end
end

return function(db, names, report)
    local sequence, counts = {}, {}
    for i, name in ipairs(names) do
        sequence[i] = assert(db.entities[name])
        counts[name] = (counts[name] or 0) + 1
    end
    assert(#sequence > 0)
    for name, count in pairs(counts) do report("copies", name, count) end
    local tested = 0
    for name, template in pairs(db.entities) do
        local ok, err = pcall(equivalent, quickcopy(template), fast(template))
        assert(ok, name .. " " .. tostring(err))
        tested = tested + 1
    end
    report("verified", tested, #sequence)
    local clock = jit.doveclock
    local ms = 1000 / select(11, jit.dovestats())
    local function run(index, fn)
        collectgarbage("collect")
        collectgarbage("stop")
        local kb = collectgarbage("count")
        local start = clock()
        for i = 1, #sequence do fn(sequence[i]) end
        local elapsed = (clock() - start) * ms
        local delta = collectgarbage("count") - kb
        collectgarbage("restart")
        report("clone", index, fn == fast and "native" or "lua", elapsed, delta)
    end
    for i = 0, 4 do
        run(i, quickcopy)
        run(i, fast)
        run(i, fast)
        run(i, quickcopy)
    end
end
