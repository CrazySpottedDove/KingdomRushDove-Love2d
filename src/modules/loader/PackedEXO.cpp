#include "PackedEXO.h"

#include "common/Exception.h"
#include "common/runtime.h"
#include "data/ByteData.h"
#include "data/DataView.h"

#include <cstring>
#include <zlib.h>

namespace love
{
namespace loader
{

namespace
{

struct Reader
{
	const uint8 *p;
	size_t left;

	const uint8 *take(size_t size)
	{
		if (size > left)
			throw Exception("Truncated EXO3 data.");
		left -= size;
		p += size;
		return p - size;
	}

	uint16 u16()
	{
		auto b = take(2);
		return b[0] | (b[1] << 8);
	}

	uint32 u32()
	{
		auto b = take(4);
		return b[0] | (b[1] << 8) | (b[2] << 16) | (uint32(b[3]) << 24);
	}

	float f32()
	{
		uint32 bits = u32();
		float v;
		memcpy(&v, &bits, sizeof(v));
		return v;
	}

	std::string_view string()
	{
		const size_t size = u16();
		return { (const char *) take(size), size };
	}
};

void pushString(lua_State *L, std::string_view s)
{
	lua_pushlstring(L, s.data(), s.size());
}

} // anonymous namespace

PackedEXO::PackedEXO(filesystem::FileData *file)
{
	Reader header = { (const uint8 *) file->getData(), file->getSize() };
	if (header.u32() != 0x334f5845 || header.u16() != 1)
		throw Exception("Invalid EXO3 file or version.");

	const bool compressed = (header.u16() & 1) != 0;
	const size_t length = header.u32();
	// Never grow a buffer on a bogus size or an unbounded plugin stream.
	if (length < 14 || length > 128 * 1024 * 1024)
		throw Exception("Invalid EXO3 payload size.");

	if (compressed)
	{
		payload.set(new data::ByteData(length, false), Acquire::NORETAIN);
		uLongf actual = (uLongf) length;
		if (uncompress((Bytef *) payload->getData(), &actual, header.p, (uLong) header.left) != Z_OK || actual != length)
			throw Exception("Invalid compressed EXO3 payload.");
	}
	else
	{
		if (header.left != length)
			throw Exception("Invalid EXO3 file size.");
		payload.set(new data::DataView(file, 12, length), Acquire::NORETAIN);
	}

	Reader r = { (const uint8 *) payload->getData(), length };
	const size_t partCount = r.u16();
	const size_t attachCount = r.u16();
	const size_t animationCount = r.u16();
	const size_t frameCount = r.u32();
	const size_t entries = r.u32();
	// Each unique frame becomes a Lua table. Empty frames still cost memory.
	if (partCount * 10 + attachCount * 2 + animationCount * 6 > r.left
	    || frameCount > r.left / 2 || entries > r.left / 40 || frameCount > 1024 * 1024)
		throw Exception("Invalid EXO3 counts.");

	parts.reserve(partCount);
	for (size_t i = 0; i < partCount; i++)
		parts.push_back({r.string(), r.f32(), r.f32()});

	attachments.reserve(attachCount);
	for (size_t i = 0; i < attachCount; i++)
		attachments.push_back(r.string());

	animations.reserve(animationCount);
	for (size_t i = 0; i < animationCount; i++)
	{
		const auto name = r.string();
		const size_t count = r.u32();
		if (count > r.left / 4)
			throw Exception("Invalid EXO3 animation length.");
		animations.push_back({name, refs.size(), count});
		for (size_t j = 0; j < count; j++)
		{
			uint32 ref = r.u32();
			if (ref == 0 || ref > frameCount)
				throw Exception("Invalid EXO3 frame reference.");
			refs.push_back(ref);
		}
	}

	if (frameCount > r.left / 2 || r.left - frameCount * 2 != entries * 40)
		throw Exception("Invalid EXO3 frame data size.");
	frames.reserve(frameCount);
	size_t total = 0;
	for (size_t i = 0; i < frameCount; i++)
	{
		uint16 count = r.u16();
		if (count > entries - total)
			throw Exception("Invalid EXO3 frame size.");
		frames.push_back({total * 10, count});
		total += count;
	}
	if (total != entries)
		throw Exception("Invalid EXO3 entry count.");
	offset = length - r.left;
}

size_t PackedEXO::getSize() const
{
	return payload->getSize() + parts.capacity() * sizeof(Part) + attachments.capacity() * sizeof(std::string_view)
	     + animations.capacity() * sizeof(Animation) + refs.capacity() * sizeof(uint32) + frames.capacity() * sizeof(Frame);
}

void PackedEXO::push(lua_State *L, const std::string &name) const
{
	lua_createtable(L, 0, 6);
	int exo = lua_gettop(L);
	pushString(L, name);
	lua_setfield(L, exo, "name");

	lua_createtable(L, (int) parts.size(), (int) parts.size());
	int i = 0;
	for (const auto &part : parts)
	{
		lua_createtable(L, 3, 0);
		pushString(L, part.name);
		lua_rawseti(L, -2, 1);
		lua_pushnumber(L, part.x);
		lua_rawseti(L, -2, 2);
		lua_pushnumber(L, part.y);
		lua_rawseti(L, -2, 3);
		pushString(L, part.name);
		lua_pushvalue(L, -2);
		lua_rawset(L, -4);
		lua_rawseti(L, -2, ++i);
	}
	lua_setfield(L, exo, "parts");

	lua_createtable(L, 0, (int) attachments.size());
	lua_createtable(L, (int) attachments.size(), (int) attachments.size());
	i = 0;
	for (auto point : attachments)
	{
		pushString(L, point);
		lua_pushinteger(L, ++i);
		lua_rawset(L, -4);
		lua_createtable(L, 1, 0);
		pushString(L, point);
		lua_rawseti(L, -2, 1);
		pushString(L, point);
		lua_pushvalue(L, -2);
		lua_rawset(L, -4);
		lua_rawseti(L, -2, i);
	}
	lua_setfield(L, exo, "attach_points");
	lua_setfield(L, exo, "attach_idx");

	// References to the same frame must share one mutable Lua record.
	lua_createtable(L, (int) frames.size(), 0);
	const int records = lua_gettop(L);
	i = 0;
	for (const auto &frame : frames)
	{
		lua_createtable(L, 0, 3);
		pushString(L, name);
		lua_setfield(L, -2, "exo_name");
		lua_pushinteger(L, (lua_Integer) frame.base);
		lua_setfield(L, -2, "base");
		lua_pushinteger(L, frame.count);
		lua_setfield(L, -2, "count");
		lua_rawseti(L, records, ++i);
	}

	lua_createtable(L, (int) animations.size(), 0);
	i = 0;
	for (const auto &anim : animations)
	{
		lua_createtable(L, 0, 2);
		pushString(L, anim.name);
		lua_setfield(L, -2, "name");
		lua_createtable(L, (int) anim.count, 0);
		for (size_t j = 0; j < anim.count; j++)
		{
			lua_rawgeti(L, records, refs[anim.first + j]);
			lua_rawseti(L, -2, (int) j + 1);
		}
		lua_setfield(L, -2, "frames");
		lua_rawseti(L, -2, ++i);
	}
	lua_setfield(L, exo, "animations");
	lua_pop(L, 1);

	if (offset < payload->getSize())
	{
		StrongRef<data::DataView> floats(new data::DataView(payload, offset, payload->getSize() - offset), Acquire::NORETAIN);
		luax_pushtype(L, floats);
		lua_setfield(L, exo, "floats");
	}
}

} // loader
} // love
