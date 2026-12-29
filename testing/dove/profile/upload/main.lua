-- Isolate SpriteBatch uploads without changing the number or order of draws.
local G = love.graphics
local batchCount, frames = 98, 250
local batches = {}

local function measure(name, round, a, b)
	local update = name == "separate" or name == "interleave"
	for i = 1, batchCount do
		batches[i]:setTexture(name ~= "staticSame" and i % 2 == 0 and b or a)
	end

	local draw, total = 0, 0
	local now = love.timer.getTime
	for frame = -49, frames do
		love.event.pump()
		for event in love.event.poll() do
			if event == "quit" then return false end
		end
		local start = now()
		G.clear(0, 0, 0, 1)
		if update then
			for i = 1, batchCount do batches[i]:set(1, i*10, 100) end
		end
		if name == "interleave" then
			for i = 1, batchCount do
				batches[i]:flush()
				G.draw(batches[i])
			end
		else
			if update then
				for i = 1, batchCount do batches[i]:flush() end
			end
			for i = 1, batchCount do G.draw(batches[i]) end
		end
		if frame == 0 then assert(G.getStats().drawcalls == batchCount) end
		local pre = now()
		G.present()
		local finish = now()
		if frame > 0 then
			draw = draw + (pre - start)
			total = total + (finish - start)
		end
	end
	print("RESULT", round, name, draw*1000/frames, (total-draw)*1000/frames, total*1000/frames)
	return true
end

function love.run()
	return function()
		print(G.getRendererInfo())
		print("vsync", love.window.getVSync(), G.getDimensions())
		assert(love.window.getVSync() == 0)
		local data = love.image.newImageData(16, 16)
		data:mapPixel(function(x, y) return x/16, y/16, 0.5, 0.6 end)
		local a, b = G.newImage(data), G.newImage(data)
		for i = 1, batchCount do
			local batch = G.newSpriteBatch(a, 90, "stream")
			batch:add(i*10, 100)
			batch:add(i*10, 120)
			batches[i] = batch
		end
		local order = {"staticSame", "staticAlt", "separate", "interleave"}
		for round = 1, 6 do
			for i = 1, #order do
				local index = round % 2 == 0 and #order+1-i or i
				if not measure(order[index], round, a, b) then return 0 end
			end
		end
		return 0
	end
end

function love.errorhandler(message)
	print(debug.traceback(message))
	return function() return 1 end
end
