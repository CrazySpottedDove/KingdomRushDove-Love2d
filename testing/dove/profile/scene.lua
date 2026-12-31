-- Appended to a disposable copy of main.lua.
local wave = os.getenv("KRD_PROFILE") == "wave"
local log = wave and assert(io.open("measure.log", "w")) or io.stderr
local function report(...)
	log:write("KRD ", table.concat({ ... }, " "), "\n")
	log:flush()
end

if wave then
	function love.errorhandler(message)
		report("ERROR", debug.traceback(tostring(message)))
		os.exit(1)
	end
end

local ffi = require("ffi")
local now, cpu, processMemory
if jit.os == "Windows" then
	assert(ffi.abi("64bit"))
	ffi.cdef([[
		void * __stdcall GetCurrentThread(void);
		int __stdcall GetThreadTimes(void*, uint64_t*, uint64_t*, uint64_t*, uint64_t*);
		void * __stdcall GetCurrentProcess(void);
		int __stdcall K32GetProcessMemoryInfo(void*, void*, unsigned long);
	]])
	local thread, ts = ffi.C.GetCurrentThread(), ffi.new("uint64_t[4]")
	now = love.timer.getTime
	cpu = function()
		assert(ffi.C.GetThreadTimes(thread, ts, ts+1, ts+2, ts+3) ~= 0)
		return tonumber(ts[2] + ts[3]) * 1e-7
	end
	processMemory = function()
		-- PROCESS_MEMORY_COUNTERS_EX on 64-bit Windows.
		local info = ffi.new("uint64_t[10]")
		info[0] = ffi.sizeof(info)
		assert(ffi.C.K32GetProcessMemoryInfo(ffi.C.GetCurrentProcess(), info, ffi.sizeof(info)) ~= 0)
		return tonumber(info[2]), tonumber(info[9])
	end
else
	ffi.cdef([[
		int getpid(void);
		int clock_gettime(int clock, void *ts);
	]])
	local ts = ffi.new("long[2]")
	local function clock(id)
		assert(ffi.C.clock_gettime(id, ts) == 0)
		return tonumber(ts[0]) + tonumber(ts[1]) * 1e-9
	end
	now = function() return clock(1) end -- perf record --clockid mono
	cpu = function() return clock(3) end
	processMemory = function()
		local file = assert(io.open("/proc/self/status"))
		local status = file:read("*a")
		file:close()
		return tonumber(status:match("VmRSS:%s+(%d+)")) * 1024, tonumber(status:match("RssAnon:%s+(%d+)")) * 1024
	end
end

local G = love.graphics
local cycles = wave and tonumber(os.getenv("KRD_MEMORY")) or 0
local textures = setmetatable({}, { __mode = "k" })
if cycles > 0 then
	-- Attribute exact engine estimates, including compressed formats and mipmaps.
	local newImage = G.newImage
	G.newImage = function(...)
		local before = G.getStats().texturememory
		local image = newImage(...)
		textures[image] = G.getStats().texturememory - before
		return image
	end
end

local function memory(phase)
	if not wave then return end
	local stats = G.getStats()
	local rss, private = processMemory()
	report("memory", phase, rss, private, collectgarbage("count") * 1024, stats.texturememory,
		stats.buffermemory, stats.textures, stats.fonts)
	if cycles > 0 then
		local db = require("lib.klove.image_db")
		local frames = db:get_frame_stats()
		report("frames", phase, frames.used, frames.free, frames.blocks)
		local seen = {}
		if phase:sub(1, 2) == "gc" then
			local indexed, hidden = {}, {}
			for _, id in pairs(db.db_atlas) do indexed[id] = true end
			for id in pairs(db.quads) do
				if not indexed[id] then
					local group = db:frame(id).group
					hidden[group] = (hidden[group] or 0) + 1
				end
			end
			for group, n in pairs(hidden) do report("hidden", phase, n, group) end
		end
		for name, item in pairs(db.db_images) do
			local image = item[1]
			if textures[image] and not seen[image] then
				report("atlas", phase, textures[image], image:getFormat(), name)
				seen[image] = true
			end
		end
	end
end

local function sample()
	local profile = require("jit.profile")
	local counts = {}
	profile.start("fi1", function(thread, n, state)
		local trace = state .. " " .. profile.dumpstack(thread, "F@l;", 5)
		counts[trace] = (counts[trace] or 0) + n
	end)
	return function()
		profile.stop()
		for trace, n in pairs(counts) do report("sample", n, trace) end
	end
end

local function traceEvents()
	local sound = require("sound_db")
	local update, play = sound.update, sound._play
	local requests, starts = {}, {}
	local audio = 0
	function sound:_play(request, sources)
		local id = request.id
		requests[id] = (requests[id] or 0) + 1
		local group = self.active_sources[request.options.source_group]
		local previous = group and group[#group]
		local result = play(self, request, sources)
		local current = group and group[#group]
		if current and current ~= previous and current.id == id then
			starts[id] = (starts[id] or 0) + 1
		end
		return result
	end
	function sound:update(dt)
		local start = now()
		update(self, dt)
		audio = audio + now() - start
	end
	local function traceQueue(i, kind, queue)
		local names = {}
		for _, e in ipairs(queue) do
			local name = e.template_name
			names[name] = (names[name] or 0) + 1
		end
		for name, n in pairs(names) do report(kind, i, name, n) end
	end
	return function(i, store)
		if i > 0 then
			report("audio_ms", i, audio * 1000)
			for id, n in pairs(requests) do
				report("attempts", i, id, n)
				report("plays", i, id, starts[id] or 0)
				if n > 1 then
					local group = sound.sounds[id].source_group
					for _, item in ipairs(sound.active_sources[group]) do
						report("voice", i, group, item.id, item.source:getVolume(), tostring(item.source:isPlaying()))
					end
				end
			end
			if #store.pending_inserts > 0 then traceQueue(i, "insert", store.pending_inserts) end
			if #store.pending_removals > 0 then traceQueue(i, "remove", store.pending_removals) end
		end
		audio = 0
		for id in pairs(requests) do requests[id], starts[id] = nil, nil end
	end
end

local boot = love.run
function love.run()
	boot()
	local h = main.handler
	local commands = require("dove_modules.test.commands").map
	local function snapshot()
		local snap = h:snapshot()
		local s = assert(snap.game)
		report(
			"scene",
			s.gen_id,
			s.level_idx,
			s.tick_ts,
			s.wave,
			s.towers,
			s.enemies,
			h:count_entities(),
			snap.log_errors
		)
		assert(not snap.failed and not s.paused and not s.outcome and snap.log_errors == 0)
		return s.tick_ts
	end
	report("renderer", G.getRendererInfo())
	report("dimensions", G.getDimensions())
	assert(G.getWidth() .. "x" .. G.getHeight() == os.getenv("KRD_TEST_RESOLUTION"))
	if jit.os == "Linux" then report("pid", ffi.C.getpid()) end
	if wave then
		assert(love.window.getVSync() == 0)
		report("version", love.getVersion())
		report("jit", jit.version)
		local enabled = os.getenv("KRD_HUD") == "1"
		configer.ui_settings().perf_enabled = enabled
		perf.set_enabled(enabled)
		if enabled then perf_ui.enable() else perf_ui.disable() end
		if os.getenv("KRD_PRELOAD") then
			local db = require("lib.klove.image_db")
			local lookup = db.i
			function db:i(name)
				local entry = self.db_images[name]
				if entry and not entry[1] and entry[4] then
					local start = now()
					local image, width, height = lookup(self, name)
					report("miss", name, (now() - start) * 1000)
					return image, width, height
				end
				return lookup(self, name)
			end
		end
		memory("boot")
	end
	math.randomseed(91)
	love.math.setRandomSeed(91)
	local case = assert(os.getenv("KRD_PROFILE"))
	local settings = configer.config()
	settings.enabled = true
	settings.enemy_count_multiplier = (case == "dense" or case == "logic") and 12 or 1
	if wave then settings.enemy_count_multiplier = assert(tonumber(os.getenv("KRD_MULTIPLIER"))) end
	local function openLevel()
		commands.open_level(h, { gen_id = "kr1", level_idx = wave and 1 or 12, mode = 1, difficulty = 1 })
		assert(commands.run_until(h, { condition = "scene_ready", name = "game", load_timeout_ms = 90000 }).met)
	end
	openLevel()
	memory("ready")
	commands.autoplay_start(h, { lives = wave and 99999 or 20, auto_click = false, force_boss = false, send_next_wave = false })
	assert(DRAW_FPS == 144)
	local dt = 1 / DRAW_FPS
	commands.force_next_wave(h)
	h:tick(12 + math.floor((wave and 12 or 7) / TICK_LENGTH))
	assert(h:snapshot().game.wave == 1)
	local game = assert(h:get_game())
	report("tick", TICK_LENGTH, game.store.tick_length, game.store.speed_factor)
	main.handler = h.director
	love.setDeprecationOutput(wave or case == "notices")
	report("notices", tostring(love.hasDeprecationOutput()))
	local count = wave and tonumber(os.getenv("KRD_FRAMES")) or 1440
	local render = case ~= "logic"
	local bounds = not wave and ffi.new("double[?][4]", count)
	local times = ffi.new("double[?][6]", count)
	local events = wave and os.getenv("KRD_EVENTS") == "1" and traceEvents()
	local stats = {}
	local draws, batches, samples = 0, 0, 0
	local function frame(i)
		local t0 = now()
		love.event.pump()
		for name, a, b, c, d, e, f in love.event.poll() do
			if name == "quit" then
				error("quit")
			end
			love.handlers[name](a, b, c, d, e, f)
		end
		love.timer.step()
		local t1 = now()
		local updated = love.update(dt)
		local t2 = now()
		if render then
			G.clear()
			G.origin()
			love.draw()
		end
		local drawn = now()
		if updated then
			perf_ui.sync_data()
			perf.reset()
		end
		if render then
			perf_ui.draw()
			if i % 24 == 0 or i == count then
				G.getStats(stats)
				if i > 0 then
					draws, batches, samples =
						draws + stats.drawcalls, batches + stats.drawcallsbatched, samples + 1
				end
			end
		end
		local t3 = now()
		if render then
			G.present()
		end
		local t4 = now()
		collectgarbage("step")
		local t5 = now()
		if events then events(i, game.store) end
		if i > 0 then
			if bounds then
				local b = bounds[i - 1]
				b[0], b[1], b[2], b[3] = t1, t2, t3, t4
			end
			local t = times[i - 1]
			t[0], t[1], t[2] = t2 - t1, (wave and drawn or t3) - t2, t4 - t3
			t[3], t[4], t[5] = t1 - t0 + t5 - t4, t5 - t0, t3 - drawn
		end
	end
	local function flush()
		for i = 1, 8 do
			love.event.pump()
			h:tick(1)
			G.clear()
			G.origin()
			h.director:draw()
			G.present()
		end
	end
	return function()
		if wave then
			perf.reset()
			game.next_frame_ts = now()
			love.timer.step()
		end
		for i = wave and -199 or -215, 0 do
			frame(i)
		end
		memory("warm")
		local before = snapshot() + game.store.to
		local stop = wave and os.getenv("KRD_SAMPLE") == "1" and sample()
		local start, startCPU = now(), cpu()
		for i = 1, count do
			frame(i)
		end
		local finish, elapsed = now(), cpu() - startCPU
		if stop then stop() end
		report("range", string.format("%.9f %.9f", start, finish), count, elapsed * 1000 / count)
		assert(math.abs(snapshot() + game.store.to - before - count * dt) < 1e-7)
		memory("end")
		if wave then
			local file = assert(io.open("frames.csv", "w"))
			file:write("index,update,draw,present,other,frame,hud\n")
			for i = 1, count do
				local t = times[i - 1]
				file:write(string.format("%d,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f\n", i,
					t[0] * 1000, t[1] * 1000, t[2] * 1000, t[3] * 1000, t[4] * 1000, t[5] * 1000))
			end
			file:close()
		end
		if bounds then
			local file = assert(io.open(os.getenv("KRD_BOUNDS"), "w"))
			for i = 0, count - 1 do
				local b = bounds[i]
				file:write(string.format("%.9f %.9f %.9f %.9f\n", b[0], b[1], b[2], b[3]))
			end
			file:close()
		end
		for i, k in ipairs({ "update", "draw", "present", "other", "frame", wave and "hud" or nil }) do
			local t, sum = {}, 0
			for j = 1, count do
				t[j] = times[j-1][i-1] * 1000
				sum = sum + t[j]
			end
			table.sort(t)
			report(k, sum / count, t[math.ceil(count / 2)], t[math.ceil(count * 0.95)], t[math.ceil(count * 0.99)])
		end
		if render then
			if samples > 0 then
				report("drawcalls", draws / samples, batches / samples)
			end
			for k, v in pairs(stats) do
				report("stats", k, v)
			end
		end
		if cycles > 0 then
			local db = require("lib.klove.image_db")
			local function checkScale(phase)
				local item = h.director.active_item
				local scale = h.director:get_texture_scale(item.item_name, item.ref_res)
				local actual = db:s("bg_bottom_left").ref_scale
				report("scale", phase, actual, scale)
				assert(math.abs(actual - scale) < 0.00001, "Stale gui_common atlas scale")
			end
			checkScale("game1")
			main.handler = h
			game = nil
			commands.autoplay_stop(h)
			for i = 1, cycles do
				if i > 1 then
					openLevel()
					flush()
					checkScale("game" .. i)
					memory("reload" .. i)
				end
				assert(h:get_game()).game_gui:go_to_map()
				assert(commands.run_until(h, { condition = "scene_ready", name = "map", load_timeout_ms = 90000 }).met)
				flush()
				checkScale("map" .. i)
				memory("map" .. i)
				collectgarbage("collect")
				collectgarbage("collect")
				flush()
				memory("gc" .. i)
				assert(h:snapshot().log_errors == 0)
			end
		end
		report("done", 1)
		return 0
	end
end
