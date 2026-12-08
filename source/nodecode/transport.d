/++
Phobos `std.net.curl` HTTPS transport with strict security defaults:
- Enforces HTTPS on all non-loopback hosts unless explicitly opted out.
- Disables automatic HTTP redirects (`followlocation = 0`) so credentials
  are never forwarded across hosts.
- Performs zero prompt or response logging.
+/
module nodecode.transport;

import core.time : dur;
import std.algorithm.searching : startsWith;
import std.array : appender;
import std.conv : to;
import std.net.curl : CurlOption, HTTP, ThrowOnError;
import std.string : indexOf, strip, toLower;

import nodecode.errors : ConfigException, TransportException, redactSecret;

/// Raw HTTP response returned by `performHttpRequest`.
struct HttpResponse
{
    /// HTTP status code (for example, 200, 401, 402, 429).
    int statusCode;
    /// Response headers normalized to lowercase keys.
    string[string] headers;
    /// Raw UTF-8 response body (empty when consumed via streaming callback).
    string bodyText;
}

/// Validates that a base URL uses HTTPS unless targeting loopback or explicitly allowed.
void validateEndpointUrl(string url, bool allowInsecureHttp = false) pure @safe
{
    auto trimmed = url.strip();
    if (trimmed.length == 0)
        throw new ConfigException("Endpoint URL must not be empty.");

    auto lower = trimmed.toLower();
    if (lower.startsWith("https://"))
        return;

    if (!lower.startsWith("http://"))
        throw new ConfigException("Endpoint URL must start with https:// or http:// (loopback only).");

    if (allowInsecureHttp)
        return;

    string rest = lower["http://".length .. $];
    size_t hostEnd = rest.length;
    foreach (i, char c; rest)
    {
        if (c == '/' || c == '?' || c == '#')
        {
            hostEnd = i;
            break;
        }
    }
    string authority = rest[0 .. hostEnd];
    if (authority.indexOf('@') >= 0)
        throw new ConfigException("Plain HTTP endpoint URLs are restricted to loopback hosts.");

    string host = authority;
    if (host.startsWith("["))
    {
        auto closeBracket = host.indexOf(']');
        if (closeBracket > 0)
            host = host[0 .. cast(size_t) closeBracket + 1];
    }
    else
    {
        auto colon = host.indexOf(':');
        if (colon >= 0)
            host = host[0 .. cast(size_t) colon];
    }

    bool isLoopback = (host == "127.0.0.1" || host == "localhost" || host == "[::1]");
    if (!isLoopback)
        throw new ConfigException("Insecure http:// is only allowed for loopback hosts (127.0.0.1, localhost, [::1]); use https://.");
}

/// Executes an HTTP GET or POST request via Phobos `std.net.curl`.
HttpResponse performHttpRequest(
    string method,
    string url,
    const(string[string]) requestHeaders,
    string requestBody = null,
    long connectTimeoutMs = 15_000,
    long operationTimeoutMs = 300_000,
    bool allowInsecureHttp = false,
    string secretForRedaction = null,
    scope void delegate(const(char)[]) onDataChunk = null
)
{
    validateEndpointUrl(url, allowInsecureHttp);

    HttpResponse resp;
    auto bodyBuf = appender!string();

    try
    {
        auto http = HTTP(url);
        http.connectTimeout = dur!"msecs"(connectTimeoutMs > 0 ? connectTimeoutMs : 15_000);
        http.operationTimeout = dur!"msecs"(operationTimeoutMs > 0 ? operationTimeoutMs : 300_000);

        // Refuse HTTP redirects so Authorization / x-api-key headers never leak.
        http.handle.set(CurlOption.followlocation, 0);

        string contentType = "application/json";
        foreach (k, v; requestHeaders)
        {
            if (k.toLower() == "content-type")
                contentType = v;
            http.addRequestHeader(k, v);
        }

        auto upperMethod = method.toLower();
        if (upperMethod == "post")
        {
            http.method = HTTP.Method.post;
            http.setPostData(requestBody, contentType);
        }
        else if (upperMethod == "get")
        {
            http.method = HTTP.Method.get;
        }
        else
        {
            throw new ConfigException("Unsupported HTTP method: " ~ method);
        }

        http.onReceiveStatusLine = (HTTP.StatusLine sl) {
            resp.statusCode = sl.code;
        };

        http.onReceiveHeader = (in char[] key, in char[] value) {
            resp.headers[key.toLower().idup] = value.strip().idup;
        };

        http.onReceive = (ubyte[] data) {
            auto text = cast(const(char)[]) data;
            if (onDataChunk !is null && resp.statusCode >= 200 && resp.statusCode < 300)
            {
                onDataChunk(text);
            }
            else
            {
                bodyBuf.put(text);
            }
            return data.length;
        };

        auto curlStatus = http.perform(ThrowOnError.no);
        if (curlStatus != 0)
        {
            throw new TransportException(
                redactSecret("HTTP transport error (libcurl code " ~ curlStatus.to!string ~ ") for " ~ url, secretForRedaction)
            );
        }
    }
    catch (ConfigException e)
    {
        throw e;
    }
    catch (TransportException e)
    {
        throw e;
    }
    catch (Exception e)
    {
        throw new TransportException(redactSecret("HTTP request failed: " ~ e.msg, secretForRedaction));
    }

    resp.bodyText = bodyBuf.data;
    return resp;
}
