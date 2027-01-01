/**
 * Copyright (c) 2006-2026 LOVE Development Team
 *
 * This software is provided 'as-is', without any express or implied
 * warranty.  In no event will the authors be held liable for any damages
 * arising from the use of this software.
 *
 * Permission is granted to anyone to use this software for any purpose,
 * including commercial applications, and to alter it and redistribute it
 * freely, subject to the following restrictions:
 *
 * 1. The origin of this software must not be misrepresented; you must not
 *    claim that you wrote the original software. If you use this software
 *    in a product, an acknowledgment in the product documentation would be
 *    appreciated but is not required.
 * 2. Altered source versions must be plainly marked as such, and must not be
 *    misrepresented as being the original software.
 * 3. This notice may not be removed or altered from any source distribution.
 **/

#include "common/config.h"
#include "RenderProfile.h"
#include "SpriteBatch.h"

// LOVE
#include "Texture.h"
#include "Quad.h"
#include "Graphics.h"
#include "Buffer.h"
#include "data/ByteData.h"

// C++
#include <algorithm>
#include <climits>
#include <cmath>
#include <type_traits>

#if defined(__SSE2__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2)
#define LOVE_SPRITE_SSE2
#include <emmintrin.h>
#elif defined(LOVE_SIMD_NEON)
#include <arm_neon.h>
#endif

// C
#include <stddef.h>
#include <string.h>

namespace love
{
namespace graphics
{

love::Type SpriteBatch::type("SpriteBatch", &Drawable::type);

struct SpriteBatch::MultiTexture
{
	struct Group
	{
		Texture *textures[MAX_SPRITE_TEXTURES] = {};
		int end = 0;
	};
	struct Key
	{
		int z;
		float y;
		int order;
		int prior;
		int slot;
		uint32 frame;

		bool operator < (const Key &other) const
		{
			if (z != other.z)
				return z < other.z;
			if (y != other.y)
				return y > other.y;
			if (order != other.order)
				return order < other.order;
			return prior < other.prior;
		}
	};

	StrongRef<data::ByteData> shared;
	std::vector<SpriteState> copy;
	const SpriteState *states = nullptr;
	std::vector<Key> sorted, scratch;
	std::vector<int> ranks;
	double lag = 0;

	// Between ticks only the Y keys change. Repair local crossings in place
	// and limit shifts to a linear budget before falling back to merge sort.
	bool interpolate()
	{
		const int count = (int) sorted.size();
		int shifts = 0;
		bool ordered = true;
		auto keys = sorted.data();
		for (int i = 0; i < count; ++i)
		{
			const auto &s = states[keys[i].slot];
			keys[i].y = (float) (s.sortY - s.sortDY * lag);
			if (i == 0 || !ordered || !(keys[i] < keys[i - 1]))
				continue;

			auto key = keys[i];
			int j = i;
			do
			{
				keys[j] = keys[j - 1];
				ranks[keys[j].slot] = keys[j].prior = j;
				--j;
			} while (j > 0 && key < keys[j - 1]);
			keys[j] = key;
			ranks[key.slot] = keys[j].prior = j;
			// Allow a short initial run to cross, then one shift per key.
			shifts += i - j;
			ordered = shifts <= i + 24;
		}
		return ordered;
	}

	// Reuse the previous permutation between ticks. Usually most of the
	// runs are already ordered, especially when only a few objects move.
	void sort(int first, int end)
	{
		auto keys = sorted.data();
		if (end - first <= 24)
		{
			for (int i = first + 1; i < end; i++)
			{
				if (!(keys[i] < keys[i - 1]))
					continue;
				auto key = keys[i];
				int j = i;
				do
				{
					keys[j] = keys[j - 1];
					--j;
				} while (j > first && key < keys[j - 1]);
				keys[j] = key;
			}
			return;
		}

		int mid = (first + end) / 2;
		sort(first, mid);
		sort(mid, end);
		if (!(keys[mid] < keys[mid - 1]))
			return;

		// Disjoint runs in reverse order can be moved as two blocks.
		auto left = scratch.data();
		if (keys[end - 1] < keys[first])
		{
			std::copy(keys + first, keys + mid, left);
			auto out = std::copy(keys + mid, keys + end, keys + first);
			std::copy(left, left + (mid - first), out);
			return;
		}

		// Skip the sorted prefix, keeping ties on the left ahead of the right.
		if (!(keys[mid] < keys[first]))
			first = (int) (std::upper_bound(keys + first, keys + mid - 1, keys[mid]) - keys);
		std::copy(keys + first, keys + mid, left);
		int i = 0, j = mid, out = first;
		while (i < mid - first && j < end)
			keys[out++] = keys[j] < left[i] ? keys[j++] : left[i++];
		std::copy(left + i, left + (mid - first), keys + out);
	}

	std::vector<Group> groups;
	StrongRef<Shader> shader;
	// Submitted frames already keep their textures alive. Only individual
	// additions and edits need per-sprite owners until clearFrames().
	std::vector<Texture *> textures;
	std::vector<StrongRef<Texture>> owners;
	bool customAttributes = false;

	// Append-only batches can write their final slots along with the UVs.
	// An edit can shift every later slot, so defer that rebuild to flush().
	Texture *slots[MAX_SPRITE_TEXTURES];
	int limit = DEFAULT_SPRITE_TEXTURES;
	int used = 0;
	bool slotsValid = true;

	int assignSlot(Texture *tex)
	{
		if (!slotsValid)
			return 0;
		for (int slot = 0; slot < used; slot++)
		{
			if (slots[slot] == tex)
				return slot;
		}
		if (used == limit)
			used = 0;
		slots[used] = tex;
		return used++;
	}

	void setTexture(int index, Texture *tex)
	{
		if (index >= (int) owners.size())
			owners.resize(index + 1);
		if (index == (int) textures.size())
			textures.push_back(tex);
		else
		{
			textures[index] = tex;
			slotsValid = false;
		}
		owners[index].set(tex);
	}
};

std::string SpriteBatch::getMultiTextureCode(SpriteTextureMode mode)
{
	bool indexed = mode != SpriteTextureMode::BRANCH;
	int limit = indexed ? MAX_SPRITE_TEXTURES : DEFAULT_SPRITE_TEXTURES;
	std::string code;
	if (indexed)
		code = "#pragma language glsl4\n#extension GL_EXT_nonuniform_qualifier : require\n";
	code += "uniform Image SpriteTextures[" + std::to_string(limit) + R"(];
void effect()
{
	highp vec2 uv = VaryingTexCoord.st;
)";
	// Compute derivatives before entering the sampler selection branches.
	if (mode != SpriteTextureMode::INDEXED_IMPLICIT)
		code += "\thighp vec2 dx = dFdx(uv), dy = dFdy(uv);\n";
	code += "\tint slot = int(VaryingTexCoord.z + 0.5);\n\tvec4 color;\n";

	// Every vertex of a sprite carries the same slot. The indexed lookup
	// has uniform control flow and one sampler per derivative quad.
	if (mode == SpriteTextureMode::INDEXED_IMPLICIT)
		code += "color = texture(SpriteTextures[nonuniformEXT(slot)], uv);\n";
	else if (indexed)
		code += "color = textureGrad(SpriteTextures[nonuniformEXT(slot)], uv, dx, dy);\n";
	else
	{
		// GLES 3 requires constant sampler indices.
		for (int i = 0; i < limit; i++)
		{
			if (i > 0)
				code += "else ";
			if (i + 1 < limit)
				code += "if (slot == " + std::to_string(i) + ") ";
			code += "color = textureGrad(SpriteTextures[" + std::to_string(i) + "], uv, dx, dy);\n";
		}
	}
	return code + "love_PixelColor = color * VaryingColor;\n}\n";
}

SpriteBatch::SpriteBatch(Graphics *gfx, Texture *texture, int size, BufferDataUsage usage, Shader *multiShader)
	: texture(texture)
	, size(size)
	, next(0)
	, color(255, 255, 255, 255)
	, colorf(1.0f, 1.0f, 1.0f, 1.0f)
	, attributesID()
	, array_buf(nullptr)
	, vertex_data(nullptr)
	, modified_sprites()
	, range_start(-1)
	, range_count(-1)
{
	if (size <= 0)
		throw love::Exception("Invalid SpriteBatch size.");

	if (multiShader)
	{
		multi.reset(new MultiTexture);
		multi->shader.set(multiShader);
		multi->limit = multiShader->getUniformInfo("SpriteTextures")->count;
		multi->textures.reserve(size);
	}
	else if (texture == nullptr)
		throw love::Exception("A texture must be used when creating a SpriteBatch.");

	if (multi || texture->getTextureType() == TEXTURE_2D_ARRAY)
		vertex_format = CommonFormat::XYf_STPf_RGBAub;
	else
		vertex_format = CommonFormat::XYf_STf_RGBAub;

	vertex_stride = getFormatStride(vertex_format);

	size_t vertex_size = vertex_stride * 4 * size;

	vertex_data = (uint8 *) malloc(vertex_size);
	if (vertex_data == nullptr)
		throw love::Exception("Out of memory.");

	memset(vertex_data, 0, vertex_size);

	// Streamed batches keep their authoritative copy on the CPU. Binding 0
	// will point at a fresh slice of the shared stream after flush().
	if (usage == BUFFERDATAUSAGE_STREAM && gfx->getSpriteStreamGeneration() != 0)
		return;

	Buffer::Settings settings(BUFFERUSAGEFLAG_VERTEX, usage);
	auto decl = Buffer::getCommonFormatDeclaration(vertex_format);

	array_buf.set(gfx->newBuffer(settings, decl, nullptr, vertex_size, 0), Acquire::NORETAIN);
}

SpriteBatch::~SpriteBatch()
{
	free(vertex_data);
}

int SpriteBatch::add(const Matrix4 &m, int index /*= -1*/)
{
	if (multi)
		throw love::Exception("Expected a texture for this sprite.");
	return add(texture->getQuad(), m, index);
}

int SpriteBatch::add(Quad *quad, const Matrix4 &m, int index /*= -1*/)
{
	DOVE_RENDER_SCOPE(sprite);
	if (vertex_format == CommonFormat::XYf_STPf_RGBAub)
		return addLayer(quad->getLayer(), quad, m, index);

	if (index < -1 || index >= size)
		throw love::Exception("Invalid sprite index: %d", index + 1);

	if (index == -1 && next >= size)
		setBufferSize(size * 2);

	const Vector2 *quadpositions = quad->getVertexPositions();
	const Vector2 *quadtexcoords = quad->getVertexTexCoords();

	int spriteindex = (index == -1 ? next : index);

	size_t offset = spriteindex * vertex_stride * 4;
	auto verts = (XYf_STf_RGBAub *) (vertex_data + offset);

	m.transformXY(verts, quadpositions, 4);

	for (int i = 0; i < 4; i++)
	{
		verts[i].s = quadtexcoords[i].x;
		verts[i].t = quadtexcoords[i].y;
		verts[i].color = color;
	}

	modified_sprites.encapsulate(spriteindex);

	// Increment counter.
	if (index == -1)
		return next++;

	return index;
}

static void checkSpriteTexture(Texture *tex)
{
	if (tex->getTextureType() != TEXTURE_2D || !tex->isReadable()
		|| isPixelFormatInteger(tex->getPixelFormat()) || tex->getSamplerState().depthSampleMode.hasValue)
		throw love::Exception("Multi-texture SpriteBatches require readable 2D textures compatible with an Image sampler.");
}

int SpriteBatch::add(Texture *tex, Quad *quad, const Matrix4 &m, int index)
{
	DOVE_RENDER_SCOPE(sprite);
	return addTexture(tex, quad, m, index, color);
}

int SpriteBatch::addTransformed(Texture *tex, Quad *quad, const Matrix4 &m)
{
	auto gfx = Module::getInstance<Graphics>(Module::M_GRAPHICS);
	const auto &transform = gfx->getTransform();
	if (!transform.isAffine2DTransform())
		throw love::Exception("addTransformed requires a 2D graphics transform.");

	// Match Texture::draw without changing the batch's own color.
	return addTexture(tex, quad, Matrix4(transform, m), -1, toColor32(gfx->getColor()));
}

int SpriteBatch::addTexture(Texture *tex, Quad *quad, const Matrix4 &m, int index, Color32 tint)
{
	if (!multi)
		throw love::Exception("Expected a multi-texture SpriteBatch.");
	if (index < -1 || index >= next)
		throw love::Exception("Invalid sprite index: %d", index + 1);

	checkSpriteTexture(tex);
	if (index == -1 && next >= size)
	{
		multi->textures.reserve(size * 2);
		setBufferSize(size * 2);
	}

	multi->setTexture(index == -1 ? next : index, tex);

	return addWithLayer(multi->assignSlot(tex), quad ? quad : tex->getQuad(), m, index, tint);
}

int SpriteBatch::addLayer(int layer, const Matrix4 &m, int index)
{
	if (multi)
		throw love::Exception("addLayer requires an Array Texture.");
	return addLayer(layer, texture->getQuad(), m, index);
}

int SpriteBatch::addLayer(int layer, Quad *quad, const Matrix4 &m, int index)
{
	if (multi || vertex_format != CommonFormat::XYf_STPf_RGBAub)
		throw love::Exception("addLayer can only be called on a SpriteBatch that uses an Array Texture.");

	if (index < -1 || index >= size)
		throw love::Exception("Invalid sprite index: %d", index + 1);

	if (layer < 0 || layer >= texture->getLayerCount())
		throw love::Exception("Invalid layer: %d (Texture has %d layers)", layer + 1, texture->getLayerCount());

	if (index == -1 && next >= size)
		setBufferSize(size * 2);

	return addWithLayer(layer, quad, m, index, color);
}

int SpriteBatch::addWithLayer(int layer, Quad *quad, const Matrix4 &m, int index, Color32 tint)
{
	const Vector2 *quadpositions = quad->getVertexPositions();
	const Vector2 *quadtexcoords = quad->getVertexTexCoords();

	int spriteindex = (index == -1 ? next : index);

	size_t offset = spriteindex * vertex_stride * 4;
	auto verts = (XYf_STPf_RGBAub *) (vertex_data + offset);

	m.transformXY(verts, quadpositions, 4);

	for (int i = 0; i < 4; i++)
	{
		verts[i].s = quadtexcoords[i].x;
		verts[i].t = quadtexcoords[i].y;
		verts[i].p = (float) layer;
		verts[i].color = tint;
	}

	modified_sprites.encapsulate(spriteindex);

	// Increment counter.
	if (index == -1)
		return next++;

	return index;
}

int SpriteBatch::registerFrame(Texture *tex, Quad *quad)
{
	if (multi)
		checkSpriteTexture(tex);
	else if (texture->getTextureType() != TEXTURE_2D || tex != texture.get())
		throw love::Exception("Expected the SpriteBatch's 2D texture.");
	if (frames.size() >= INT_MAX)
		throw love::Exception("Too many registered SpriteBatch frames.");

	frames.push_back({multi ? tex : nullptr, quad});
	return (int) frames.size();
}

void SpriteBatch::clearFrames()
{
	if (!multi)
	{
		frames.clear();
		return;
	}

	// Sprites remain drawable after the frame registry is discarded.
	multi->owners.resize(next);
	for (int i = 0; i < next; i++)
	{
		if (!multi->owners[i])
			multi->owners[i].set(multi->textures[i]);
	}
	frames.clear();
	multi->states = nullptr;
	multi->shared.set(nullptr);
	multi->copy.clear();
	multi->sorted.clear();
	multi->ranks.clear();
}

static inline Colorf clampSpriteColor(const Colorf &c)
{
	return Colorf(std::min(std::max(c.r, 0.0f), 1.0f),
	              std::min(std::max(c.g, 0.0f), 1.0f),
	              std::min(std::max(c.b, 0.0f), 1.0f),
	              std::min(std::max(c.a, 0.0f), 1.0f));
}

#ifdef LOVE_SPRITE_SSE2
static inline __m128i spriteBytes(const SpriteBatch::SpriteCommand &cmd)
{
	auto color = _mm_loadu_ps(&cmd.r);
	color = _mm_min_ps(_mm_max_ps(color, _mm_setzero_ps()), _mm_set1_ps(1.0f));
	auto channels = _mm_cvttps_epi32(_mm_mul_ps(color, _mm_set1_ps(255.0f)));
	auto words = _mm_packs_epi32(channels, channels);
	return _mm_packus_epi16(words, words);
}
#endif

static inline Color32 spriteTint(const SpriteBatch::SpriteCommand &cmd)
{
#if defined(LOVE_SPRITE_SSE2) || defined(LOVE_SIMD_NEON)
	// Match toColor32's truncation, including values between two bytes.
	static_assert(sizeof(Color32) == 4, "Unexpected sprite color layout.");
	static_assert(offsetof(SpriteBatch::SpriteCommand, a) == offsetof(SpriteBatch::SpriteCommand, r) + 3 * sizeof(float),
	              "Sprite color channels must be consecutive.");
#ifdef LOVE_SPRITE_SSE2
	auto pixel = _mm_cvtsi128_si32(spriteBytes(cmd));
#else
	auto color = vld1q_f32(&cmd.r);
	color = vminq_f32(vmaxq_f32(color, vdupq_n_f32(0)), vdupq_n_f32(1));
	auto channels = vcvtq_u32_f32(vmulq_n_f32(color, 255.0f));
	auto words = vmovn_u32(channels);
	auto bytes = vmovn_u16(vcombine_u16(words, words));
	auto pixel = vget_lane_u32(vreinterpret_u32_u8(bytes), 0);
#endif
	Color32 tint;
	memcpy(&tint, &pixel, sizeof(tint));
	return tint;
#else
	return toColor32(clampSpriteColor(Colorf(cmd.r, cmd.g, cmd.b, cmd.a)));
#endif
}

#ifdef LOVE_SPRITE_SSE2
static inline void writeSpriteQuad(XYf_STPf_RGBAub *vertices, const Vector2 *uv, __m128 xy, __m128 slotColor)
{
	// Write each column of two 24-byte vertices in three contiguous stores.
	// [x top u0 v0] [slot color x bottom] [u1 v1 slot color].
	static_assert(sizeof(XYf_STPf_RGBAub) == 24 && offsetof(XYf_STPf_RGBAub, color) == 20 && sizeof(Vector2) == 8,
	              "Unexpected sprite vertex layout.");
	auto left = _mm_loadu_ps(&uv[0].x);
	auto right = _mm_loadu_ps(&uv[2].x);
	auto store = [vertices](int offset, __m128 value) { memcpy((uint8 *) vertices + offset, &value, 16); };
	store(0, _mm_movelh_ps(xy, left));
	store(16, _mm_shuffle_ps(slotColor, xy, _MM_SHUFFLE(3, 0, 1, 0)));
	store(32, _mm_shuffle_ps(left, slotColor, _MM_SHUFFLE(1, 0, 3, 2)));
	store(48, _mm_shuffle_ps(xy, right, _MM_SHUFFLE(1, 0, 1, 2)));
	store(64, _mm_shuffle_ps(slotColor, xy, _MM_SHUFFLE(3, 2, 1, 0)));
	store(80, _mm_shuffle_ps(right, slotColor, _MM_SHUFFLE(1, 0, 3, 2)));
}
#endif

template <typename Vertex>
static inline void writeSprite(Vertex *vertices, Quad *quad, const SpriteBatch::SpriteCommand &cmd, float slot = 0)
{
	const Vector2 *positions = quad->getVertexPositions();
	const Vector2 *uv = quad->getVertexTexCoords();

	if (cmd.angle == 0 && cmd.kx == 0 && cmd.ky == 0)
	{
		float left = cmd.x - cmd.ox * cmd.sx;
		float top = cmd.y - cmd.oy * cmd.sy;
		float right = left + positions[2].x * cmd.sx;
		float bottom = top + positions[1].y * cmd.sy;
#ifdef LOVE_SPRITE_SSE2
		if constexpr (std::is_same_v<Vertex, XYf_STPf_RGBAub>)
		{
			auto xy = _mm_setr_ps(left, top, right, bottom);
			auto slotColor = _mm_unpacklo_ps(_mm_set_ss(slot), _mm_castsi128_ps(spriteBytes(cmd)));
			writeSpriteQuad(vertices, uv, xy, slotColor);
			return;
		}
#endif
		vertices[0].x = vertices[1].x = left;
		vertices[0].y = vertices[2].y = top;
		vertices[2].x = vertices[3].x = right;
		vertices[1].y = vertices[3].y = bottom;
	}
	else
	{
		Matrix4 m(cmd.x, cmd.y, cmd.angle, cmd.sx, cmd.sy, cmd.ox, cmd.oy, cmd.kx, cmd.ky);
		m.transformXY(vertices, positions, 4);
	}

	Color32 tint = spriteTint(cmd);
	for (int j = 0; j < 4; j++)
	{
		vertices[j].s = uv[j].x;
		vertices[j].t = uv[j].y;
		vertices[j].color = tint;
		if constexpr (std::is_same_v<Vertex, XYf_STPf_RGBAub>)
			vertices[j].p = slot;
	}
}

void SpriteBatch::addBuffer(const void *data, int count)
{
	DOVE_RENDER_SCOPE(sprite);
	static_assert(sizeof(SpriteCommand) == 56, "Unexpected sprite command layout.");
	if (!multi && texture->getTextureType() != TEXTURE_2D)
		throw love::Exception("addBuffer requires a 2D SpriteBatch.");

	constexpr int limit = INT_MAX / (4 * sizeof(XYf_STPf_RGBAub));
	if (count < 0 || count > limit - next)
		throw love::Exception("Invalid SpriteBatch command count.");
	if (count == 0)
		return;

	int end = next + count;
	if (end > size)
	{
		int capacity = std::max(end, size > limit / 2 ? limit : size * 2);
		if (multi)
			multi->textures.reserve(capacity);
		setBufferSize(capacity);
	}

	const auto *bytes = (const uint8 *) data;
	for (int i = 0; i < count; i++)
	{
		SpriteCommand cmd;
		memcpy(&cmd, bytes + i * sizeof(cmd), sizeof(cmd));
		if (cmd.frame == 0 || cmd.frame > frames.size())
		{
			if (multi)
			{
				multi->textures.resize(next);
				multi->slotsValid = false;
			}
			throw love::Exception("Invalid SpriteBatch frame ID at command %d.", i + 1);
		}

		const auto &frame = frames[cmd.frame - 1];
		int offset = 4 * (next + i);
		if (multi)
		{
			multi->textures.push_back(frame.texture);
			float slot = (float) multi->assignSlot(frame.texture);
			writeSprite((XYf_STPf_RGBAub *) vertex_data + offset, frame.quad, cmd, slot);
		}
		else
			writeSprite((XYf_STf_RGBAub *) vertex_data + offset, frame.quad, cmd);
	}

	modified_sprites.encapsulate(next, count);
	next = end;
}

void SpriteBatch::prepareSprites(double lag, data::ByteData *buffer, int count, bool share)
{
	static_assert(sizeof(SpriteState) == 120, "Unexpected SpriteState layout.");
	if (!multi)
		throw love::Exception("prepareSprites requires a multi-texture SpriteBatch.");
	if (!std::isfinite(lag))
		throw love::Exception("Expected a finite interpolation factor.");

	auto &m = *multi;
	if (count >= 0)
	{
		if ((size_t) count > INT_MAX / sizeof(SpriteState))
			throw love::Exception("Too many sprite states.");
		auto input = (const SpriteState *) buffer->getData();

		// Place surviving sprites at their previous ranks. New sprites start
		// at the end. Only commit after every frame ID has been validated.
		int previous = (int) m.ranks.size();
		m.scratch.resize(previous + count);
		for (int i = 0; i < previous; i++)
			m.scratch[i].slot = -1;
		int end = previous;
		for (int i = 0; i < count; i++)
		{
			const auto &s = input[i];
			if (s.frame > frames.size())
				throw love::Exception("Invalid SpriteBatch frame ID at state %d.", i + 1);
			int prior = s.previous && s.previous <= m.ranks.size() ? m.ranks[s.previous - 1] : INT_MAX;
			int dest = prior < previous && m.scratch[prior].slot < 0 ? prior : end++;
			m.scratch[dest] = {s.z, (float) (s.sortY - s.sortDY * lag), s.drawOrder, prior, i, s.frame};
		}

		m.sorted.resize(count);
		m.ranks.resize(count);
		if (!share)
		{
			m.copy.resize(count);
			if (count)
				memcpy(m.copy.data(), input, count * sizeof(SpriteState));
		}
		m.shared.set(share && count ? buffer : nullptr);
		m.states = share ? (count ? input : nullptr) : m.copy.data();
		int out = 0;
		for (int i = 0; i < end; i++)
			if (m.scratch[i].slot >= 0)
				m.sorted[out++] = m.scratch[i];
	}
	else if (lag == m.lag)
		return;

	m.lag = lag;
	if (count < 0 && m.interpolate())
		return;

	m.sort(0, (int) m.sorted.size());
	for (int i = 0; i < (int) m.sorted.size(); i++)
	{
		auto &key = m.sorted[i];
		m.ranks[key.slot] = key.prior = i;
	}
}

void SpriteBatch::getSpritePosition(int index, double &x, double &y, int &rank) const
{
	if (!multi || index < 0 || (size_t) index >= multi->ranks.size())
		throw love::Exception("Invalid SpriteBatch state index.");
	const auto &s = multi->states[index];
	x = s.x - s.dx * multi->lag;
	y = s.y - s.dy * multi->lag;
	rank = multi->ranks[index];
}

int SpriteBatch::drawInterpolated(int start, int maxZ, const double *bounds, uint32 &external, bool &adjacent)
{
	if (!multi || start < 0 || (size_t) start > multi->sorted.size())
		throw love::Exception("Invalid SpriteBatch starting position.");
	const auto &m = *multi;
	int n = (int) m.sorted.size();
	int end = start;
	while (end < n && m.sorted[end].z < maxZ && m.sorted[end].frame)
		++end;

	drawCommands(end - start, [&](int i, SpriteCommand &cmd)
	{
		const auto &s = m.states[m.sorted[start + i].slot];
		double x = s.x - s.dx * m.lag;
		double y = s.y - s.dy * m.lag;
		if (bounds && (x + s.halfWidth < bounds[0] || x - s.halfWidth > bounds[1]
			|| y + s.halfHeight < bounds[2] || y - s.halfHeight > bounds[3]))
			return false;
		cmd = {m.sorted[start + i].frame, (float) x, (float) y, s.angle, s.sx, s.sy, s.ox, s.oy, s.kx, s.ky, s.r, s.g, s.b, s.a};
		return true;
	});

	// Yield at a custom shader or skeleton without reordering the two sides.
	if (end < n && m.sorted[end].z < maxZ)
	{
		int slot = m.sorted[end].slot;
		external = m.states[slot].index ? m.states[slot].index : slot + 1;
		++end;
		adjacent = end < n && m.sorted[end].z < maxZ && !m.sorted[end].frame;
	}
	return end;
}

void SpriteBatch::drawBuffer(const void *data, int count)
{
	drawCommands(count, [&](int i, SpriteCommand &cmd)
	{
		memcpy(&cmd, (const uint8 *) data + i * sizeof(cmd), sizeof(cmd));
		if (cmd.frame == 0 || cmd.frame > frames.size())
			throw love::Exception("Invalid SpriteBatch frame ID at command %d.", i + 1);
		return true;
	});
}

template <typename ReadCommand>
void SpriteBatch::drawCommands(int count, const ReadCommand &read)
{
	DOVE_RENDER_SCOPE(sprite);
	if (!multi || next != 0 || !attached_attributes.empty() || range_count > 0)
		throw love::Exception("drawBuffer requires an empty multi-texture SpriteBatch without attributes or a draw range.");
	if (count < 0 || (size_t) count > INT_MAX / (4 * sizeof(XYf_STPf_RGBAub)))
		throw love::Exception("Invalid SpriteBatch command count.");
	if (!count)
		return;

	auto gfx = Module::getInstance<Graphics>(Module::M_GRAPHICS);
	gfx->flushBatchedDraws();
	bool custom = gfx->getShader() != nullptr;
	bool canvas = gfx->isRenderTargetActive();
	if (array_buf && count > size)
		setBufferSize(count);
	if (!attributesID.isValid() || multi->customAttributes != custom)
	{
		multi->customAttributes = custom;
		updateVertexAttributes(gfx);
	}

	// One-shot submission can write directly to the frame's stream. Never read
	// back the mapped vertices to find batch boundaries (even on discrete GPUs).
	size_t bytes = count * 4 * vertex_stride;
	auto &groups = multi->groups;
	groups.clear();
	auto stream = array_buf ? nullptr : gfx->getSpriteStream(bytes);
	auto vertices = (XYf_STPf_RGBAub *) (stream ? stream->map(bytes).data : vertex_data);
	int written = 0;
	int limit = custom ? 1 : multi->limit;
	int used = 0;
	groups.emplace_back();
	auto group = &groups.back();
	for (int i = 0; i < count; i++)
	{
		SpriteCommand cmd;
		if (!read(i, cmd))
			continue;
		const auto &frame = frames[cmd.frame - 1];
		Texture *tex = frame.texture;
		int slot = 0;
		while (slot < used && group->textures[slot] != tex)
			slot++;
		if (slot == used)
		{
			if (canvas && gfx->isRenderTargetActive(tex))
				throw love::Exception("Cannot sample a texture while it is an active Canvas.");
			if (used == limit)
			{
				group->end = written;
				groups.emplace_back();
				group = &groups.back();
				used = slot = 0;
			}
			group->textures[used++] = tex;
		}
		writeSprite(vertices, frame.quad, cmd, (float) slot);
		vertices += 4;
		++written;
	}
	group->end = written;
	bytes = written * 4 * vertex_stride;
	if (!written)
		return;

	if (stream)
	{
		bufferBindings.set(0, stream, stream->unmap(bytes));
		stream->markUsed(bytes);
	}
	else
		array_buf->fill(0, bytes, vertex_data);

	drawGroups(gfx);
}

void SpriteBatch::clear()
{
	if (multi)
	{
		multi->textures.clear();
		multi->owners.clear();
		multi->used = 0;
		multi->slotsValid = true;
		modified_sprites.invalidate();
	}

	// Reset the position of the next index.
	next = 0;
}

void SpriteBatch::updateTextureSlots()
{
	if (multi->slotsValid)
		return;

	multi->used = 0;
	multi->slotsValid = true;
	auto vertices = (XYf_STPf_RGBAub *) vertex_data;
	for (int i = 0; i < next; i++)
	{
		int slot = multi->assignSlot(multi->textures[i]);

		// Replacing one texture can change slots well beyond the edited sprite.
		if (vertices[4*i].p != (float) slot)
		{
			for (int j = 0; j < 4; j++)
				vertices[4*i+j].p = (float) slot;
			modified_sprites.encapsulate(i);
		}
	}
}

void SpriteBatch::flush()
{
	if (!array_buf)
	{
		if (next == 0)
			return;
		auto gfx = Module::getInstance<Graphics>(Module::M_GRAPHICS);
		if (!modified_sprites.isValid() && streamGeneration == gfx->getSpriteStreamGeneration())
			return;

		if (multi && modified_sprites.isValid())
			updateTextureSlots();
		// Even a one-sprite edit needs a complete snapshot. Earlier draws may
		// still read the previous slice, including after clear() and reuse.
		streamGeneration = gfx->uploadSpriteVertices(vertex_data, next * 4 * vertex_stride, bufferBindings);
		modified_sprites.invalidate();
		return;
	}

	if (modified_sprites.isValid())
	{
		if (multi)
			updateTextureSlots();

		size_t offset = modified_sprites.getOffset() * vertex_stride * 4;
		size_t size = modified_sprites.getSize() * vertex_stride * 4;

		if (array_buf->getDataUsage() == BUFFERDATAUSAGE_STREAM)
			array_buf->fill(0, array_buf->getSize(), vertex_data);
		else
			array_buf->fill(offset, size, vertex_data + offset);

		modified_sprites.invalidate();
	}
}

void SpriteBatch::setTexture(Texture *newtexture)
{
	if (multi)
		throw love::Exception("Expected a sprite index for this texture.");

	if (texture->getTextureType() != newtexture->getTextureType())
		throw love::Exception("Texture must have the same type as the SpriteBatch's previous texture.");

	texture.set(newtexture);
}

Texture *SpriteBatch::getTexture() const
{
	return texture.get();
}

void SpriteBatch::setTexture(Texture *tex, int index)
{
	if (!multi || index < 0 || index >= next)
		throw love::Exception("Invalid sprite index: %d", index + 1);

	checkSpriteTexture(tex);
	multi->setTexture(index, tex);
	modified_sprites.encapsulate(index);
}

Texture *SpriteBatch::getTexture(int index) const
{
	if (!multi || index < 0 || index >= next)
		throw love::Exception("Invalid sprite index: %d", index + 1);

	return multi->textures[index];
}

void SpriteBatch::setColor(const Colorf &c)
{
	colorf = clampSpriteColor(c);
	color = toColor32(colorf);
}

Colorf SpriteBatch::getColor() const
{
	return colorf;
}

int SpriteBatch::getCount() const
{
	return next;
}

void SpriteBatch::setBufferSize(int newsize)
{
	if (newsize <= 0)
		throw love::Exception("Invalid SpriteBatch size.");

	if (newsize == size)
		return;

	size_t vertex_size = vertex_stride * 4 * newsize;

	int new_next = std::min(next, newsize);

	void *new_vertex_data = realloc(vertex_data, vertex_size);
	if (new_vertex_data == nullptr)
		throw love::Exception("Out of memory.");
	// realloc may have freed the previous address even if GPU allocation fails.
	vertex_data = (uint8 *) new_vertex_data;

	if (array_buf)
	{
		auto gfx = Module::getInstance<graphics::Graphics>(Module::M_GRAPHICS);
		Buffer::Settings settings(array_buf->getUsageFlags(), array_buf->getDataUsage());
		auto decl = Buffer::getCommonFormatDeclaration(vertex_format);

		StrongRef<Buffer> newBuffer(gfx->newBuffer(settings, decl, nullptr, vertex_size, 0), Acquire::NORETAIN);
		newBuffer->fill(0, vertex_stride * 4 * new_next, new_vertex_data);
		array_buf = newBuffer;
	}

	size = newsize;
	next = new_next;

	attributesID.invalidate();
}

int SpriteBatch::getBufferSize() const
{
	return size;
}

void SpriteBatch::attachAttribute(const std::string &name, Buffer *buffer, Mesh *mesh)
{
	if ((buffer->getUsageFlags() & BUFFERUSAGEFLAG_VERTEX) == 0)
		throw love::Exception("GraphicsBuffer must be created with vertex buffer support to be used as a SpriteBatch vertex attribute.");

	AttachedAttribute oldattrib = {};
	AttachedAttribute newattrib = {};

	if (buffer->getArrayLength() < (size_t) next * 4)
		throw love::Exception("Buffer has too few vertices to be attached to this SpriteBatch (at least %d vertices are required)", next*4);

	auto it = attached_attributes.find(name);
	if (it != attached_attributes.end())
		oldattrib = it->second;

	newattrib.index = buffer->getDataMemberIndex(name);

	if (newattrib.index < 0)
		throw love::Exception("The specified Buffer does not have a vertex attribute named '%s'", name.c_str());

	newattrib.buffer = buffer;
	newattrib.mesh = mesh;
	newattrib.bindingIndex = buffer->getDataMember(newattrib.index).decl.bindingLocation;

	BuiltinVertexAttribute builtinattrib;
	if (newattrib.bindingIndex < 0 && getConstant(name.c_str(), builtinattrib))
		newattrib.bindingIndex = (int)builtinattrib;

	if (multi && newattrib.bindingIndex == ATTRIB_TEXCOORD)
		throw love::Exception("A multi-texture SpriteBatch reserves VertexTexCoord for texture selection.");

	attached_attributes[name] = newattrib;

	attributesID.invalidate();
}

void SpriteBatch::setDrawRange(int start, int count)
{
	if (start < 0 || count <= 0)
		throw love::Exception("Invalid draw range.");

	range_start = start;
	range_count = count;
}

void SpriteBatch::setDrawRange()
{
	range_start = range_count = -1;
}

bool SpriteBatch::getDrawRange(int &start, int &count) const
{
	if (range_start < 0 || range_count <= 0)
		return false;

	start = range_start;
	count = range_count;
	return true;
}

void SpriteBatch::updateVertexAttributes(Graphics *gfx)
{
	VertexAttributes attributes;
	BufferBindings &buffers = bufferBindings;

	if (array_buf)
		buffers.set(0, array_buf, 0);
	attributes.setCommonFormat(vertex_format, 0);
	if (multi && multi->customAttributes)
		attributes.set(ATTRIB_TEXCOORD, DATAFORMAT_FLOAT_VEC2, offsetof(XYf_STPf_RGBAub, s), 0);

	int activebuffers = 1;

	for (const auto &it : attached_attributes)
	{
		Buffer *buffer = it.second.buffer.get();

		int bindingindex = it.second.bindingIndex;

		// If the attribute is one of the LOVE-defined ones, use the constant
		// attribute index for it, otherwise query the index from the shader.
		if (bindingindex < 0 && Shader::current)
			bindingindex = Shader::current->getVertexAttributeIndex(it.first);

		if (bindingindex >= 0)
		{
			const auto &member = buffer->getDataMember(it.second.index);

			uint16 offset = (uint16) buffer->getMemberOffset(it.second.index);
			uint16 stride = (uint16) buffer->getArrayStride();

			int bufferindex = activebuffers;

			for (int i = 1; i < activebuffers; i++)
			{
				if (buffers.info[i].buffer == buffer && attributes.bufferLayouts[i].stride == stride)
				{
					bufferindex = i;
					break;
				}
			}

			attributes.set(bindingindex, member.decl.format, offset, bufferindex);
			attributes.setBufferLayout(bufferindex, stride);

			buffers.set(bufferindex, buffer, 0);

			activebuffers = std::max(activebuffers, bufferindex + 1);
		}
	}

	attributesID = gfx->registerVertexAttributes(attributes);
}

void SpriteBatch::drawMulti(Graphics *gfx, int start, int count)
{
	DOVE_RENDER_SCOPE(sprite);
	const int end = start + count;
	if (gfx->isRenderTargetActive())
	{
		for (int i = start; i < end; i++)
		{
			if (gfx->isRenderTargetActive(multi->textures[i]))
				throw love::Exception("Cannot sample a texture while it is an active Canvas.");
		}
	}

	const auto vertices = (const XYf_STPf_RGBAub *) vertex_data;
	auto &groups = multi->groups;
	groups.clear();
	int first = start;
	while (start < end)
	{
		groups.emplace_back();
		auto &group = groups.back();
		for (; start < end; start++)
		{
			int slot = multi->customAttributes ? 0 : (int) vertices[4*start].p;
			Texture *tex = multi->textures[start];
			if (group.textures[slot] && group.textures[slot] != tex)
				break;
			group.textures[slot] = tex;
		}
		group.end = start;
	}
	drawGroups(gfx, first);
}

void SpriteBatch::drawGroups(Graphics *gfx, int start)
{
	// A user shader expects an ordinary MainTex and two-component UVs.
	if (multi->customAttributes)
	{
		for (const auto &group : multi->groups)
		{
			Texture *tex = group.textures[0];
			Shader::current->validateDrawState(gfx, PRIMITIVE_TRIANGLES, tex);
			gfx->drawQuads(start, group.end - start, attributesID, bufferBindings, tex);
			start = group.end;
		}
		return;
	}

	Shader *shader = multi->shader;
	const auto *uniform = shader->getUniformInfo("SpriteTextures");
	shader->validateDrawState(gfx, PRIMITIVE_TRIANGLES, nullptr);
	struct Restore
	{
		Shader *shader;
		const Shader::UniformInfo *uniform;
		~Restore()
		{
			Shader::attachDefault(Shader::STANDARD_DEFAULT);
			// The shared shader must not keep the last batch's atlases alive.
			Texture *empty[MAX_SPRITE_TEXTURES] = {};
			shader->sendTextures(uniform, empty, uniform->count);
		}
	} restore{shader, uniform};

	Texture *fallback = gfx->getTextureOrDefaultForActiveShader(nullptr);
	for (auto &group : multi->groups)
	{
		shader->sendTextures(uniform, group.textures, uniform->count);
		shader->attach();
		gfx->drawQuads(start, group.end - start, attributesID, bufferBindings, fallback);
		start = group.end;
	}
}

void SpriteBatch::draw(Graphics *gfx, const Matrix4 &m)
{
	if (next == 0)
		return;

	gfx->flushBatchedDraws();

	if (texture.get())
	{
		if (Shader::isDefaultActive())
		{
			Shader::StandardShader defaultshader = Shader::STANDARD_DEFAULT;
			if (texture->getTextureType() == TEXTURE_2D_ARRAY)
				defaultshader = Shader::STANDARD_ARRAY;

			Shader::attachDefault(defaultshader);
		}
	}

	if (!multi && Shader::current)
		Shader::current->validateDrawState(gfx, PRIMITIVE_TRIANGLES, texture);

	flush(); // Upload any modified sprite data to the GPU.

	bool attributesIDneedsupdate = !attributesID.isValid();
	if (multi && multi->customAttributes != (gfx->getShader() != nullptr))
	{
		multi->customAttributes = gfx->getShader() != nullptr;
		attributesIDneedsupdate = true;
	}

	for (const auto &it : attached_attributes)
	{
		Buffer *buffer = it.second.buffer.get();

		// We have to do this check here as wll because setBufferSize can be
		// called after attachAttribute.
		if (buffer->getArrayLength() < (size_t) next * 4)
			throw love::Exception("Buffer with attribute '%s' attached to this SpriteBatch has too few vertices", it.first.c_str());

		// If the attribute is one of the LOVE-defined ones, use the constant
		// attribute index for it, otherwise query the index from the shader.
		if (it.second.bindingIndex < 0)
			attributesIDneedsupdate = true;

		if (it.second.mesh.get())
			it.second.mesh->flush();
	}

	if (attributesIDneedsupdate)
		updateVertexAttributes(gfx);

	Graphics::TempTransform transform(gfx, m);

	int start = std::min(std::max(0, range_start), next - 1);

	int count = next;
	if (range_count > 0)
		count = std::min(count, range_count);

	count = std::min(count, next - start);

	if (multi)
		drawMulti(gfx, start, count);
	else if (count > 0)
	{
		Texture *tex = gfx->getTextureOrDefaultForActiveShader(texture);
		gfx->drawQuads(start, count, attributesID, bufferBindings, tex);
	}
}

} // graphics
} // love
