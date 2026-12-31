// ZIP32 archives use native paths. Source and destination directories are
// virtual filesystem paths, so extraction writes only to the save directory.
#include "wrap_Filesystem.h"
#include "Filesystem.h"
#ifdef LOVE_WINDOWS
# include "common/utf8.h"
#else
# include <fcntl.h>
# include <sys/mman.h>
# include <sys/stat.h>
# include <unistd.h>
#endif
#include "data/HashFunction.h"
#include "common/Exception.h"
#include <SDL3/SDL_filesystem.h>
#include <SDL3/SDL_iostream.h>
#include <zlib.h>
#include <algorithm>
#include <array>
#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace love
{
namespace filesystem
{
namespace
{
using Bytes = std::vector<unsigned char>;
using Names = std::unordered_set<std::string>;
using Rename = std::unordered_map<std::string, std::string>;
using StreamPtr = std::unique_ptr<SDL_IOStream, decltype(&SDL_CloseIO)>;

void check(bool ok, const char *message)
{
	if (!ok)
		throw Exception("%s", message);
}

uint32 le16(const unsigned char *p)
{
	return p[0] | (uint32(p[1]) << 8);
}

uint32 le32(const unsigned char *p)
{
	return le16(p) | (le16(p + 2) << 16);
}

void put16(Bytes &b, uint32 v)
{
	b.push_back(v & 255);
	b.push_back((v >> 8) & 255);
}

void put32(Bytes &b, uint32 v)
{
	put16(b, v);
	put16(b, v >> 16);
}

void readAt(SDL_IOStream *file, int64 pos, void *data, size_t count)
{
	check(SDL_SeekIO(file, pos, SDL_IO_SEEK_SET) == pos
	      && SDL_ReadIO(file, data, count) == count, "Truncated ZIP");
}

void writeBytes(SDL_IOStream *file, const void *data, size_t count)
{
	check(SDL_WriteIO(file, data, count) == count, "Cannot write ZIP");
}

void checkName(const std::string &name, Names &names)
{
	check(!name.empty() && name.size() <= 4096, "Invalid ZIP name");
	check(std::count(name.begin(), name.end(), '/') <= 128, "ZIP path too deep");
	std::string key = name;
	for (size_t i = 0; i < key.size(); ++i)
	{
		unsigned char c = key[i];
		check(c >= 32 && !strchr("\\:*?\"<>|", c), "Unsafe ZIP name");
		if (c == '/')
			check(i > 0 && key[i-1] != '/' && key[i-1] != '.' && key[i-1] != ' ', "Unsafe ZIP path");
#ifdef LOVE_WINDOWS
		if (c >= 'A' && c <= 'Z')
			key[i] += 'a' - 'A';
#endif
	}
	check(key.back() != '.' && key.back() != ' ', "Unsafe ZIP name");
	if (key.back() == '/')
		key.pop_back();
	check(names.insert(key).second, "Duplicate ZIP path");
}

// A mapped archive gives PhysFS independent memory cursors without copying
// textures or reopening the entire ZIP on every virtual filesystem read.
class MappedZip final : public Data
{
public:
	explicit MappedZip(const char *path)
	{
#ifdef LOVE_WINDOWS
		HANDLE file = CreateFileW(to_widestr(path).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE,
		                          nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
		if (file == INVALID_HANDLE_VALUE)
			return;
		LARGE_INTEGER length;
		if (GetFileSizeEx(file, &length) && length.QuadPart >= 22 && length.QuadPart < 0xffffffffLL)
		{
			size = (size_t) length.QuadPart;
			HANDLE mapping = CreateFileMappingW(file, nullptr, PAGE_READONLY, 0, 0, nullptr);
			if (mapping)
			{
				buffer = MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, size);
				CloseHandle(mapping);
			}
		}
		CloseHandle(file);
#else
		int fd = open(path, O_RDONLY | O_CLOEXEC);
		if (fd < 0)
			return;
		struct stat st;
		if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= 22 && st.st_size < 0xffffffffLL)
		{
			size = (size_t) st.st_size;
			buffer = mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0);
			if (buffer == MAP_FAILED)
				buffer = nullptr;
		}
		close(fd);
#endif
	}

	~MappedZip() override
	{
		if (buffer)
		{
#ifdef LOVE_WINDOWS
			UnmapViewOfFile(buffer);
#else
			munmap(buffer, size);
#endif
		}
	}

	void *getData() const override { return buffer; }
	size_t getSize() const override { return size; }
	Data *clone() const override { throw Exception("Archive mapping is private"); }

private:
	void *buffer = nullptr;
	size_t size = 0;
};

struct Entry
{
	std::string name;
	uint32 method, crc, packed, size, offset, date;
};

struct Archive
{
	StreamPtr file;
	std::vector<Entry> entries;

	explicit Archive(const char *path)
		: file(path ? SDL_IOFromFile(path, "rb") : nullptr, SDL_CloseIO)
	{
		if (!path)
			return;
		check(file != nullptr, "Cannot open ZIP");
		int64 length = SDL_GetIOSize(file.get());
		check(length >= 22 && length < 0xffffffffLL, "Unsupported ZIP size");
		Bytes tail(size_t(std::min<int64>(length, 65557)));
		readAt(file.get(), length - tail.size(), tail.data(), tail.size());
		int end = int(tail.size()) - 22;
		for (; end >= 0; --end)
			if (le32(&tail[end]) == 0x06054b50 && end + 22 + le16(&tail[end+20]) == tail.size())
				break;
		check(end >= 0, "Missing ZIP directory");
		auto footer = &tail[end];
		uint32 count = le16(footer + 10), size = le32(footer + 12), start = le32(footer + 16);
		check(le32(footer + 4) == 0 && le16(footer + 8) == count && count < 65535
		      && size <= 32 * 1024 * 1024 && uint64(start) + size == length - tail.size() + end,
		      "Unsupported ZIP directory");
		Bytes directory(size);
		if (size)
			readAt(file.get(), start, directory.data(), size);
		Names names, files;
		uint64 total = 0;
		size_t pos = 0;
		entries.reserve(count);
		for (uint32 i = 0; i < count; ++i)
		{
			check(pos + 46 <= size, "Short ZIP directory");
			auto c = directory.data() + pos;
			uint32 n = le16(c + 28), flags = le16(c + 8);
			pos += 46 + n + le16(c + 30) + le16(c + 32);
			check(pos <= size && le32(c) == 0x02014b50 && le16(c + 34) == 0
			      && !(flags & ~0x80eu) && (le32(c + 38) >> 28) != 10, "Unsupported ZIP entry");
			Entry e{std::string((const char *) c + 46, n), le16(c + 10), le32(c + 16),
			        le32(c + 20), le32(c + 24), le32(c + 42), le32(c + 12)};
			checkName(e.name, names);
			total += e.size;
			check((e.method == 8 || (e.method == 0 && e.packed == e.size))
			      && total < 0xffffffffULL && uint64(e.offset) + 30 + n + e.packed <= start,
			      "Unsupported ZIP member size or compression");
			unsigned char local[30];
			readAt(file.get(), e.offset, local, sizeof(local));
			check(le32(local) == 0x04034b50 && le16(local + 6) == flags && le16(local + 8) == e.method
			      && le16(local + 26) == n && ((flags & 8) || (le32(local + 14) == e.crc
			      && le32(local + 18) == e.packed && le32(local + 22) == e.size)), "Invalid ZIP header");
			Bytes name(n);
			check(SDL_ReadIO(file.get(), name.data(), n) == n && !memcmp(name.data(), e.name.data(), n),
			      "ZIP name mismatch");
			uint64 offset = uint64(e.offset) + 30 + n + le16(local + 28);
			check(offset + e.packed <= start, "Invalid ZIP member offset");
			e.offset = uint32(offset);
			if (e.name.back() != '/')
			{
				files.insert(e.name);
				entries.emplace_back(std::move(e));
			}
			else
				check(e.size == 0, "Invalid ZIP directory entry");
		}
		check(pos == size, "Unexpected ZIP directory data");
		for (auto &entry : entries)
			for (size_t i = entry.name.find('/'); i != std::string::npos; i = entry.name.find('/', i + 1))
				check(!files.count(entry.name.substr(0, i)), "ZIP file shadows directory");
	}

};

struct Inflater
{
	z_stream stream{};
	Inflater() { check(inflateInit2(&stream, -MAX_WBITS) == Z_OK, "Cannot initialize ZIP decoder"); }
	~Inflater() { inflateEnd(&stream); }
};

struct Progress
{
	lua_State *L;
	int callback;
	size_t total, index = 0;
	uint64 next = 0;

	void report(uint64 bytes = 0, uint64 size = 0)
	{
		if (!callback || (bytes && bytes < next))
			return;
		next = bytes + 1024 * 1024;
		lua_pushvalue(L, callback);
		lua_pushnumber(L, double(index) + (size ? double(bytes) / size : 0));
		lua_pushnumber(L, (double) total);
		if (lua_pcall(L, 2, 1, 0) != 0)
		{
			const char *err = lua_tostring(L, -1);
			throw Exception("%s", err ? err : "ZIP progress callback failed");
		}
		bool cancelled = lua_isboolean(L, -1) && !lua_toboolean(L, -1);
		lua_pop(L, 1);
		check(!cancelled, "cancelled");
	}
};

struct Reader
{
	Bytes input = Bytes(65536), output = Bytes(65536);
	Inflater decoder;

	std::string verify(SDL_IOStream *file, const Entry &e, bool hash, File *dst = nullptr, Progress *progress = nullptr)
	{
		data::SHA256Stream sha;
		uint32 crc = 0, consumed = 0;
		uint64 size = 0;
		auto consume = [&](const unsigned char *p, size_t n)
		{
			size += n;
			check(size <= e.size, "ZIP entry exceeds declared size");
			crc = crc32(crc, p, (uInt) n);
			if (hash)
				sha.update(p, n);
			if (dst && n)
			{
				check(dst->write(p, (int64) n), "Cannot write extracted file");
				progress->report(size, e.size);
			}
		};
		auto &z = decoder.stream;
		if (e.method)
			check(inflateReset(&z) == Z_OK, "Cannot reset ZIP decoder");
		int status = Z_OK;
		while (consumed < e.packed)
		{
			uint32 n = std::min<uint32>(e.packed - consumed, (uint32) input.size());
			readAt(file, e.offset + consumed, input.data(), n);
			consumed += n;
			if (e.method == 0)
			{
				consume(input.data(), n);
				continue;
			}
			z.next_in = input.data();
			z.avail_in = n;
			do
			{
				z.next_out = output.data();
				z.avail_out = (uInt) output.size();
				status = inflate(&z, Z_NO_FLUSH);
				check(status == Z_OK || status == Z_STREAM_END, "Invalid deflate stream");
				consume(output.data(), output.size() - z.avail_out);
				if (status == Z_STREAM_END)
					check(z.avail_in == 0 && consumed == e.packed, "Trailing deflate data");
			} while (z.avail_in || (status == Z_OK && !z.avail_out && consumed == e.packed));
		}
		check((!e.method || status == Z_STREAM_END) && size == e.size && crc == e.crc, "ZIP CRC or size mismatch");
		if (!hash)
			return {};
		data::HashFunction::Value digest;
		sha.finish(digest);
		std::string hex(64, '0');
		for (size_t i = 0; i < hex.size(); ++i)
			hex[i] = "0123456789abcdef"[(digest.data[i / 2] >> (i % 2 ? 0 : 4)) & 15];
		return hex;
	}
};

int inspect(lua_State *L, bool hash)
{
	const char *path = luaL_checkstring(L, 1);
	bool verify = hash || luax_optboolean(L, 2, true);
	try
	{
		Archive zip(path);
		Reader reader;
		lua_createtable(L, 0, (int) zip.entries.size());
		for (auto &e : zip.entries)
		{
			std::string hex;
			if (verify)
				hex = reader.verify(zip.file.get(), e, hash);
			if (hash)
				luax_pushstring(L, hex);
			else
				lua_pushnumber(L, e.size);
			lua_setfield(L, -2, e.name.c_str());
		}
		return 1;
	}
	catch (const std::exception &err)
	{
		lua_pushnil(L);
		lua_pushstring(L, err.what());
		return 2;
	}
}

// Creation and patching share the exact same ZIP32 layout. For new
// members we fill in the local header after the streaming deflate pass.
struct Directory
{
	Bytes central, header;
	uint64 pos = 0, unpacked = 0;
	uint32 count = 0;

	void add(const Entry &e)
	{
		unpacked += e.size;
		check(++count < 65535 && unpacked < 0xffffffffULL
		      && pos + 30 + e.name.size() + e.packed < 0xffffffffULL
		      && central.size() + 46 + e.name.size() <= 32 * 1024 * 1024, "ZIP32 size exceeded");
		header.clear();
		put32(header, 0x04034b50);
		put16(header, 20);
		put16(header, 0x800);
		put16(header, e.method);
		put32(header, e.date);
		put32(header, e.crc);
		put32(header, e.packed);
		put32(header, e.size);
		put16(header, (uint32) e.name.size());
		put16(header, 0);
		put32(central, 0x02014b50);
		put16(central, 20);
		central.insert(central.end(), header.begin() + 4, header.end());
		put16(central, 0);
		put32(central, 0);
		put32(central, 0);
		put32(central, (uint32) pos);
		central.insert(central.end(), e.name.begin(), e.name.end());
		header.insert(header.end(), e.name.begin(), e.name.end());
		pos += header.size() + e.packed;
	}

	void finish()
	{
		uint32 bytes = (uint32) central.size();
		check(pos + bytes + 22 < 0xffffffffULL, "ZIP32 size exceeded");
		put32(central, 0x06054b50);
		put32(central, 0);
		put16(central, count);
		put16(central, count);
		put32(central, bytes);
		put32(central, (uint32) pos);
		put16(central, 0);
	}
};

void merge(Archive &base, Archive &patch, const char *output, Names &skip, Rename &select, bool filtered)
{
	for (auto &e : patch.entries)
	{
		if (filtered)
		{
			auto it = select.find(e.name);
			if (it == select.end())
			{
				e.name.clear();
				continue;
			}
			e.name = it->second;
			select.erase(it);
		}
		check(skip.insert(e.name).second, "Conflicting ZIP update");
	}
	check(select.empty(), "ZIP patch is missing files");
	check(!SDL_GetPathInfo(output, nullptr), "ZIP output already exists");
	StreamPtr dst(SDL_IOFromFile(output, "wb"), SDL_CloseIO);
	check(dst != nullptr, "Cannot create ZIP");
	try
	{
		Bytes buf(65536);
		Names seen;
		Directory directory;
		for (auto *src : {&base, &patch})
		{
			for (auto &e : src->entries)
			{
				if (e.name.empty() || (src == &base && skip.count(e.name)))
					continue;
				checkName(e.name, seen);
				directory.add(e);
				writeBytes(dst.get(), directory.header.data(), directory.header.size());
				for (uint32 offset = 0; offset < e.packed;)
				{
					uint32 n = std::min<uint32>(e.packed - offset, (uint32) buf.size());
					readAt(src->file.get(), e.offset + offset, buf.data(), n);
					writeBytes(dst.get(), buf.data(), n);
					offset += n;
				}
			}
		}
		directory.finish();
		writeBytes(dst.get(), directory.central.data(), directory.central.size());
		check(SDL_CloseIO(dst.release()), "Cannot close ZIP");
	}
	catch (...)
	{
		dst.reset();
		SDL_RemovePath(output);
		throw;
	}
}
struct Source
{
	std::string name;
	bool embedded = false;
	std::string content;
};

void collect(Filesystem *fs, const std::string &dir, const std::string &prefix, std::vector<Source> &sources)
{
	std::vector<std::string> names;
	check(std::count(prefix.begin(), prefix.end(), '/') <= 128, "ZIP path too deep");
	check(fs->getDirectoryItems((dir + prefix).c_str(), names), "Cannot list ZIP source");
	for (const auto &name : names)
	{
		std::string path = prefix + name;
		Filesystem::Info info;
		check(fs->getInfo((dir + path).c_str(), info), "Cannot stat ZIP source");
		if (info.type == Filesystem::FILETYPE_DIRECTORY)
			collect(fs, dir, path + "/", sources);
		else if (info.type == Filesystem::FILETYPE_FILE)
			sources.push_back({path, false, {}});
	}
}

struct Deflater
{
	z_stream z{};
	Bytes input = Bytes(65536), output = Bytes(65536);

	Deflater()
	{
		check(deflateInit2(&z, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) == Z_OK,
		      "Cannot initialize ZIP encoder");
	}

	~Deflater() { deflateEnd(&z); }

	void add(Filesystem *fs, const std::string &root, const Source &source, Directory &dir, Bytes &result, Progress &progress)
	{
		StrongRef<File> file;
		if (!source.embedded)
			file.set(fs->openFile((root + source.name).c_str(), File::MODE_READ), Acquire::NORETAIN);
		int64 size = source.embedded ? (int64) source.content.size() : file->getSize();
		check(size >= 0 && size < 0xffffffffLL, "Unsupported ZIP file size");
		Entry e{source.name, 8, 0, 0, (uint32) size, 0, 0x00210000};
		size_t start = result.size();
		result.resize(start + 30 + e.name.size());
		check(deflateReset(&z) == Z_OK, "Cannot reset ZIP encoder");
		uint32 read = 0;
		int status;
		do
		{
			if (!z.avail_in && read < e.size)
			{
				uint32 n = std::min<uint32>(e.size - read, (uint32) input.size());
				if (source.embedded)
					memcpy(input.data(), source.content.data() + read, n);
				else
					check(file->read(input.data(), n) == n, "Cannot read ZIP source");
				e.crc = crc32(e.crc, input.data(), n);
				read += n;
				z.next_in = input.data();
				z.avail_in = n;
				progress.report(read, e.size);
			}
			z.next_out = output.data();
			z.avail_out = (uInt) output.size();
			status = deflate(&z, read == e.size ? Z_FINISH : Z_NO_FLUSH);
			check(status == Z_OK || status == Z_STREAM_END, "ZIP compression failed");
			size_t n = output.size() - z.avail_out;
			check(uint64(result.size()) + n < 0xffffffffULL, "ZIP32 size exceeded");
			result.insert(result.end(), output.begin(), output.begin() + n);
		} while (status != Z_STREAM_END);
		e.packed = (uint32) z.total_out;
		dir.add(e);
		std::copy(dir.header.begin(), dir.header.end(), result.begin() + start);
	}
};

std::string memberString(lua_State *L, int index)
{
	check(lua_type(L, index) == LUA_TSTRING, "Expected ZIP member string");
	size_t length;
	const char *value = lua_tolstring(L, index, &length);
	return std::string(value, length);
}

} // namespace

// createZip(sourceDirectory, [relativeFiles], [extraFiles], [progress]) -> bytes
int w_createZip(lua_State *L)
{
	const char *path = luaL_checkstring(L, 1);
	if (!lua_isnoneornil(L, 2))
		luaL_checktype(L, 2, LUA_TTABLE);
	if (!lua_isnoneornil(L, 3))
		luaL_checktype(L, 3, LUA_TTABLE);
	if (!lua_isnoneornil(L, 4))
		luaL_checktype(L, 4, LUA_TFUNCTION);
	auto fs = Module::getInstance<Filesystem>(Module::M_FILESYSTEM);
	try
	{
		std::string root = path;
		if (!root.empty() && root.back() != '/')
			root += '/';
		std::vector<Source> sources;
		if (lua_istable(L, 2))
		{
			int count = (int) lua_objlen(L, 2);
			for (int i = 1; i <= count; ++i)
			{
				lua_rawgeti(L, 2, i);
				sources.push_back({memberString(L, -1), false, {}});
				lua_pop(L, 1);
			}
		}
		else
			collect(fs, root, "", sources);
		if (lua_istable(L, 3))
		{
			lua_pushnil(L);
			while (lua_next(L, 3))
			{
				sources.push_back({memberString(L, -2), true, memberString(L, -1)});
				lua_pop(L, 1);
			}
		}
		check(!sources.empty() && sources.size() < 65535, "Invalid ZIP file count");
		std::sort(sources.begin(), sources.end(), [](const Source &a, const Source &b) { return a.name < b.name; });
		Progress progress{L, lua_isfunction(L, 4) ? 4 : 0, sources.size()};
		Directory directory;
		Deflater deflater;
		Names seen;
		Bytes result;
		for (const auto &source : sources)
		{
			checkName(source.name, seen);
			check(source.name.back() != '/', "Expected ZIP file name");
			progress.report();
			deflater.add(fs, root, source, directory, result, progress);
			++progress.index;
		}
		directory.finish();
		result.insert(result.end(), directory.central.begin(), directory.central.end());
		lua_pushlstring(L, (const char *) result.data(), result.size());
		return 1;
	}
	catch (const std::exception &err)
	{
		lua_pushnil(L);
		lua_pushstring(L, err.what());
		return 2;
	}
}

// extractZip(absoluteArchive, destinationDirectory, [progress]) -> success
int w_extractZip(lua_State *L)
{
	const char *path = luaL_checkstring(L, 1);
	const char *target = luaL_checkstring(L, 2);
	if (!lua_isnoneornil(L, 3))
		luaL_checktype(L, 3, LUA_TFUNCTION);
	auto fs = Module::getInstance<Filesystem>(Module::M_FILESYSTEM);
	try
	{
		Archive zip(path);
		Reader reader;
		Names directories;
		Progress progress{L, lua_isfunction(L, 3) ? 3 : 0, zip.entries.size()};
		for (const auto &entry : zip.entries)
		{
			progress.report();
			std::string name = std::string(target) + "/" + entry.name;
			std::string parent = name.substr(0, name.rfind('/'));
			if (directories.insert(parent).second)
				check(fs->createDirectory(parent.c_str()), "Cannot create ZIP destination");
			StrongRef<File> out(fs->openFile(name.c_str(), File::MODE_WRITE), Acquire::NORETAIN);
			try
			{
				reader.verify(zip.file.get(), entry, false, out.get(), &progress);
				check(out->close(), "Cannot close extracted file");
			}
			catch (...)
			{
				out.set(nullptr);
				fs->remove(name.c_str());
				throw;
			}
			++progress.index;
		}
		lua_pushboolean(L, 1);
		return 1;
	}
	catch (const std::exception &err)
	{
		lua_pushboolean(L, 0);
		lua_pushstring(L, err.what());
		return 2;
	}
}

int w_mountZip(lua_State *L)
{
	const char *path = luaL_checkstring(L, 1);
	const char *point = luaL_checkstring(L, 2);
	bool append = luax_optboolean(L, 3, false);
	auto fs = Module::getInstance<Filesystem>(Module::M_FILESYSTEM);
	luax_catchexcept(L, [&]()
	{
		StrongRef<MappedZip> data(new MappedZip(path), Acquire::NORETAIN);
		bool mounted = data->getData() && fs->mount(data.get(), path, point, append);
		lua_pushboolean(L, mounted);
	});
	return 1;
}

int w_validateZip(lua_State *L) { return inspect(L, false); }
int w_getZipHashes(lua_State *L) { return inspect(L, true); }

int w_mergeZip(lua_State *L)
{
	const char *base = luaL_optstring(L, 1, nullptr);
	const char *patch = luaL_optstring(L, 2, nullptr);
	const char *output = luaL_checkstring(L, 3);
	bool filtered = !lua_isnoneornil(L, 5);
	if (!lua_isnoneornil(L, 4))
		luaL_checktype(L, 4, LUA_TTABLE);
	if (filtered)
		luaL_checktype(L, 5, LUA_TTABLE);
	Names skip;
	Rename select;
	if (lua_istable(L, 4))
	{
		for (int i = 1; i <= (int) lua_objlen(L, 4); ++i)
		{
			lua_rawgeti(L, 4, i);
			skip.insert(luax_checkstring(L, -1));
			lua_pop(L, 1);
		}
	}
	if (filtered)
	{
		lua_pushnil(L);
		while (lua_next(L, 5))
		{
			luaL_checktype(L, -2, LUA_TSTRING);
			select.emplace(luax_checkstring(L, -2), luax_checkstring(L, -1));
			lua_pop(L, 1);
		}
	}
	try
	{
		Archive old(base), changes(patch);
		merge(old, changes, output, skip, select, filtered);
		lua_pushboolean(L, 1);
		return 1;
	}
	catch (const std::exception &err)
	{
		lua_pushnil(L);
		lua_pushstring(L, err.what());
		return 2;
	}
}

int w_replaceFile(lua_State *L)
{
	const char *from = luaL_checkstring(L, 1);
	const char *to = luaL_checkstring(L, 2);
	if (!SDL_RenamePath(from, to))
	{
		lua_pushnil(L);
		lua_pushstring(L, SDL_GetError());
		return 2;
	}
	lua_pushboolean(L, 1);
	return 1;
}

} // filesystem
} // love
