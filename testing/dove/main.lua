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

function love.load()
	assert(love.getVersion() == 12)
	assert(jit and require("ffi"))
	assert(type(love.system.setTargetFrameRate) == "function")
	print(jit.version, love.graphics.getRendererInfo())
	checkFontFallbacks()
	love.event.quit(0)
end

function love.errorhandler(message)
	print(debug.traceback(message))
	return function() return 1 end
end
