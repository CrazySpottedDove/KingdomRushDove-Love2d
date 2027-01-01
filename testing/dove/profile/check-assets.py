"""Exercise compressed image ownership, audio conversion and concurrent PhysFS reads."""
import argparse
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import wave
import zipfile
import zlib

CONF = """
function love.conf(t)
	for k in pairs(t.modules) do t.modules[k] = false end
	t.modules.data, t.modules.timer, t.modules.thread = true, true, true
	t.modules.loader = true
	t.modules.audio, t.modules.sound, t.modules.image = true, true, true
	t.window = false
end

function love.errorhandler(e)
	local f = assert(io.open("error.txt", "wb"))
	f:write(tostring(e), debug.traceback())
	f:close()
	os.exit(1)
end
"""

MAIN = r"""
local fs, image, audio, sound = love.filesystem, love.image, love.audio, love.sound
local ffi = require("ffi")

local function change(data, offset)
	local bytes = ffi.cast("uint8_t *", data:getFFIPointer())
	bytes[offset] = (bytes[offset] + 1) % 256
end

local function checkImage(name, header, bytes, width, levels)
	local raw = assert(fs.read(name))
	local expected = raw:sub(header + 1, header + bytes)
	local img = image.newCompressedData(name)
	assert(img:getSize() == bytes and img:getString() == expected, name)
	assert(img:getMipmapCount() == levels)
	for i = 1, levels do
		local w, h = img:getDimensions(i)
		assert(w == width and h == width)
		width = math.max(1, width / 2)
	end

	-- Neither mutable Lua buffers nor a clone may alias the image.
	local clone = img:clone()
	change(img, 0)
	img:release()
	collectgarbage()
	assert(clone:getString() == expected)
	for _, data in ipairs({fs.newFileData(name), love.data.newByteData(raw)}) do
		local snapshot = image.newCompressedData(data)
		change(data, header)
		data:release()
		assert(snapshot:getString() == expected)
	end
	local file = assert(fs.openFile(name, "r"))
	local fromFile = image.newCompressedData(file)
	file:close()
	file:release()
	collectgarbage()
	assert(fromFile:getString() == expected)
end

local function checkAudio(name)
	local file = fs.newFileData(name)
	local pcm = sound.newSoundData(file)
	local decoder = sound.newDecoder(file, 1024)
	local first = assert(decoder:decode())
	local rest = sound.newSoundData(decoder)
	assert(first:getString() .. rest:getString() == pcm:getString(), name)
	for _, input in ipairs({name, file, love.data.newByteData(file:getString()), pcm}) do
		local src = audio.newSource(input, "static")
		assert(src:getType() == "static")
		assert(src:getChannelCount() == pcm:getChannelCount())
		assert(src:getDuration("samples") == pcm:getSampleCount())
		src:release()
	end
	assert(audio.newSource(name, "stream"):getType() == "stream")
	assert(audio.newSource(sound.newDecoder(name)):getType() == "stream")
end

local function checkHooks()
	for _, key in ipairs({"newDecoder", "newSoundData"}) do
		local original = sound[key]
		local calls = 0
		sound[key] = function(...)
			calls = calls + 1
			return original(...)
		end
		local src = audio.newSource("click.ogg", "static")
		assert(calls == 1 and src:getType() == "static", key)
		sound[key] = original
	end
end

local function checkReaders()
	fs.setSymlinksEnabled(true)
	local overlay = fs.getSource() .. "/overlay"
	local archive = fs.getSource() .. "/assets.zip"
	assert(fs.mountFullPath(archive, "pack", "read", true))
	assert(fs.mountFullPath(overlay, "/", "read", false))
	assert(fs.read("marker") == "b")
	local held = assert(fs.openFile("marker", "r"))
	assert(not fs.unmountFullPath(overlay))
	assert(held:close())
	assert(fs.unmountFullPath(overlay) and fs.read("marker") == "a")
	assert(not fs.getInfo("../marker") and not fs.openFile("../marker", "r"))

	local workers = {}
	for i = 1, 4 do
		local t = love.thread.newThread([[
			local fs = require("love.filesystem")
			for j = 1, 300 do
				assert(fs.getInfo("marker").size == 1)
				local value = assert(fs.read("marker"))
				assert(value == "a" or value == "b")
				assert(not fs.getInfo("missing"))
				assert(fs.read("pack/marker") == "z")
			end
		]])
		t:start()
		workers[i] = t
	end
	local mounted = false
	for i = 1, 300 do
		if not mounted then
			assert(fs.mountFullPath(overlay, "/", "read", false))
			mounted = true
		end
		if fs.unmountFullPath(overlay) then mounted = false end
	end
	for _, t in ipairs(workers) do
		t:wait()
		assert(not t:getError(), t:getError())
	end
	if mounted then assert(fs.unmountFullPath(overlay)) end
	assert(fs.unmountFullPath(archive))
	fs.setSymlinksEnabled(false)
	assert(fs.read("marker") == "a")
end

local function checkLoader()
	local loader = love.loader
	local empty = loader.newBatch()
	assert(empty:isComplete())
	empty:start()
	assert(empty:poll(error, true))
	assert(not pcall(empty.addAudio, empty, "bad", "click.ogg", "invalid"))
	assert(not pcall(empty.addImage, empty, "bad", "a\0b"))
	assert(not pcall(empty.addImage, empty, "bad\0key", "pixel.png"))
	assert(not pcall(empty.poll, empty, error, true, 0))

	local batch = loader.newBatch()
	batch:addAudio("static", "click.ogg")
	batch:addAudio("stream", "clickmono.ogg", "stream")
	batch:addImage("dds", "levels.dds")
	batch:addImage("png", "pixel.png")
	batch:addFile("raw", "floats")
	batch:addImage("astc", "block.astc")
	assert(not batch:isComplete())
	assert(not pcall(batch.poll, batch, error, true))
	batch:start()
	batch:addEXO("plain", "plain.exo3")
	batch:addEXO("packed", "packed.exo3")
	batch:addImage("missing", "missing.png")
	batch:addAudio("badAudio", "bad.ogg")
	for _, key in ipairs({"short", "invalid", "count", "ref", "size"}) do
		batch:addEXO(key, key .. ".exo3")
	end
	batch:start()

	local received, count = {}, 0
	local function accept(key, value, err)
		assert(not received[key], key)
		assert((value and err == nil) or (not value and type(err) == "string"), key)
		received[key] = value or err
		count = count + 1
	end
	repeat
		local before = count
		local done, progress = batch:poll(accept, true, 2)
		assert(count > before and count <= before + 2)
		assert(done == batch:isComplete() and progress == count / 15)
	until done
	collectgarbage()
	assert(count == 15 and received.raw == fs.read("floats"))
	for _, key in ipairs({"missing", "badAudio", "short", "invalid", "count", "ref", "size"}) do
		assert(type(received[key]) == "string", key)
	end
	local pcm = sound.newSoundData("click.ogg")
	assert(received.static:getType() == "static")
	assert(received.static:getDuration("samples") == pcm:getSampleCount())
	assert(received.static:getChannelCount() == pcm:getChannelCount())
	assert(received.stream:getType() == "stream" and received.stream:clone():getType() == "stream")
	assert(received.dds:getString() == image.newCompressedData("levels.dds"):getString())
	assert(received.astc:getString() == image.newCompressedData("block.astc"):getString())
	assert(received.png:getString() == image.newImageData("pixel.png"):getString())
	for _, key in ipairs({"packed", "plain"}) do
		local e = received[key]
		assert(e.name == key and e.parts[1] == e.parts.part)
		assert(e.parts[1][2] == -1 and e.parts[1][3] == 2.25)
		assert(e.attach_points[1] == e.attach_points.hand and e.attach_idx.hand == 1)
		assert(e.animations[1].name == "idle")
		local f = e.animations[1].frames
		assert(f[1] == f[3] and f[1] ~= f[2] and f[1].exo_name == key)
		assert(f[1].count == 1 and f[1].base == 0 and f[2].base == 10 and f[2].count == 0)
		assert(e.floats:getString() == fs.read("floats"))
	end

	-- A full staging queue cannot occupy the workers waiting for a consumer.
	local pending = loader.newBatch()
	for i = 1, 32 do pending:addEXO(tostring(i), "large.exo3") end
	pending:start()
	local other = loader.newBatch()
	other:addAudio("short", "samples.wav")
	other:start()
	assert(other:poll(function(key, source)
		assert(key == "short" and source:getType() == "static")
	end, true))
	pending:cancel()
	assert(pending:isComplete() and pending:poll(error, true))

	local more = loader.newBatch()
	more:addImage("first", "pixel.png")
	more:start()
	local complete, fraction = more:poll(function(key)
		assert(key == "first")
		more:addImage("next", "pixel.png")
		more:start()
	end, true)
	assert(not complete and fraction == 0.5)
	assert(more:poll(function(key) assert(key == "next") end, true))
	more:cancel()
	assert(not pcall(more.addImage, more, "late", "pixel.png"))

	local interrupted, seen = loader.newBatch(), 0
	for i = 1, 32 do interrupted:addImage("interrupt", "pixel.png") end
	interrupted:start()
	assert(interrupted:poll(function()
		seen = seen + 1
		interrupted:cancel()
		interrupted:release()
	end, true))
	assert(seen == 1)

	for i = 1, 12 do
		local abandoned = loader.newBatch()
		for j = 1, 40 do abandoned:addImage("drop", "levels.dds") end
		if i % 2 == 1 then abandoned:start() end
		if i % 3 == 0 then
			abandoned:cancel()
			abandoned:cancel()
			assert(abandoned:isComplete() and abandoned:poll(error, true))
			assert(not pcall(abandoned.addImage, abandoned, "drop", "levels.dds"))
		end
	end
	collectgarbage()
	batch:addImage("entry", "levels.dds")
	batch:start()
	local ok, err = pcall(batch.poll, batch, function() error("consumer exception") end, true)
	assert(not ok and tostring(err):find("consumer exception"))
	assert(batch:isComplete() and not pcall(batch.addImage, batch, "later", "pixel.png"))
end

function love.run()
	checkLoader()
	checkImage("levels.dds", 128, 2744, 64, 7)
	checkImage("tail.dds", 128, 2744, 64, 7)
	checkImage("block.astc", 16, 16, 4, 1)
	checkImage("block.pkm", 16, 8, 4, 1)
	checkImage("block.pvr", 52, 8, 4, 1)
	for _, file in ipairs({"zero.astc", "short.astc", "short.dds", "short.pvr"}) do
		assert(not pcall(image.newCompressedData, file), file)
	end
	checkAudio("click.ogg")
	checkAudio("clickmono.ogg")
	checkAudio("samples.wav")
	checkHooks()
	assert(not pcall(audio.newSource, "bad.ogg", "static"))
	assert(not pcall(audio.newSource, "missing.ogg", "static"))
	checkReaders()
	assert(io.open("done", "w")):close()
	return function() return 0 end
end
"""


def fixtures(root):
    resources = Path(__file__).resolve().parents[2] / "resources"
    for name in ("click.ogg", "clickmono.ogg"):
        shutil.copyfile(resources / name, root / name)
    with wave.open(str(root / "samples.wav"), "wb") as wav:
        wav.setparams((1, 2, 22050, 0, "NONE", ""))
        wav.writeframes(bytes(range(256)) * 17)
    (root / "bad.ogg").write_bytes(b"OggS" + bytes(22) + b"\x01\x1e\x01vorbis")
    dds = (resources / "love.dxt1").read_bytes()
    astc = bytes.fromhex("13 ab a1 5c 04 04 01 04 00 00 04 00 00 01 00 00") + bytes(range(16))
    pvr = struct.pack("<IIQ9I", 0x03525650, 0, 7, 0, 0, 4, 4, 1, 1, 1, 1, 0) + bytes(range(8))
    (root / "levels.dds").write_bytes(dds)
    (root / "tail.dds").write_bytes(dds + b"trailer")
    (root / "short.dds").write_bytes(dds[:130])
    (root / "block.astc").write_bytes(astc)
    (root / "short.astc").write_bytes(astc[:-1])
    (root / "zero.astc").write_bytes(astc[:6] + b"\0" + astc[7:])
    (root / "block.pkm").write_bytes(b"PKM 20" + struct.pack(">5H", 1, 4, 4, 4, 4) + bytes(range(8)))
    (root / "block.pvr").write_bytes(pvr)
    (root / "short.pvr").write_bytes(pvr[:-1])
    def chunk(typ, data):
        return struct.pack(">I", len(data)) + typ + data + struct.pack(">I", zlib.crc32(typ + data))

    (root / "pixel.png").write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", 1, 1, 8, 6, 0, 0, 0))
                                     + chunk(b"IDAT", zlib.compress(b"\0\x01\x02\x03\xff")) + chunk(b"IEND", b""))

    def exo(payload, compressed=True):
        return (struct.pack("<4sHHI", b"EXO3", 1, compressed, len(payload))
                + (zlib.compress(payload) if compressed else payload))

    floats = struct.pack("<10f", *range(10))
    header = struct.pack("<HHHII", 1, 1, 1, 2, 1)
    names = b"\4\0part" + struct.pack("<ff", -1, 2.25) + b"\4\0hand\4\0idle"
    frames = struct.pack("<4I2H", 3, 1, 2, 1, 1, 0)
    payload = header + names + frames + floats
    (root / "floats").write_bytes(floats)
    (root / "plain.exo3").write_bytes(exo(payload, False))
    (root / "packed.exo3").write_bytes(exo(payload))
    (root / "short.exo3").write_bytes(exo(payload)[:-2])
    (root / "invalid.exo3").write_bytes(exo(payload[:17]))
    (root / "count.exo3").write_bytes(exo(header + names + frames[:-2] + b"\1\0" + floats))
    (root / "ref.exo3").write_bytes(exo(header + names + struct.pack("<II", 3, 0) + frames[8:] + floats))
    (root / "size.exo3").write_bytes(exo(payload)[:8] + b"\xff" * 4)
    large = struct.pack("<HHHIIHH", 0, 0, 0, 2, 100000, 50000, 50000) + bytes(4000000)
    (root / "large.exo3").write_bytes(exo(large))
    (root / "marker").write_bytes(b"a")
    (root / "overlay").mkdir()
    (root / "overlay/marker").write_bytes(b"b")
    with zipfile.ZipFile(root / "assets.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("marker", b"z")


def check(executable):
    with tempfile.TemporaryDirectory(prefix="krd-assets-") as tmp:
        root = Path(tmp)
        fixtures(root)
        (root / "conf.lua").write_text(CONF, encoding="utf-8")
        (root / "main.lua").write_text(MAIN, encoding="utf-8")
        env = dict(os.environ, ALSOFT_DRIVERS="null", SDL_VIDEODRIVER="dummy")
        result = subprocess.run([executable.resolve(), "."], cwd=root, env=env, timeout=90)
        if (root / "error.txt").exists():
            raise RuntimeError((root / "error.txt").read_text(encoding="utf-8"))
        result.check_returncode()
        if not (root / "done").exists():
            raise RuntimeError("Player exited before checks finished")
        print(executable, "asset checks passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engines", type=Path, nargs="+")
    for engine in parser.parse_args().engines:
        check(engine)
