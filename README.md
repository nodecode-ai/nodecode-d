# nodecode (D SDK)

Zero-dependency D client for the [Nodecode](https://nodecode.ai/) inference API and Streamable HTTP MCP endpoint. Built for [Cyber v1](https://nodecode.ai/cyber) (`nodecode-cyber-v1`), Decide v1 (`nodecode-decide-v1`), and Image v1 (`nodecode-image-v1`).

Operated by Foresight Labs (based in the EU) with architectural [Zero Data Retention](https://nodecode.ai/zero-data-retention).

## Features

- **Zero DUB dependencies:** Uses the D standard library (Phobos `std.net.curl`, `std.json`, `std.base64`) only.
- **OpenAI-compatible chat and streaming:** `chatCompletion` and live Server-Sent Events `chatCompletionStream` with reasoning extraction (`firstReasoning`, `deltaReasoning`).
- **Anthropic Messages and OpenAI Responses:** `anthropicMessages` (`x-api-key` + `anthropic-version: 2023-06-01`) and `responses`.
- **Models, usage, images, and balance:** `listModels`, `getModel`, `usage`, `decide`, `generateImage`, `decodeImageBytes`, `agentBalance`, and `listCryptoCoins`.
- **Streamable HTTP MCP client (`McpClient`):** JSON-RPC 2.0 over `https://nodecode.ai/mcp` with `Mcp-Session-Id` tracking and both JSON and SSE response decoding.
- **Security defaults:** Enforces HTTPS on non-loopback endpoints, disables automatic redirects to protect API keys, redacts secrets from error text, and performs zero prompt logging.
- **Typed exceptions and retries:** `AuthenticationException` (401), `InsufficientBalanceException` (402 with `refillUrl`), `RateLimitException` (429), `ServerException` (5xx), and `McpException`, with automatic backoff retries on 429 and 5xx.

## Installation

Add `nodecode` to your project with DUB:

```sh
dub add nodecode
```

Or declare it in `dub.json`:

```json
{
    "dependencies": {
        "nodecode": "~>1.0.0"
    }
}
```

Or in `dub.sdl`:

```sdl
dependency "nodecode" version="~>1.0.0"
```

Uses Phobos `std.net.curl` with runtime `libcurl` (`libcurl4` on Debian/Ubuntu; no `-dev` headers required).

## Quickstart

Create an API key (`sk-nc-...`) at [nodecode.ai/account/keys](https://nodecode.ai/account/keys) and export `NODECODE_API_KEY`:

```d
import std.stdio : writeln;
import nodecode;

void main()
{
    auto client = new NodecodeClient(); // reads NODECODE_API_KEY

    ChatRequest req;
    req.model = MODEL_CYBER_V1;
    req.messages = [
        ChatMessage("user", "22/tcp and 8080/tcp are open. What next, in order?")
    ];
    req.maxTokens = 600;

    auto resp = client.chatCompletion(req);
    writeln("Reasoning: ", firstReasoning(resp));
    writeln("Answer: ", firstContent(resp));
}
```

## Streaming (SSE)

```d
import std.stdio : write, writeln;
import nodecode;

void main()
{
    auto client = new NodecodeClient();

    ChatRequest req;
    req.model = MODEL_CYBER_V1;
    req.messages = [
        ChatMessage("user", "Audit this Dockerfile for privilege escalation.")
    ];
    req.maxTokens = 1024;

    auto summary = client.chatCompletionStream(req, (chunk) {
        auto text = deltaContent(chunk);
        if (text.length > 0)
            write(text);
    });

    writeln("\nFinish reason: ", summary.finishReason);
}
```

## Reasoning token budget

Cyber v1 thinks first, and `maxTokens` covers both reasoning and final output. Passing a very small limit (such as 100) can exhaust the budget during thinking and leave final `content` empty. Give calls at least a few hundred tokens.

## Anthropic Messages API

```d
import std.json : parseJSON;
import std.stdio : writeln;
import nodecode;

void main()
{
    auto client = new NodecodeClient();

    auto payload = parseJSON(`{
        "model": "nodecode-cyber-v1",
        "max_tokens": 512,
        "system": "Respond concisely with concrete commands.",
        "messages": [
            {"role": "user", "content": "Check an Nginx config for SSRF misconfigurations."}
        ]
    }`);

    auto msg = client.anthropicMessages(payload);
    writeln(msg["content"].array[0]["text"].str);
}
```

## Streamable HTTP MCP Client

```d
import std.stdio : writeln;
import nodecode;

void main()
{
    auto mcp = new McpClient(); // defaults to https://nodecode.ai/mcp
    auto server = mcp.initializeSession();
    auto tools = mcp.listTools();
    writeln("Connected to: ", server["serverInfo"]["name"].str);
    writeln("Tools available: ", tools["tools"].array.length);
}
```

## Development and Testing

```sh
dub test
```

## Documentation

- [Cyber v1 API documentation](https://nodecode.ai/docs/cyber)
- [Nodecode models and limits](https://nodecode.ai/docs/models)
- [API pricing and prompt cache tiers](https://nodecode.ai/docs/pricing)
- [Zero Data Retention architecture](https://nodecode.ai/zero-data-retention)
- [Nodecode homepage](https://nodecode.ai/)

## License

MIT License. Copyright (c) 2026 Foresight Labs.
