-- Appended to the scratch copy of conf.lua. Keep the normal startup sequence.
local mark = love._startupMark
if not mark then os.exit(4) end
mark("conf.begin")

-- Include time spent in the OS loader before main, independently of the outer launcher.
local ffi = require("ffi")
ffi.cdef[[
void *GetCurrentProcess(void);
int GetProcessTimes(void *, uint64_t *, uint64_t *, uint64_t *, uint64_t *);
void GetSystemTimePreciseAsFileTime(uint64_t *);
unsigned long GetCurrentThreadId(void);
void *GetThreadDesktop(unsigned long);
void *OpenDesktopA(const char *, unsigned long, int, unsigned long);
int SetThreadDesktop(void *);
int GetUserObjectInformationA(void *, int, void *, unsigned long, unsigned long *);
]]
local kernel = ffi.C
local times = ffi.new("uint64_t[4]")
assert(kernel.GetProcessTimes(kernel.GetCurrentProcess(), times, times+1, times+2, times+3) ~= 0)
kernel.GetSystemTimePreciseAsFileTime(times+1)
mark("age." .. tonumber(times[1] - times[0]))
local user = ffi.load("user32")
local desktop = ffi.new("char[128]")
local expected = os.getenv("KRD_DESKTOP")
local function onTestDesktop()
	local handle = user.GetThreadDesktop(kernel.GetCurrentThreadId())
	return user.GetUserObjectInformationA(handle, 2, desktop, 128, nil) ~= 0 and ffi.string(desktop) == expected
end
if not onTestDesktop() then
	-- The outer launcher may create grandchildren without inheriting handles.
	local target = expected and user.OpenDesktopA(expected, 0, 0, 0x1ff)
	if target == nil or user.SetThreadDesktop(target) == 0 or not onTestDesktop() then os.exit(3) end
end

local conf = love.conf
function love.conf(t)
	conf(t)
	mark("conf.end")
end

local original = require
local calls, now = {}, nil
local function record(name, elapsed)
	local entry = calls[name] or {count = 0, time = 0}
	entry.count = entry.count + 1
	entry.time = entry.time + elapsed
	calls[name] = entry
end

local function measure(object, method, name)
	local f = assert(object[method], name)
	object[method] = function(...)
		local start = now()
		local a, b = f(...)
		local elapsed = now() - start
		record(name, elapsed)
		if name == "fs.getInfo" and not a then record("fs.miss", elapsed) end
		return a, b
	end
end

local function stage(object, method, name)
	local f = assert(object[method], name)
	object[method] = function(...)
		mark(name .. ".begin")
		local a, b = f(...)
		mark(name .. ".end")
		return a, b
	end
end

local function save()
	local lines = {mark()}
	for name, entry in pairs(calls) do
		lines[#lines + 1] = string.format("cost\t%s\t%d\t%.3f\n", name, entry.count, entry.time * 1000)
	end
	assert(love.filesystem.write("startup.tsv", table.concat(lines)))
end

function love._startupFail(msg)
	mark("error")
	save()
	io.stderr:write(debug.traceback(tostring(msg)), "\n")
	io.stderr:flush()
	os.exit(2)
end

love.errorhandler = love._startupFail

local first = true
local function traceFrames()
	local g = love.graphics
	local present = g.present
	g.present = function()
		local active = main.handler and main.handler.active_item
		local map = active and active.item_name == "map"
		if first then mark("first.present.begin") end
		if map then mark("map.present.begin") end
		present()
		if first then
			mark("first.present.end")
			mark("renderer." .. g.getRendererInfo())
			mark("size." .. g.getWidth() .. "x" .. g.getHeight())
			first = false
		end
		if map then
			mark("map.present.end")
			save()
			g.present = present
			love.event.quit()
		end
	end
end

-- Only include uncached requires. Subtract nested requires to avoid counting them twice.
local total = 0
local detailed = os.getenv("KRD_DETAILS")
function require(name)
	if package.loaded[name] then return original(name) end
	local engine = name:sub(1, 5) == "love."
	if engine then mark(name .. ".begin") end
	if name == "main" then
		mark("main.lua.begin")
		love.audio.setVolume(0)
		traceFrames()
		if detailed then
			measure(love.filesystem, "getInfo", "fs.getInfo")
			measure(love.filesystem, "load", "fs.load")
			measure(love.graphics, "newShader", "graphics.newShader")
		end
	end
	local start, children = now and now(), total
	local module = original(name)
	if start and not engine then
		local exclusive = now() - start - (total - children)
		total = total + exclusive
		record("require", exclusive)
		if detailed then record("require." .. name, exclusive) end
	end
	if engine then mark(name .. ".end") end
	if name == "love.timer" then
		now = love.timer.getTime
	elseif name == "main" then
		mark("main.lua.end")
		stage(main, "set_locale", "locale")
		love.errorhandler = love._startupFail
	elseif name == "all.storage" then
		stage(module, "load_settings", "settings")
	elseif name == "lib.klove.font_db" then
		stage(module, "load", "fonts")
	elseif name == "klove.shader_db" then
		stage(module, "init", "game.shaders")
	elseif name == "sound_db" then
		stage(module, "init", "sound")
		measure(module, "queue_load_done", "sounds.queue")
	elseif name == "lib.klove.image_db" then
		measure(module, "queue_load_done", "images.queue")
	elseif name == "heroes.registry" or name == "generations.registry" then
		stage(module, "init", name)
	elseif name == "director" then
		stage(module, "init", "director")
		stage(module, "queue_load_item_named", "resources.queue")
	elseif name == "plugin_db" then
		stage(module, "init", "plugins.scan")
	elseif name == "plugin.plugin_main" then
		stage(module, "after_init", "plugins")
	elseif name == "entity_db" then
		stage(module, "Load", "entities")
		stage(module, "load", "templates")
	elseif name == "screen_map" then
		stage(module, "init", "map.init")
	end
	return module
end
