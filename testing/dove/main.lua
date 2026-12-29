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

function love.load()
	assert(love.getVersion() == 12)
	assert(jit and require("ffi"))
	assert(type(love.system.setTargetFrameRate) == "function")
	print(jit.version, love.graphics.getRendererInfo())
	checkFontFallbacks()
	checkTextShaping()
	love.event.quit(0)
end

function love.errorhandler(message)
	print(debug.traceback(message))
	return function() return 1 end
end
