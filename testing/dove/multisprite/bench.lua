-- Optional CPU timings for bulk uploads and Vulkan draw submission.
-- Leave the GPU presentation wait outside the timed region.
local ffi = require("ffi")
local G = love.graphics
local count, repeats = 1024, 12
local data = love.data.newByteData(count * 56)
local commands = ffi.cast([[
	struct {
		uint32_t frame;
		float x, y, angle, sx, sy, ox, oy, kx, ky;
		float r, g, b, a;
	} *
]], data:getFFIPointer())
local batch = G.newMultiSpriteBatch(count, "stream")
for i = 1, 16 do
	local image = G.newImage(love.image.newImageData(4, 4))
	assert(i == batch:registerFrame(image, G.newQuad(0, 0, 4, 4, image)))
end
local target = G.newCanvas(480, 240)
local now = love.timer.getTime
for _, mode in ipairs({"upload", "single", "mixed", "canvas", "retained", "direct", "direct-mixed"}) do
	for i = 0, count - 1 do
		local c = commands[i]
		if mode == "single" then
			c.frame = 1
		elseif mode == "mixed" or mode == "direct-mixed" then
			c.frame = math.floor(i / 8) % 16 + 1
		else
			c.frame = i % 8 + 1
		end
		c.x, c.y = i % 100 * 4, math.floor(i / 100) * 4
		c.angle = i % 19 == 0 and 0.25 or 0
		c.sx, c.sy = 1, 1
		c.r, c.g, c.b, c.a = 1, 1, 1, 1
	end

	local direct = mode == "direct" or mode == "direct-mixed"
	batch:clear()
	local samples = {}
	for frame = 1, 52 do
		if mode == "canvas" then G.setCanvas(target) end
		G.clear()
		local start = now()
		for j = 1, repeats do
			if direct then
				batch:drawBuffer(data, count)
			else
				batch:clear()
				batch:addBuffer(data, count)
				if mode == "upload" then batch:flush() else G.draw(batch) end
			end
		end
		local us = (now() - start) * 1e6 / repeats
		if mode == "canvas" then G.setCanvas() end
		G.present()
		if frame > 8 then samples[#samples + 1] = us end
	end
	table.sort(samples)
	local mid = #samples / 2
	print(("%-8s %7.2f us per %d sprites"):format(mode, (samples[mid] + samples[mid+1]) / 2, count))
end

local function measureText(name, draw)
	local samples = {}
	local calls
	for frame = 1, 14 do
		G.clear()
		local before = G.getStats().drawcalls
		local start = now()
		for i = 1, 400 do
			draw()
			G.flushBatch()
		end
		local elapsed = (now() - start) * 1e6 / 400
		calls = (G.getStats().drawcalls - before) / 400
		if frame > 3 then samples[#samples + 1] = elapsed end
		G.present()
	end
	table.sort(samples)
	print(("%-20s %7.2f us, %.1f draws"):format(name, samples[6], calls))
end

G.push("all")
local font = G.newFont(12)
G.setFont(font)
local text = {"99999", "2373", "15/15"}
local labels = {}
local group = G.newTextBatch(font)
for i = 1, 3 do
	labels[i] = G.newTextBatch(font, text[i])
	group:add(text[i], 80 * i, 25)
end
measureText("printf", function()
	for i = 1, 3 do G.printf(text[i], 80 * i, 25, 71, "left", 0, 1) end
end)
measureText("print", function()
	for i = 1, 3 do G.print(text[i], 80 * i, 25) end
end)
measureText("drawLabel", function()
	for i = 1, 3 do G.drawLabel(text[i], 80 * i, 25, 71, "left", 1) end
end)
measureText("separate TextBatch", function()
	for i = 1, 3 do G.draw(labels[i]) end
end)
measureText("single TextBatch", function() G.draw(group) end)
measureText("outlined printf", function()
	G.setColor(0, 0, 0, 0.85)
	G.printf("Test Boss", 41, 25, 150, "left")
	G.printf("Test Boss", 39, 25, 150, "left")
	G.printf("Test Boss", 40, 26, 150, "left")
	G.printf("Test Boss", 40, 24, 150, "left")
	G.setColor(1, 1, 1, 1)
	G.printf("Test Boss", 40, 25, 150, "left")
end)
measureText("outlined drawLabel", function()
	G.drawLabel("Test Boss", 40, 25, 150, "left", 1, 1, 0.85)
end)
G.pop()
