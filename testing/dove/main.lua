local function checkResumeWithStatus()
	local resume = coroutine.resumeWithStatus
	if jit.arch == "x64" or jit.arch == "arm64" then
		assert(require("jit.util").funcinfo(resume).ffid, "missing LuaJIT resumeWithStatus")
	end
	local function expect(count, ...)
		assert(select("#", ...) == count)
		return ...
	end

	local co = coroutine.create(function(a, b, c)
		assert(a == 1 and b == nil and c == 3)
		local x, y = coroutine.yield("waiting", nil)
		assert(x == 4 and y == 5)
		coroutine.yield()
		return false, nil, 7
	end)
	local state, value = expect(3, resume(co, 1, nil, 3))
	assert(state == "suspended" and value == "waiting")
	collectgarbage("collect")
	assert(expect(1, resume(co, 4, 5)) == "suspended")
	local done, a, b, c = expect(4, resume(co))
	assert(done == "dead" and a == false and b == nil and c == 7)
	assert(resume(co, function() error("never run") end) == "error")
	assert(not pcall(resume, {}))

	local msg = {}
	co = coroutine.create(function() error(msg) end)
	local failed, err = resume(co)
	assert(failed == "error" and err == msg and coroutine.status(co) == "dead")
	assert(debug.traceback(co):find("main.lua", 1, true))
	assert(resume(co) == "error")

	co = coroutine.create(function()
		coroutine.yield()
		error(nil, 0)
	end)
	assert(coroutine.resume(co))
	failed, err = expect(2, resume(co))
	assert(failed == "error" and err == nil)

	local parent = coroutine.create(function()
		local self = coroutine.running()
		assert(resume(self) == "error")
		local child = coroutine.create(function()
			assert(resume(self) == "error")
		end)
		assert(expect(1, resume(child)) == "dead")
	end)
	assert(expect(1, resume(parent)) == "dead")

	local many = {}
	for i = 1, 128 do many[i] = i end
	co = coroutine.create(function(...)
		return coroutine.yield(...)
	end)
	assert(expect(129, resume(co, unpack(many))) == "suspended")
	assert(expect(129, coroutine.resume(co, unpack(many))) == true)
	assert(coroutine.status(co) == "dead")

	-- Force the caller to grow its stack while copying results, without
	-- first growing it by passing the same number of arguments.
	for i = 129, 2048 do many[i] = i end
	co = coroutine.create(function()
		coroutine.yield(unpack(many))
		return unpack(many)
	end)
	assert(expect(2049, resume(co)) == "suspended")
	assert(expect(2049, resume(co)) == "dead")

	local wrapped = coroutine.wrap(function(x)
		return coroutine.yield(x)
	end)
	assert(wrapped(1) == 1 and wrapped(2) == 2)
	assert(not pcall(wrapped))
end

local function checkWindowsPaths()
	local full = love.path.getFull
	local cwd = full(love.filesystem.getWorkingDirectory())
	assert(require("utf8").len(cwd))
	assert(full(".") == cwd)
	-- An unmappable component must still be normalized, even in an ASCII checkout.
	local prefix = love.path.endslash(cwd)
	assert(full(prefix .. "中文🚀/../启动.lua") == prefix .. "启动.lua")
end

local function checkFontFallbacks()
	local g = love.graphics
	local canvas = g.newCanvas(128, 48, { dpiscale = 1 })
	local fallback = g.newFont(32)
	local function render(font, text)
		g.setCanvas(canvas)
		g.clear(0, 0, 0, 0)
		g.print(text, font, 4, 4)
		g.setCanvas()
		return g.readbackTexture(canvas):getString()
	end

	local used, fresh = g.newFont(32), g.newFont(32)
	render(used, "WM")
	used:setFallbacks(fallback)
	fresh:setFallbacks(fallback)
	assert(render(used, "i!.") == render(fresh, "i!."), "Stale glyph pixels after setFallbacks")
end

local function checkTextShaping()
	local g = love.graphics
	local canvas = g.newCanvas(256, 96, { dpiscale = 1 })
	local font = g.newFont(19)
	local fallback = g.newFont(19)
	local function render(text, limit, align)
		g.setCanvas(canvas)
		g.clear(0, 0, 0, 0)
		g.printf(text, font, 0, 0, limit, align)
		g.setCanvas()
		return g.readbackTexture(canvas):getString()
	end

	for _, text in ipairs({ "A\tV é fi", "A B C\r\nD", "العربية", "开始", string.rep("AV ", 48) }) do
		local width = font:getWidth(text)
		local wide = render(text, 250, "center")
		local colored = { { 1, 0, 0 }, text }
		local narrow = render(colored, 60, "justify")
		font:getWrap(text, 71)
		assert(font:getWidth(text) == width)
		assert(render(text, 250, "center") == wide)
		assert(render(colored, 60, "justify") == narrow)
		assert(font:getWidth("") == 0)
		font:getWidth("different")
		assert(font:getWidth(text) == width)
	end

	-- Reuse the same text with different drawing colors and layout parameters.
	local lines = "AV\nAV"
	local plain = render(lines, 250, "left")
	g.setColor(0.25, 0.5, 1, 0.75)
	assert(render(lines, 250, "left") ~= plain)
	g.setColor(1, 1, 1, 1)
	assert(render(lines, 250, "left") == plain)
	local height = font:getLineHeight()
	font:setLineHeight(height * 1.5)
	assert(render(lines, 250, "left") ~= plain)
	font:setLineHeight(height)
	local right = render(lines, 250, "right")
	assert(right ~= plain and render(lines, 100, "right") ~= right)
	assert(render(lines, 250, "left") == plain)

	-- Keep glyph packing identical on both sides of the atlas rebuild.
	font = g.newFont(19)
	-- A rejected fallback must leave both the current buffers and font usable.
	local label = "A\t开始"
	local original = render(label, 250, "left")
	font:setFallbacks(fallback)
	local width = font:getWidth(label)
	local bad = g.newFont(19, { dpiscale = font:getDPIScale() * 2 })
	assert(not pcall(font.setFallbacks, font, bad))
	font:getWidth("different")
	assert(font:getWidth(label) == width)
	font:setFallbacks()
	assert(render(label, 250, "left") == original)
end

local function checkVM()
	local stats = jit.dovestats
	local player = os.getenv("PLAYER_FLAG")
	if player then assert((stats == nil) == (player == "--release")) end
	if not stats then return end
	local gc, atomic, _, bytes, _, cycles, _, _, _, full = stats(true)
	local objects = {}
	for i = 1, 1024 do objects[i] = { i } end
	collectgarbage("collect")
	-- Coroutines must read and disable the same counters as the main thread.
	local stopStats = coroutine.wrap(function() return stats(false) end)
	local g, a, _, b, _, c, _, _, _, f, frequency = stopStats()
	assert(g > gc and a >= atomic and g - gc >= a - atomic)
	assert(b > bytes and c > cycles and f > full and frequency > 0)
	collectgarbage("collect")
	assert(stats() == g)
end

function love.load()
	assert(love.getVersion() == 12)
	assert(jit and require("ffi"))
	assert(type(love.system.setTargetFrameRate) == "function")
	print(jit.version, love.graphics.getRendererInfo())
	if jit.os == "Windows" then checkWindowsPaths() end
	checkVM()
	checkResumeWithStatus()
	checkFontFallbacks()
	checkTextShaping()
	love.event.quit(0)
end

function love.errorhandler(message)
	print(debug.traceback(message))
	return function() return 1 end
end
