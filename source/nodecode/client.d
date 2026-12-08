/++
HTTP client for the Nodecode inference API (Cyber v1, Decide v1, Image v1)
and public/authenticated agent endpoints.
+/
module nodecode.client;

import core.thread : Thread;
import core.time : dur;
import std.algorithm.comparison : min;
import std.json : JSONException, JSONType, JSONValue, parseJSON;
import std.process : environment;
import std.string : strip, stripRight;
import std.uri : encodeComponent;

import nodecode : DEFAULT_ANTHROPIC_VERSION, DEFAULT_BASE_URL, DEFAULT_SITE_URL,
                  MODEL_CYBER_V1, MODEL_DECIDE_V1, MODEL_IMAGE_V1, NODECODE_SDK_VERSION;
import nodecode.errors : ApiException, ConfigException, NodecodeException,
                         buildApiException, redactSecret;
import nodecode.sse : SseEvent, SseParser;
import nodecode.transport : HttpResponse, performHttpRequest, validateEndpointUrl;
import nodecode.types : ChatMessage, ChatRequest, ImageRequest, StreamSummary,
                        deltaContent, deltaReasoning;

/// Configuration options for `NodecodeClient`.
struct ClientConfig
{
    /// Nodecode API key (`sk-nc-...`). Defaults to `NODECODE_API_KEY` environment variable.
    string apiKey;
    /// Inference API base URL (defaults to `https://api.nodecode.ai/v1`).
    string baseUrl = DEFAULT_BASE_URL;
    /// Site API base URL (defaults to `https://nodecode.ai`).
    string siteUrl = DEFAULT_SITE_URL;
    /// TCP/TLS connect timeout in milliseconds.
    long connectTimeoutMs = 15_000;
    /// Full HTTP request timeout in milliseconds.
    long operationTimeoutMs = 300_000;
    /// Maximum automatic retry attempts on HTTP 429 and 5xx (non-streaming requests).
    uint maxRetries = 2;
    /// Base backoff delay in milliseconds before exponential retry sleep.
    long retryBaseDelayMs = 250;
    /// Maximum Retry-After wait honored per attempt in milliseconds.
    long maxRetryDelayMs = 5_000;
    /// Custom User-Agent header value.
    string userAgent = "nodecode-d/" ~ NODECODE_SDK_VERSION;
    /// Set to `true` only if intentionally talking to a non-loopback `http://` proxy.
    bool allowInsecureHttp = false;
}

/// Zero-dependency HTTP client for the Nodecode inference and account APIs.
class NodecodeClient
{
    private ClientConfig cfg;

    /// Constructs a new client from explicit `ClientConfig`.
    this(ClientConfig config = ClientConfig.init)
    {
        cfg = config;
        if (cfg.apiKey.length == 0)
            cfg.apiKey = environment.get("NODECODE_API_KEY", "");
        if (cfg.baseUrl.length == 0)
            cfg.baseUrl = DEFAULT_BASE_URL;
        if (cfg.siteUrl.length == 0)
            cfg.siteUrl = DEFAULT_SITE_URL;
        if (cfg.userAgent.length == 0)
            cfg.userAgent = "nodecode-d/" ~ NODECODE_SDK_VERSION;

        cfg.baseUrl = cfg.baseUrl.strip().stripRight("/");
        cfg.siteUrl = cfg.siteUrl.strip().stripRight("/");

        validateEndpointUrl(cfg.baseUrl, cfg.allowInsecureHttp);
        validateEndpointUrl(cfg.siteUrl, cfg.allowInsecureHttp);
    }

    /// Convenience constructor accepting an API key and optional base URL.
    this(string apiKey, string baseUrl = DEFAULT_BASE_URL, string siteUrl = DEFAULT_SITE_URL)
    {
        ClientConfig c;
        c.apiKey = apiKey;
        c.baseUrl = baseUrl;
        c.siteUrl = siteUrl;
        this(c);
    }

    /// Returns the configured inference API base URL.
    @property string baseUrl() const pure @safe nothrow { return cfg.baseUrl; }

    /// Returns the configured site base URL.
    @property string siteUrl() const pure @safe nothrow { return cfg.siteUrl; }

    /// Lists all public Nodecode models and live pricing (`GET /v1/models`).
    /// No API key is required.
    JSONValue listModels()
    {
        return requestJson("GET", cfg.baseUrl ~ "/models", JSONValue.init, false);
    }

    /// Fetches metadata and live pricing for a single model ID (`GET /v1/models/{id}`).
    /// No API key is required.
    JSONValue getModel(string modelId)
    {
        if (modelId.strip().length == 0)
            throw new ConfigException("modelId must not be empty.");
        return requestJson("GET", cfg.baseUrl ~ "/models/" ~ encodeComponent(modelId), JSONValue.init, false);
    }

    /// Returns remaining plan allowance, prepaid credit balance, and active concurrency
    /// for the configured API key (`GET /v1/usage`). Costs nothing.
    JSONValue usage()
    {
        return requestJson("GET", cfg.baseUrl ~ "/usage", JSONValue.init, true);
    }

    /// Creates an OpenAI-compatible chat completion (`POST /v1/chat/completions`).
    JSONValue chatCompletion(const ChatRequest request)
    {
        return chatCompletion(request.toJson(false));
    }

    /// Creates an OpenAI-compatible chat completion from a raw `JSONValue` payload.
    JSONValue chatCompletion(JSONValue payload)
    {
        if (payload.type != JSONType.object)
            throw new ConfigException("Chat completion payload must be a JSON object.");
        payload["stream"] = false;
        return requestJson("POST", cfg.baseUrl ~ "/chat/completions", payload, true);
    }

    /// Streams an OpenAI-compatible chat completion over Server-Sent Events (SSE).
    StreamSummary chatCompletionStream(
        const ChatRequest request,
        scope void delegate(JSONValue chunk) onChunk = null
    )
    {
        return chatCompletionStream(request.toJson(true), onChunk);
    }

    /// Streams an OpenAI-compatible chat completion from a raw `JSONValue` payload.
    StreamSummary chatCompletionStream(
        JSONValue payload,
        scope void delegate(JSONValue chunk) onChunk = null
    )
    {
        if (payload.type != JSONType.object)
            throw new ConfigException("Chat completion payload must be a JSON object.");
        requireApiKey();
        payload["stream"] = true;

        string[string] headers = defaultHeaders(true, false, null);
        headers["Accept"] = "text/event-stream";

        StreamSummary summary;
        SseParser parser;
        bool done = false;

        void handleEvent(SseEvent ev)
        {
            if (done)
                return;
            auto data = ev.data.strip();
            if (data.length == 0)
                return;
            if (data == "[DONE]")
            {
                done = true;
                return;
            }
            JSONValue chunk;
            try
            {
                chunk = parseJSON(data);
            }
            catch (JSONException e)
            {
                throw new NodecodeException("Failed to parse SSE JSON chunk: " ~ e.msg);
            }

            summary.chunkCount++;
            if (chunk.type == JSONType.object)
            {
                if (auto m = "model" in chunk)
                    if (m.type == JSONType.string && m.str.length > 0)
                        summary.model = m.str;
                if (auto u = "usage" in chunk)
                    if (u.type == JSONType.object)
                        summary.usage = *u;
                if (auto ch = "choices" in chunk)
                {
                    if (ch.type == JSONType.array && ch.array.length > 0 && ch.array[0].type == JSONType.object)
                    {
                        if (auto fr = "finish_reason" in ch.array[0])
                            if (fr.type == JSONType.string && fr.str.length > 0)
                                summary.finishReason = fr.str;
                    }
                }
            }

            auto dc = deltaContent(chunk);
            if (dc.length > 0)
                summary.content ~= dc;
            auto dr = deltaReasoning(chunk);
            if (dr.length > 0)
                summary.reasoning ~= dr;

            if (onChunk !is null)
                onChunk(chunk);
        }

        auto resp = performHttpRequest(
            "POST",
            cfg.baseUrl ~ "/chat/completions",
            headers,
            payload.toString(),
            cfg.connectTimeoutMs,
            cfg.operationTimeoutMs,
            cfg.allowInsecureHttp,
            cfg.apiKey,
            (const(char)[] chunkBytes) {
                parser.feed(chunkBytes, &handleEvent);
            }
        );

        if (resp.statusCode < 200 || resp.statusCode >= 300)
            throw buildApiException(resp.statusCode, resp.bodyText, resp.headers, cfg.apiKey);

        parser.finish(&handleEvent);
        return summary;
    }

    /// Convenience helper for Decide v1 (`nodecode-decide-v1`) classification prompts.
    JSONValue decide(string prompt, string systemPrompt = null, long maxTokens = 256)
    {
        ChatRequest req;
        req.model = MODEL_DECIDE_V1;
        req.maxTokens = maxTokens;
        if (systemPrompt.length > 0)
            req.messages ~= ChatMessage("system", systemPrompt);
        req.messages ~= ChatMessage("user", prompt);
        return chatCompletion(req);
    }

    /// Calls the Anthropic Messages-compatible endpoint (`POST /v1/messages`)
    /// using `x-api-key` and `anthropic-version` headers.
    JSONValue anthropicMessages(JSONValue payload, string anthropicVersion = DEFAULT_ANTHROPIC_VERSION)
    {
        if (payload.type != JSONType.object)
            throw new ConfigException("Anthropic messages payload must be a JSON object.");
        return requestJson("POST", cfg.baseUrl ~ "/messages", payload, true, true, anthropicVersion);
    }

    /// Calls the OpenAI Responses API endpoint (`POST /v1/responses`).
    JSONValue responses(JSONValue payload)
    {
        if (payload.type != JSONType.object)
            throw new ConfigException("Responses payload must be a JSON object.");
        return requestJson("POST", cfg.baseUrl ~ "/responses", payload, true);
    }

    /// Generates an image with Image v1 (`POST /v1/images/generations`).
    JSONValue generateImage(const ImageRequest request)
    {
        return generateImage(request.toJson());
    }

    /// Generates an image from a raw `JSONValue` payload (`POST /v1/images/generations`).
    JSONValue generateImage(JSONValue payload)
    {
        if (payload.type != JSONType.object)
            throw new ConfigException("Image generation payload must be a JSON object.");
        return requestJson("POST", cfg.baseUrl ~ "/images/generations", payload, true);
    }

    /// Returns prepaid agent credit balance (`GET /api/v1/agent/balance` on `siteUrl`).
    JSONValue agentBalance()
    {
        return requestJson("GET", cfg.siteUrl ~ "/api/v1/agent/balance", JSONValue.init, true);
    }

    /// Lists supported crypto payment rails for agent funding (`GET /api/v1/agent/coins`).
    /// No API key is required.
    JSONValue listCryptoCoins()
    {
        return requestJson("GET", cfg.siteUrl ~ "/api/v1/agent/coins", JSONValue.init, false);
    }

    private void requireApiKey() const @safe
    {
        if (cfg.apiKey.strip().length == 0)
            throw new ConfigException("Missing Nodecode API key. Pass ClientConfig.apiKey or set NODECODE_API_KEY.");
    }

    private string[string] defaultHeaders(bool requireAuth, bool useAnthropicAuth, string anthropicVersion) const @safe
    {
        string[string] headers;
        headers["Accept"] = "application/json";
        headers["User-Agent"] = cfg.userAgent;
        if (requireAuth)
        {
            if (useAnthropicAuth)
            {
                headers["x-api-key"] = cfg.apiKey;
                headers["anthropic-version"] = anthropicVersion.length > 0
                    ? anthropicVersion
                    : DEFAULT_ANTHROPIC_VERSION;
            }
            else
            {
                headers["Authorization"] = "Bearer " ~ cfg.apiKey;
            }
        }
        return headers;
    }

    private JSONValue requestJson(
        string method,
        string url,
        JSONValue bodyJson,
        bool requireAuth,
        bool useAnthropicAuth = false,
        string anthropicVersion = null
    )
    {
        if (requireAuth)
            requireApiKey();

        auto headers = defaultHeaders(requireAuth, useAnthropicAuth, anthropicVersion);
        string bodyStr = null;
        if (method == "POST")
        {
            headers["Content-Type"] = "application/json";
            bodyStr = bodyJson.type == JSONType.null_ ? "{}" : bodyJson.toString();
        }

        uint attempt = 0;
        while (true)
        {
            HttpResponse resp = performHttpRequest(
                method,
                url,
                headers,
                bodyStr,
                cfg.connectTimeoutMs,
                cfg.operationTimeoutMs,
                cfg.allowInsecureHttp,
                cfg.apiKey
            );

            if (resp.statusCode >= 200 && resp.statusCode < 300)
            {
                auto trimmed = resp.bodyText.strip();
                if (trimmed.length == 0)
                    return JSONValue(null);
                try
                {
                    return parseJSON(trimmed);
                }
                catch (JSONException e)
                {
                    throw new NodecodeException(redactSecret("Invalid JSON response from API: " ~ e.msg, cfg.apiKey));
                }
            }

            ApiException err = buildApiException(resp.statusCode, resp.bodyText, resp.headers, cfg.apiKey);
            bool retryable = (resp.statusCode == 429 || (resp.statusCode >= 500 && resp.statusCode <= 599));
            if (!retryable || attempt >= cfg.maxRetries)
                throw err;

            long delayMs = cfg.retryBaseDelayMs * (1L << attempt);
            if (err.retryAfterSeconds >= 0)
                delayMs = min(err.retryAfterSeconds * 1000L, cfg.maxRetryDelayMs);
            else
                delayMs = min(delayMs, cfg.maxRetryDelayMs);

            if (delayMs > 0)
                Thread.sleep(dur!"msecs"(delayMs));
            attempt++;
        }
    }
}
