/++
Typed request builders and JSON response extraction helpers for the Nodecode D SDK.
+/
module nodecode.types;

import std.base64 : Base64;
import std.json : JSONType, JSONValue;

/// A single chat message with role and text content.
struct ChatMessage
{
    /// Role name: `"system"`, `"user"`, `"assistant"`, or `"tool"`.
    string role;
    /// Message text content.
    string content;
    /// Optional tool call identifier for `"tool"` role messages.
    string toolCallId;
    /// Optional sender name.
    string name;

    /// Serializes this message into a `JSONValue` object.
    JSONValue toJson() const @safe
    {
        JSONValue obj = JSONValue(string[string].init);
        obj["role"] = role;
        obj["content"] = content;
        if (toolCallId.length > 0)
            obj["tool_call_id"] = toolCallId;
        if (name.length > 0)
            obj["name"] = name;
        return obj;
    }
}

/// Request parameters for `POST /v1/chat/completions`.
struct ChatRequest
{
    /// Model identifier (defaults to `nodecode-cyber-v1`).
    string model = "nodecode-cyber-v1";
    /// Ordered conversation messages.
    ChatMessage[] messages;
    /// Maximum tokens for reasoning plus final answer (0 omits the field).
    long maxTokens = 0;
    /// Sampling temperature (NaN omits the field).
    double temperature = double.nan;
    /// Nucleus sampling threshold (NaN omits the field).
    double topP = double.nan;
    /// Optional reasoning effort hint (empty omits the field).
    string reasoningEffort;
    /// Optional OpenAI-compatible tool definitions JSON array.
    JSONValue tools;
    /// Optional `tool_choice` JSON value.
    JSONValue toolChoice;
    /// Optional extra top-level JSON parameters merged into the payload.
    JSONValue[string] extra;

    /// Serializes this request into a `JSONValue` object with explicit `stream` flag.
    JSONValue toJson(bool stream = false) const
    {
        JSONValue obj = JSONValue(string[string].init);
        obj["model"] = model.length > 0 ? model : "nodecode-cyber-v1";

        JSONValue[] msgArr;
        msgArr.reserve(messages.length);
        foreach (m; messages)
            msgArr ~= m.toJson();
        obj["messages"] = JSONValue(msgArr);
        obj["stream"] = stream;

        if (maxTokens > 0)
            obj["max_tokens"] = maxTokens;
        if (temperature == temperature)
            obj["temperature"] = temperature;
        if (topP == topP)
            obj["top_p"] = topP;
        if (reasoningEffort.length > 0)
            obj["reasoning_effort"] = reasoningEffort;
        if (tools.type == JSONType.array && tools.array.length > 0)
            obj["tools"] = tools;
        if (toolChoice.type != JSONType.null_)
            obj["tool_choice"] = toolChoice;

        foreach (k, v; extra)
            obj[k] = v;

        return obj;
    }
}

/// Request parameters for `POST /v1/images/generations` (Image v1).
struct ImageRequest
{
    /// Text prompt describing the image to generate.
    string prompt;
    /// Model identifier (defaults to `nodecode-image-v1`).
    string model = "nodecode-image-v1";
    /// Output dimensions such as `"1024x1024"` (empty omits the field).
    string size;
    /// Number of images to generate (0 omits the field).
    int n = 0;
    /// Response format such as `"b64_json"` or `"url"` (empty omits the field).
    string responseFormat;

    /// Serializes this image request into a `JSONValue` object.
    JSONValue toJson() const @safe
    {
        JSONValue obj = JSONValue(string[string].init);
        obj["model"] = model.length > 0 ? model : "nodecode-image-v1";
        obj["prompt"] = prompt;
        if (size.length > 0)
            obj["size"] = size;
        if (n > 0)
            obj["n"] = n;
        if (responseFormat.length > 0)
            obj["response_format"] = responseFormat;
        return obj;
    }
}

/// Aggregated result returned after consuming a streaming SSE chat completion.
struct StreamSummary
{
    /// Concatenated assistant answer content across all chunks.
    string content;
    /// Concatenated assistant reasoning content across all chunks.
    string reasoning;
    /// Final `finish_reason` reported by the stream, if any.
    string finishReason;
    /// Model identifier echoed by chunks, if any.
    string model;
    /// Total JSON SSE data chunks processed before `[DONE]`.
    size_t chunkCount;
    /// Final usage object reported by the stream, if present.
    JSONValue usage;
}

/// Returns the first choice's assistant text `content` from a chat completion response.
string firstContent(const JSONValue response)
{
    if (response.type != JSONType.object)
        return "";
    auto choices = "choices" in response;
    if (choices is null || choices.type != JSONType.array || choices.array.length == 0)
        return "";
    auto first = choices.array[0];
    if (first.type != JSONType.object)
        return "";
    auto msg = "message" in first;
    if (msg is null || msg.type != JSONType.object)
        return "";
    if (auto c = "content" in *msg)
        if (c.type == JSONType.string)
            return c.str;
    return "";
}

/// Returns the first choice's reasoning text (`reasoning_content` or `reasoning`) from a chat response.
string firstReasoning(const JSONValue response)
{
    if (response.type != JSONType.object)
        return "";
    auto choices = "choices" in response;
    if (choices is null || choices.type != JSONType.array || choices.array.length == 0)
        return "";
    auto first = choices.array[0];
    if (first.type != JSONType.object)
        return "";
    auto msg = "message" in first;
    if (msg is null || msg.type != JSONType.object)
        return "";
    if (auto rc = "reasoning_content" in *msg)
        if (rc.type == JSONType.string && rc.str.length > 0)
            return rc.str;
    if (auto r = "reasoning" in *msg)
        if (r.type == JSONType.string)
            return r.str;
    return "";
}

/// Returns the streaming delta `content` text from a chat completion SSE chunk.
string deltaContent(const JSONValue chunk)
{
    if (chunk.type != JSONType.object)
        return "";
    auto choices = "choices" in chunk;
    if (choices is null || choices.type != JSONType.array || choices.array.length == 0)
        return "";
    auto first = choices.array[0];
    if (first.type != JSONType.object)
        return "";
    auto delta = "delta" in first;
    if (delta is null || delta.type != JSONType.object)
        return "";
    if (auto c = "content" in *delta)
        if (c.type == JSONType.string)
            return c.str;
    return "";
}

/// Returns the streaming delta reasoning text (`reasoning_content` or `reasoning`) from a chat SSE chunk.
string deltaReasoning(const JSONValue chunk)
{
    if (chunk.type != JSONType.object)
        return "";
    auto choices = "choices" in chunk;
    if (choices is null || choices.type != JSONType.array || choices.array.length == 0)
        return "";
    auto first = choices.array[0];
    if (first.type != JSONType.object)
        return "";
    auto delta = "delta" in first;
    if (delta is null || delta.type != JSONType.object)
        return "";
    if (auto rc = "reasoning_content" in *delta)
        if (rc.type == JSONType.string && rc.str.length > 0)
            return rc.str;
    if (auto r = "reasoning" in *delta)
        if (r.type == JSONType.string)
            return r.str;
    return "";
}

/// Decodes a Base64 `b64_json` image string into raw bytes.
ubyte[] decodeImageBytes(string b64Json) @safe
{
    return Base64.decode(b64Json);
}
