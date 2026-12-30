#include "WinINetClient.h"

#ifdef HTTPS_BACKEND_WININET

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <stdexcept>
#include <vector>

#include <windows.h>
#include <wininet.h>

#include "../common/HTTPRequest.h"

class LazyHInternetLoader final
{
public:
	LazyHInternetLoader(): hInternet(nullptr) { }
	~LazyHInternetLoader()
	{
		if (hInternet)
			InternetCloseHandle(hInternet);
	}

	HINTERNET getInstance()
	{
		if (!hInternet)
		{
			hInternet = InternetOpenA("", INTERNET_OPEN_TYPE_PRECONFIG, nullptr, nullptr, 0);
			if (hInternet)
			{
				// Try to enable HTTP2
				DWORD httpProtocol = HTTP_PROTOCOL_FLAG_HTTP2;
				InternetSetOptionA(hInternet, INTERNET_OPTION_ENABLE_HTTP_PROTOCOL, &httpProtocol, sizeof(DWORD));
				SetLastError(0); // If it errors, ignore.
			}
		}

		return hInternet;
	}

private:
	HINTERNET hInternet;
};

static thread_local LazyHInternetLoader hInternetCache;

static std::string wininetFailure(const char *call, DWORD error)
{
	return std::string(call) + " failed (WinINet error " + std::to_string(error) + ")";
}

bool WinINetClient::valid() const
{
	// Allow disablement of WinINet backend.
	const char *disabler = getenv("LUAHTTPS_DISABLE_WININET");
	if (disabler && strcmp(disabler, "1") == 0)
		return false;

	return hInternetCache.getInstance() != nullptr;
}

HTTPSClient::Reply WinINetClient::request(const HTTPSClient::Request &req)
{
	Reply reply;
	reply.responseCode = 0;

	// Parse URL
	auto parsedUrl = HTTPRequest::parseUrl(req.url);

	// Default flags
	DWORD inetFlags =
		INTERNET_FLAG_NO_AUTH |
		INTERNET_FLAG_NO_CACHE_WRITE |
		INTERNET_FLAG_NO_COOKIES |
		INTERNET_FLAG_NO_UI;

	if (parsedUrl.schema == "https")
		inetFlags |= INTERNET_FLAG_SECURE;
	else if (parsedUrl.schema != "http")
	{
		reply.body = "WinINet could not use the URL scheme";
		return reply;
	}

	// Keep-Alive
	auto connectHeader = req.headers.find("Connection");
	auto headerEnd = req.headers.end();
	if ((connectHeader != headerEnd && connectHeader->second != "close") || connectHeader == headerEnd)
		inetFlags |= INTERNET_FLAG_KEEP_CONNECTION;

	// Open internet
	HINTERNET hInternet = hInternetCache.getInstance();
	if (hInternet == nullptr)
	{
		reply.body = wininetFailure("InternetOpenA", GetLastError());
		return reply;
	}

	// Connect
	HINTERNET hConnect = InternetConnectA(
		hInternet,
		parsedUrl.hostname.c_str(),
		parsedUrl.port,
		nullptr, nullptr,
		INTERNET_SERVICE_HTTP,
		INTERNET_FLAG_EXISTING_CONNECT,
		(DWORD_PTR) this
	);
	if (!hConnect)
	{
		reply.body = wininetFailure("InternetConnectA", GetLastError());
		return reply;
	}

	std::string httpMethod = req.method;
	std::transform(
		httpMethod.begin(),
		httpMethod.end(),
		httpMethod.begin(),
		[](char c) {return (char)toupper((unsigned char) c); }
	);

	// Open HTTP request
	HINTERNET hHTTP = HttpOpenRequestA(
		hConnect,
		httpMethod.c_str(),
		parsedUrl.query.c_str(),
		nullptr,
		nullptr,
		nullptr,
		inetFlags,
		(DWORD_PTR) this
	);
	if (!hHTTP)
	{
		reply.body = wininetFailure("HttpOpenRequestA", GetLastError());
		InternetCloseHandle(hConnect);
		return reply;
	}

	if (req.timeoutMs)
	{
		DWORD timeout = (DWORD) req.timeoutMs;
		InternetSetOptionA(hHTTP, INTERNET_OPTION_CONNECT_TIMEOUT, &timeout, sizeof(timeout));
		InternetSetOptionA(hHTTP, INTERNET_OPTION_SEND_TIMEOUT, &timeout, sizeof(timeout));
		InternetSetOptionA(hHTTP, INTERNET_OPTION_RECEIVE_TIMEOUT, &timeout, sizeof(timeout));
	}

	// Send additional headers
	HttpAddRequestHeadersA(hHTTP, "User-Agent:", 0, HTTP_ADDREQ_FLAG_REPLACE);
	for (const auto &header: req.headers)
	{
		std::string headerString = header.first + ": " + header.second + "\r\n";
		HttpAddRequestHeadersA(hHTTP, headerString.c_str(), headerString.length(), HTTP_ADDREQ_FLAG_ADD | HTTP_ADDREQ_FLAG_REPLACE);
	}

	// POST data
	const char *postData = nullptr;
	if (req.postdata.length() > 0 && (httpMethod != "GET" && httpMethod != "HEAD"))
	{
		char temp[48];
		int len = sprintf(temp, "Content-Length: %u\r\n", (unsigned int) req.postdata.length());
		postData = req.postdata.c_str();

		HttpAddRequestHeadersA(hHTTP, temp, len, HTTP_ADDREQ_FLAG_ADD | HTTP_ADDREQ_FLAG_REPLACE);
	}

	// Send away!
	BOOL result = FALSE;
	const char *sendCall = "HttpSendRequestA";
	if (postData)
	{
		INTERNET_BUFFERSA buffers = {};
		buffers.dwStructSize = sizeof(buffers);
		buffers.dwBufferTotal = (DWORD) req.postdata.length();
		sendCall = "HttpSendRequestExA";
		result = HttpSendRequestExA(hHTTP, &buffers, nullptr, HSR_INITIATE, 0);
		if (result)
		{
			DWORD offset = 0;
			while (offset < req.postdata.length())
			{
				if (req.cancelled && req.cancelled())
				{
					result = FALSE;
					SetLastError(ERROR_CANCELLED);
					break;
				}
				DWORD written = 0;
				DWORD count = (DWORD) std::min<size_t>(65536, req.postdata.length() - offset);
				sendCall = "InternetWriteFile";
				result = InternetWriteFile(hHTTP, req.postdata.data() + offset, count, &written);
				if (!result)
					break;
				if (written == 0)
				{
					result = FALSE;
					SetLastError(ERROR_WRITE_FAULT);
					break;
				}
				offset += written;
				if (req.progress)
					req.progress(offset, req.postdata.length());
			}
			if (result)
			{
				sendCall = "HttpEndRequestA";
				result = HttpEndRequestA(hHTTP, nullptr, 0, 0);
			}
		}
	}
	else
		result = HttpSendRequestA(hHTTP, nullptr, 0, nullptr, 0);
	if (!result)
	{
		reply.body = wininetFailure(sendCall, GetLastError());
		InternetCloseHandle(hHTTP);
		InternetCloseHandle(hConnect);
		return reply;
	}

	DWORD bufferLength = sizeof(DWORD);
	DWORD headerCounter = 0;

	// Status code
	DWORD statusCode = 0;
	if (!HttpQueryInfoA(hHTTP, HTTP_QUERY_STATUS_CODE | HTTP_QUERY_FLAG_NUMBER, &statusCode, &bufferLength, &headerCounter))
	{
		reply.body = wininetFailure("HttpQueryInfoA (status)", GetLastError());
		InternetCloseHandle(hHTTP);
		InternetCloseHandle(hConnect);
		return reply;
	}

	// Query headers
	std::vector<char> responseHeaders;
	bufferLength = 0;
	HttpQueryInfoA(hHTTP, HTTP_QUERY_RAW_HEADERS, responseHeaders.data(), &bufferLength, &headerCounter);
	const DWORD headerError = GetLastError();
	if (headerError != ERROR_INSUFFICIENT_BUFFER)
	{
		reply.body = wininetFailure("HttpQueryInfoA (header size)", headerError);
		InternetCloseHandle(hHTTP);
		InternetCloseHandle(hConnect);
		return reply;
	}

	responseHeaders.resize(bufferLength);
	if (!HttpQueryInfoA(hHTTP, HTTP_QUERY_RAW_HEADERS, responseHeaders.data(), &bufferLength, &headerCounter))
	{
		reply.body = wininetFailure("HttpQueryInfoA (headers)", GetLastError());
		InternetCloseHandle(hHTTP);
		InternetCloseHandle(hConnect);
		return reply;
	}

	for (const char *headerData = responseHeaders.data(); *headerData; headerData += strlen(headerData) + 1)
	{
		const char *value = strchr(headerData, ':');
		if (value)
		{
			ptrdiff_t keyLen = (ptrdiff_t) (value - headerData);
			++value;
			while (*value == ' ' || *value == '\t')
				++value;
			reply.headers[std::string(headerData, keyLen)] = value;
		}
	}
	const uint64_t length = reply.contentLength();
	const uint64_t total = reply.progressTotal();
	const bool hasBody = httpMethod != "HEAD" && statusCode != 204 && statusCode != 304;
	if (hasBody)
		reply.body.reserve(std::min<uint64_t>(length, 16 * 1024 * 1024));

	DWORD readError = ERROR_SUCCESS;
	char buffer[65536];
	while (hasBody)
	{
		if (req.cancelled && req.cancelled())
		{
			readError = ERROR_CANCELLED;
			break;
		}
		DWORD count = 0;
		if (!InternetReadFile(hHTTP, buffer, sizeof(buffer), &count))
		{
			readError = GetLastError();
			break;
		}
		if (count == 0)
		{
			if (length && reply.body.size() != length && !reply.headers.count("Transfer-Encoding"))
			{
				readError = ERROR_HANDLE_EOF;
			}
			break;
		}
		reply.body.append(buffer, count);
		if (req.progress && req.postdata.empty())
			req.progress(reply.body.size(), total);
	}

	InternetCloseHandle(hHTTP);
	InternetCloseHandle(hConnect);

	if (readError != ERROR_SUCCESS)
	{
		reply.headers.clear();
		reply.body = "InternetReadFile failed (WinINet error " + std::to_string(readError)
			+ ", HTTP " + std::to_string(statusCode) + ", " + std::to_string(reply.body.size()) + " bytes read)";
	}
	else
	{
		reply.responseCode = statusCode;
	}
	return reply;
}

#endif // HTTPS_BACKEND_WININET
