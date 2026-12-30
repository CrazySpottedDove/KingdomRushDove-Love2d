-- Dev probe for a disposable wave runner. Never retain the template graph.
local ffi = require("ffi")
local clock = assert(jit.doveclock)
local tag = assert(jit.dovetag)
local P = {}
local rows = ffi.typeof("struct { double count, wall, gc, compiler, longest; }[?]")
local groups, frames, ticks, capacity = {}, {}, 0, 0

-- Follow only raw table keys and values. Shared descendants count once.
function P.templates(db)
    local seen, total, added = {}, 0, 0
    local function visit(t)
        if seen[t] then return end
        seen[t] = true
        total = total + 1
        if not tag(t, true) then added = added + 1 end
        for k, v in next, t do
            if type(k) == "table" then visit(k) end
            if type(v) == "table" then visit(v) end
        end
    end
    visit(db.entities)
    local entities = total
    visit(db.components)
    return entities, total - entities, total, added
end

function P.start(maxTicks)
    capacity = maxTicks
    P.frame = 0
end

function P.tick()
    if not P.frame then return end
    ticks = ticks + 1
    assert(ticks <= capacity)
    frames[ticks] = P.frame
end

local function record(r, elapsed, gc, compiler)
    r.count = r.count + 1
    r.wall = r.wall + elapsed
    r.gc = r.gc + gc
    r.compiler = r.compiler + compiler
    if elapsed > r.longest then r.longest = elapsed end
end

-- Sections must end in the same resume. Nested calls belong to the outer one.
local active, depth = false, 0
local row, started, gc0, jit0
P.created = {}

function P.enter(key)
    if not active then return end
    depth = depth + 1
    if depth ~= 1 then return end
    local group = groups[key]
    if not group then
        group = { [P.enter] = rows(capacity) }
        groups[key] = group
    end
    row = group[P.enter][ticks - 1]
    started, gc0, jit0 = clock()
end

function P.leave(...)
    if not active then return ... end
    depth = depth - 1
    if depth == 0 then
        local now, gc, compiler = clock()
        record(row, now - started, gc - gc0, compiler - jit0)
    end
    return ...
end

function P.wrap(key, fn)
    return function(...)
        P.enter(key)
        return P.leave(fn(...))
    end
end

function P.copy(name)
    if active then P.created[#P.created + 1] = name end
    P.enter("@quickcopy")
end

local resume = coroutine.resumeWithStatus
function P.resume(co, e, store)
    if not P.frame then return resume(co, e, store) end
    local name, fn = e.template_name, e.main_script.update
    local group = groups[name]
    if not group then
        group = {}
        groups[name] = group
    end
    local data = group[fn]
    if not data then
        data = rows(capacity)
        group[fn] = data
    end
    local r = data[ticks - 1]
    active = true
    local t, g, j = clock()
    local status, err = resume(co, e, store)
    local t1, g1, j1 = clock()
    active = false
    assert(depth == 0, "profile section spanned a yield")
    record(r, t1 - t, g1 - g, j1 - j)
    return status, err
end

-- Write only after the frame loop. Times are raw ticks from jit.doveclock.
function P.write(file)
    P.frame = nil
    assert(ticks > 0)
    file:write("tick\tframe\ttemplate\tentry\tcount\twall\tgc\tcompiler\tlongest\n")
    for name, group in pairs(groups) do
        for fn, data in pairs(group) do
            local info = debug.getinfo(fn, "S")
            local entry = info.short_src .. ":" .. info.linedefined
            for i = 1, ticks do
                local r = data[i - 1]
                if r.count > 0 then
                    file:write(i, "\t", frames[i], "\t", name, "\t", entry, "\t",
                        r.count, "\t", r.wall, "\t", r.gc, "\t", r.compiler, "\t", r.longest, "\n")
                end
            end
        end
    end
end

return P
