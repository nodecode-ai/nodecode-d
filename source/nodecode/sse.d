/++
Incremental Server-Sent Events (SSE) parser used for streaming chat completions
and Streamable HTTP MCP event streams.
+/
module nodecode.sse;

import std.array : join;
import std.string : indexOf;

/// A single decoded Server-Sent Event frame.
struct SseEvent
{
    /// Event type name (empty if no `event:` field was sent).
    string eventType;
    /// Joined `data:` payload lines separated by `\n`.
    string data;
    /// Optional event `id:` field.
    string id;
}

/// Stateful incremental SSE parser that accepts arbitrary network byte chunks.
struct SseParser
{
    private string pendingLine;
    private string currentEvent;
    private string currentId;
    private string[] dataLines;

    /// Feeds a chunk of UTF-8 text into the parser and invokes `onEvent` for
    /// each complete SSE frame delimited by a blank line.
    void feed(const(char)[] chunk, scope void delegate(SseEvent) onEvent)
    {
        if (chunk.length == 0)
            return;

        pendingLine ~= chunk;

        while (true)
        {
            auto nl = pendingLine.indexOf('\n');
            if (nl < 0)
                break;

            string line = pendingLine[0 .. cast(size_t) nl];
            pendingLine = pendingLine[cast(size_t) nl + 1 .. $];
            if (line.length > 0 && line[$ - 1] == '\r')
                line = line[0 .. $ - 1];

            processLine(line, onEvent);
        }
    }

    /// Flushes any remaining buffered line and dispatches a pending event if present.
    void finish(scope void delegate(SseEvent) onEvent)
    {
        if (pendingLine.length > 0)
        {
            string line = pendingLine;
            pendingLine = null;
            if (line.length > 0 && line[$ - 1] == '\r')
                line = line[0 .. $ - 1];
            processLine(line, onEvent);
        }
        flushEvent(onEvent);
    }

    private void processLine(string line, scope void delegate(SseEvent) onEvent)
    {
        if (line.length == 0)
        {
            flushEvent(onEvent);
            return;
        }
        if (line[0] == ':')
            return;

        auto colon = line.indexOf(':');
        string field;
        string value;
        if (colon < 0)
        {
            field = line;
            value = "";
        }
        else
        {
            field = line[0 .. cast(size_t) colon];
            value = line[cast(size_t) colon + 1 .. $];
            if (value.length > 0 && value[0] == ' ')
                value = value[1 .. $];
        }

        if (field == "data")
            dataLines ~= value;
        else if (field == "event")
            currentEvent = value;
        else if (field == "id")
            currentId = value;
    }

    private void flushEvent(scope void delegate(SseEvent) onEvent)
    {
        if (dataLines.length == 0 && currentEvent.length == 0 && currentId.length == 0)
            return;

        SseEvent ev;
        ev.eventType = currentEvent;
        ev.data = dataLines.join("\n");
        ev.id = currentId;

        currentEvent = null;
        currentId = null;
        dataLines.length = 0;

        if (onEvent !is null)
            onEvent(ev);
    }
}

/// Parses a complete SSE text payload into an array of events.
SseEvent[] parseSseEvents(string payload)
{
    SseEvent[] outEvents;
    SseParser parser;
    parser.feed(payload, (SseEvent ev) { outEvents ~= ev; });
    parser.finish((SseEvent ev) { outEvents ~= ev; });
    return outEvents;
}
