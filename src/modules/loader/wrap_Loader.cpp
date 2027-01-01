#include "Loader.h"
#include "common/runtime.h"

#include <cstring>
#include <limits>

namespace love
{
namespace loader
{

static int newBatch(lua_State *L)
{
	Batch *batch = nullptr;
	luax_catchexcept(L, [&] { batch = new Batch(Module::getInstance<Loader>(Module::M_LOADER)); });
	luax_pushtype(L, batch);
	batch->release();
	return 1;
}

static int add(lua_State *L, Kind kind, bool stream = false)
{
	auto batch = luax_checktype<Batch>(L, 1);
	size_t length;
	const char *key = luaL_checklstring(L, 2, &length);
	if (memchr(key, 0, length))
		return luaL_argerror(L, 2, "Expected a key without NUL bytes.");
	const char *path = luaL_checklstring(L, 3, &length);
	if (length == 0 || memchr(path, 0, length))
		return luaL_argerror(L, 3, "Expected a non-empty file path without NUL bytes.");
	luax_catchexcept(L, [&] { batch->add(kind, key, path, stream); });
	return 0;
}

static int addFile(lua_State *L)
{
	return add(L, FILE_BYTES);
}

static int addAudio(lua_State *L)
{
	static const char *const modes[] = { "static", "stream", nullptr };
	return add(L, AUDIO, luaL_checkoption(L, 4, "static", modes) == 1);
}

static int addImage(lua_State *L)
{
	return add(L, IMAGE);
}

static int addEXO(lua_State *L)
{
	return add(L, EXO);
}

static int start(lua_State *L)
{
	auto batch = luax_checktype<Batch>(L, 1);
	luax_catchexcept(L, [&] { batch->start(); });
	return 0;
}

static int poll(lua_State *L)
{
	auto batch = luax_checktype<Batch>(L, 1);
	luaL_checktype(L, 2, LUA_TFUNCTION);
	bool wait = lua_toboolean(L, 3) != 0;
	auto limit = luaL_optinteger(L, 4, std::numeric_limits<int>::max());
	if (limit < 1)
		return luaL_argerror(L, 4, "Expected a positive result limit.");

	double progress = 0;
	bool failed = false;
	luax_catchexcept(L, [&] {
		StrongRef<Batch> keepAlive(batch);
		std::list<Job> jobs;
		batch->poll(jobs, wait, (size_t) limit);
		// Never call user code while holding a lock. Release each staging buffer
		// as soon as its callback returns, even during a large upload.
		while (!jobs.empty() && !batch->isCancelled())
		{
			auto &job = jobs.front();
			lua_pushvalue(L, 2);
			luax_pushstring(L, job.key);
			if (!job.exo && !job.object)
			{
				lua_pushnil(L);
				lua_pushstring(L, job.error.empty() ? "Resource loader returned no data." : job.error.c_str());
			}
			else
			{
				if (job.kind == FILE_BYTES)
				{
					auto data = static_cast<filesystem::FileData *>(job.object.get());
					lua_pushlstring(L, (const char *) data->getData(), data->getSize());
				}
				else if (job.exo)
					job.exo->push(L, job.key);
				else
					luax_pushtype(L, *job.type, job.object.get());
				lua_pushnil(L);
			}
			jobs.pop_front();
			if (lua_pcall(L, 3, 0, 0) != 0)
			{
				batch->cancel();
				failed = true;
				break;
			}
		}
		progress = batch->getProgress();
	});
	if (failed)
		return lua_error(L);

	luax_pushboolean(L, progress == 1.0);
	lua_pushnumber(L, progress);
	return 2;
}

static int isComplete(lua_State *L)
{
	luax_pushboolean(L, luax_checktype<Batch>(L, 1)->getProgress() == 1.0);
	return 1;
}

static int cancel(lua_State *L)
{
	luax_checktype<Batch>(L, 1)->cancel();
	return 0;
}

static int openBatch(lua_State *L)
{
	static const luaL_Reg methods[] = {
		{ "addFile", addFile },
		{ "addAudio", addAudio },
		{ "addImage", addImage },
		{ "addEXO", addEXO },
		{ "start", start },
		{ "poll", poll },
		{ "isComplete", isComplete },
		{ "cancel", cancel },
		{ nullptr, nullptr }
	};
	return luax_register_type(L, &Batch::type, methods, nullptr);
}

extern "C" int luaopen_love_loader(lua_State *L)
{
	auto instance = Module::getInstance<Loader>(Module::M_LOADER);
	if (!instance)
		luax_catchexcept(L, [&] { instance = new Loader(); });
	else
		instance->retain();

	static const luaL_Reg functions[] = {
		{ "newBatch", newBatch },
		{ nullptr, nullptr }
	};
	static const lua_CFunction types[] = {openBatch, nullptr};
	WrappedModule w;
	w.module = instance;
	w.name = "loader";
	w.type = &Module::type;
	w.functions = functions;
	w.types = types;
	return luax_register_module(L, w);
}

} // loader
} // love
