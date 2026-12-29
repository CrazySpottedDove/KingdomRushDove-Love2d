function love.load()
	assert(love.getVersion() == 12)
	assert(jit and require("ffi"))
	assert(type(love.system.setTargetFrameRate) == "function")
	print(jit.version, love.graphics.getRendererInfo())
	love.event.quit(0)
end

function love.errorhandler(message)
	print(debug.traceback(message))
	return function() return 1 end
end
