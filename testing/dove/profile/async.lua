-- Run with the Windows x64 Dev luajit.exe built with DOVE_ASYNC_JIT.
local async = assert(jit.doveasync)
local ffi = require("ffi")
local input = ffi.new("int[128]")
for i = 0, 127 do input[i] = i * 3 end

-- Both branches need enough IR to reach the experimental size threshold.
local terms, values = {}, {}
for i = 1, 48 do
	terms[i] = "values[" .. i .. "]"
	values[i] = i
end
local sum = assert(loadstring(([[
return function(n, values)
	local result = 0
	for i = 1, n do
		if i %% 3 == 0 then
			result = result + i + %s
		else
			result = result - i - %s
		end
	end
	return result
end
]]):format(table.concat(terms, " + "), table.concat(terms, " - "))))()

local function lookup(n)
	local result = 0
	for i = 1, n do
		local value = input[i % 128]
		if value > 150 then result = result + value else result = result - value end
	end
	return result
end

jit.off()
local expected = lookup(20000)
jit.on()
jit.opt.start("hotloop=10", "hotexit=2")
jit.dovestats(true)
assert(async(true))
local function exercise()
	for i = 1, 50 do
		jit.flush()
		collectgarbage("collect")
		collectgarbage("stop")
		assert(sum(30000, values) == -149985000 - 10000 * 1176)
		assert(lookup(20000) == expected)
		if i % 2 == 0 then
			jit.off()
			jit.on()
		else
			assert(not async(false))
			assert(async(true))
		end
		collectgarbage("restart")
		collectgarbage("step", 64)
	end
end
jit.off(exercise)
exercise()
-- Catch a side trace between submission and the next publish point.
local function interrupt(action)
	for n = 8, 64 do
		jit.flush()
		collectgarbage("collect")
		collectgarbage("stop")
		local m = math.floor(n / 3)
		local expectedSum = 3 * m * (m + 1) - n * (n + 1) / 2 + (2 * m - n) * 1176
		assert(sum(n, values) == expectedSum)
		local q, done, discarded = async()
		if q > done + discarded then
			action()
			local _, _, dropped = async()
			assert(dropped == discarded + 1)
			assert(async(true))
			collectgarbage("restart")
			return
		end
	end
	error("no pending trace to cancel")
end
jit.off(interrupt)
interrupt(jit.flush)
interrupt(function() collectgarbage("collect") end)
interrupt(function() async(false) end)
-- Attached trace callbacks must see synchronous start/stop events.
local events = 0
local function trace() events = events + 1 end
jit.attach(trace, "trace")
local before = async()
jit.flush()
assert(sum(30000, values) == -149985000 - 10000 * 1176)
assert(async() == before and events > 0)
jit.attach(trace)
assert(not async(false))
local queued, installed, dropped = async()
assert(installed > 0 and queued == installed + dropped)
local _, mark, _, _, _, _, _, _, tables, slots = jit.dovegc()
assert(mark > 0 and tables > 0 and slots > 0)
local assembly, publish, flush, release = jit.dovecompile()
assert(assembly > 0 and publish > 0 and flush >= release)
print("queued", queued, "installed", installed, "discarded", dropped)

-- Optional cold-loop experiment. Time a fixed workload through retirement
-- of the last job. The driver and the timer stay in the interpreter.
local function bench()
	ffi.cdef[[
		int QueryPerformanceCounter(int64_t *value);
		int QueryPerformanceFrequency(int64_t *value);
	]]
	local counter = ffi.new("int64_t[1]")
	assert(ffi.C.QueryPerformanceFrequency(counter) ~= 0)
	local us = 1e6 / tonumber(counter[0])
	local function now()
		assert(ffi.C.QueryPerformanceCounter(counter) ~= 0)
		return tonumber(counter[0])
	end
	jit.off(now)
	local results = { {}, {} }
	local order = { 1, 2, 2, 1 }
	jit.dovestats(false)
	for round = 0, 50 do
		for _, mode in ipairs(order) do
			jit.flush()
			collectgarbage("collect")
			collectgarbage("stop")
			assert(async(mode == 2) == (mode == 2))
			local start = now()
			local result = sum(30000, values)
			async(false)
			local elapsed = (now() - start) * us
			assert(result == -149985000 - 10000 * 1176)
			collectgarbage("restart")
			if round > 0 then table.insert(results[mode], elapsed) end
		end
	end
	for i, times in ipairs(results) do
		table.sort(times)
		print(i == 1 and "sync" or "async", #times, "median_us", (times[50] + times[51]) / 2, "p95_us", times[95])
	end
	local q, n, d = async()
	print("including warm-up", q - queued, "installed", n - installed, "discarded", d - dropped)
end
jit.off(bench)
if arg[1] == "--bench" then bench() end

-- Exercise shutdown with the worker still enabled.
assert(async(true))
jit.flush()
collectgarbage("collect")
assert(sum(60, values) == -570 - 20 * 1176)
