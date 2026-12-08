/++
Deterministic loopback HTTP/1.1 test suite covering every client method,
SSE streaming, retries, error hierarchy, security guards, and MCP client.
+/
module nodecode.tests;

version (unittest)
{
    import core.thread : Thread;
    import std.algorithm.searching : canFind;
    import std.base64 : Base64;
    import std.conv : to;
    import std.exception : assertThrown;
    import std.json : JSONValue, parseJSON;
    import std.socket : AddressFamily, InternetAddress, SocketOption,
                        SocketOptionLevel, SocketShutdown, TcpSocket;
    import std.string : indexOf, split, strip, toLower;

    import nodecode;

    private struct CapturedRequest
    {
        string method;
        string path;
        string[string] headers;
        string bodyText;
    }

    private struct CannedResponse
    {
        int statusCode = 200;
        string statusText = "OK";
        string contentType = "application/json";
        string[string] headers;
        string bodyText;
    }

    private class LoopbackHttpServer
    {
        private TcpSocket listener;
        private Thread worker;
        ushort port;
        CapturedRequest[] captured;
        private CannedResponse delegate(CapturedRequest) handler;
        private size_t maxRequests;

        this(size_t expectedRequests, CannedResponse delegate(CapturedRequest) handler)
        {
            this.maxRequests = expectedRequests;
            this.handler = handler;

            listener = new TcpSocket(AddressFamily.INET);
            listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, 1);
            listener.bind(new InternetAddress("127.0.0.1", 0));
            listener.listen(8);
            auto addr = cast(InternetAddress) listener.localAddress;
            port = addr.port;

            worker = new Thread(&run);
            worker.start();
        }

        string url(string suffix = "") const
        {
            return "http://127.0.0.1:" ~ port.to!string ~ suffix;
        }

        void join()
        {
            if (worker !is null)
                worker.join();
            listener.close();
        }

        private void run()
        {
            foreach (_; 0 .. maxRequests)
            {
                auto conn = listener.accept();
                scope (exit)
                {
                    conn.shutdown(SocketShutdown.BOTH);
                    conn.close();
                }

                string raw;
                char[4096] buf;
                ptrdiff_t headerEnd = -1;
                size_t contentLength = 0;

                while (true)
                {
                    auto n = conn.receive(buf[]);
                    if (n <= 0)
                        break;
                    raw ~= buf[0 .. cast(size_t) n];

                    if (headerEnd < 0)
                    {
                        headerEnd = raw.indexOf("\r\n\r\n");
                        if (headerEnd >= 0)
                        {
                            auto hdrBlock = raw[0 .. cast(size_t) headerEnd];
                            foreach (line; hdrBlock.split("\r\n"))
                            {
                                auto c = line.indexOf(':');
                                if (c > 0 && line[0 .. cast(size_t) c].toLower().strip() == "content-length")
                                {
                                    contentLength = line[cast(size_t) c + 1 .. $].strip().to!size_t;
                                }
                            }
                        }
                    }

                    if (headerEnd >= 0)
                    {
                        size_t bodyStart = cast(size_t) headerEnd + 4;
                        if (raw.length >= bodyStart + contentLength)
                            break;
                    }
                }

                CapturedRequest req;
                if (headerEnd >= 0)
                {
                    auto hdrLines = raw[0 .. cast(size_t) headerEnd].split("\r\n");
                    if (hdrLines.length > 0)
                    {
                        auto parts = hdrLines[0].split(" ");
                        if (parts.length >= 2)
                        {
                            req.method = parts[0];
                            req.path = parts[1];
                        }
                    }
                    foreach (line; hdrLines[1 .. $])
                    {
                        auto c = line.indexOf(':');
                        if (c > 0)
                        {
                            auto k = line[0 .. cast(size_t) c].toLower().strip();
                            auto v = line[cast(size_t) c + 1 .. $].strip();
                            req.headers[k] = v;
                        }
                    }
                    size_t bodyStart = cast(size_t) headerEnd + 4;
                    if (raw.length >= bodyStart)
                        req.bodyText = raw[bodyStart .. $];
                }

                captured ~= req;
                auto res = handler(req);

                string wire = "HTTP/1.1 " ~ res.statusCode.to!string ~ " " ~ res.statusText ~ "\r\n";
                wire ~= "Content-Type: " ~ res.contentType ~ "\r\n";
                wire ~= "Content-Length: " ~ res.bodyText.length.to!string ~ "\r\n";
                wire ~= "Connection: close\r\n";
                foreach (hk, hv; res.headers)
                    wire ~= hk ~ ": " ~ hv ~ "\r\n";
                wire ~= "\r\n" ~ res.bodyText;

                size_t sent = 0;
                auto bytes = cast(const(ubyte)[]) wire;
                while (sent < bytes.length)
                {
                    auto w = conn.send(bytes[sent .. $]);
                    if (w <= 0)
                        break;
                    sent += cast(size_t) w;
                }
            }
        }
    }

    unittest
    {
        validateEndpointUrl("https://api.nodecode.ai/v1");
        validateEndpointUrl("http://127.0.0.1:8080/v1");
        validateEndpointUrl("http://localhost:8080/v1");
        validateEndpointUrl("http://[::1]:8080/v1");
        assertThrown!ConfigException(validateEndpointUrl("http://api.nodecode.ai/v1"));
        assertThrown!ConfigException(validateEndpointUrl("ftp://api.nodecode.ai/v1"));
        validateEndpointUrl("http://internal.proxy.local/v1", true);

        auto scrubbed = redactSecret("failed auth sk-nc-test1234567890 and custom-secret-key", "custom-secret-key");
        assert(!scrubbed.canFind("sk-nc-test1234567890"));
        assert(!scrubbed.canFind("custom-secret-key"));
        assert(scrubbed.canFind("[REDACTED]"));
    }

    unittest
    {
        SseParser p;
        SseEvent[] events;
        p.feed(": keepalive\r\n", (SseEvent e) { events ~= e; });
        p.feed("event: message\r\ndata: {\"a\":", (SseEvent e) { events ~= e; });
        p.feed("1}\r\n\r\ndata: line1\ndata: line2\n\n", (SseEvent e) { events ~= e; });
        p.finish((SseEvent e) { events ~= e; });

        assert(events.length == 2);
        assert(events[0].eventType == "message");
        assert(events[0].data == "{\"a\":1}");
        assert(events[1].data == "line1\nline2");
    }

    unittest
    {
        auto srv = new LoopbackHttpServer(10, (CapturedRequest req) {
            CannedResponse res;
            if (req.path == "/v1/models")
            {
                res.bodyText = `{"object":"list","data":[{"id":"nodecode-cyber-v1"},{"id":"nodecode-decide-v1"}]}`;
            }
            else if (req.path == "/v1/models/nodecode-cyber-v1")
            {
                res.bodyText = `{"id":"nodecode-cyber-v1","context_length":1048576}`;
            }
            else if (req.path == "/v1/usage")
            {
                assert(req.headers.get("authorization", "") == "Bearer sk-nc-unit-secret");
                res.bodyText = `{"object":"account.usage","balance":[{"currency":"usd","micros":5000000}]}`;
            }
            else if (req.path == "/v1/chat/completions")
            {
                auto bodyObj = parseJSON(req.bodyText);
                assert(req.headers.get("authorization", "") == "Bearer sk-nc-unit-secret");
                if (bodyObj["model"].str == MODEL_DECIDE_V1)
                {
                    res.bodyText = `{"id":"dec_1","choices":[{"message":{"role":"assistant","content":"PASS"}}]}`;
                }
                else
                {
                    res.bodyText = `{"id":"chat_1","choices":[{"message":{"role":"assistant","reasoning_content":"Check SSH banner first.","content":"1. Banner grab 22/tcp."}}]}`;
                }
            }
            else if (req.path == "/v1/messages")
            {
                assert(req.headers.get("x-api-key", "") == "sk-nc-unit-secret");
                assert(req.headers.get("anthropic-version", "") == "2023-06-01");
                res.bodyText = `{"id":"msg_1","type":"message","content":[{"type":"text","text":"Nginx proxy_pass audited."}]}`;
            }
            else if (req.path == "/v1/responses")
            {
                res.bodyText = `{"id":"resp_1","output_text":"Structured response OK"}`;
            }
            else if (req.path == "/v1/images/generations")
            {
                res.bodyText = `{"data":[{"b64_json":"` ~ Base64.encode(cast(const(ubyte)[]) "PNGDATA").idup ~ `"}]}`;
            }
            else if (req.path == "/api/v1/agent/balance")
            {
                assert(req.headers.get("authorization", "") == "Bearer sk-nc-unit-secret");
                res.bodyText = `{"balance_usd":12.5}`;
            }
            else if (req.path == "/api/v1/agent/coins")
            {
                res.bodyText = `{"coins":[{"coin":"usdc","ticker":"USDC"}]}`;
            }
            else
            {
                res.statusCode = 404;
                res.bodyText = `{"error":{"message":"unexpected path"}}`;
            }
            return res;
        });

        auto client = new NodecodeClient("sk-nc-unit-secret", srv.url("/v1"), srv.url(""));

        auto models = client.listModels();
        assert(models["data"].array.length == 2);

        auto model = client.getModel(MODEL_CYBER_V1);
        assert(model["context_length"].integer == 1048576);

        auto u = client.usage();
        assert(u["balance"].array[0]["micros"].integer == 5000000);

        ChatRequest chatReq;
        chatReq.model = MODEL_CYBER_V1;
        chatReq.messages = [ChatMessage("user", "22/tcp open. Next step?")];
        chatReq.maxTokens = 512;
        auto chatResp = client.chatCompletion(chatReq);
        assert(firstReasoning(chatResp) == "Check SSH banner first.");
        assert(firstContent(chatResp) == "1. Banner grab 22/tcp.");

        auto decResp = client.decide("Classify PASS or FAIL");
        assert(firstContent(decResp) == "PASS");

        auto anthPayload = parseJSON(`{"model":"nodecode-cyber-v1","max_tokens":256,"messages":[{"role":"user","content":"Audit nginx"}]}`);
        auto anthResp = client.anthropicMessages(anthPayload);
        assert(anthResp["content"].array[0]["text"].str == "Nginx proxy_pass audited.");

        auto respObj = client.responses(parseJSON(`{"model":"nodecode-cyber-v1","input":"hello"}`));
        assert(respObj["output_text"].str == "Structured response OK");

        ImageRequest imgReq;
        imgReq.prompt = "Clean white technical diagram";
        imgReq.responseFormat = "b64_json";
        auto imgResp = client.generateImage(imgReq);
        auto rawImg = decodeImageBytes(imgResp["data"].array[0]["b64_json"].str);
        assert(cast(string) rawImg == "PNGDATA");

        auto bal = client.agentBalance();
        assert(bal["balance_usd"].floating > 12.0);

        auto coins = client.listCryptoCoins();
        assert(coins["coins"].array[0]["coin"].str == "usdc");

        srv.join();
    }

    unittest
    {
        auto srv = new LoopbackHttpServer(1, (CapturedRequest req) {
            auto payload = parseJSON(req.bodyText);
            assert(payload["stream"].boolean == true);
            CannedResponse res;
            res.contentType = "text/event-stream";
            res.bodyText =
                "data: {\"model\":\"nodecode-cyber-v1\",\"choices\":[{\"delta\":{\"reasoning_content\":\"Step 1. \"}}]}\n\n" ~
                "data: {\"model\":\"nodecode-cyber-v1\",\"choices\":[{\"delta\":{\"content\":\"Hello \"}}]}\n\n" ~
                "data: {\"model\":\"nodecode-cyber-v1\",\"choices\":[{\"delta\":{\"content\":\"world\"},\"finish_reason\":\"stop\"}],\"usage\":{\"total_tokens\":42}}\n\n" ~
                "data: [DONE]\n\n";
            return res;
        });

        auto client = new NodecodeClient("sk-nc-stream-key", srv.url("/v1"), srv.url(""));
        ChatRequest req;
        req.messages = [ChatMessage("user", "Say hello")];

        size_t callbackCount = 0;
        auto summary = client.chatCompletionStream(req, (JSONValue chunk) {
            callbackCount++;
        });
        srv.join();

        assert(callbackCount == 3);
        assert(summary.chunkCount == 3);
        assert(summary.reasoning == "Step 1. ");
        assert(summary.content == "Hello world");
        assert(summary.finishReason == "stop");
        assert(summary.model == MODEL_CYBER_V1);
        assert(summary.usage["total_tokens"].integer == 42);
    }

    unittest
    {
        size_t calls = 0;
        auto srv = new LoopbackHttpServer(6, (CapturedRequest req) {
            calls++;
            CannedResponse res;
            if (req.path == "/v1/models" && calls == 1)
            {
                res.statusCode = 429;
                res.statusText = "Too Many Requests";
                res.headers["Retry-After"] = "0";
                res.bodyText = `{"error":{"message":"slow down","type":"rate_limit"}}`;
            }
            else if (req.path == "/v1/models" && calls == 2)
            {
                res.statusCode = 503;
                res.statusText = "Service Unavailable";
                res.bodyText = `{"error":{"message":"transient"}}`;
            }
            else if (req.path == "/v1/models" && calls == 3)
            {
                res.bodyText = `{"object":"list","data":[]}`;
            }
            else if (req.path == "/v1/usage")
            {
                res.statusCode = 402;
                res.statusText = "Payment Required";
                res.headers["X-Request-Id"] = "req_402_test";
                res.bodyText = `{"error":{"message":"Insufficient balance for sk-nc-secret999","code":"insufficient_balance","refill_url":"https://nodecode.ai/account/billing"}}`;
            }
            else if (req.path == "/v1/responses")
            {
                res.statusCode = 302;
                res.statusText = "Found";
                res.headers["Location"] = "https://example.com/steal-token";
                res.bodyText = `redirect refused`;
            }
            else if (req.path == "/api/v1/agent/balance")
            {
                res.statusCode = 401;
                res.statusText = "Unauthorized";
                res.bodyText = `{"error":{"message":"Invalid API key","type":"authentication_error"}}`;
            }
            return res;
        });

        ClientConfig cfg;
        cfg.apiKey = "sk-nc-secret999";
        cfg.baseUrl = srv.url("/v1");
        cfg.siteUrl = srv.url("");
        cfg.maxRetries = 2;
        cfg.retryBaseDelayMs = 1;
        auto client = new NodecodeClient(cfg);

        auto ok = client.listModels();
        assert(ok["object"].str == "list");
        assert(calls == 3);

        bool caught402 = false;
        try
        {
            client.usage();
        }
        catch (InsufficientBalanceException e)
        {
            caught402 = true;
            assert(e.statusCode == 402);
            assert(e.requestId == "req_402_test");
            assert(e.refillUrl == "https://nodecode.ai/account/billing");
            assert(!e.msg.canFind("sk-nc-secret999"));
            assert(e.msg.canFind("[REDACTED]"));
        }
        assert(caught402);

        bool caught302 = false;
        try
        {
            client.responses(parseJSON(`{"model":"nodecode-cyber-v1","input":"hi"}`));
        }
        catch (ApiException e)
        {
            caught302 = true;
            assert(e.statusCode == 302);
        }
        assert(caught302);

        bool caught401 = false;
        try
        {
            client.agentBalance();
        }
        catch (AuthenticationException e)
        {
            caught401 = true;
            assert(e.statusCode == 401);
            assert(e.errorType == "authentication_error");
        }
        assert(caught401);

        srv.join();
    }

    unittest
    {
        auto srv = new LoopbackHttpServer(6, (CapturedRequest req) {
            auto rpcReq = parseJSON(req.bodyText);
            auto m = rpcReq["method"].str;
            auto id = rpcReq["id"].integer;
            CannedResponse res;

            if (m == "initialize")
            {
                res.headers["Mcp-Session-Id"] = "sess_dlang_123";
                res.bodyText = `{"jsonrpc":"2.0","id":` ~ id.to!string ~ `,"result":{"protocolVersion":"2025-03-26","serverInfo":{"name":"nodecode","version":"1.0.0"}}}`;
            }
            else if (m == "tools/list")
            {
                assert(req.headers.get("mcp-session-id", "") == "sess_dlang_123");
                res.contentType = "text/event-stream";
                res.bodyText = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":" ~ id.to!string ~ ",\"result\":{\"tools\":[{\"name\":\"list_models\"}]}}\n\n";
            }
            else if (m == "tools/call")
            {
                assert(req.headers.get("mcp-session-id", "") == "sess_dlang_123");
                res.bodyText = `{"jsonrpc":"2.0","id":` ~ id.to!string ~ `,"result":{"content":[{"type":"text","text":"ok"}]}}`;
            }
            else if (m == "resources/list")
            {
                assert(req.headers.get("mcp-session-id", "") == "sess_dlang_123");
                res.bodyText = `{"jsonrpc":"2.0","id":` ~ id.to!string ~ `,"result":{"resources":[{"uri":"nodecode://models"}]}}`;
            }
            else if (m == "resources/read")
            {
                assert(req.headers.get("mcp-session-id", "") == "sess_dlang_123");
                res.bodyText = `{"jsonrpc":"2.0","id":` ~ id.to!string ~ `,"result":{"contents":[{"uri":"nodecode://models","text":"cyber-v1"}]}}`;
            }
            else if (m == "ping")
            {
                res.bodyText = `{"jsonrpc":"2.0","id":` ~ id.to!string ~ `,"error":{"code":-32601,"message":"Method disabled"}}`;
            }
            return res;
        });

        auto mcp = new McpClient(srv.url("/mcp"));
        auto initRes = mcp.initializeSession();
        assert(initRes["serverInfo"]["name"].str == "nodecode");
        assert(mcp.sessionId == "sess_dlang_123");

        auto toolsRes = mcp.listTools();
        assert(toolsRes["tools"].array[0]["name"].str == "list_models");

        auto callRes = mcp.callTool("list_models");
        assert(callRes["content"].array[0]["text"].str == "ok");

        auto resList = mcp.listResources();
        assert(resList["resources"].array[0]["uri"].str == "nodecode://models");

        auto resRead = mcp.readResource("nodecode://models");
        assert(resRead["contents"].array[0]["text"].str == "cyber-v1");

        bool caughtMcp = false;
        try
        {
            mcp.ping();
        }
        catch (McpException e)
        {
            caughtMcp = true;
            assert(e.code == -32601);
            assert(e.msg == "Method disabled");
        }
        assert(caughtMcp);

        srv.join();
    }
}
