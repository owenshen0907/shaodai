import Foundation
import Testing
@testable import ShunshouCore

@Suite struct AIRequestTests {
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
    }

    @Test func anthropicRequest() throws {
        let request = try AIRequestBuilder.build(config: AIConfig(), apiKey: " key ", request: AIRequest(instruction: "翻译", text: "hi", imagePNG: Data([1, 2])))
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "key")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        let json = try body(request)
        #expect(json["model"] as? String == "claude-opus-5-6")
        #expect(json["fallbacks"] as? String == "default")
        #expect((json["output_config"] as? [String: String]) == ["effort": "low"])
        let content = try #require(((json["messages"] as? [[String: Any]])?.first?["content"]) as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "text"])
        #expect((content[1]["text"] as? String)?.contains("<content>\nhi\n</content>") == true)
    }

    @Test func olderModelsOmitUnsupportedOptions() throws {
        let json = try body(AIRequestBuilder.build(config: AIConfig(model: "claude-haiku-4-5"), apiKey: "k", request: AIRequest(instruction: "", text: "")))
        #expect(json["fallbacks"] == nil && json["output_config"] == nil)
    }

    @Test func compatibleRequestAllowsLocalWithoutKey() throws {
        let local = AIConfig(provider: .openAICompatible, baseURL: "http://localhost:11434/v1", model: "qwen")
        let request = try AIRequestBuilder.build(config: local, apiKey: nil, request: AIRequest(instruction: "a", text: "b"))
        #expect(request.url?.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func refusesToSendWithoutKeyOrOverPlainHTTP() {
        let request = AIRequest(instruction: "", text: "")
        #expect(throws: AIError.self) { try AIRequestBuilder.build(config: AIConfig(), apiKey: "", request: request) }
        #expect(throws: AIError.self) {
            try AIRequestBuilder.build(config: AIConfig(provider: .openAICompatible, baseURL: "http://evil.com/v1", model: "m"), apiKey: "k", request: request)
        }
    }

    @Test func parsesBothStreamFormats() {
        let claude = AIStreamParser(provider: .anthropic)
        #expect(claude.parse(line: "event: content_block_delta") == nil)
        #expect(claude.parse(line: #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"你"}}"#) == .text("你"))
        #expect(claude.parse(line: #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"…"}}"#) == nil)
        #expect(claude.parse(line: #"data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}"#) == .failed(.refused))
        #expect(claude.parse(line: #"data: {"type":"error","error":{"type":"overloaded_error","message":"忙"}}"#) == .failed(.service("忙")))
        #expect(claude.parse(line: #"data: {"type":"message_stop"}"#) == .finished)
        let open = AIStreamParser(provider: .openAICompatible)
        #expect(open.parse(line: #"data: {"choices":[{"delta":{"content":"好"},"finish_reason":null}]}"#) == .text("好"))
        #expect(open.parse(line: #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#) == .finished)
        #expect(open.parse(line: "data: [DONE]") == .finished)
    }
}

/// 用假的网络层走完整条流式链路，不发真实请求。
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var replies: [String: (Int, String)] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.replies[request.url!.host!]!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct AIClientTests {
    private func run(_ host: String, _ status: Int, _ body: String) async throws -> String {
        StubProtocol.replies[host] = (status, body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let stream = AIClient(session: URLSession(configuration: configuration))
            .stream(config: AIConfig(baseURL: "https://\(host)"), apiKey: "k", request: AIRequest(instruction: "", text: ""))
        var result = ""
        for try await piece in stream { result += piece }
        return result
    }
    private let hello = "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"好\"}}\n\n"
    private let stop = "data: {\"type\":\"message_stop\"}\n\n"

    @Test func completes() async throws { #expect(try await run("ok.test", 200, hello + hello + stop) == "好好") }
    @Test func reportsCutOffStream() async { await #expect(throws: AIError.truncated) { try await run("cut.test", 200, hello) } }
    @Test func reportsEmptyReply() async { await #expect(throws: AIError.emptyReply) { try await run("empty.test", 200, stop) } }
    @Test func reportsHTTPError() async {
        await #expect(throws: AIError.http(status: 401, message: "bad key")) {
            try await run("auth.test", 401, #"{"error":{"message":"bad key"}}"#)
        }
    }
}
