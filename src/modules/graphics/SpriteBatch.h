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

#pragma once

// C
#include <cstring>

// C++
#include <memory>
#include <unordered_map>
#include <vector>

// LOVE
#include "common/math.h"
#include "common/Matrix.h"
#include "common/Color.h"
#include "common/Range.h"
#include "Drawable.h"
#include "Mesh.h"
#include "vertex.h"

namespace love
{
namespace data { class ByteData; }
namespace graphics
{

// Forward declarations.
class Graphics;
class Texture;
class Quad;
class Buffer;
class Shader;
enum class SpriteTextureMode;

class SpriteBatch : public Drawable
{
public:

	static love::Type type;

	SpriteBatch(Graphics *gfx, Texture *texture, int size, BufferDataUsage usage, Shader *multiShader = nullptr);
	virtual ~SpriteBatch();

	int add(const Matrix4 &m, int index = -1);
	int add(Quad *quad, const Matrix4 &m, int index = -1);
	int add(Texture *tex, Quad *quad, const Matrix4 &m, int index = -1);
	int addTransformed(Texture *tex, Quad *quad, const Matrix4 &m);
	int addLayer(int layer, const Matrix4 &m, int index = -1);
	int addLayer(int layer, Quad *quad, const Matrix4 &m, int index = -1);

	// Dove: native-endian ByteData records. Frame IDs are one-based and local to this batch.
	struct SpriteCommand
	{
		uint32 frame;
		float x, y, angle, sx, sy, ox, oy, kx, ky;
		float r, g, b, a;
	};

	int registerFrame(Texture *tex, Quad *quad);
	void clearFrames();
	void addBuffer(const void *data, int count);
	// Draw immediately without retaining the commands.
	void drawBuffer(const void *data, int count);

	// A snapshot of one logic step. Positions and sort keys stay double until
	// after interpolation. frame == 0 marks an externally drawn sprite.
	struct SpriteState
	{
		double x, y, dx, dy, sortY, sortDY;
		int32 z, drawOrder;
		uint32 previous, index;
		float halfWidth, halfHeight;
		uint32 frame;
		float angle, sx, sy, ox, oy, kx, ky;
		float r, g, b, a;
	};

	// Shared buffers must stay unchanged from submission through the last draw.
	void prepareSprites(double lag, data::ByteData *buffer, int count, bool share = false);
	void getSpritePosition(int index, double &x, double &y, int &rank) const;
	int drawInterpolated(int start, int maxZ, const double *bounds, uint32 &external, bool &adjacent);

	void clear();

	void flush();

	void setTexture(Texture *newtexture);
	Texture *getTexture() const;
	void setTexture(Texture *newtexture, int index);
	Texture *getTexture(int index) const;
	bool isMultiTexture() const { return multi != nullptr; }
	static std::string getMultiTextureCode(SpriteTextureMode mode);

	/**
	 * Set the current color for this SpriteBatch. The sprites added after this
	 * call will use this color.
	 *
	 * @param color The color to use for the following sprites.
	 */
	void setColor(const Colorf &color);

	/**
	 * Get the current color for this SpriteBatch.
	 **/
	Colorf getColor() const;

	/**
	 * Get the number of sprites currently in this SpriteBatch.
	 **/
	int getCount() const;

	/**
	 * Get the total number of sprites this SpriteBatch can currently hold.
	 **/
	int getBufferSize() const;

	/**
	 * Attaches a specific vertex attribute from a Buffer to this SpriteBatch.
	 * The vertex attribute will be used when drawing the SpriteBatch.
	 * If the attribute comes from a Mesh, it should be given as an argument as
	 * well, to make sure the SpriteBatch flushes its data to its Buffer when
	 * the SpriteBatch is drawn.
	 **/
	void attachAttribute(const std::string &name, Buffer *buffer, Mesh *mesh);

	void setDrawRange(int start, int count);
	void setDrawRange();
	bool getDrawRange(int &start, int &count) const;

	// Implements Drawable.
	void draw(Graphics *gfx, const Matrix4 &m) override;

private:

	void updateVertexAttributes(Graphics *gfx);
	int addTexture(Texture *tex, Quad *quad, const Matrix4 &m, int index, Color32 tint);
	int addWithLayer(int layer, Quad *quad, const Matrix4 &m, int index, Color32 tint);
	void updateTextureSlots();
	void drawMulti(Graphics *gfx, int start, int count);
	void drawGroups(Graphics *gfx, int start = 0);
	template <typename ReadCommand> void drawCommands(int count, const ReadCommand &read);

	struct AttachedAttribute
	{
		StrongRef<Buffer> buffer;
		StrongRef<Mesh> mesh;
		int index;
		int bindingIndex;
	};

	/**
	 * Sets the total number of sprites this SpriteBatch can hold.
	 * Leaves existing sprite data intact when possible.
	 **/
	void setBufferSize(int newsize);

	StrongRef<Texture> texture;
	struct Frame
	{
		StrongRef<Texture> texture;
		StrongRef<Quad> quad;
	};
	std::vector<Frame> frames;
	struct MultiTexture;
	std::unique_ptr<MultiTexture> multi;

	// Max number of sprites in the batch.
	int size;

	// The next free element.
	int next;

	// Current color. This color will be applied to the next added sprite.
	Color32 color;
	Colorf colorf;

	CommonFormat vertex_format;
	size_t vertex_stride;

	VertexAttributesID attributesID;
	BufferBindings bufferBindings;

	StrongRef<love::graphics::Buffer> array_buf;
	uint64 streamGeneration = 0;
	uint8 *vertex_data;

	Range modified_sprites;

	std::unordered_map<std::string, AttachedAttribute> attached_attributes;
	
	int range_start;
	int range_count;
	
}; // SpriteBatch

} // graphics
} // love
