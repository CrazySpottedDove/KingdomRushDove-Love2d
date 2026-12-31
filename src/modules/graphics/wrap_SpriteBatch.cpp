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

// LOVE
#include "wrap_SpriteBatch.h"
#include "Texture.h"
#include "wrap_Texture.h"
#include "wrap_Quad.h"
#include "data/wrap_ByteData.h"
#include <climits>

namespace love
{
namespace graphics
{

SpriteBatch *luax_checkspritebatch(lua_State *L, int idx)
{
	return luax_checktype<SpriteBatch>(L, idx);
}

static inline int w_SpriteBatch_add_or_set(lua_State *L, SpriteBatch *t, int startidx, int index, bool transformed = false)
{
	Texture *texture = t->isMultiTexture() ? luax_checktexture(L, startidx++) : nullptr;
	Quad *quad = luax_totype<Quad>(L, startidx);

	if (quad != nullptr)
		startidx++;
	else if (lua_isnil(L, startidx) && !lua_isnoneornil(L, startidx + 1))
		return luax_typerror(L, startidx, "Quad");

	luax_checkstandardtransform(L, startidx, [&](const Matrix4 &m)
	{
		luax_catchexcept(L, [&]()
		{
			if (transformed)
				index = t->addTransformed(texture, quad, m);
			else if (texture)
				index = t->add(texture, quad, m, index);
			else if (quad)
				index = t->add(quad, m, index);
			else
				index = t->add(m, index);
		});
	});

	return index;
}

static int w_SpriteBatch_addLayer_or_setLayer(lua_State *L, SpriteBatch *t, int startidx, int index)
{
	int layer = (int) luaL_checkinteger(L, startidx) - 1;
	startidx++;

	Quad *quad = luax_totype<Quad>(L, startidx);

	if (quad != nullptr)
		startidx++;
	else if (lua_isnil(L, startidx) && !lua_isnoneornil(L, startidx + 1))
		return luax_typerror(L, startidx, "Quad");

	luax_checkstandardtransform(L, startidx, [&](const Matrix4 &m)
	{
		luax_catchexcept(L, [&]()
		{
			if (quad)
				index = t->addLayer(layer, quad, m, index);
			else
				index = t->addLayer(layer, m, index);
		});
	});

	return index;
}

static int w_SpriteBatch_registerFrame(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	Texture *texture = t->isMultiTexture() ? luax_checktexture(L, 2) : t->getTexture();
	Quad *quad = luax_checkquad(L, t->isMultiTexture() ? 3 : 2);
	int id = 0;
	luax_catchexcept(L, [&]() { id = t->registerFrame(texture, quad); });
	lua_pushinteger(L, id);
	return 1;
}

static int w_SpriteBatch_clearFrames(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	return luax_catchexcept(L, [&]() { t->clearFrames(); });
}

template <void (SpriteBatch::*submit)(const void *, int)>
static int w_SpriteBatch_submitBuffer(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	auto buffer = data::luax_checkbytedata(L, 2);
	double count = luaL_checknumber(L, 3);
	if (!(count >= 0 && count <= INT_MAX && count == (int) count)
		|| (size_t) count > buffer->getSize() / sizeof(SpriteBatch::SpriteCommand))
		return luaL_argerror(L, 3, "expected a whole number of sprite commands within the ByteData");

	return luax_catchexcept(L, [&]() { (t->*submit)(buffer->getData(), (int) count); });
}

static int w_SpriteBatch_prepareSprites(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	double lag = luaL_checknumber(L, 2);
	if (lua_isnoneornil(L, 3))
		return luax_catchexcept(L, [&]() { t->prepareSprites(lag, nullptr, -1); });

	auto buffer = data::luax_checkbytedata(L, 3);
	double count = luaL_checknumber(L, 4);
	if (!(count >= 0 && count <= INT_MAX && count == (int) count)
		|| (size_t) count > buffer->getSize() / sizeof(SpriteBatch::SpriteState))
		return luaL_argerror(L, 4, "expected a whole number of sprite states within the ByteData");

	bool share = luax_optboolean(L, 5, false);
	return luax_catchexcept(L, [&]() { t->prepareSprites(lag, buffer, (int) count, share); });
}

static int w_SpriteBatch_getSpritePosition(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	double index = luaL_checknumber(L, 2);
	if (!(index >= 1 && index <= INT_MAX && index == (int) index))
		return luaL_argerror(L, 2, "expected a positive sprite index");

	double x = 0, y = 0;
	int rank = 0;
	luax_catchexcept(L, [&]() { t->getSpritePosition((int) index - 1, x, y, rank); });
	lua_pushnumber(L, x);
	lua_pushnumber(L, y);
	lua_pushinteger(L, rank + 1);
	return 3;
}

static int w_SpriteBatch_drawInterpolated(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	double first = luaL_optnumber(L, 2, 1);
	double maxZ = luaL_optnumber(L, 3, INT_MAX);
	if (!(first >= 1 && first <= INT_MAX && first == (int) first))
		return luaL_argerror(L, 2, "expected a positive starting position");
	if (!(maxZ >= INT_MIN && maxZ <= INT_MAX && maxZ == (int) maxZ))
		return luaL_argerror(L, 3, "expected an integer layer limit");

	double bounds[4];
	bool cull = !lua_isnoneornil(L, 4);
	if (cull)
	{
		for (int i = 0; i < 4; i++)
			bounds[i] = luaL_checknumber(L, i + 4);
	}

	int last = 0;
	uint32 external = 0;
	bool adjacent = false;
	luax_catchexcept(L, [&]() {
		last = t->drawInterpolated((int) first - 1, (int) maxZ, cull ? bounds : nullptr, external, adjacent);
	});
	lua_pushinteger(L, last);
	if (!external)
		return 1;
	lua_pushnumber(L, external);
	lua_pushboolean(L, adjacent);
	return 3;
}

int w_SpriteBatch_add(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);

	int index = w_SpriteBatch_add_or_set(L, t, 2, -1);
	lua_pushinteger(L, index + 1);

	return 1;
}

static int w_SpriteBatch_addTransformed(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	if (!t->isMultiTexture())
		return luaL_error(L, "addTransformed requires a multi-texture SpriteBatch.");

	int index = w_SpriteBatch_add_or_set(L, t, 2, -1, true);
	lua_pushinteger(L, index + 1);
	return 1;
}

int w_SpriteBatch_set(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	int index = (int) luaL_checkinteger(L, 2) - 1;
	if (t->isMultiTexture() && index < 0)
		return luaL_error(L, "Invalid sprite index.");

	w_SpriteBatch_add_or_set(L, t, 3, index);

	return 0;
}

int w_SpriteBatch_addLayer(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);

	int index = w_SpriteBatch_addLayer_or_setLayer(L, t, 2, -1);
	lua_pushinteger(L, index + 1);

	return 1;
}

int w_SpriteBatch_setLayer(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	int index = (int) luaL_checkinteger(L, 2) - 1;

	w_SpriteBatch_addLayer_or_setLayer(L, t, 3, index);
	
	return 0;
}

int w_SpriteBatch_clear(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	t->clear();
	return 0;
}

int w_SpriteBatch_flush(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	luax_catchexcept(L, [&]() { t->flush(); });
	return 0;
}

int w_SpriteBatch_setTexture(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	Texture *tex = luax_checktexture(L, 2);
	if (t->isMultiTexture())
	{
		int index = (int) luaL_checkinteger(L, 3) - 1;
		luax_catchexcept(L, [&](){ t->setTexture(tex, index); });
	}
	else
		luax_catchexcept(L, [&](){ t->setTexture(tex); });
	return 0;
}

int w_SpriteBatch_getTexture(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	Texture *tex = t->getTexture();
	if (t->isMultiTexture())
	{
		int index = (int) luaL_checkinteger(L, 2) - 1;
		luax_catchexcept(L, [&](){ tex = t->getTexture(index); });
	}
	luax_pushtype(L, tex);
	return 1;
}

static int w_SpriteBatch_isMultiTexture(lua_State *L)
{
	lua_pushboolean(L, luax_checkspritebatch(L, 1)->isMultiTexture());
	return 1;
}

int w_SpriteBatch_setColor(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	Colorf c;

	if (lua_istable(L, 2))
	{
		for (int i = 1; i <= 4; i++)
			lua_rawgeti(L, 2, i);

		c.r = (float) luaL_checknumber(L, -4);
		c.g = (float) luaL_checknumber(L, -3);
		c.b = (float) luaL_checknumber(L, -2);
		c.a = (float) luaL_optnumber(L, -1, 1.0);

		lua_pop(L, 4);
	}
	else
	{
		c.r = (float) luaL_checknumber(L, 2);
		c.g = (float) luaL_checknumber(L, 3);
		c.b = (float) luaL_checknumber(L, 4);
		c.a = (float) luaL_optnumber(L, 5, 1.0);
	}

	t->setColor(c);

	return 0;
}

int w_SpriteBatch_getColor(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	Colorf color = t->getColor();

	lua_pushnumber(L, color.r);
	lua_pushnumber(L, color.g);
	lua_pushnumber(L, color.b);
	lua_pushnumber(L, color.a);
	return 4;
}

int w_SpriteBatch_getCount(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	lua_pushinteger(L, t->getCount());
	return 1;
}

int w_SpriteBatch_getBufferSize(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	lua_pushinteger(L, t->getBufferSize());
	return 1;
}

int w_SpriteBatch_attachAttribute(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);
	const char *name = luaL_checkstring(L, 2);

	Buffer *buffer = nullptr;
	Mesh *mesh = nullptr;
	if (luax_istype(L, 3, Buffer::type))
	{
		buffer = luax_checktype<Buffer>(L, 3);
	}
	else
	{
		mesh = luax_checktype<Mesh>(L, 3);
		buffer = mesh->getVertexBuffer();
		if (buffer == nullptr)
			return luaL_error(L, "Mesh does not have its own vertex buffer.");
	}

	luax_catchexcept(L, [&](){ t->attachAttribute(name, buffer, mesh); });
	return 0;
}

int w_SpriteBatch_setDrawRange(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);

	if (lua_isnoneornil(L, 2))
		t->setDrawRange();
	else
	{
		int start = (int) luaL_checkinteger(L, 2) - 1;
		int count = (int) luaL_checkinteger(L, 3);
		luax_catchexcept(L, [&](){ t->setDrawRange(start, count); });
	}

	return 0;
}

int w_SpriteBatch_getDrawRange(lua_State *L)
{
	SpriteBatch *t = luax_checkspritebatch(L, 1);

	int start = 0;
	int count = 1;
	if (!t->getDrawRange(start, count))
		return 0;

	lua_pushnumber(L, start + 1);
	lua_pushnumber(L, count);
	return 2;
}

static const luaL_Reg w_SpriteBatch_functions[] =
{
	{ "add", w_SpriteBatch_add },
	{ "addTransformed", w_SpriteBatch_addTransformed },
	{ "registerFrame", w_SpriteBatch_registerFrame },
	{ "clearFrames", w_SpriteBatch_clearFrames },
	{ "addBuffer", w_SpriteBatch_submitBuffer<&SpriteBatch::addBuffer> },
	{ "drawBuffer", w_SpriteBatch_submitBuffer<&SpriteBatch::drawBuffer> },
	{ "prepareSprites", w_SpriteBatch_prepareSprites },
	{ "getSpritePosition", w_SpriteBatch_getSpritePosition },
	{ "drawInterpolated", w_SpriteBatch_drawInterpolated },
	{ "set", w_SpriteBatch_set },
	{ "addLayer", w_SpriteBatch_addLayer },
	{ "setLayer", w_SpriteBatch_setLayer },
	{ "clear", w_SpriteBatch_clear },
	{ "flush", w_SpriteBatch_flush },
	{ "setTexture", w_SpriteBatch_setTexture },
	{ "getTexture", w_SpriteBatch_getTexture },
	{ "isMultiTexture", w_SpriteBatch_isMultiTexture },
	{ "setColor", w_SpriteBatch_setColor },
	{ "getColor", w_SpriteBatch_getColor },
	{ "getCount", w_SpriteBatch_getCount },
	{ "getBufferSize", w_SpriteBatch_getBufferSize },
	{ "attachAttribute", w_SpriteBatch_attachAttribute },
	{ "setDrawRange", w_SpriteBatch_setDrawRange },
	{ "getDrawRange", w_SpriteBatch_getDrawRange },
	{ 0, 0 }
};

extern "C" int luaopen_spritebatch(lua_State *L)
{
	return luax_register_type(L, &SpriteBatch::type, w_SpriteBatch_functions, nullptr);
}

} // graphics
} // love
