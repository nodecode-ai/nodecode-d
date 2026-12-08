import std.stdio : write, writeln;
import nodecode;

void main()
{
    auto client = new NodecodeClient();

    ChatRequest req;
    req.model = MODEL_CYBER_V1;
    req.messages = [
        ChatMessage("user", "22/tcp and 8080/tcp are open. What next, in order?")
    ];
    req.maxTokens = 600;

    auto resp = client.chatCompletion(req);
    writeln("Reasoning:\n", firstReasoning(resp));
    writeln("\nAnswer:\n", firstContent(resp));

    writeln("\n--- Streaming ---");
    auto summary = client.chatCompletionStream(req, (chunk) {
        auto text = deltaContent(chunk);
        if (text.length > 0)
            write(text);
    });
    writeln("\nFinish reason: ", summary.finishReason);
}
