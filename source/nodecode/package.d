/++
Zero-dependency D SDK for the Nodecode inference API (Cyber v1, Decide v1,
Image v1) and Streamable HTTP Model Context Protocol (MCP).

Built on the D standard library (Phobos) with zero third-party DUB dependencies.
Operated by Foresight Labs (based in the EU) with architectural Zero Data
Retention.

See_Also:
    $(LINK2 https://nodecode.ai/docs/cyber, Cyber v1 API documentation)
    $(LINK2 https://nodecode.ai/zero-data-retention, Zero Data Retention architecture)
+/
module nodecode;

public import nodecode.errors;
public import nodecode.types;
public import nodecode.sse;
public import nodecode.transport;
public import nodecode.client;
public import nodecode.mcp;

/// SDK semantic version string.
enum string NODECODE_SDK_VERSION = "1.0.0";

/// Default inference API base URL.
enum string DEFAULT_BASE_URL = "https://api.nodecode.ai/v1";

/// Default Nodecode site base URL (for agent balance and crypto rail endpoints).
enum string DEFAULT_SITE_URL = "https://nodecode.ai";

/// Default Streamable HTTP MCP endpoint URL.
enum string DEFAULT_MCP_URL = "https://nodecode.ai/mcp";

/// Default Anthropic API version header value sent to `/v1/messages`.
enum string DEFAULT_ANTHROPIC_VERSION = "2023-06-01";

/// Default MCP protocol version advertised during `initialize`.
enum string DEFAULT_MCP_PROTOCOL_VERSION = "2025-03-26";

/// Cyber v1 security and coding model identifier (1M context window).
enum string MODEL_CYBER_V1 = "nodecode-cyber-v1";

/// Decide v1 fast classifier and binary/categorical decision model identifier.
enum string MODEL_DECIDE_V1 = "nodecode-decide-v1";

/// Image v1 text-to-image generation model identifier.
enum string MODEL_IMAGE_V1 = "nodecode-image-v1";
