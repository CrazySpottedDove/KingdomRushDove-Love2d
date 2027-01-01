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

local function observeQueue(db, key)
	local done = db.queue_load_done
	local start
	db.queue_load_done = function(self, ...)
		start = start or now()
		local complete = done(self, ...)
		if complete and not result[key] then
			result[key] = now() - start
		end
		return complete
	end
end

local function startLevel(main, graphics)
	local pm = require("plugin.plugin_main")
	local plugin = require("dove_modules.test.handlers.plugin")
	assert(pm.registry.Sleepless_Barrow, "Enable Sleepless_Barrow first")
	assert(graphics.getRendererInfo() == "Vulkan")
	result.width, result.height = graphics.getPixelDimensions()
	result.cpus = love.system.getProcessorCount()
	result.plugins = 0
	for _ in pairs(pm.registry) do result.plugins = result.plugins + 1 end

	observeQueue(require("lib.klove.image_db"), "image")
	observeQueue(require("sound_db"), "audio")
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
	result.cpu = cpu()
	result.begin = now()
	plugin.open_custom_level(handler, {entry = "Sleepless_Barrow"})
end

local function record(game)
	result.ready = now()
	result.cpu = cpu() - result.cpu
	result.elapsed = result.ready - result.begin
	assert(game.store and game.store.game_gui and game.store.level)
	assert(result.image and result.audio, "Missing resource queue completion")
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
