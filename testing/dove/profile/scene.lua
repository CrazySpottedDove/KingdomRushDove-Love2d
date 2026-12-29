-- Appended to a disposable copy of main.lua.
local boot = love.run
function love.run()
	boot() -- Use the test harness only for setup. During capture love.update and love.draw call the director.
	local h = main.handler
	local commands = require("dove_modules.test.commands").map
	local ffi = require("ffi")
	ffi.cdef([[
	int getpid(void);
	int clock_gettime(int clock, void *ts);
	]])
	local ts = ffi.new("long[2]")
	local function clock(id)
		assert(ffi.C.clock_gettime(id, ts) == 0)
		return tonumber(ts[0]) + tonumber(ts[1]) * 1e-9
	end
	local function report(...)
		io.stderr:write("KRD ", table.concat({ ... }, " "), "\n")
		io.stderr:flush()
	end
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
	local G = love.graphics
	report("renderer", G.getRendererInfo())
	report("dimensions", G.getDimensions())
	assert(G.getWidth() == 1920 and G.getHeight() == 1080)
	report("pid", ffi.C.getpid())
	math.randomseed(91)
	love.math.setRandomSeed(91)
	local case = assert(os.getenv("KRD_PROFILE"))
	local settings = configer.config()
	settings.enabled = true
	settings.enemy_count_multiplier = (case == "dense" or case == "logic") and 12 or 1
	commands.open_level(h, { gen_id = "kr1", level_idx = 12, mode = 1, difficulty = 1 })
	assert(commands.run_until(h, { condition = "game_start", load_timeout_ms = 90000 }).met)
	commands.autoplay_start(h, { lives = 20, auto_click = false, force_boss = false, send_next_wave = false })
	local dt = 1 / 144
	assert(math.abs(TICK_LENGTH - dt) < 1e-8)
	commands.force_next_wave(h)
	h:tick(12 + math.floor(7 / TICK_LENGTH))
	assert(h:snapshot().game.wave == 1)
	local game = assert(h:get_game())
	report("tick", TICK_LENGTH, game.store.tick_length, game.store.speed_factor)
	main.handler = h.director
	love.setDeprecationOutput(case == "notices")
	report("notices", tostring(love.hasDeprecationOutput()))
	local count = 1440
	local render = case ~= "logic"
	-- Match perf record --clockid mono. Write boundaries after the sample window.
	local function now()
		return clock(1)
	end
	local bounds = ffi.new("double[?][4]", count)
	local times = { {}, {}, {}, {}, {} }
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
		if updated then
			perf_ui.sync_data()
			perf.reset()
		end
		if render then
			perf_ui.draw()
			if i % 24 == 0 then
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
		if i > 0 then
			local b = bounds[i - 1]
			b[0], b[1], b[2], b[3] = t1, t2, t3, t4
			times[1][i], times[2][i], times[3][i], times[4][i], times[5][i] =
				t2 - t1, t3 - t2, t4 - t3, t1 - t0 + t5 - t4, t5 - t0
		end
	end
	return function()
		for i = -215, 0 do
			frame(i)
		end
		local before = snapshot()
		if os.getenv("KRD_BATCH_PROFILE") == "1" then
			_G.krdBatchCounts = { shader = 0, atlas = 0, capacity = 0, total = 0, sprites = 0 }
		end
		local start, cpu = clock(1), clock(3)
		for i = 1, count do
			frame(i)
		end
		local finish, elapsed = clock(1), clock(3) - cpu
		report("range", string.format("%.9f %.9f", start, finish), count, elapsed * 1000 / count)
		assert(math.abs(snapshot() - before - count * dt) < dt)
		if _G.krdBatchCounts then
			for key, value in pairs(krdBatchCounts) do
				report("batch", key, value / count)
			end
		end
		local file = assert(io.open(os.getenv("KRD_BOUNDS"), "w"))
		for i = 0, count - 1 do
			local b = bounds[i]
			file:write(string.format("%.9f %.9f %.9f %.9f\n", b[0], b[1], b[2], b[3]))
		end
		file:close()
		for i, k in ipairs({ "update", "draw", "present", "other", "frame" }) do
			local t = times[i]
			table.sort(t)
			local sum = 0
			for _, v in ipairs(t) do
				sum = sum + v
			end
			report(k, sum * 1000 / count, t[math.ceil(count / 2)] * 1000, t[math.ceil(count * 0.95)] * 1000)
		end
		if render then
			if samples > 0 then
				report("drawcalls", draws / samples, batches / samples)
			end
			for k, v in pairs(stats) do
				report("stats", k, v)
			end
		end
		return 0
	end
end
