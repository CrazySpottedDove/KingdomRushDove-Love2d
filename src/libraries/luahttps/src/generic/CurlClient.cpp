#include "CurlClient.h"

#ifdef HTTPS_BACKEND_CURL

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <stdexcept>
#include <cstring>

static std::atomic<bool> curl_client_alive(true);

struct ThreadCurlHandle
{
	CURL *handle = nullptr;
	decltype(&curl_easy_cleanup) cleanup = nullptr;

	~ThreadCurlHandle()
	{
		// If the global Curl shutdown already ran, the loader may have been
		// unloaded; skip cleanup in that case. Otherwise release the handle and
		// its connection cache when the worker thread exits.
		if (handle && cleanup && curl_client_alive.load())
			cleanup(handle);
	}
};

typedef struct StringReader
{
	const std::string *str;
	size_t pos;
	std::function<void(uint64_t, uint64_t)> progress;
} StringReader;

struct ResponseWriter
{
	HTTPSClient::Reply &reply;
	std::function<void(uint64_t, uint64_t)> progress;
	uint64_t total;
};

CurlClient::Curl::Curl()
: handle(nullptr)
, loaded(false)
, global_cleanup(nullptr)
, easy_init(nullptr)
, easy_cleanup(nullptr)
, easy_reset(nullptr)
, easy_setopt(nullptr)
, easy_perform(nullptr)
, easy_getinfo(nullptr)
, easy_strerror(nullptr)
, slist_append(nullptr)
, slist_free_all(nullptr)
{
	using namespace LibraryLoader;

#ifdef _WIN32
	handle = OpenLibrary("libcurl.dll");
#else
	handle = OpenLibrary("libcurl.so.4");
#endif
	if (!handle)
		return;

	// Load symbols
	decltype(&curl_global_init) global_init = nullptr;
	if (!LoadSymbol(global_init, handle, "curl_global_init"))
		return;
	if (!LoadSymbol(global_cleanup, handle, "curl_global_cleanup"))
		return;
	if (!LoadSymbol(easy_init, handle, "curl_easy_init"))
		return;
	if (!LoadSymbol(easy_cleanup, handle, "curl_easy_cleanup"))
		return;
	if (!LoadSymbol(easy_reset, handle, "curl_easy_reset"))
		return;
	if (!LoadSymbol(easy_setopt, handle, "curl_easy_setopt"))
		return;
	if (!LoadSymbol(easy_perform, handle, "curl_easy_perform"))
		return;
	if (!LoadSymbol(easy_getinfo, handle, "curl_easy_getinfo"))
		return;
	if (!LoadSymbol(easy_strerror, handle, "curl_easy_strerror"))
		return;
	if (!LoadSymbol(slist_append, handle, "curl_slist_append"))
		return;
	if (!LoadSymbol(slist_free_all, handle, "curl_slist_free_all"))
		return;

	global_init(CURL_GLOBAL_DEFAULT);
	loaded = true;
}

CurlClient::Curl::~Curl()
{
	curl_client_alive = false;

	if (loaded)
		global_cleanup();

	// Do not CloseLibrary here: per-thread easy handles are released when their
	// worker threads exit, which may be after this destructor runs. Leaving the
	// library mapped avoids calling into an unloaded libcurl during shutdown.
}

static size_t stringReader(char *ptr, size_t size, size_t nmemb, StringReader *reader)
{
	const char *data = reader->str->data();
	size_t len = reader->str->length();
	size_t count = std::min(len - reader->pos, size * nmemb);
	std::memcpy(ptr, data + reader->pos, count);
	reader->pos += count;
	if (reader->progress && count)
		reader->progress(reader->pos, len);
	return count;
}

static size_t bodyWriter(char *ptr, size_t size, size_t nmemb, ResponseWriter *writer)
{
	size_t count = size * nmemb;
	auto &body = writer->reply.body;
	if (body.empty())
	{
		body.reserve(std::min<uint64_t>(writer->reply.contentLength(), 16 * 1024 * 1024));
		writer->total = writer->reply.progressTotal();
	}
	body.append(ptr, count);
	if (writer->progress)
		writer->progress(body.size(), writer->total);
	return count;
}

static size_t headerWriter(char *ptr, size_t size, size_t nmemb, HTTPSClient::Reply *reply)
{
	size_t count = size * nmemb;
	std::string line(ptr, count);
	if (line.compare(0, 5, "HTTP/") == 0)
	{
		reply->headers.clear();
		reply->body.clear();
		return count;
	}
	size_t split = line.find(':');
	if (split != std::string::npos)
	{
		size_t end = line.find_first_of("\r\n", split + 1);
		reply->headers[line.substr(0, split)] = line.substr(split + 1, end - split - 1);
	}
	return count;
}

static int checkCancellation(void *data, curl_off_t, curl_off_t, curl_off_t, curl_off_t)
{
	return static_cast<const HTTPSClient::Request *>(data)->cancelled() ? 1 : 0;
}

bool CurlClient::valid() const
{
	return curl.loaded;
}

HTTPSClient::Reply CurlClient::request(const HTTPSClient::Request &req)
{
	Reply reply;
	reply.responseCode = 0;

	// Keep one libcurl easy handle per OS thread. curl_easy_reset() clears
	// request options but keeps libcurl's live connection cache, so repeated
	// requests to the same host reuse the existing TCP/TLS connection instead
	// of doing a fresh handshake every time.
	//
	// The handle is released when the worker thread exits (see ThreadCurlHandle).
	static thread_local ThreadCurlHandle tls;
	if (!tls.handle)
	{
		tls.handle = curl.easy_init();
		if (!tls.handle)
			throw std::runtime_error("Could not create curl request");
		tls.cleanup = curl.easy_cleanup;
	}
	else
	{
		curl.easy_reset(tls.handle);
	}
	CURL *handle = tls.handle;

	curl.easy_setopt(handle, CURLOPT_URL, req.url.c_str());
	curl.easy_setopt(handle, CURLOPT_CONNECTTIMEOUT, 15L);
	curl.easy_setopt(handle, CURLOPT_TCP_NODELAY, 1L);
#if LIBCURL_VERSION_NUM >= 0x071900
	curl.easy_setopt(handle, CURLOPT_TCP_KEEPALIVE, 1L);
#endif
	curl.easy_setopt(handle, CURLOPT_NOSIGNAL, 1L);
	if (req.timeoutMs)
		curl.easy_setopt(handle, CURLOPT_TIMEOUT_MS, req.timeoutMs);
	if (req.cancelled)
	{
		curl.easy_setopt(handle, CURLOPT_NOPROGRESS, 0L);
		curl.easy_setopt(handle, CURLOPT_XFERINFOFUNCTION, checkCancellation);
		curl.easy_setopt(handle, CURLOPT_XFERINFODATA, &req);
	}
	curl.easy_setopt(handle, CURLOPT_FOLLOWLOCATION, 1L);
	curl.easy_setopt(handle, CURLOPT_CUSTOMREQUEST, req.method.c_str());

	StringReader reader {};

	if (req.postdata.size() > 0 && (req.method != "GET" && req.method != "HEAD"))
	{
		reader.str = &req.postdata;
		reader.pos = 0;
		reader.progress = req.progress;
		curl.easy_setopt(handle, CURLOPT_UPLOAD, 1L);
		curl.easy_setopt(handle, CURLOPT_READFUNCTION, stringReader);
		curl.easy_setopt(handle, CURLOPT_READDATA, &reader);
		curl.easy_setopt(handle, CURLOPT_INFILESIZE_LARGE, (curl_off_t) req.postdata.length());
	}

	if (req.method == "HEAD")
		curl.easy_setopt(handle, CURLOPT_NOBODY, 1L);

	curl_slist *sendHeaders = nullptr;
	for (const auto &header : req.headers)
	{
		std::string line = header.first + ": " + header.second;
		sendHeaders = curl.slist_append(sendHeaders, line.c_str());
	}

	if (sendHeaders)
		curl.easy_setopt(handle, CURLOPT_HTTPHEADER, sendHeaders);

	ResponseWriter writer {reply, req.postdata.empty() ? req.progress : nullptr, 0};
	curl.easy_setopt(handle, CURLOPT_WRITEFUNCTION, bodyWriter);
	curl.easy_setopt(handle, CURLOPT_WRITEDATA, &writer);
	curl.easy_setopt(handle, CURLOPT_HEADERFUNCTION, headerWriter);
	curl.easy_setopt(handle, CURLOPT_HEADERDATA, &reply);

	const CURLcode result = curl.easy_perform(handle);

	if (sendHeaders)
		curl.slist_free_all(sendHeaders);

	if (result != CURLE_OK)
	{
		reply.headers.clear();
		reply.body = "libcurl error " + std::to_string(result) + ": " + curl.easy_strerror(result);
	}
	else
	{
		long responseCode = 0;
		curl.easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &responseCode);
		reply.responseCode = (int) responseCode;
	}

	return reply;
}

CurlClient::Curl CurlClient::curl;

#endif // HTTPS_BACKEND_CURL
