/++
Stateful Streamable HTTP Model Context Protocol (MCP) JSON-RPC 2.0 client.

Connects to `https://nodecode.ai/mcp` (or any Streamable HTTP MCP endpoint),
tracks the `Mcp-Session-Id` header across calls, and decodes both
`application/json` and `text/event-stream` responses.
+/
module nodecode.mcp;

import std.algorithm.searching : canFind;
import std.json : JSONException, JSONType, JSONValue, parseJSON;
import std.string : strip, toLower;

import nodecode : DEFAULT_MCP_PROTOCOL_VERSION, DEFAULT_MCP_URL, NODECODE_SDK_VERSION;
import nodecode.errors : McpException, buildApiException, redactSecret;
import nodecode.sse : parseSseEvents;
import nodecode.transport : performHttpRequest, validateEndpointUrl;

/// Stateful Streamable HTTP JSON-RPC 2.0 MCP client.
class McpClient
{
    private string _endpoint;
    private string _apiKey;
    private string _sessionId;
    private long _connectTimeoutMs;
    private long _operationTimeoutMs;
    private string _userAgent;
    private bool _allowInsecureHttp;
    private long _nextId = 0;

    /// Constructs a new Streamable HTTP MCP client.
    this(
        string endpoint = DEFAULT_MCP_URL,
        string apiKey = null,
        long connectTimeoutMs = 15_000,
        long operationTimeoutMs = 60_000,
        string userAgent = "nodecode-d/" ~ NODECODE_SDK_VERSION,
        bool allowInsecureHttp = false
    )
    {
        _endpoint = endpoint.strip();
        _apiKey = apiKey;
        _connectTimeoutMs = connectTimeoutMs;
        _operationTimeoutMs = operationTimeoutMs;
        _userAgent = userAgent.length > 0 ? userAgent : ("nodecode-d/" ~ NODECODE_SDK_VERSION);
        _allowInsecureHttp = allowInsecureHttp;
        validateEndpointUrl(_endpoint, _allowInsecureHttp);
    }

    /// Configured MCP endpoint URL.
    @property string endpoint() const pure @safe nothrow { return _endpoint; }

    /// Active `Mcp-Session-Id` assigned by the server, if any.
    @property string sessionId() const pure @safe nothrow { return _sessionId; }

    /// Performs the MCP `initialize` handshake.
    JSONValue initializeSession(
        string clientName = "nodecode-d",
        string clientVersion = NODECODE_SDK_VERSION,
        string protocolVersion = DEFAULT_MCP_PROTOCOL_VERSION
    )
    {
        JSONValue clientInfo = JSONValue(string[string].init);
        clientInfo["name"] = clientName;
        clientInfo["version"] = clientVersion;

        JSONValue params = JSONValue(string[string].init);
        params["protocolVersion"] = protocolVersion;
        params["capabilities"] = JSONValue(string[string].init);
        params["clientInfo"] = clientInfo;

        return rpc("initialize", params);
    }

    /// Lists available MCP tools (`tools/list`).
    JSONValue listTools()
    {
        return rpc("tools/list", JSONValue(string[string].init));
    }

    /// Invokes a named MCP tool (`tools/call`).
    JSONValue callTool(string name, JSONValue arguments = JSONValue.init)
    {
        JSONValue params = JSONValue(string[string].init);
        params["name"] = name;
        params["arguments"] = (arguments.type == JSONType.object)
            ? arguments
            : JSONValue(string[string].init);
        return rpc("tools/call", params);
    }

    /// Lists readable MCP resources (`resources/list`).
    JSONValue listResources()
    {
        return rpc("resources/list", JSONValue(string[string].init));
    }

    /// Reads an MCP resource by URI (`resources/read`).
    JSONValue readResource(string uri)
    {
        JSONValue params = JSONValue(string[string].init);
        params["uri"] = uri;
        return rpc("resources/read", params);
    }

    /// Sends a lightweight MCP liveness check (`ping`).
    JSONValue ping()
    {
        return rpc("ping", JSONValue(string[string].init));
    }

    /// Sends a raw JSON-RPC 2.0 request to the MCP endpoint and returns its `result` object.
    JSONValue rpc(string method, JSONValue params)
    {
        _nextId++;
        long reqId = _nextId;

        JSONValue envelope = JSONValue(string[string].init);
        envelope["jsonrpc"] = "2.0";
        envelope["id"] = reqId;
        envelope["method"] = method;
        envelope["params"] = (params.type == JSONType.null_)
            ? JSONValue(string[string].init)
            : params;

        string[string] headers;
        headers["Content-Type"] = "application/json";
        headers["Accept"] = "application/json, text/event-stream";
        headers["User-Agent"] = _userAgent;
        if (_apiKey.length > 0)
            headers["Authorization"] = "Bearer " ~ _apiKey;
        if (_sessionId.length > 0)
            headers["Mcp-Session-Id"] = _sessionId;

        auto resp = performHttpRequest(
            "POST",
            _endpoint,
            headers,
            envelope.toString(),
            _connectTimeoutMs,
            _operationTimeoutMs,
            _allowInsecureHttp,
            _apiKey
        );

        if (auto sid = "mcp-session-id" in resp.headers)
            if (sid.length > 0)
                _sessionId = *sid;

        if (resp.statusCode < 200 || resp.statusCode >= 300)
            throw buildApiException(resp.statusCode, resp.bodyText, resp.headers, _apiKey);

        string contentType;
        if (auto ct = "content-type" in resp.headers)
            contentType = (*ct).toLower();

        JSONValue rpcResponse = decodeRpcPayload(resp.bodyText, contentType, reqId);
        if (rpcResponse.type != JSONType.object)
            throw new McpException("Invalid MCP JSON-RPC response payload.");

        if (auto err = "error" in rpcResponse)
        {
            long code = 0;
            string msg = "MCP JSON-RPC error";
            string dataJson = null;
            if (err.type == JSONType.object)
            {
                if (auto c = "code" in *err)
                    if (c.type == JSONType.integer) code = c.integer;
                if (auto m = "message" in *err)
                    if (m.type == JSONType.string) msg = m.str;
                if (auto d = "data" in *err)
                    dataJson = d.toString();
            }
            throw new McpException(redactSecret(msg, _apiKey), code, dataJson);
        }

        if (auto res = "result" in rpcResponse)
            return *res;
        return rpcResponse;
    }

    private JSONValue decodeRpcPayload(string rawBody, string contentType, long expectedId)
    {
        if (contentType.canFind("text/event-stream"))
        {
            auto events = parseSseEvents(rawBody);
            JSONValue lastValid;
            bool found = false;
            foreach (ev; events)
            {
                auto d = ev.data.strip();
                if (d.length == 0 || d == "[DONE]")
                    continue;
                try
                {
                    auto parsed = parseJSON(d);
                    if (parsed.type == JSONType.object)
                    {
                        lastValid = parsed;
                        found = true;
                        if (auto idVal = "id" in parsed)
                        {
                            if (idVal.type == JSONType.integer && idVal.integer == expectedId)
                                return parsed;
                        }
                    }
                }
                catch (JSONException)
                {
                    // Skip non-JSON SSE control messages.
                }
            }
            if (!found)
                throw new McpException("MCP event stream did not contain a JSON-RPC message.");
            return lastValid;
        }

        try
        {
            return parseJSON(rawBody.strip());
        }
        catch (JSONException e)
        {
            throw new McpException("Failed to decode MCP JSON response: " ~ e.msg);
        }
    }
}
