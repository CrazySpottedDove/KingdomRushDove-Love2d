#pragma once

#ifdef DOVE_PROFILE_RENDER

#include <chrono>
#include <cstdint>

namespace love
{
namespace graphics
{

struct RenderProfile
{
	using Clock = std::chrono::steady_clock;

	struct Counter
	{
		Clock::duration time{};
		uint64_t calls = 0;
	};

	Counter sprite, upload, texture, textLayout, textVertices, batch, slots, flush;
	Counter record, descriptors, descriptorWrites, submit, present, wait, acquire;
	Counter *active = nullptr;
	double frame = -1;
	double gpuFrame = -1;
	double gpu = -1;
};

inline thread_local RenderProfile renderProfile;

// Charge nested operations (e.g. a flush inside a texture draw) only once.
struct RenderScope
{
	RenderProfile::Counter &counter;
	RenderProfile::Counter *parent = renderProfile.active;
	RenderProfile::Clock::time_point start = RenderProfile::Clock::now();

	explicit RenderScope(RenderProfile::Counter &c) : counter(c)
	{
		renderProfile.active = &counter;
	}

	~RenderScope()
	{
		auto elapsed = RenderProfile::Clock::now() - start;
		counter.time += elapsed;
		counter.calls++;
		if (parent)
			parent->time -= elapsed;
		renderProfile.active = parent;
	}
};

} // graphics
} // love

#define DOVE_RENDER_SCOPE(name) RenderScope profileScope_##name(renderProfile.name)
#define DOVE_RENDER_CALL(name, call) ([&] { DOVE_RENDER_SCOPE(name); return call; }())
#else
#define DOVE_RENDER_SCOPE(name)
#define DOVE_RENDER_CALL(name, call) call
#endif
