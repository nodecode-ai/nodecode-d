/++
Typed exception hierarchy and error parsing helpers for the Nodecode D SDK.
+/
module nodecode.errors;

import std.algorithm.searching : canFind;
import std.conv : to;
import std.json : JSONException, JSONType, JSONValue, parseJSON;
import std.string : indexOf, replace, strip, toLower;

/// Base exception for all errors raised by the Nodecode D SDK.
class NodecodeException : Exception
{
    this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable next = null) pure @safe
    {
        super(msg, file, line, next);
    }
}

/// Raised when client configuration or inputs are invalid (for example,
/// missing API key or insecure non-loopback HTTP endpoint).
class ConfigException : NodecodeException
{
    this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable next = null) pure @safe
    {
        super(msg, file, line, next);
    }
}

/// Raised when an HTTP transport failure or timeout occurs before a valid HTTP response arrives.
class TransportException : NodecodeException
{
    this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable next = null) pure @safe
    {
        super(msg, file, line, next);
    }
}

/// Raised when the Nodecode API returns a non-2xx HTTP status code.
class ApiException : NodecodeException
{
    /// HTTP status code returned by the API.
    int statusCode;
    /// Request identifier header (`x-request-id` or `request-id`), if returned.
    string requestId;
    /// Structured error type from the JSON payload, if present.
    string errorType;
    /// Structured error code from the JSON payload, if present.
    string errorCode;
    /// Billing or top-up URL returned on HTTP 402 responses, if present.
    string refillUrl;
    /// Retry-After delay in seconds parsed from HTTP 429/503 headers, or -1 if absent.
    long retryAfterSeconds = -1;
    /// Raw response body (with any known API key redacted).
    string rawBody;

    this(
        string msg,
        int statusCode,
        string requestId = null,
        string errorType = null,
        string errorCode = null,
        string refillUrl = null,
        long retryAfterSeconds = -1,
        string rawBody = null,
        string file = __FILE__,
        size_t line = __LINE__
    ) pure @safe
    {
        this.statusCode = statusCode;
        this.requestId = requestId;
        this.errorType = errorType;
        this.errorCode = errorCode;
        this.refillUrl = refillUrl;
        this.retryAfterSeconds = retryAfterSeconds;
        this.rawBody = rawBody;
        super(msg, file, line);
    }
}

/// Raised on HTTP 401 authentication failures.
class AuthenticationException : ApiException
{
    this(
        string msg,
        int statusCode = 401,
        string requestId = null,
        string errorType = null,
        string errorCode = null,
        string rawBody = null,
        string file = __FILE__,
        size_t line = __LINE__
    ) pure @safe
    {
        super(msg, statusCode, requestId, errorType, errorCode, null, -1, rawBody, file, line);
    }
}

/// Raised on HTTP 402 insufficient credit balance responses.
class InsufficientBalanceException : ApiException
{
    this(
        string msg,
        int statusCode = 402,
        string requestId = null,
        string errorType = null,
        string errorCode = null,
        string refillUrl = null,
        string rawBody = null,
        string file = __FILE__,
        size_t line = __LINE__
    ) pure @safe
    {
        super(msg, statusCode, requestId, errorType, errorCode, refillUrl, -1, rawBody, file, line);
    }
}

/// Raised on HTTP 429 rate-limit responses.
class RateLimitException : ApiException
{
    this(
        string msg,
        int statusCode = 429,
        string requestId = null,
        string errorType = null,
        string errorCode = null,
        long retryAfterSeconds = -1,
        string rawBody = null,
        string file = __FILE__,
        size_t line = __LINE__
    ) pure @safe
    {
        super(msg, statusCode, requestId, errorType, errorCode, null, retryAfterSeconds, rawBody, file, line);
    }
}

/// Raised on HTTP 5xx server or upstream gateway errors.
class ServerException : ApiException
{
    this(
        string msg,
        int statusCode = 500,
        string requestId = null,
        string errorType = null,
        string errorCode = null,
        long retryAfterSeconds = -1,
        string rawBody = null,
        string file = __FILE__,
        size_t line = __LINE__
    ) pure @safe
    {
        super(msg, statusCode, requestId, errorType, errorCode, null, retryAfterSeconds, rawBody, file, line);
    }
}

/// Raised when a Streamable HTTP MCP JSON-RPC 2.0 call returns an error object.
class McpException : NodecodeException
{
    /// JSON-RPC numeric error code, if supplied.
    long code;
    /// Serialized JSON-RPC error `data` field, if supplied.
    string dataJson;

    this(string msg, long code = 0, string dataJson = null, string file = __FILE__, size_t line = __LINE__) pure @safe
    {
        this.code = code;
        this.dataJson = dataJson;
        super(msg, file, line);
    }
}

/// Redacts an API key (and any `sk-nc-...` token prefix) from diagnostic text.
string redactSecret(string text, string secret = null) pure @safe
{
    if (text.length == 0)
        return text;
    string result = text;
    if (secret.length >= 6)
    {
        result = result.replace(secret, "[REDACTED]");
    }
    size_t pos = 0;
    while (pos < result.length)
    {
        auto idx = result[pos .. $].indexOf("sk-nc-");
        if (idx < 0)
            break;
        size_t start = pos + cast(size_t) idx;
        size_t end = start + 6;
        while (end < result.length)
        {
            char c = result[end];
            bool isTok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                         (c >= '0' && c <= '9') || c == '_' || c == '-';
            if (!isTok)
                break;
            end++;
        }
        result = result[0 .. start] ~ "[REDACTED]" ~ result[end .. $];
        pos = start + 10;
    }
    return result;
}

/// Parses a Retry-After header value (delta seconds) into a bounded non-negative integer, or -1.
long parseRetryAfterSeconds(string headerVal) pure @safe
{
    auto trimmed = headerVal.strip();
    if (trimmed.length == 0)
        return -1;
    foreach (ch; trimmed)
    {
        if (ch < '0' || ch > '9')
            return -1;
    }
    try
    {
        return trimmed.to!long;
    }
    catch (Exception)
    {
        return -1;
    }
}

/// Builds the appropriate typed `ApiException` subclass from an HTTP status, headers, and body.
ApiException buildApiException(
    int statusCode,
    string rawBody,
    const(string[string]) headers,
    string secret = null
) @safe
{
    string safeBody = redactSecret(rawBody, secret);
    string requestId;
    if (auto p = "x-request-id" in headers)
        requestId = *p;
    else if (auto p = "request-id" in headers)
        requestId = *p;

    long retryAfter = -1;
    if (auto p = "retry-after" in headers)
        retryAfter = parseRetryAfterSeconds(*p);

    string message;
    string errorType;
    string errorCode;
    string refillUrl;

    try
    {
        if (safeBody.strip().length > 0 && safeBody.strip()[0] == '{')
        {
            auto parsed = parseJSON(safeBody);
            if (parsed.type == JSONType.object)
            {
                if (auto errVal = "error" in parsed)
                {
                    if (errVal.type == JSONType.object)
                    {
                        if (auto v = "message" in *errVal)
                            if (v.type == JSONType.string) message = v.str;
                        if (auto v = "type" in *errVal)
                            if (v.type == JSONType.string) errorType = v.str;
                        if (auto v = "code" in *errVal)
                        {
                            if (v.type == JSONType.string) errorCode = v.str;
                            else if (v.type == JSONType.integer) errorCode = v.integer.to!string;
                        }
                        if (auto v = "refill_url" in *errVal)
                        {
                            if (v.type == JSONType.string) refillUrl = v.str;
                        }
                        else if (auto v2 = "topup_url" in *errVal)
                        {
                            if (v2.type == JSONType.string) refillUrl = v2.str;
                        }
                    }
                    else if (errVal.type == JSONType.string)
                    {
                        message = errVal.str;
                    }
                }
                if (message.length == 0)
                {
                    if (auto v = "message" in parsed)
                        if (v.type == JSONType.string) message = v.str;
                }
                if (refillUrl.length == 0)
                {
                    if (auto v = "refill_url" in parsed)
                    {
                        if (v.type == JSONType.string) refillUrl = v.str;
                    }
                    else if (auto v2 = "topup_url" in parsed)
                    {
                        if (v2.type == JSONType.string) refillUrl = v2.str;
                    }
                    else if (auto v3 = "refill" in parsed)
                    {
                        if (v3.type == JSONType.object)
                        {
                            if (auto u = "url" in *v3)
                            {
                                if (u.type == JSONType.string) refillUrl = u.str;
                            }
                        }
                    }
                }
            }
        }
    }
    catch (JSONException)
    {
        // Fall back to raw text snippet below.
    }

    if (message.length == 0)
    {
        auto compact = safeBody.strip();
        if (compact.length > 240)
            compact = compact[0 .. 240] ~ "...";
        message = compact.length > 0
            ? "HTTP " ~ statusCode.to!string ~ ": " ~ compact
            : "HTTP " ~ statusCode.to!string ~ " error";
    }
    message = redactSecret(message, secret);

    if (statusCode == 401)
        return new AuthenticationException(message, statusCode, requestId, errorType, errorCode, safeBody);
    if (statusCode == 402)
        return new InsufficientBalanceException(message, statusCode, requestId, errorType, errorCode, refillUrl, safeBody);
    if (statusCode == 429)
        return new RateLimitException(message, statusCode, requestId, errorType, errorCode, retryAfter, safeBody);
    if (statusCode >= 500 && statusCode <= 599)
        return new ServerException(message, statusCode, requestId, errorType, errorCode, retryAfter, safeBody);
    return new ApiException(message, statusCode, requestId, errorType, errorCode, refillUrl, retryAfter, safeBody);
}
