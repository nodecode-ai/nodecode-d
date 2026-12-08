import std.json : JSONType;
import std.stdio : writeln;
import nodecode;

void main()
{
    auto client = new NodecodeClient();

    auto models = client.listModels();
    assert(models.type == JSONType.object);
    assert("data" in models && models["data"].array.length >= 3);
    string[] ids;
    foreach (m; models["data"].array)
        ids ~= m["id"].str;
    writeln("models=", ids);

    auto cyber = client.getModel(MODEL_CYBER_V1);
    assert(cyber["id"].str == MODEL_CYBER_V1);
    writeln("cyber_context=", cyber["context_length"].integer);

    auto coins = client.listCryptoCoins();
    assert("coins" in coins && coins["coins"].array.length > 0);
    writeln("coins_count=", coins["coins"].array.length);

    auto mcp = new McpClient();
    auto initRes = mcp.initializeSession();
    assert(initRes["serverInfo"]["name"].str == "nodecode");
    auto toolsRes = mcp.listTools();
    assert("tools" in toolsRes && toolsRes["tools"].array.length > 0);
    writeln("mcp_server=", initRes["serverInfo"]["name"].str, " tools_count=", toolsRes["tools"].array.length);
}
