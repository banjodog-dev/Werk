import Foundation

/// Thin client for the Anthropic Messages API. Used only for programme *design*; all weekly
/// math is done locally by the deterministic engine.
struct AnthropicClient {
    enum ClientError: Error, LocalizedError {
        case noKey
        case http(Int, String)
        case decoding(String)
        case noToolUse
        var errorDescription: String? {
            switch self {
            case .noKey: return "AI isn't configured."
            case .http(let code, let body): return "API error \(code): \(body)"
            case .decoding(let m): return "Could not read response: \(m)"
            case .noToolUse: return "Model did not return a structured plan."
            }
        }
    }

    /// Where requests go. `.proxy` is the default shipping config — the real Anthropic key lives
    /// server-side, never in the app, so there's nothing to extract from the binary. `.direct` is
    /// used only when a user pastes their own key in Settings (calls Anthropic straight).
    enum Endpoint {
        case direct(apiKey: String)
        case proxy(url: URL, token: String)
    }

    var endpoint: Endpoint
    var model: String = "claude-opus-4-8"
    var session: URLSession = .shared

    /// Call the API forcing a single tool call, returning the decoded tool input.
    func generate<Output: Decodable>(
        system: String,
        userPrompt: String,
        tool: ToolSpec,
        as outputType: Output.Type
    ) async throws -> Output {
        let request = try makeRequest(system: system, userPrompt: userPrompt, tool: tool)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.decoding("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        // Find the tool_use block and decode its `input` as Output.
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            throw ClientError.decoding("Malformed response envelope")
        }
        guard let toolUse = content.first(where: { $0["type"] as? String == "tool_use" }),
              let input = toolUse["input"] else {
            throw ClientError.noToolUse
        }
        let inputData = try JSONSerialization.data(withJSONObject: input)
        do {
            return try JSONDecoder().decode(Output.self, from: inputData)
        } catch {
            throw ClientError.decoding(String(describing: error))
        }
    }

    /// Call the API for a free-text reply (no forced tool), with optional multi-turn history.
    /// Used by the in-workout coach chat and the programme-explanation summary.
    func reply(system: String, messages: [ChatTurn], maxTokens: Int = 1024) async throws -> String {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": messages.map { ["role": $0.role, "content": $0.content] }
        ]
        let request = try makeRequest(body: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.decoding("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            throw ClientError.decoding("Malformed response envelope")
        }
        let text = content
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.isEmpty else { throw ClientError.decoding("Empty response") }
        return text
    }

    /// Call the API for a reply that MAY include tool calls (`tool_choice` left at the default
    /// `auto`, so the model can answer in plain text, propose a tool call, or both in one turn).
    /// Returns the joined assistant text plus any `tool_use` blocks as `ToolCall` values. Used by the
    /// in-workout coach: the tool calls are surfaced to the athlete as confirm cards, never executed
    /// automatically, so there is no multi-turn `tool_result` round-trip here — one assistant turn.
    func converse(system: String, messages: [ChatTurn], tools: [ToolSpec],
                  maxTokens: Int = 1024) async throws -> (text: String, toolCalls: [ToolCall]) {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "tools": tools.map(\.json),
            "messages": messages.map { ["role": $0.role, "content": $0.content] }
        ]
        let request = try makeRequest(body: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.decoding("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            throw ClientError.decoding("Malformed response envelope")
        }
        let text = content
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        var calls: [ToolCall] = []
        for block in content where block["type"] as? String == "tool_use" {
            guard let id = block["id"] as? String, let name = block["name"] as? String,
                  let input = block["input"] else { continue }
            let inputData = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
            calls.append(ToolCall(id: id, name: name, inputJSON: inputData))
        }
        // A text-only answer is valid (the athlete just asked a question), and so is a tool-only turn
        // (the card carries the message) — so, unlike `reply`, don't throw on empty text.
        return (text, calls)
    }

    /// Build the tool-forcing request (single-shot structured output).
    private func makeRequest(system: String, userPrompt: String, tool: ToolSpec) throws -> URLRequest {
        try makeRequest(body: [
            "model": model,
            "max_tokens": 8000,
            "system": system,
            "tools": [tool.json],
            "tool_choice": ["type": "tool", "name": tool.name],
            "messages": [["role": "user", "content": userPrompt]]
        ])
    }

    /// Wrap a Messages-API JSON body for the active endpoint. The proxy speaks the same JSON, so the
    /// body is identical — only the URL and auth header differ (the proxy injects the real key and
    /// `anthropic-version` server-side).
    private func makeRequest(body: [String: Any]) throws -> URLRequest {
        let bodyData = try JSONSerialization.data(withJSONObject: body)

        var request: URLRequest
        switch endpoint {
        case .direct(let apiKey):
            guard !apiKey.isEmpty else { throw ClientError.noKey }
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .proxy(let proxyURL, let token):
            guard !token.isEmpty else { throw ClientError.noKey }
            request = URLRequest(url: proxyURL)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData
        return request
    }
}

/// One turn in a multi-message conversation. `role` is "user" or "assistant".
struct ChatTurn: Equatable {
    let role: String
    let content: String
}

/// One `tool_use` block from a `converse` reply. Sendable value types only (`Data`, not
/// `[String: Any]`), so it can cross the actor boundary back from the async client call.
struct ToolCall: Sendable {
    let id: String
    let name: String
    let inputJSON: Data
    func decoded<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: inputJSON)
    }
}

/// A JSON-schema tool definition for forcing structured output.
struct ToolSpec {
    let name: String
    let description: String
    let inputSchema: [String: Any]
    var json: [String: Any] {
        ["name": name, "description": description, "input_schema": inputSchema]
    }
}
