import SwiftUI
import UtterCore

/// A single model can run out of requests before reaching its audio or token allowance.
public struct ModelBudget: Identifiable, Sendable, Equatable {
    public let id: String
    let title: String
    let requests: RequestBudget
    let usage: String
    let resourceShare: Double
    let resourceRemaining: String

    var requestShare: Double { HomeQuota.share(requests.limit - requests.remaining, requests.limit) }
    var fraction: Double { max(requestShare, resourceShare) }
    var requestsLeft: String { "\(HubFormat.count(requests.remaining, "request", "requests")) left" }
    var tightestRemaining: String { requestShare >= resourceShare ? requestsLeft : resourceRemaining }

    init(speech: WhisperUsage, limits: QuotaLimits, now: Date, budget: RequestBudget? = nil) {
        id = speech.model.rawValue
        title = speech.model == .turbo ? "Whisper Turbo" : "Whisper v3"
        requests = budget ?? speech.requestBudget(limits: limits, at: now)
        let hour = limits.whisperAudioSecondsPerHour
        let day = limits.whisperAudioSecondsPerDay
        let hourly = hour > 0 ? min(1, speech.billedSecondsLastHour / Double(hour)) : 0
        let daily = day > 0 ? min(1, speech.billedSecondsToday / Double(day)) : 0
        resourceShare = max(hourly, daily)
        let remaining = hourly >= daily ? Double(hour) - speech.billedSecondsLastHour : Double(day) - speech.billedSecondsToday
        resourceRemaining = "\(Self.minutes(remaining)) min left " + (hourly >= daily ? "this hour" : "today")
        usage = "\(Self.minutes(speech.billedSecondsLastHour))/\(Self.minutes(Double(hour))) min this hour"
            + " · \(Self.minutes(speech.billedSecondsToday))/\(Self.minutes(Double(day))) min today"
    }

    init(chat: ChatModelUsage, limits: QuotaLimits, now: Date, budget: RequestBudget? = nil) {
        id = chat.model
        title = switch chat.model {
        case GroqEndpoint.meetingLargeModel: "GPT-OSS 120B"
        case GroqEndpoint.meetingSmallModel: "GPT-OSS 20B"
        default: "Qwen cleanup"
        }
        requests = budget ?? chat.requestBudget(limits: limits, at: now)
        resourceShare = HomeQuota.share(chat.tokensToday, limits.chatTokensPerDay)
        usage = "\(HubFormat.compact(chat.tokensToday, of: limits.chatTokensPerDay)) tokens today"
        resourceRemaining = "\(HubFormat.compact(max(0, limits.chatTokensPerDay - chat.tokensToday))) tokens left"
    }

    private static func minutes(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0" }
        if seconds < 60 { return "<1" }
        return (seconds / 60).formatted(.number.precision(.fractionLength(0...1)))
    }
}

/// Compact cards show the tightest limit. The full view also shows the audio or token totals.
struct ModelBudgetRow: View {
    @Environment(\.hubPalette) private var p
    let line: ModelBudget
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            QuotaRow(label: line.title, value: compact ? line.tightestRemaining : line.requestsLeft,
                     fraction: compact ? line.fraction : line.requestShare,
                     color: line.fraction >= 0.9 ? p.warn : p.good)
            if !compact {
                Text(line.usage)
                    .font(HubFont.subheadline).monospacedDigit()
                    .foregroundStyle(line.resourceShare >= 0.9 ? p.warnText : p.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help("\(line.requests.remaining) of \(line.requests.limit) daily requests left. \(line.usage)")
        .accessibilityElement(children: .combine)
    }
}
