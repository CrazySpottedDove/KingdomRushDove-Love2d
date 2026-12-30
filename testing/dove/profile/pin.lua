-- Run after the wave, with no more game updates or profiling counters.
local gc = require("gc")
return function(db, report)
    local clock = jit.doveclock
    local ms = 1000 / select(11, jit.dovestats())
    local function sample(index, pinned)
        gc.unpin(db.entities)
        gc.unpin(db.components)
        collectgarbage()
        local start = clock()
        if pinned then
            gc.pin(db.entities)
            gc.pin(db.components)
        end
        local build = clock() - start
        collectgarbage()
        collectgarbage()
        local heap = collectgarbage("count")
        local t = clock()
        for i = 1, 6 do
            repeat until gc.step(64)
        end
        report("cycles", index, tostring(pinned), build * ms, (clock() - t) * ms / 6, heap)
    end
    for i = 0, 4 do
        sample(i, false)
        sample(i, true)
        sample(i, true)
        sample(i, false)
    end
end
