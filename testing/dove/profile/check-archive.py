"""Exercise PhysFS file, mounted ZIP and in-memory reads without a window."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

CONF = """
function love.conf(t)
	for k in pairs(t.modules) do t.modules[k] = false end
	t.modules.data, t.modules.timer = true, true
	t.window = false
end
function love.errorhandler(e)
	local f = assert(io.open('error.txt', 'wb'))
	f:write(tostring(e), debug.traceback())
	f:close()
	os.exit(1)
end
"""

MAIN = r"""
function love.run()
	local fs = love.filesystem
	local f, err = fs.openFile('missing.txt', 'r')
	assert(not f and err:find('Does not exist', 1, true), tostring(err))
	f = assert(fs.openFile('loose/m1.lua', 'r'))
	assert(f:read(2) == '--')
	assert(f:close())
	assert(f:setBuffer('full', 1024))
	assert(f:open('r'))
	assert(f:read(2) == '--' and f:getBuffer() == 'full')
	assert(f:close())

	local archive = fs.getSource() .. '/scripts.zip'
	assert(fs.mountFullPath(archive, 'packed', 'read', true))
	local a = assert(fs.openFile('packed/m1.lua', 'r'))
	local b = assert(fs.openFile('packed/m600.lua', 'r'))
	assert(not fs.unmountFullPath(archive))
	local front = a:read(43)
	local middle = b:read(72)
	assert(a:read() == fs.read('loose/m1.lua'):sub(44))
	assert(a:close())
	assert(fs.read('packed/m42.lua') == fs.read('loose/m42.lua'))
	assert(b:read() == fs.read('loose/m600.lua'):sub(73))
	assert(b:close())
	assert(front == fs.read('loose/m1.lua'):sub(1, 43) and middle == fs.read('loose/m600.lua'):sub(1, 72))

	local out = assert(io.open('fs.tsv', 'w'))
	for _, p in ipairs({'loose', 'packed'}) do
		local paths = {}
		for i = 1, 600 do paths[i] = p .. '/m' .. i .. '.lua' end
		for j = 1, 4 do
			local t = love.timer.getTime()
			for i, path in ipairs(paths) do
				local fn = assert(fs.load(path))
				assert(fn() == i)
			end
			out:write(p, ' ', j, ' ', (love.timer.getTime() - t) * 1000, '\n')
		end
	end

	assert(fs.unmountFullPath(archive))
	assert(not fs.load('packed/m1.lua'))

	local zipdata = assert(fs.read('data', 'scripts.zip'))
	assert(fs.mount(zipdata, 'mem-test.zip', 'memory', true))
	assert(fs.read('memory/m9.lua') == fs.read('loose/m9.lua'))
	assert(fs.unmount(zipdata))

	assert(os.rename('scripts.zip', 'moved.zip'))
	assert(os.rename('moved.zip', 'scripts.zip'))
	for i = 1, 10 do
		assert(fs.mountFullPath(archive, 'again', 'read', true))
		assert(fs.read('again/m600.lua') == fs.read('loose/m600.lua'))
		assert(fs.unmountFullPath(archive))
	end
	out:close()
	return function() return 0 end
end
"""


def check(executable):
    with tempfile.TemporaryDirectory(prefix="krd-read-") as tmp:
        root = Path(tmp)
        (root / "loose").mkdir()
        with zipfile.ZipFile(root / "scripts.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for i in range(1, 601):
                name = f"m{i}.lua"
                source = b"--" + b"a" * (600 + 13*i) + f"\nreturn {i}".encode()
                (root / "loose" / name).write_bytes(source)
                archive.writestr(name, source)
        (root / "conf.lua").write_text(CONF, encoding="utf-8")
        (root / "main.lua").write_text(MAIN, encoding="utf-8")
        env = dict(os.environ, ALSOFT_DRIVERS="null", SDL_VIDEODRIVER="dummy")
        result = subprocess.run([executable.resolve(), "."], cwd=root, env=env, timeout=120)
        if (root / "error.txt").exists():
            raise RuntimeError((root / "error.txt").read_text(encoding="utf-8"))
        result.check_returncode()
        print(executable, "(ms)", (root / "fs.tsv").read_text().strip().replace("\n", ", "))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engines", type=Path, nargs="+")
    for engine in parser.parse_args().engines:
        check(engine)
