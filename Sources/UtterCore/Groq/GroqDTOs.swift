import Foundation

/// Wire shapes of the Groq OpenAI-compatible API.
enum GroqDTOs {
    struct Transcription: Decodable {
        /// `verbose_json` only; `json` answers have no segments.
        struct Segment: Decodable {
            let start: Double
            let end: Double
            let text: String
            let noSpeechProb: Double?
            let avgLogprob: Double?
            let compressionRatio: Double?

            enum CodingKeys: String, CodingKey {
                case start, end, text
                case noSpeechProb = "no_speech_prob"
                case avgLogprob = "avg_logprob"
                case compressionRatio = "compression_ratio"
            }
        }

        /// `verbose_json` with `timestamp_granularities[]=word` only.
        struct Word: Decodable {
            let word: String
            let start: Double
            let end: Double
        }

        let text: String
        let segments: [Segment]?
        /// Nil when absent, and when any word cannot be read: the segments still carry the answer.
        let words: [Word]?

        enum CodingKeys: String, CodingKey { case text, segments, words }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            text = try container.decode(String.self, forKey: .text)
            segments = try container.decodeIfPresent([Segment].self, forKey: .segments)
            words = try? container.decodeIfPresent([Word].self, forKey: .words)
        }
    }

    struct ChatBody: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        struct ResponseFormat: Encodable {
            let type: String
        }

        let model: String
        let messages: [Message]
        let temperature: Int
        /// Sent only to models that accept it (qwen "none", gpt-oss "low"); others reject unknown values.
        let reasoningEffort: String?
        let maxCompletionTokens: Int
        let stream: Bool
        /// Meetings only. Nil fields are left out, so dictation's body is unchanged.
        var responseFormat: ResponseFormat? = nil
        var includeReasoning: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case model, messages, temperature, stream
            case reasoningEffort = "reasoning_effort"
            case maxCompletionTokens = "max_completion_tokens"
            case responseFormat = "response_format"
            case includeReasoning = "include_reasoning"
        }
    }

    struct Chat: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }

        struct Usage: Decodable {
            let promptTokens: Int
            let completionTokens: Int

            enum CodingKeys: String, CodingKey {
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
            }
        }

        let choices: [Choice]
        let usage: Usage?
    }

    struct ErrorEnvelope: Decodable {
        struct Body: Decodable {
            let message: String?
            let type: String?
            let code: String?
            let failedGeneration: String?

            enum CodingKeys: String, CodingKey {
                case message, type, code
                case failedGeneration = "failed_generation"
            }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                message = try fields.decodeIfPresent(String.self, forKey: .message)
                type = try fields.decodeIfPresent(String.self, forKey: .type)
                code = try fields.decodeIfPresent(String.self, forKey: .code)
                // Tool validation errors can carry this as an object. Keep decoding their error code and message.
                failedGeneration = try? fields.decode(String.self, forKey: .failedGeneration)
            }
        }

        let error: Body
    }
}
