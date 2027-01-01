local G = love.graphics

local function imageData(i)
	local data = love.image.newImageData(4 + math.floor((i-1) / 3), 8)
	data:mapPixel(function(x, y)
		return i / 18, x / 16, y / 8, 0.75
	end)
	return data
end

local function image(i)
	local tex = G.newImage(imageData(i), { mipmaps = true })
	tex:setFilter("nearest", "nearest")
	return tex
end

local function render(draw, shader)
	local canvas = G.newCanvas(48, 12, { dpiscale = 1 })
	G.setCanvas(canvas)
	G.clear(0, 0, 0, 0)
	G.setShader(shader)
	local before = G.getStats().drawcalls
	draw()
	G.flushBatch()
	local calls = G.getStats().drawcalls - before
	assert(G.getShader() == shader)
	G.setShader()
	G.setCanvas()
	return G.readbackTexture(canvas):getString(), calls
end

local function checkUniformReuse()
	local shader = G.newShader([[
		extern number gain;
		vec4 effect(vec4 color, Image tex, vec2 uv, vec2 pixel) {
			return Texel(tex, uv) * color * gain;
		}
	]])
	local textures = {image(1), image(2)}
	local function draw(reuse)
		shader:send("gain", 1)
		for i, id in ipairs({1, 1, 1, 2, 1, 1}) do
			local tex = reuse and textures[id] or image(id)
			local filter = i == 2 and "linear" or "nearest"
			tex:setFilter(filter, filter)
			if reuse and i == 3 then shader:send("gain", 0) end
			if reuse and i == 4 then shader:send("gain", 1) end
			if reuse or i ~= 3 then
				G.draw(tex, (i - 1) * 8, 0, 0, 2, 1.5)
				G.flushBatch()
			end
		end
	end
	local reference = render(function() draw(false) end, shader)
	local result = render(function() draw(true) end, shader)
	assert(result == reference, "a sampler or uniform change was lost between draws")
end

local function checkSpriteSampling()
	local a = G.newImage(imageData(1))
	local b = G.newImage(imageData(10))
	local mip = image(14)
	local batch = G.newMultiSpriteBatch(3, "stream")
	local function compare(c)
		local function draw(which)
			local function sprite(tex, x, scale)
				if which == "batch" then
					batch:add(tex, x, 1, 0, scale, scale)
				else
					G.draw(tex, x, 1, 0, scale, scale)
					if which == "single" then G.flushBatch() end
				end
			end
			batch:clear()
			sprite(a, 1, 1.25)
			sprite(b, 12, 0.375)
			sprite(c, 20, 0.25)
			if which == "batch" then G.draw(batch) end
		end
		local reference = render(function() draw("single") end)
		for _, mode in ipairs({"batch", "auto"}) do
			local actual, calls = render(function() draw(mode) end)
			assert(actual == reference and calls == 1, mode .. " changed minification or split a batch")
		end
	end
	compare(a)
	b:setFilter("nearest", "linear")
	compare(a)
	b:setFilter("linear", "linear")
	compare(mip)
	compare(a)
end

local function checkTextureLimit(textures)
	local batch = G.newMultiSpriteBatch(17, "stream")
	local function draw(n, separate)
		for i = 1, n do
			G.draw(textures[i], 2*i, 1)
			if separate then G.flushBatch() end
		end
	end
	local _, calls = render(function() draw(16, false) end)
	local limit = calls == 1 and 16 or 8
	assert(limit == 8 or G.getRendererInfo() == "Vulkan")
	for _, n in ipairs({8, 9, 16, 17}) do
		batch:clear()
		for i = 1, n do batch:add(textures[i], 2*i, 1) end
		local reference = render(function() draw(n, true) end)
		local auto, autoCalls = render(function() draw(n, false) end)
		local explicit, explicitCalls = render(function() G.draw(batch) end)
		assert(auto == reference and explicit == reference, "slot overflow changed pixels at " .. n)
		assert(autoCalls == math.ceil(n / limit) and explicitCalls == autoCalls, "wrong draw count at " .. n)
	end
	return limit
end

local function checkAutomaticBatch(textures, limit)
	local order = {1, 2, 1, 3, 4, 5, 6, 7, 8, 2, 9, 1}
	local function sprites(separate)
		for i, id in ipairs(order) do
			G.draw(textures[id], i * 3, 1)
			if separate then G.flushBatch() end
		end
	end
	local reference = render(function() sprites(true) end)
	local actual, calls = render(function() sprites(false) end)
	assert(actual == reference and calls == math.ceil(9 / limit), "automatic batching changed overlap or slot overflow")

	local function clipped(separate)
		G.draw(textures[1], 0, 2)
		if separate then G.flushBatch() end
		G.draw(textures[2], 1, 2)
		G.setScissor(2, 3, 3, 4)
		G.draw(textures[3], 1, 1)
		if separate then G.flushBatch() end
		G.draw(textures[2], 3, 0)
		G.setScissor()
	end
	reference = render(function() clipped(true) end)
	actual, calls = render(function() clipped(false) end)
	assert(actual == reference and calls == 2, "automatic batch crossed scissor change")

	local shader = G.newShader([[
		vec4 effect(vec4 color, Image tex, vec2 uv, vec2 pixel) {
			return Texel(tex, uv).bgra * color + vec4(VaryingTexCoord.z);
		}
	]])
	reference = render(function() sprites(true) end, shader)
	actual, calls = render(function() sprites(false) end, shader)
	assert(actual == reference and calls == #order, "custom shader saw automatic texture slots")

	collectgarbage("collect")
	local before = G.getStats().textures
	local pending = {}
	for i = 1, limit do pending[i] = image(i) end
	local drawcalls = G.getStats().drawcalls
	for _, tex in ipairs(pending) do
		G.draw(tex)
		tex:release()
	end
	assert(G.getStats().textures == before + limit)
	G.flushBatch()
	assert(G.getStats().drawcalls == drawcalls + 1)
	collectgarbage("collect")
	assert(G.getStats().textures == before, "automatic batch kept a texture alive")
end

local function checkLabels()
	G.push("all")
	G.setFont(G.newFont(9))
	for _, align in ipairs({"left", "center", "right"}) do
		local reference = render(function()
			G.setColor(0, 0, 0, 0.7)
			for _, offset in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
				G.printf({"123"}, 2 + offset[1], 1 + offset[2], 50, align, 0, 0.8)
			end
			G.setColor(0.5, 0.6, 0.9, 0.8)
			G.printf({"123"}, 2, 1, 50, align, 0, 0.8)
		end)
		local actual, calls = render(function()
			G.drawLabel("123", 2, 1, 50, align, 0.8, 1, 0.7)
		end)
		assert(actual == reference and calls == 1, "label outline changed text or split the batch")
	end
	G.pop()
end

local function checkViewBatch(textures)
	local batch = G.newMultiSpriteBatch(1, "stream")
	batch:setColor(1, 0, 0, 1)
	local quad = G.newQuad(1, 1, 3, 5, textures[1])
	local function views(batched)
		G.push("all")
		G.translate(6, 1)
		G.setColor(0.25, 0.5, 1, 0.75)
		if batched then
			G.pushView(1.5, 0.8, 0.2, -2, -1, 0.625)
			batch:addTransformed(textures[1], quad, 1, 2)
			G.pushView(1, -1, 0, 2, -9, 0.5)
			batch:addTransformed(textures[2], 0, 0)
			G.pop()
			batch:addTransformed(textures[3], 4, 0)
			G.pop()
			G.push("transformcolor")
			G.origin()
			G.setColor(1, 1, 1, 1)
			G.draw(batch)
			G.pop()
			assert(select(2, batch:getColor()) == 0)
		else
			G.push()
			G.scale(1.5, 0.8)
			G.rotate(0.2)
			G.translate(-2, -1)
			G.setColor(1, 1, 1, 0.75 * 0.625)
			G.draw(textures[1], quad, 1, 2)
			G.push()
			G.scale(1, -1)
			G.translate(2, -9)
			G.setColor(1, 1, 1, 0.75 * 0.625 * 0.5)
			G.draw(textures[2], 0, 0)
			G.pop()
			G.setColor(1, 1, 1, 0.75 * 0.625)
			G.draw(textures[3], 4, 0)
			G.pop()
			G.setColor(0.25, 0.5, 1, 0.75)
		end
		G.draw(textures[1], 20, 1)
		G.pop()
	end
	local expected = render(function() views(false) end)
	local actual, calls = render(function() views(true) end)
	assert(actual == expected and calls == 2)
end

local function checkStreamReuse(textures)
	local a, b = textures[1], textures[2]
	local single = G.newSpriteBatch(a, 90, "stream")
	local multi = G.newMultiSpriteBatch(1, "stream")
	local large = G.newSpriteBatch(b, 1024, "stream")
	local array = G.newArrayTexture({imageData(1), imageData(2)})
	array:setFilter("nearest", "nearest")
	local layers = G.newSpriteBatch(array, 1, "stream")
	layers:addLayer(2, 44, 0)
	for i = 1, 1024 do large:add(0, 0) end
	large:setDrawRange(1024, 1)
	multi:add(a, 0, 0)
	multi:add(b, 4, 0)

	local expected = render(function()
		for i, tex in ipairs({a, a, a, b, a, b, a, b, a, b, a, b}) do
			G.draw(tex, 4*(i-1), 0)
		end
	end)
	for frame = 1, 5 do
		local actual = render(function()
			-- Explicit flushes must not clobber pending automatic draws.
			G.draw(a, 0, 0)
			single:clear()
			single:add(4, 0)
			single:flush()
			single:flush()
			G.draw(single)
			G.draw(multi, 8, 0)
			-- Force stream growth between uses of the same unmodified batch.
			large:flush()
			G.draw(multi, 16, 0)
			single:set(1, 24, 0)
			G.draw(single)
			G.draw(large, 28, 0)
			single:clear()
			single:add(32, 0)
			G.draw(single)
			multi:setDrawRange(2, 1)
			G.draw(multi, 32, 0)
			multi:setDrawRange()
			G.draw(single, 8, 0)
			G.draw(layers)
		end)
		assert(actual == expected, "stream reuse changed pixels in frame " .. frame)
		G.present()
	end
end

local function checkInterpolated(textures)
	local ffi = require("ffi")
	local State = ffi.typeof([[
		struct {
			double x, y, dx, dy, sort_y, sort_dy;
			int32_t z, draw_order;
			uint32_t previous, index;
			float half_width, half_height;
			uint32_t frame;
			float angle, sx, sy, ox, oy, kx, ky, r, g, b, a;
		}
	]])
	assert(ffi.sizeof(State) == 120)
	local n = 63
	local data = love.data.newByteData(n * ffi.sizeof(State))
	local states = ffi.cast(ffi.typeof("$ *", State), data:getFFIPointer())
	ffi.fill(states, data:getSize())
	local batch = G.newMultiSpriteBatch(1, "stream")
	for i = 1, 2 do
		local tex = textures[i]
		local s = states[i-1]
		s.frame = batch:registerFrame(tex, G.newQuad(0, 0, 4, 8, tex))
		s.x, s.y, s.sx, s.sy = 6, 2, 1, 1
		s.half_width, s.half_height = 2, 4
		s.r, s.g, s.b, s.a = 1, 1, 1, 1
	end
	states[0].dx, states[0].dy = 2, -2
	states[0].sort_y, states[0].sort_dy = 1, 2
	batch:prepareSprites(0, data, 2)
	states[0].frame = 3
	assert(not pcall(batch.prepareSprites, batch, 0, data, 2))
	assert(not pcall(batch.prepareSprites, batch, 0, data, n + 1))
	assert(not pcall(batch.prepareSprites, batch, 0/0))
	assert(not pcall(batch.getSpritePosition, batch, 0))
	assert(not pcall(batch.drawInterpolated, batch, 4))
	for _, lag in ipairs({0, 1, 0.5, 0}) do
		batch:prepareSprites(lag)
		local x, y, rank = batch:getSpritePosition(1)
		assert(x == 6 - 2 * lag and y == 2 + 2 * lag and rank == (lag >= 0.5 and 2 or 1))
		local expected = render(function()
			if rank == 2 then G.draw(textures[2], 6, 2) end
			G.draw(textures[1], x, y)
			if rank == 1 then G.draw(textures[2], 6, 2) end
		end)
		local actual, calls = render(function()
			assert(batch:drawInterpolated(1, 0) == 0)
			assert(batch:drawInterpolated(1, 1) == 2)
		end)
		assert(actual == expected and calls == 1)
	end
	states[0].frame, states[0].previous, states[1].previous = 1, 2, 1
	states[2].z, states[2].index = 1, 99
	states[3].z, states[3].index = 1, 36
	batch:prepareSprites(0.5, data, 4)
	assert(select(3, batch:getSpritePosition(1)) == 2)
	local _, calls = render(function()
		assert(batch:drawInterpolated(1, 1, 20, 30, 0, 12) == 2)
		local last, index, adjacent = batch:drawInterpolated(3, 2)
		assert(last == 3 and index == 99 and adjacent)
		last, index, adjacent = batch:drawInterpolated(last + 1, 2)
		assert(last == 4 and index == 36 and not adjacent)
	end)
	assert(calls == 0)

	local order = {}
	for i = 1, n do
		local s = states[i-1]
		s.z, s.sort_y, s.sort_dy, s.draw_order = i % 3, i % 7, i % 5, i
		order[i] = i
	end
	batch:prepareSprites(0, data, n)
	for _, lag in ipairs({0, 0.75, 0.25, 1}) do
		batch:prepareSprites(lag)
		table.sort(order, function(i, j)
			local a, b = states[i-1], states[j-1]
			if a.z ~= b.z then return a.z < b.z end
			local y1, y2 = a.sort_y - a.sort_dy * lag, b.sort_y - b.sort_dy * lag
			if y1 ~= y2 then return y1 > y2 end
			return i < j
		end)
		for rank, slot in ipairs(order) do
			assert(select(3, batch:getSpritePosition(slot)) == rank)
		end
	end

	-- A full reversal exhausts the local repair budget. At the crossing
	-- all Y keys tie and must retain the last order in either direction.
	for i = 1, n do
		local s = states[i-1]
		s.z, s.sort_y, s.sort_dy, s.draw_order = 0, i, 2 * i, 0
	end
	batch:prepareSprites(0, data, n, true)
	local reversed = false
	for _, lag in ipairs({0, 0.5, 1, 0.5, 0}) do
		batch:prepareSprites(lag)
		if lag ~= 0.5 then reversed = lag == 1 end
		for i = 1, n do
			assert(select(3, batch:getSpritePosition(i)) == (reversed and i or n + 1 - i))
		end
	end

	-- Only the first item of the right half crosses. It must follow equal keys.
	local crossing = math.floor(n / 2) + 1
	for i = 1, n do
		local s = states[i-1]
		s.z, s.sort_y, s.sort_dy, s.draw_order, s.previous = 0, 0, 0, i, 0
	end
	for _, after in ipairs({0, 10, crossing - 2}) do
		states[crossing-1].draw_order = after
		batch:prepareSprites(0, data, n)
		for i = 1, n do
			local rank = i
			if i == crossing then
				rank = after + 1
			elseif i > after and i < crossing then
				rank = i + 1
			end
			assert(select(3, batch:getSpritePosition(i)) == rank)
		end
	end

	-- A shared submission can drop, add and reorder entries with equal keys.
	for i = 1, n do
		local s = states[i-1]
		s.z, s.sort_y, s.sort_dy, s.draw_order = 0, 0, 0, n - i
		s.frame = 1
	end
	batch:prepareSprites(0, data, n, true)
	for i = 1, n do
		assert(select(3, batch:getSpritePosition(i)) == n + 1 - i)
	end
	for i, previous in ipairs({0, 1, n, 0, 1, 3}) do
		states[i-1].previous, states[i-1].draw_order = previous, 0
	end
	batch:prepareSprites(0, data, 6, true)
	for slot, rank in ipairs({5, 3, 1, 6, 4, 2}) do
		assert(select(3, batch:getSpritePosition(slot)) == rank)
	end

	-- ByteData stays alive even when Lua releases its last reference.
	states, data = nil, nil
	collectgarbage()
	batch:prepareSprites(0.5)
	local x, y = batch:getSpritePosition(1)
	assert(x == 5 and y == 3)
	local _, sharedCalls = render(function()
		assert(batch:drawInterpolated(1, 1) == 6)
	end)
	assert(sharedCalls == 1)
	batch:clearFrames()
	assert(not pcall(batch.getSpritePosition, batch, 1))
	batch:prepareSprites(0, love.data.newByteData(1), 0)
	assert(batch:drawInterpolated() == 0)
end

local function checkBufferColors(Command)
	local ffi = require("ffi")
	local pixel = love.image.newImageData(1, 1)
	pixel:setPixel(0, 0, 1, 1, 1, 1)
	local tex = G.newImage(pixel)
	local quad = G.newQuad(0, 0, 1, 1, tex)
	local reference = G.newSpriteBatch(tex, 256)
	local single = G.newSpriteBatch(tex, 256)
	local multi = G.newMultiSpriteBatch(256, "stream")
	local id = multi:registerFrame(tex, quad)
	assert(single:registerFrame(quad) == id)
	local data = love.data.newByteData(256 * ffi.sizeof(Command))
	local cmds = ffi.cast(ffi.typeof("$ *", Command), data:getFFIPointer())
	ffi.fill(cmds, data:getSize())
	for i = 0, 255 do
		local c = cmds[i]
		c.frame, c.x, c.y, c.sx, c.sy = id, i % 32, math.floor(i / 32), 1, 1
		-- Exercise exact byte values, truncation on both sides and clamping.
		c.r, c.g, c.b, c.a = i / 255, (i - 0.25) / 255, (255.75 - i) / 255, (i + 0.5) / 255
		reference:setColor(c.r, c.g, c.b, c.a)
		reference:add(quad, c.x, c.y)
	end
	single:addBuffer(data, 256)
	G.push("all")
	G.setBlendMode("replace", "premultiplied")
	local expected = render(function() G.draw(reference) end)
	assert(render(function() G.draw(single) end) == expected, "single-texture command colors changed")
	assert(render(function() multi:drawBuffer(data, 256) end) == expected, "multi-texture command colors changed")
	G.pop()
end

local function checkBuffer(textures, shader)
	local ffi = require("ffi")
	local Command = ffi.typeof([[
		struct {
			uint32_t frame;
			float x, y, angle, sx, sy, ox, oy, kx, ky;
			float r, g, b, a;
		}
	]])
	assert(ffi.sizeof(Command) == 56)
	checkBufferColors(Command)
	local data = love.data.newByteData(#textures * ffi.sizeof(Command))
	local commands = ffi.cast(ffi.typeof("$ *", Command), data:getFFIPointer())
	local reference = G.newMultiSpriteBatch(1, "dynamic")
	local batch = G.newMultiSpriteBatch(1, "stream")
	local quad = G.newQuad(0, 0, 4, 8, textures[1])
	for i, tex in ipairs(textures) do
		local c = commands[i-1]
		c.frame = batch:registerFrame(tex, quad)
		c.x, c.y, c.angle = 2*i, 5, i == 3 and 0.4 or 0
		c.sx, c.sy, c.ox, c.oy = i % 2 == 0 and -1 or 1, 1.1, 1, 2
		c.kx, c.ky = i == 5 and 0.25 or 0, i == 7 and -0.2 or 0
		c.r, c.g, c.b, c.a = 1.1, 0.7, i == 2 and -1 or 1, i / 9
	end
	quad:setViewport(1, 1, 3, 5)
	for i, tex in ipairs(textures) do
		local c = commands[i-1]
		reference:setColor(c.r, c.g, c.b, c.a)
		reference:add(tex, quad, c.x, c.y, c.angle, c.sx, c.sy, c.ox, c.oy, c.kx, c.ky)
	end
	batch:setColor(0.5, 1, 0, 1)
	batch:addBuffer(data, 0)
	assert(batch:getCount() == 0)
	for _, count in ipairs({-1, 0.5, #textures + 1, 1e20}) do
		assert(not pcall(batch.addBuffer, batch, data, count))
		assert(not pcall(batch.drawBuffer, batch, data, count))
	end
	assert(not pcall(batch.addBuffer, batch, "invalid", 1))
	local single = G.newSpriteBatch(textures[1], 1)
	assert(not pcall(single.registerFrame, single, textures[1], quad))
	assert(not pcall(single.addBuffer, single, data, 1))
	assert(not pcall(single.drawBuffer, single, data, 1))
	local ordinary = G.newSpriteBatch(textures[1], 1)
	for i = 1, #textures do
		assert(single:registerFrame(quad) == i)
		local c = commands[i-1]
		ordinary:setColor(c.r, c.g, c.b, c.a)
		ordinary:add(quad, c.x, c.y, c.angle, c.sx, c.sy, c.ox, c.oy, c.kx, c.ky)
	end
	single:addBuffer(data, #textures)
	single:clearFrames()
	assert(not pcall(single.addBuffer, single, data, 1))
	assert(single:getCount() == #textures)
	assert(render(function() G.draw(ordinary) end) == render(function() G.draw(single) end))
	batch:drawBuffer(data, 0)
	batch:addBuffer(data, 1)
	assert(not pcall(batch.drawBuffer, batch, data, 1))
	local saved = commands[1].frame
	for _, id in ipairs({0, #textures + 1}) do
		commands[1].frame = id
		assert(not pcall(batch.addBuffer, batch, data, 2))
		assert(batch:getCount() == 1 and batch:getTexture(1) == textures[1])
	end
	commands[1].frame = saved
	batch:clear()
	commands[1].frame = 0
	assert(not pcall(batch.drawBuffer, batch, data, 2))
	commands[1].frame = saved
	G.push()
	G.translate(1, 1)
	for _, custom in ipairs({false, shader}) do
		local expected, draws = render(function() G.draw(reference) end, custom or nil)
		local actual, calls = render(function() batch:drawBuffer(data, #textures) end, custom or nil)
		assert(actual == expected and calls == draws and batch:getCount() == 0, "immediate sprites differ")
	end
	G.pop()
	local canvas = G.newCanvas(4, 8, {dpiscale = 1})
	local original = commands[1].frame
	commands[1].frame = batch:registerFrame(canvas, quad)
	G.setCanvas(canvas)
	assert(not pcall(batch.drawBuffer, batch, data, 2))
	G.setCanvas()
	commands[1].frame = original
	batch:addBuffer(data, #textures)
	assert(batch:getCount() == #textures and batch:getColor() == 0.5)
	batch:clearFrames()
	assert(not pcall(batch.addBuffer, batch, data, 1))
	for _, custom in ipairs({false, shader}) do
		local expected, draws = render(function() G.draw(reference) end, custom or nil)
		local actual, calls = render(function() G.draw(batch) end, custom or nil)
		assert(actual == expected and calls == draws, "buffered sprites differ from individual adds")
	end

	batch:clear()
	collectgarbage("collect")
	local before = G.getStats().textures
	commands[0].frame = batch:registerFrame(image(1), G.newQuad(0, 0, 4, 8, 4, 8))
	collectgarbage("collect")
	batch:addBuffer(data, 1)
	batch:addBuffer(data, 1)
	batch:clear()
	collectgarbage("collect")
	assert(G.getStats().textures == before + 1)
	batch:clearFrames()
	collectgarbage("collect")
	assert(G.getStats().textures == before, "clearFrames kept a texture alive")

	-- Mix frame-backed sprites, edits and ordinary additions, then remove
	-- the registry while the batch is the last owner of all three images.
	commands[0].frame = batch:registerFrame(image(1), quad)
	batch:addBuffer(data, 1)
	batch:addBuffer(data, 1)
	batch:setTexture(image(2), 2)
	batch:add(image(3), 10, 0)
	batch:clearFrames()
	collectgarbage("collect")
	assert(G.getStats().textures == before + 3)
	render(function() G.draw(batch) end)
	batch:setTexture(textures[1], 1)
	collectgarbage("collect")
	assert(G.getStats().textures == before + 2)
	batch:clear()
	collectgarbage("collect")
	assert(G.getStats().textures == before)
end

function love.load(args)
	print(G.getRendererInfo())
	local textures = {}
	for i = 1, 17 do textures[i] = image(i) end
	local limit = checkTextureLimit(textures)
	print("Sprite texture slots", limit)
	checkAutomaticBatch(textures, limit)
	checkSpriteSampling()
	checkUniformReuse()
	checkLabels()
	local batch = G.newMultiSpriteBatch(1, "dynamic")
	assert(batch:typeOf("SpriteBatch") and batch:isMultiTexture())
	local quad = G.newQuad(1, 1, 3, 5, textures[1])
	local transform = love.math.newTransform(1, 2)
	local order = {1, 2, 1, 3, 4, 5, 6, 7, 8, 2}
	local function fill()
		batch:clear()
		batch:setColor(1, 1, 1, 1)
		for i, id in ipairs(order) do
			local tex = textures[id]
			if i == 1 then
				assert(batch:add(tex, quad, transform) == i)
			else
				assert(batch:add(tex, (i-1)*3, 2) == i)
			end
		end
	end
	local function check(expected, shader)
		local first, count = batch:getDrawRange()
		first, count = first or 1, count or #order
		local reference = render(function()
			for i = first, math.min(first+count-1, #order) do
				local tex = textures[order[i]]
				assert(batch:getTexture(i) == tex)
				if i == 1 then
					G.draw(tex, quad, transform)
				else
					G.draw(tex, (i-1)*3, 2)
				end
			end
		end, shader)
		local actual, calls = render(function() G.draw(batch) end, shader)
		assert(expected == calls, ("expected %d draws, got %d"):format(expected, calls))
		assert(reference == actual, "SpriteBatch differs from ordered individual draws")
	end

	fill()
	assert(batch:getBufferSize() >= #order)
	check(1)
	order[11] = 9
	batch:add(textures[9], 30, 2)
	batch:flush()
	check(math.ceil(9 / limit))
	batch:setDrawRange(3, 9)
	check(math.ceil(9 / limit))
	batch:setDrawRange(10, 2)
	check(1)
	batch:setDrawRange()
	order[2], order[10] = 3, 3
	batch:set(2, textures[3], 3, 2)
	batch:setTexture(textures[3], 10)
	check(1)
	local shader = G.newShader([[
		vec4 effect(vec4 color, Image tex, vec2 uv, vec2 pixel) {
			return Texel(tex, uv).bgra * color + vec4(VaryingTexCoord.z);
		}
	]])
	check(11, shader)
	check(1)
	batch:set(2, textures[1], 3, 2)
	order[2] = 1
	check(9, shader)
	check(1)
	assert(not pcall(batch.set, batch, 0, textures[1]))
	assert(not pcall(batch.set, batch, 12, textures[1]))
	assert(not pcall(batch.addLayer, batch, 1))
	assert(not pcall(batch.getTexture, batch, 0))
	assert(not pcall(batch.setTexture, batch, textures[1], 12))
	batch:clear()
	assert(batch:getCount() == 0)
	local _, empty = render(function() G.draw(batch) end)
	assert(empty == 0)
	fill()
	check(1)

	local single = G.newSpriteBatch(textures[1], 2)
	assert(not single:isMultiTexture())
	single:add(0, 0)
	single:setTexture(textures[2])
	assert(single:getTexture() == textures[2])
	local layer = love.image.newImageData(2, 2)
	local array = G.newArrayTexture({layer, layer})
	local layered = G.newSpriteBatch(array, 2)
	assert(layered:addLayer(2) == 1)
	assert(not pcall(batch.add, batch, array))
	render(function()
		G.draw(layered)
		G.draw(batch)
		G.draw(single)
	end)

	local stream = G.newMultiSpriteBatch(1, "stream")
	local canvas = G.newCanvas(4, 4, { dpiscale = 1 })
	stream:add(canvas)
	G.setCanvas(canvas)
	assert(not pcall(G.draw, stream))
	G.clear(0, 1, 1, 1)
	G.setCanvas()
	stream:setColor(1, 0, 0, 1)
	stream:add(textures[1], 0, 0, 0, 0.5)
	local expected = render(function()
		G.draw(canvas, 2, 1)
		G.setColor(1, 0, 0, 1)
		G.draw(textures[1], 2, 1, 0, 0.5)
		G.setColor(1, 1, 1, 1)
	end)
	local actual, calls = render(function() G.draw(stream, 2, 1) end)
	assert(expected == actual and calls == 1)

	-- Clearing a batch must release even the textures of the last GPU draw.
	collectgarbage("collect")
	local count = G.getStats().textures
	stream:clear()
	for i = 1, limit do stream:add(image(i)) end
	collectgarbage("collect")
	assert(G.getStats().textures == count + limit)
	G.draw(stream)
	stream:clear()
	collectgarbage("collect")
	assert(G.getStats().textures == count, "multi-texture shader kept old textures alive")
	checkBuffer(textures, shader)
	checkInterpolated(textures)
	checkStreamReuse(textures)
	checkViewBatch(textures)
	print("Dove multi-texture SpriteBatch OK")
	if args and args[1] == "--bench" then
		require("bench")
	end
	if love.system.getOS() == "Android" then
		local renderer, version, vendor, device = G.getRendererInfo()
		local result = table.concat({
			"PASS   /   SpriteBatch",
			renderer .. "   " .. version, vendor .. "   " .. device, "",
			("%d textures in 1 draw, %d in 2 draws"):format(limit, limit + 1),
			"Pixels, custom shader and stream reuse passed.",
			"Tap to close."
		}, "\n")
		function love.draw()
			local scale = math.min(G.getWidth() / 380, G.getHeight() / 180)
			G.scale(scale)
			G.printf(result, 16, 18, G.getWidth() / scale - 32, "left")
		end
		function love.touchpressed() love.event.quit() end
	else
		love.event.quit(0)
	end
end

-- Keep the on-screen error handler on devices without a console.
if love.system.getOS() ~= "Android" then
	function love.errorhandler(message)
		print(debug.traceback(message))
		return function() return 1 end
	end
end
