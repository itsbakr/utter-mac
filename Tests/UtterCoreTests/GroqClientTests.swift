import Foundation
import Testing
@testable import UtterCore

@Suite struct GroqClientTests {
    private let secret = "gsk_test_secret_value"
    private let audio = EncodedAudio(data: Data([0x66, 0x4C, 0x61, 0x43, 1, 2, 3]), format: .flac, duration: 4.2)

    private func whisperRequest(prompt: String? = "Supabase, Groq.", timeout: TimeInterval = 5) -> TranscriptionRequest {
        TranscriptionRequest(audio: audio, model: .turbo, prompt: prompt, timeout: timeout)
    }

    private func chatRequest(timeout: TimeInterval = 5) -> ChatRequest {
        ChatRequest(model: GroqEndpoint.cleanupModel, system: "sys", user: "<transcript>hi</transcript>",
                    maxCompletionTokens: 400, timeout: timeout)
    }

    private let chatOK = URLProtocolStub.Response.json(200, """
        {"choices":[{"message":{"content":"Hi."},"finish_reason":"stop"}],"usage":{"prompt_tokens":640,"completion_tokens":3}}
        """, headers: ["x-ratelimit-remaining-tokens": "7300", "x-ratelimit-reset-tokens": "5.2s"])

    /// Multipart fields by name; the file part maps to its headers plus body.
    private func fields(_ captured: URLProtocolStub.Captured) -> [String: String] {
        let contentType = captured.headers["Content-Type"] ?? ""
        guard let boundary = contentType.components(separatedBy: "boundary=").last else { return [:] }
        let body = String(decoding: captured.body, as: UTF8.self)
        var out: [String: String] = [:]
        for part in body.components(separatedBy: "--\(boundary)") {
            guard let nameRange = part.range(of: "name=\""),
                  let end = part[nameRange.upperBound...].firstIndex(of: "\""),
                  let split = part.range(of: "\r\n\r\n") else { continue }
            let name = String(part[nameRange.upperBound..<end])
            var value = String(part[split.upperBound...])
            if value.hasSuffix("\r\n") { value.removeLast() }   // "\r\n" is one Character
            out[name] = name == "file" ? String(part[..<split.lowerBound]) : value
        }
        return out
    }

    @Test func whisperMultipartFieldsHeadersAndFilePart() async throws {
        let (client, host) = URLProtocolStub.client(key: secret)
        host.enqueue(.json(200, #"{"text":" I pushed the Supabase migration."}"#,
                           headers: ["x-ratelimit-remaining-requests": "1959", "x-ratelimit-reset-requests": "29m31.2s"]))
        let response = try await client.transcribe(whisperRequest())
        #expect(response.text == " I pushed the Supabase migration.")
        #expect(response.model == .turbo)
        #expect(response.rateLimit?.remainingRequests == 1_959)
        #expect(abs((response.rateLimit?.resetRequests ?? 0) - 1_771.2) < 0.001)

        let sent = try #require(host.captured.first)
        #expect(sent.method == "POST" && sent.url.path == "/openai/v1/audio/transcriptions")
        #expect(sent.headers["Authorization"] == "Bearer \(secret)")
        #expect(sent.headers["User-Agent"] == AppIdentity.userAgent)
        #expect(sent.headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=") == true)
        let form = fields(sent)
        #expect(form["model"] == "whisper-large-v3-turbo")
        #expect(form["language"] == "en" && form["temperature"] == "0" && form["response_format"] == "json")
        #expect(form["prompt"] == "Supabase, Groq.")
        let file = try #require(form["file"])
        #expect(file.contains("filename=\"yapnip.flac\"") && file.contains("Content-Type: audio/flac"))
        #expect(sent.body.range(of: audio.data) != nil)
    }

    @Test func emptyPromptIsOmitted() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"text":"ok"}"#))
        _ = try await client.transcribe(whisperRequest(prompt: ""))
        #expect(fields(try #require(host.captured.first))["prompt"] == nil)
    }

    @Test func invalidPromptRetriesOnceWithoutPrompt() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(400, #"{"error":{"message":"prompt length must be 896 characters or fewer","type":"invalid_request_error","code":"invalid_prompt"}}"#),
                     .json(200, #"{"text":"done"}"#))
        let response = try await client.transcribe(whisperRequest())
        #expect(response.text == "done")
        #expect(host.captured.count == 2)
        #expect(fields(host.captured[0])["prompt"] != nil && fields(host.captured[1])["prompt"] == nil)
    }

    @Test func serverErrorRetriesOnceThenSucceeds() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(503, "{}"), .json(200, #"{"text":"after retry"}"#))
        #expect(try await client.transcribe(whisperRequest()).text == "after retry")
        #expect(host.captured.count == 2)
    }

    @Test func serverErrorTwiceMapsToServer() async {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(500, "{}"), .json(502, "{}"), .json(200, #"{"text":"too late"}"#))
        await #expect(throws: GroqError.server(status: 502)) { try await client.transcribe(whisperRequest()) }
        #expect(host.captured.count == 2)
    }

    @Test(arguments: [
        (401, #"{"error":{"message":"Invalid API Key","code":"invalid_api_key"}}"#, [String: String](), GroqError.unauthorized),
        (429, #"{"error":{"message":"Rate limit reached","code":"rate_limit_exceeded"}}"#, ["retry-after": "7"],
         GroqError.rateLimited(retryAfter: 7)),
        (429, #"{"error":{"message":"Rate limit reached for model. Please try again in 1.5s.","code":"rate_limit_exceeded"}}"#,
         [:], GroqError.rateLimited(retryAfter: 1.5)),
        (413, #"{"error":{"message":"Request Entity Too Large","code":"request_too_large"}}"#, [:],
         GroqError.badRequest(status: 413, message: "Request Entity Too Large")),
        (403, "<html>blocked</html>", [:], GroqError.badRequest(status: 403, message: "HTTP 403")),
    ])
    func errorMapping(_ status: Int, _ body: String, _ headers: [String: String], _ expected: GroqError) async {
        let (client, host) = URLProtocolStub.client(key: secret)
        host.enqueue(.json(status, body, headers: headers))
        do {
            _ = try await client.complete(chatRequest())
            Issue.record("expected \(expected)")
        } catch {
            #expect(error as? GroqError == expected)
            #expect(!String(describing: error).contains(secret))
            #expect(!error.localizedDescription.contains(secret))
        }
        #expect(host.captured.count == 1)
    }

    @Test func rejectedJSONRemainsAnErrorUnlessTheCallerCanValidateItsOutput() async throws {
        let (client, host) = URLProtocolStub.client(key: secret)
        let message = "Failed to generate JSON. Please adjust your prompt."
        let body = #"{"error":{"message":"\#(message)","code":"json_validate_failed","failed_generation":"synthetic notes"}}"#
        let rejection = URLProtocolStub.Response.json(400, body, headers: ["x-ratelimit-remaining-tokens": "4000"])
        host.enqueue(rejection, rejection)

        var request = ChatRequest.meeting(model: GroqEndpoint.meetingLargeModel, system: "test", user: "synthetic",
                                          maxCompletionTokens: 400, timeout: 5)
        do {
            _ = try await client.complete(request)
            Issue.record("expected HTTP 400")
        } catch {
            #expect(error as? GroqError == .badRequest(status: 400, message: message))
            #expect(!String(describing: error).contains("synthetic notes"))
        }

        request.recoverRejectedJSON = true
        let response = try await client.complete(request)
        #expect(response.text == "synthetic notes" && response.finishReason == ChatResponse.rejectedJSON)
        #expect(response.usage == nil && response.rateLimit?.remainingTokens == 4_000)
    }

    @Test func aNonTextFailurePayloadKeepsTheOriginalHTTPError() async {
        let (client, host) = URLProtocolStub.client()
        let message = "Failed to generate JSON."
        host.enqueue(.json(400, #"{"error":{"message":"\#(message)","code":"json_validate_failed","failed_generation":{}}}"#))
        var request = ChatRequest.meeting(model: GroqEndpoint.meetingLargeModel, system: "test", user: "synthetic",
                                          maxCompletionTokens: 400, timeout: 5)
        request.recoverRejectedJSON = true
        await #expect(throws: GroqError.badRequest(status: 400, message: message)) { try await client.complete(request) }
    }

    @Test func transportErrorsMap() {
        #expect(GroqClient.map(URLError(.notConnectedToInternet)) == .offline)
        #expect(GroqClient.map(URLError(.networkConnectionLost)) == .offline)
        #expect(GroqClient.map(URLError(.cannotFindHost)) == .offline)
        #expect(GroqClient.map(URLError(.dataNotAllowed)) == .offline)
        #expect(GroqClient.map(URLError(.cancelled)) == .cancelled)
        #expect(GroqClient.map(CancellationError()) == .cancelled)
        #expect(GroqClient.map(URLError(.timedOut)) == .timeout)
        #expect(GroqClient.map(URLError(.secureConnectionFailed)) == .transport("URLError \(URLError.secureConnectionFailed.rawValue)"))
    }

    @Test func missingKeySendsNothing() async {
        let (client, host) = URLProtocolStub.client(key: "  ")
        await #expect(throws: GroqError.missingKey) { try await client.transcribe(whisperRequest()) }
        await #expect(throws: GroqError.missingKey) { try await client.complete(chatRequest()) }
        #expect(host.captured.isEmpty)
    }

    @Test func chatBodyAndResponse() async throws {
        let (client, host) = URLProtocolStub.client(key: secret)
        host.enqueue(chatOK)
        let response = try await client.complete(chatRequest())
        #expect(response.text == "Hi." && response.finishReason == "stop")
        #expect(response.usage == TokenUsage(promptTokens: 640, completionTokens: 3))
        #expect(response.rateLimit?.remainingTokens == 7_300)

        let sent = try #require(host.captured.first)
        #expect(sent.url.path == "/openai/v1/chat/completions")
        #expect(sent.headers["User-Agent"] == AppIdentity.userAgent)
        let json = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(json["model"] as? String == "qwen/qwen3.8-27b")
        #expect(json["reasoning_effort"] as? String == "none")
        #expect(json["max_completion_tokens"] as? Int == 400)
        #expect(json["temperature"] as? Int == 0)
        #expect(json["stream"] as? Bool == false)
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "sys"], ["role": "user", "content": "<transcript>hi</transcript>"]])
    }

    @Test func reasoningEffortOnlyForQwen() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(chatOK)
        var request = chatRequest()
        request.model = "llama-3.3-70b-versatile"
        _ = try await client.complete(request)
        let json = try #require(try JSONSerialization.jsonObject(with: host.captured[0].body) as? [String: Any])
        #expect(json["reasoning_effort"] == nil)
    }

    @Test func dictationChatBodyHasNoMeetingFields() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(chatOK)
        _ = try await client.complete(chatRequest())
        let json = try #require(try JSONSerialization.jsonObject(with: host.captured[0].body) as? [String: Any])
        #expect(Set(json.keys) == ["model", "messages", "temperature", "reasoning_effort", "max_completion_tokens", "stream"])
    }

    @Test func meetingChatAsksGptOssForLowReasoningAndJSON() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(chatOK)
        let request = ChatRequest.meeting(model: GroqEndpoint.meetingSmallModel, system: "sys", user: "part",
                                          maxCompletionTokens: 900, timeout: 30)
        _ = try await client.complete(request)
        let json = try #require(try JSONSerialization.jsonObject(with: host.captured[0].body) as? [String: Any])
        #expect(json["model"] as? String == "openai/gpt-oss-20b")
        #expect(json["reasoning_effort"] as? String == "low")
        #expect(json["include_reasoning"] as? Bool == false)
        #expect((json["response_format"] as? [String: String]) == ["type": "json_object"])
        #expect(json["max_completion_tokens"] as? Int == 900)

        host.enqueue(chatOK)
        _ = try await client.complete(ChatRequest.meeting(model: GroqEndpoint.meetingLargeModel, system: "sys", user: "ask",
                                                          maxCompletionTokens: 600, timeout: 30, json: false))
        let plain = try #require(try JSONSerialization.jsonObject(with: host.captured[1].body) as? [String: Any])
        #expect(plain["response_format"] == nil)
        #expect(plain["reasoning_effort"] as? String == "low")
    }

    @Test func verboseJSONSendsItsFormatAndDecodesSegments() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, """
            {"text":" Ship it. Then test.","segments":[
            {"id":0,"start":0.0,"end":1.4,"text":" Ship it.","no_speech_prob":0.01,"avg_logprob":-0.2,"compression_ratio":0.9},
            {"id":1,"start":1.4,"end":2.6,"text":" Then test."}]}
            """))
        var request = whisperRequest()
        request.model = .v3
        request.responseFormat = .verboseJSON
        let response = try await client.transcribe(request)
        #expect(fields(host.captured[0])["response_format"] == "verbose_json")
        #expect(response.segments == [
            WhisperSegment(start: 0, end: 1.4, text: " Ship it.", noSpeechProbability: 0.01, averageLogProbability: -0.2,
                           compressionRatio: 0.9),
            WhisperSegment(start: 1.4, end: 2.6, text: " Then test."),
        ])
    }

    @Test func plainJSONHasNoSegments() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"text":" Hello."}"#))
        let response = try await client.transcribe(whisperRequest())
        #expect(response.segments == nil && response.words == nil)
    }

    /// Dictation's upload, byte for byte as it was before meetings asked for word times (only the boundary is random).
    @Test func dictationFormIsByteForByteUnchanged() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"text":"ok"}"#))
        _ = try await client.transcribe(whisperRequest())
        let sent = try #require(host.captured.first)
        let boundary = try #require(sent.headers["Content-Type"]?.components(separatedBy: "boundary=").last)
        #expect(boundary.hasPrefix("yapnip-"))
        let disposition = "Content-Disposition: form-data; name="
        var expected = Data("--\(boundary)\r\n\(disposition)\"file\"; filename=\"yapnip.flac\"\r\n".utf8)
        expected.append(Data("Content-Type: audio/flac\r\n\r\n".utf8))
        expected.append(audio.data)
        expected.append(Data("\r\n".utf8))
        for (name, value) in [("model", "whisper-large-v3-turbo"), ("language", "en"), ("temperature", "0"),
                              ("response_format", "json"), ("prompt", "Supabase, Groq.")] {
            expected.append(Data("--\(boundary)\r\n\(disposition)\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        expected.append(Data("--\(boundary)--\r\n".utf8))
        #expect(sent.body == expected)
    }

    @Test func meetingsAskForWordTimesAndReadThem() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, """
            {"text":" Ship it. Then test.","segments":[{"id":0,"start":0.0,"end":2.6,"text":" Ship it. Then test."}],
             "words":[{"word":"Ship","start":0.0,"end":0.4},{"word":"it","start":0.4,"end":0.7},
                      {"word":"Then","start":1.5,"end":1.9},{"word":"test","start":1.9,"end":2.6}]}
            """))
        var request = whisperRequest()
        request.responseFormat = .verboseJSON
        request.wordTimestamps = true
        let response = try await client.transcribe(request)
        // The two granularities come right after the format, before the prompt.
        #expect(parts(host.captured[0]).map(\.0) == ["file", "model", "language", "temperature", "response_format",
                                                       "timestamp_granularities[]", "timestamp_granularities[]", "prompt"])
        #expect(parts(host.captured[0]).filter { $0.0 == "timestamp_granularities[]" }.map(\.1) == ["word", "segment"])
        #expect(response.segments == [WhisperSegment(start: 0, end: 2.6, text: " Ship it. Then test.")])
        #expect(response.words == [WhisperWord(text: "Ship", start: 0, end: 0.4),
                                   WhisperWord(text: "it", start: 0.4, end: 0.7),
                                   WhisperWord(text: "Then", start: 1.5, end: 1.9),
                                   WhisperWord(text: "test", start: 1.9, end: 2.6)])

        // Word times need verbose_json: a plain request leaves them out.
        host.enqueue(.json(200, #"{"text":" Ship it."}"#))
        request.responseFormat = .json
        _ = try await client.transcribe(request)
        #expect(!parts(host.captured[1]).contains { $0.0 == "timestamp_granularities[]" })
    }

    @Test func wordsThatCannotBeReadLeaveTheSegments() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, """
            {"text":" Ship it.","segments":[{"start":0.0,"end":1.4,"text":" Ship it."}],"words":[{"word":"Ship","start":0.0}]}
            """))
        var request = whisperRequest()
        request.responseFormat = .verboseJSON
        request.wordTimestamps = true
        let response = try await client.transcribe(request)
        #expect(response.segments == [WhisperSegment(start: 0, end: 1.4, text: " Ship it.")])
        #expect(response.words == nil)
    }

    /// The form's parts in order, as name and value (the file part's value is its headers).
    private func parts(_ captured: URLProtocolStub.Captured) -> [(String, String)] {
        let contentType = captured.headers["Content-Type"] ?? ""
        guard let boundary = contentType.components(separatedBy: "boundary=").last else { return [] }
        let body = String(decoding: captured.body, as: UTF8.self)
        return body.components(separatedBy: "--\(boundary)").compactMap { part in
            guard let nameRange = part.range(of: "name=\""),
                  let end = part[nameRange.upperBound...].firstIndex(of: "\""),
                  let split = part.range(of: "\r\n\r\n") else { return nil }
            let name = String(part[nameRange.upperBound..<end])
            var value = String(part[split.upperBound...])
            if value.hasSuffix("\r\n") { value.removeLast() }
            return (name, name == "file" ? String(part[..<split.lowerBound]) : value)
        }
    }

    @Test func deadlineMapsToTimeoutAfterOneRetry() async {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"text":"slow"}"#, delay: 3), .json(200, #"{"text":"slow"}"#, delay: 3))
        let start = ContinuousClock.now
        await #expect(throws: GroqError.timeout) { try await client.transcribe(whisperRequest(timeout: 0.3)) }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(host.captured.count == 2)
    }

    @Test func chatDeadlineDoesNotRetry() async {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, "{}", delay: 3))
        await #expect(throws: GroqError.timeout) { try await client.complete(chatRequest(timeout: 0.3)) }
        #expect(host.captured.count == 1)
    }

    @Test func undecodableBodyIsDecodingError() async {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"choices":[]}"#))
        await #expect(throws: GroqError.decoding) { try await client.complete(chatRequest()) }
    }

    @Test func testKeyIsTrueOnlyOn200() async {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"data":[]}"#), .json(401, "{}"))
        #expect(await client.testKey())
        #expect(await !client.testKey("gsk_other"))
        #expect(host.captured.map(\.url.path) == ["/openai/v1/models", "/openai/v1/models"])
        #expect(host.captured.last?.headers["Authorization"] == "Bearer gsk_other")
        let (noKey, _) = URLProtocolStub.client(key: nil)
        #expect(await !noKey.testKey())
    }

    @Test func prewarmSendsOneModelsRequestWhenIdle() async throws {
        let (client, host) = URLProtocolStub.client()
        host.enqueue(.json(200, #"{"data":[]}"#), .json(200, #"{"data":[]}"#))
        client.prewarmIfIdle()
        client.prewarmIfIdle()
        for _ in 0..<50 where host.captured.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(host.captured.map(\.url.path) == ["/openai/v1/models"])
        client.prewarmIfIdle(idleThreshold: 0)
        for _ in 0..<50 where host.captured.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(host.captured.count == 2)
    }

    // MARK: - Live (opt-in, UTTER_LIVE_TESTS=1)

    @Test(.enabled(if: LiveKey.sampleWAV() != nil,
                   "Set UTTER_LIVE_TESTS=1 and UTTER_TEST_AUDIO_FILE to a readable WAV to send its audio to Groq."))
    func liveWhisperOnARealClip() async throws {
        let key = try #require(LiveKey.groq())
        let wav = try #require(LiveKey.sampleWAV())
        // Re-encode only the samples, leaving the input file's metadata on disk.
        let audio = try AudioCodec.encode(AudioCodec.decode(contentsOf: wav), as: .wav)
        let client = GroqClient(apiKey: { key })
        let response = try await client.transcribe(TranscriptionRequest(
            audio: audio, model: .turbo, prompt: nil, timeout: 10))
        #expect(!response.text.trimmingCharacters(in: .whitespaces).isEmpty)
        #expect(response.rateLimit?.limitRequests != nil)
    }

    @Test(.enabled(if: LiveKey.enabled, "Set UTTER_LIVE_TESTS=1 to send the sample question to Groq."))
    func liveCleanupKeepsTheQuestion() async throws {
        let key = try #require(LiveKey.groq())
        let library = try Fixtures.prompts()
        let rules = RulesPass.run("um how do I center a div with flexbox", lexicon: .empty, pressEnterEnabled: true)
        let prompt = PromptBuilder.cleanup(rulesText: rules.text, style: .aiChat, glossary: [], library: library)
        let response = try await GroqClient(apiKey: { key }).complete(ChatRequest(
            model: GroqEndpoint.cleanupModel, system: prompt.system, user: prompt.user,
            maxCompletionTokens: prompt.maxCompletionTokens, timeout: 10))
        let output = FaithfulnessGuard.unwrap(response.text, input: rules.text)
        #expect(FaithfulnessGuard.check(input: rules.text, output: output, lexicon: .empty, placeholders: []) == nil)
        #expect(output.lowercased().contains("center a div"))
        #expect((response.usage?.promptTokens ?? 0) > 0)
    }
}
