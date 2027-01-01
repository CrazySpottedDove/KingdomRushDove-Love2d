#pragma once

#include "common/Data.h"
#include "filesystem/FileData.h"

#include <string_view>
#include <vector>

struct lua_State;

namespace love
{
namespace loader
{

// The views point into payload. Only the consumer touches the Lua state.
class PackedEXO
{
public:
	explicit PackedEXO(filesystem::FileData *file);
	size_t getSize() const;
	void push(lua_State *L, const std::string &name) const;

private:
	struct Part
	{
		std::string_view name;
		float x, y;
	};

	struct Animation
	{
		std::string_view name;
		size_t first, count;
	};

	struct Frame
	{
		size_t base;
		uint16 count;
	};

	StrongRef<Data> payload;
	size_t offset;
	std::vector<Part> parts;
	std::vector<std::string_view> attachments;
	std::vector<Animation> animations;
	std::vector<uint32> refs;
	std::vector<Frame> frames;
};

} // loader
} // love
