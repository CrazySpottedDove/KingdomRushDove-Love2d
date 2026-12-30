function love.errorhandler(message)
	print(debug.traceback(message))
	return function() return 1 end
end

function love.run()
	local ffi = require("ffi")
	ffi.cdef[[int lua_gettop(void *L);]]
	assert(ffi.C.lua_gettop)
	assert(package.preload.https)
	local request = require("https").request
	local url = assert(os.getenv("DOVE_LOCAL_TEST_URL"))
	local transferred, total
	local function progress(bytes, size)
		transferred, total = bytes, size
	end
	local code, body, headers = request(url, { headers = { Range = "bytes=2-5" }, progress = progress })
	assert(code == 206 and body == "cdef" and type(headers) == "table", body)
	assert(transferred == 4 and total == 10, "range progress")

	local data = ("a\0b"):rep(50000)
	code, body = request(url, { data = data, progress = progress })
	assert(code == 200 and body == "ok", body)
	assert(transferred == #data and total == #data, "upload progress")

	code = request(url, { cancelled = function() return true end })
	assert(code == 0, "cancel before sending")
	local calls = 0
	code = request(url .. "slow", { cancelled = function()
		calls = calls + 1
		return calls > 1
	end })
	assert(calls > 1 and code == 0, "cancel during transfer")
	code = request(url .. "slow", { timeout_ms = 50 })
	assert(code == 0, "timeout")
	code, body = request(url)
	assert(code == 200 and body == "abcdefghij", "stale options after cancellation")
	print("lua-https OK")
	return function() return 0 end
end
