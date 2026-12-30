package org.love2d.luahttps;

import android.text.TextUtils;
import android.util.Log;

import androidx.annotation.Keep;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.MalformedURLException;
import java.net.ProtocolException;
import java.net.URL;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

@Keep
class LuaHTTPS {
    static private String TAG = "LuaHTTPS";

    private String urlString;
    private String method;
    private byte[] postData;
    private byte[] response;
    private int responseCode;
    private HashMap<String, String> headers;
    private long progressCallback;
    private long cancelCallback;
    private int timeoutMs;

    @Keep
    private static native boolean nativeCancelled(long callback);

    @Keep
    public void setLimits(int timeoutMs, long cancelCallback) {
        this.timeoutMs = timeoutMs;
        this.cancelCallback = cancelCallback;
    }

    private void checkCancelled() throws IOException {
        if (cancelCallback != 0 && nativeCancelled(cancelCallback)) {
            throw new IOException("Request cancelled");
        }
    }

    @Keep
    private static native void nativeProgress(long callback, long received, long total);

    public LuaHTTPS() {
        headers = new HashMap<String, String>();
        reset();
    }

    public void reset() {
        urlString = null;
        method = "GET";
        postData = null;
        response = null;
        responseCode = 0;
        progressCallback = 0;
        cancelCallback = 0;
        timeoutMs = 0;
        headers.clear();
    }

    @Keep
    public void setUrl(String url) {
        urlString = url;
    }

    @Keep
    public void setPostData(byte[] postData) {
        this.postData = postData;
    }

    @Keep
    public void setMethod(String method) {
        this.method = method.toUpperCase();
    }

    @Keep
    public void addHeader(String key, String value) {
        headers.put(key, value);
    }

    @Keep
    public void setProgressCallback(long callback) {
        progressCallback = callback;
    }

    @Keep
    public String[] getInterleavedHeaders() {
        ArrayList<String> resultInterleaved = new ArrayList<String>();

        for (Map.Entry<String, String> header: headers.entrySet()) {
            String key = header.getKey();
            String value = header.getValue();

            if (key != null && value != null) {
                resultInterleaved.add(key);
                resultInterleaved.add(value);
            }
        }

        String[] result = new String[resultInterleaved.size()];
        resultInterleaved.toArray(result);
        return result;
    }

    @Keep
    public int getResponseCode() {
        return responseCode;
    }

    @Keep
    public byte[] getResponse() {
        return response;
    }

    @Keep
    public boolean request() {
        if (urlString == null) {
            return false;
        }

        URL url;
        try {
            url = new URL(urlString);

            if (!url.getProtocol().equals("http") && !url.getProtocol().equals("https")) {
                return false;
            }
        } catch (MalformedURLException e) {
            Log.e(TAG, "Error", e);
            return false;
        }

        HttpURLConnection connection;
        try {
            connection = (HttpURLConnection) url.openConnection();
            connection.setConnectTimeout(timeoutMs);
            connection.setReadTimeout(timeoutMs);
        } catch (IOException e) {
            Log.e(TAG, "Error", e);
            return false;
        }

        // Set request method
        try {
            connection.setRequestMethod(method);
        } catch (ProtocolException e) {
            Log.e(TAG, "Error", e);
            return false;
        }

        // Set header
        for (Map.Entry<String, String> headerData: headers.entrySet()) {
            connection.setRequestProperty(headerData.getKey(), headerData.getValue());
        }

        // Set post data
        boolean uploading = postData != null && canSendData();
        if (uploading) {
            connection.setDoOutput(true);

            try (OutputStream out = connection.getOutputStream()) {
                int offset = 0;
                while (offset < postData.length) {
                    checkCancelled();
                    int length = Math.min(65536, postData.length - offset);
                    out.write(postData, offset, length);
                    offset += length;
                    if (progressCallback != 0) {
                        nativeProgress(progressCallback, offset, postData.length);
                    }
                }
            } catch (Exception e) {
                Log.e(TAG, "Error", e);
                connection.disconnect();
                return false;
            }
        }

        // Request
        try {
            InputStream in;

            // Set response code
            responseCode = connection.getResponseCode();
            if (responseCode >= 400) {
                in = connection.getErrorStream();
            } else {
                in = connection.getInputStream();
            }

            // Read response
            checkCancelled();
            long received = 0;
            long total = 0;
            try {
                total = Long.parseLong(connection.getHeaderField("Content-Length"));
            } catch (Exception ignored) {
                total = 0;
            }
            long length = total;
            String contentRange = connection.getHeaderField("Content-Range");
            if (contentRange != null) {
                int slash = contentRange.lastIndexOf('/');
                if (slash >= 0) {
                    try {
                        total = Long.parseLong(contentRange.substring(slash + 1).trim());
                    } catch (Exception ignored) {
                        total = 0;
                    }
                }
            }

            if (in != null) {
                try (InputStream stream = in) {
                    boolean fixed = length > 0 && !method.equals("HEAD") && responseCode != 304
                            && responseCode != 204 && connection.getHeaderField("Transfer-Encoding") == null;
                    byte[] bytes = fixed && length <= 16 * 1024 * 1024 ? new byte[(int) length] : null;
                    ByteArrayOutputStream buffer = bytes == null ? new ByteArrayOutputStream() : null;
                    byte[] temp = bytes == null ? new byte[65536] : bytes;
                    while (true) {
                        int offset = bytes == null ? 0 : (int) received;
                        if (offset == temp.length) {
                            break;
                        }
                        int count = stream.read(temp, offset, Math.min(65536, temp.length - offset));
                        if (count < 0) {
                            break;
                        }
                        checkCancelled();
                        if (buffer != null) {
                            buffer.write(temp, 0, count);
                        }
                        received += count;
                        if (!uploading && progressCallback != 0) {
                            nativeProgress(progressCallback, received, total);
                        }
                    }
                    if (fixed && received != length) {
                        throw new IOException("Incomplete response");
                    }
                    this.response = bytes == null ? buffer.toByteArray() : bytes;
                }
            }

            // Read headers
            headers.clear();
            for (Map.Entry<String, List<String>> header: connection.getHeaderFields().entrySet()) {
                headers.put(header.getKey(), TextUtils.join(", ", header.getValue()));
            }
        } catch (Exception e) {
            Log.e(TAG, "Error", e);
            connection.disconnect();
            return false;
        }

        // Do not call disconnect() here: after the response body has been fully
        // consumed and the stream closed, keeping the connection allows the JVM
        // connection pool to reuse the same TCP/TLS connection for the next
        // request.
        return true;
    }

    private boolean canSendData() {
        return !method.equals("GET") && !method.equals("HEAD");
    }
}
