-- Run after the wave, with no more game updates or profiling counters.
return function(db, report)
    local clock = jit.doveclock
    local ms = 1000 / select(11, jit.dovestats())
    local function sample(index, pinned)
        db:unpin_templates()
        collectgarbage()
        local start = clock()
        if pinned then db:pin_templates() end
        local build = clock() - start
        collectgarbage()
        collectgarbage()
        local heap = collectgarbage("count")
        local t = clock()
        for i = 1, 6 do
            repeat until collectgarbage("step", 64)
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
