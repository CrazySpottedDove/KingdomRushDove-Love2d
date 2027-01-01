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
#include "FormatHandler.h"
#include "common/Exception.h"
#include "data/ByteData.h"
#include "data/DataView.h"

namespace love
{
namespace image
{

FormatHandler::FormatHandler()
{
}

FormatHandler::~FormatHandler()
{
}

bool FormatHandler::canDecode(Data* /*data*/)
{
	return false;
}

bool FormatHandler::canEncode(PixelFormat /*rawFormat*/, EncodedFormat /*encodedFormat*/)
{
	return false;
}

FormatHandler::DecodedImage FormatHandler::decode(Data* /*data*/)
{
	throw love::Exception("Image decoding is not implemented for this format backend.");
}

FormatHandler::EncodedImage FormatHandler::encode(const DecodedImage& /*img*/, EncodedFormat /*format*/)
{
	throw love::Exception("Image encoding is not implemented for this format backend.");
}

bool FormatHandler::canParseCompressed(Data* /*data*/)
{
	return false;
}

StrongRef<Data> FormatHandler::parseCompressed(Data* /*filedata*/, std::vector<StrongRef<CompressedSlice>>& /*images*/, PixelFormat& /*format*/, bool /*own*/)
{
	throw love::Exception("Compressed image parsing is not implemented for this format backend.");
}

StrongRef<Data> FormatHandler::compressedPayload(Data *filedata, size_t offset, size_t size, bool own)
{
	if (size == 0 || offset > filedata->getSize() || size > filedata->getSize() - offset)
		throw love::Exception("Invalid compressed image data size.");

	// Only fresh file reads have private storage. Lua Data may be mutable and
	// must be snapshotted. Avoid keeping unrelated trailing data alive, too.
	if (own && size == filedata->getSize() - offset)
		return StrongRef<Data>(new data::DataView(filedata, offset, size), Acquire::NORETAIN);

	const auto *bytes = (const uint8 *) filedata->getData();
	return StrongRef<Data>(new data::ByteData(bytes + offset, size), Acquire::NORETAIN);
}

void FormatHandler::freeRawPixels(unsigned char *mem)
{
	delete[] mem;
}

void FormatHandler::freeEncodedImage(unsigned char *mem)
{
	delete[] mem;
}

} // image
} // love
