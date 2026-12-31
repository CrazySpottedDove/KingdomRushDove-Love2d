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
