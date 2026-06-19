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
            case .noKey: return "No Anthropic API key set."
            case .http(let code, let body): return "API error \(code): \(body)"
            case .decoding(let m): return "Could not read response: \(m)"
            case .noToolUse: return "Model did not return a structured plan."
            }
        }
    }

    var apiKey: String
    var model: String = "claude-opus-4-8"
    var session: URLSession = .shared

    /// Call the API forcing a single tool call, returning the decoded tool input.
    func generate<Output: Decodable>(
        system: String,
        userPrompt: String,
        tool: ToolSpec,
        as outputType: Output.Type
    ) async throws -> Output {
        guard !apiKey.isEmpty else { throw ClientError.noKey }

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 8000,
            "system": system,
            "tools": [tool.json],
            "tool_choice": ["type": "tool", "name": tool.name],
            "messages": [["role": "user", "content": userPrompt]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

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
