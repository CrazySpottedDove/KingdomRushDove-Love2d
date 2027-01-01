-- Required before the game's conf.lua, before creation of an SDL window.
local ffi = require("ffi")
ffi.cdef[[
unsigned long GetCurrentThreadId(void);
void *GetThreadDesktop(unsigned long);
int GetUserObjectInformationA(void *, int, void *, unsigned long, unsigned long *);
void *GetCurrentProcess(void);
int GetProcessTimes(void *, uint64_t *, uint64_t *, uint64_t *, uint64_t *);
int QueryPerformanceCounter(int64_t *);
int QueryPerformanceFrequency(int64_t *);
]]

local user, buf = ffi.load("user32"), ffi.new("char[128]")
local desktop = user.GetThreadDesktop(ffi.C.GetCurrentThreadId())
if user.GetUserObjectInformationA(desktop, 2, buf, 128, nil) == 0
	or ffi.string(buf) ~= os.getenv("KRD_DESKTOP") then
	os.exit(89)
end

local function fail(msg)
	local f = assert(io.open("error.log", "w"))
	f:write(debug.traceback(tostring(msg)))
	f:close()
	os.exit(87)
end

love.errorhandler = fail
assert(love.filesystem.mountFullPath(love.filesystem.read("source.txt"), "/", "read", true))

local ticks = ffi.new("int64_t[1]")
assert(ffi.C.QueryPerformanceFrequency(ticks) ~= 0)
local frequency = tonumber(ticks[0])
local function now()
	ffi.C.QueryPerformanceCounter(ticks)
	return tonumber(ticks[0]) / frequency
end

local process, times = ffi.C.GetCurrentProcess(), ffi.new("uint64_t[4]")
local function cpu()
	assert(ffi.C.GetProcessTimes(process, times, times + 1, times + 2, times + 3) ~= 0)
	return tonumber(times[2] + times[3]) / 1e7
end

local result = {}
local stock = love.filesystem.getInfo("stock.flag") ~= nil

local function count(t)
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

local function observeQueue(db, key)
	local done = db.queue_load_done
	local start
	db.queue_load_done = function(self, ...)
		if not start then
			start = now()
			result[key .. "Start"] = start - result.begin
		end
		local complete = done(self, ...)
		if complete and not result[key] then
			result[key] = now() - start
		end
		return complete
	end
end

local function observeLoad(db, method, key)
	local fn = db[method]
	db[method] = function(...)
		local start = now()
		fn(...)
		result[key] = (result[key] or 0) + (now() - start)
	end
end

local function observeGC()
	local collect = collectgarbage
	result.fullGC, result.fullCollections = 0, 0
	collectgarbage = function(...)
		local mode = ...
		if mode and mode ~= "collect" then
			return collect(...)
		end
		local before, freq
		if jit.dovegc then
			freq = select(11, jit.dovestats(true))
			before = {jit.dovegc()}
		end
		local start = now()
		local value = collect(...)
		result.fullGC = result.fullGC + (now() - start)
		result.fullCollections = result.fullCollections + 1
		if before then
			local after = {jit.dovegc()}
			jit.dovestats(false)
			for i, key in ipairs({"gcPause", "gcMark", "gcAtomic", "gcStrings", "gcSweep", "gcFinal"}) do
				result[key] = (result[key] or 0) + (after[i] - before[i]) / freq
			end
			if before[12] then
				result.gcPresweep = (result.gcPresweep or 0) + (after[12] - before[12]) / freq
				result.gcEntry = before[13]
			end
		end
		return value
	end
end

local function startLevel(main, graphics)
	local pm = require("plugin.plugin_main")
	if stock then
		assert(next(pm.registry) == nil and #pm.loaded_plugins == 0, "Plugins active in stock test")
	else
		assert(pm.registry.Sleepless_Barrow, "Enable Sleepless_Barrow first")
	end
	assert(graphics.getRendererInfo() == "Vulkan")
	result.width, result.height = graphics.getPixelDimensions()
	result.cpus = love.system.getProcessorCount()
	result.plugins = count(pm.registry)

	observeQueue(require("lib.klove.image_db"), "image")
	observeQueue(require("sound_db"), "audio")
	observeLoad(require("entity_db"), "Load", "entity")
	observeLoad(require("all.exoskeleton"), "load", "exo")
	observeGC()
	-- Install after the scene has required the game, keeping script loading in the timed interval.
	local queue = main.handler.queue_load_item_named
	main.handler.queue_load_item_named = function(self, name)
		queue(self, name)
		if name == "game" then
			observeLoad(package.loaded.game_gui, "init", "gui")
			observeLoad(self.queued_item, "draw", "firstDraw")
		end
	end
	local newImage = graphics.newImage
	result.uploads, result.bytes, result.uploadTime = 0, 0, 0
	graphics.newImage = function(data, ...)
		local t = now()
		local obj = newImage(data, ...)
		result.uploadTime = result.uploadTime + (now() - t)
		result.uploads = result.uploads + 1
		if type(data) == "userdata" and data.getSize then
			result.bytes = result.bytes + data:getSize()
		end
		return obj
	end

	math.randomseed(190071)
	love.math.setRandomSeed(190071)
	local handler = {director = main.handler, plugin_main = pm}
	local enter = stock and require("dove_modules.test.handlers.screen").open_level
		or require("dove_modules.test.handlers.plugin").open_custom_level
	local args = stock and {gen_id = "kr1", level_idx = 12, mode = 1, difficulty = 1}
		or {entry = "Sleepless_Barrow"}
	result.cpu = cpu()
	result.begin = now()
	enter(handler, args)
end

local function record(game)
	result.ready = now()
	result.cpu = cpu() - result.cpu
	result.elapsed = result.ready - result.begin
	assert(game.store and game.store.game_gui and game.store.level)
	assert(result.image and result.audio, "Missing resource queue completion")
	assert(result.gui and result.firstDraw, "Missing GUI initialization or first draw")
	assert(result.fullCollections > 0, "The required full collection did not run")
	local exo = require("all.exoskeleton")
	result.templates = count(require("entity_db").entities)
	result.frames = count(require("lib.klove.image_db").db_atlas)
	result.uses = count(require("sound_db").source_uses)
	result.exos, result.exoFrames, result.links = count(exo.exos), count(exo.db), 0
	for _, skeleton in pairs(exo.exos) do
		for _, animation in ipairs(skeleton.animations) do
			result.links = result.links + #animation.frames
		end
	end
	result.sources, result.samples = 0, 0
	for _, pool in pairs(require("sound_db").sources) do
		local s = pool[1]
		if s:getType() == "static" then
			result.sources = result.sources + 1
			result.samples = result.samples + s:getDuration("samples") * s:getChannelCount()
		end
	end
	local f = assert(io.open("timing.tsv", "w"))
	for key, value in pairs(result) do
		f:write(key, "\t", string.format("%.9f", value), "\n")
	end
	f:close()
end

-- Installed at the end of main.lua. The first completed game present is
-- the end of the timed section. Validation and log output happen afterwards.
return function(main, graphics)
	love.errorhandler = fail
	local run = love.run
	function love.run()
		love.audio.setVolume(0)
		local step = run()
		love.errorhandler = fail
		local present = graphics.present
		local frames, loading, complete = 0, false, false
		graphics.present = function(...)
			present(...)
			local item = main.handler and main.handler.active_item
			if item and not loading and item.item_name == "map" then
				result.mapReady = result.mapReady or now()
				frames = frames + 1
			elseif loading and not complete and item and item.item_name == "game" then
				record(item)
				complete = true
			end
		end
		return function()
			local status = step()
			if status then return status end
			if not loading and frames >= 100 and now() - result.mapReady >= 1 then
				loading = true
				startLevel(main, graphics)
			elseif complete then
				love.event.quit()
			end
		end
	end
end
