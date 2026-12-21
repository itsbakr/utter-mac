import Foundation

/// Which Notetaker card shows (SPEC 14.2 to 14.5): one at a time, the highest priority first. A card of higher
/// priority than the visible one takes its place, and the one it replaced waits with its countdown where it
/// stopped. The visible card counts down unless hovered. VoiceOver pauses offers and doubles the time on stop cards.
/// While a dictation take listens (`hold`) nothing shows, no countdown runs and nothing expires; new cards wait by
/// priority, and when the take ends the highest card shows with its countdown where it stopped. A pure value:
/// `MeetingCardController` draws it and reports the time that passed with `advance(by:)`.
public struct MeetingCardQueue: Sendable, Equatable {
    /// The card on screen; nil while held or when no card waits.
    public private(set) var visible: MeetingCardState?
    /// Cards waiting their turn, highest priority first, in the order they came within a priority.
    public private(set) var waiting: [MeetingCardState] = []
    /// A dictation take listens: nothing shows and nothing runs.
    public private(set) var held = false
    /// Whether VoiceOver is running.
    public private(set) var voiceOverRunning = false
    /// The card the pointer is over, so a countdown it gains later starts paused.
    private var hoveredID: UUID?

    /// What is left of a countdown below this counts as run out, so rounding in the sums never keeps a card up.
    private static let tolerance: TimeInterval = 0.000_001

    public init() {}

    /// Shows a card, or replaces the card with its ID where it stands (its new countdown included).
    public mutating func show(_ card: MeetingCardState) {
        if replace(card, keepingCountdown: false) { return }
        guard !held else { return enqueue(card) }
        guard let current = visible else {
            visible = card
            return
        }
        if card.kind.priority > current.kind.priority {
            enqueue(leaving(current), first: true)
            visible = card
        } else {
            enqueue(card)
        }
    }

    /// Changes a shown or waiting card's kind (the consent card's `copied`, `canUndo`) and keeps its countdown; a
    /// card that had none takes the new one (the consent card's close after Copy). Unknown IDs are ignored.
    public mutating func update(_ card: MeetingCardState) {
        _ = replace(card, keepingCountdown: true)
    }

    public mutating func dismiss(_ id: UUID) {
        if visible?.id == id {
            visible = nil
            hoveredID = nil
            promote()
        } else {
            waiting.removeAll { $0.id == id }
        }
    }

    /// The pointer entered or left the visible card: its countdown pauses while the pointer is over it.
    public mutating func hover(_ id: UUID, _ hovering: Bool) {
        guard visible?.id == id else {
            if !hovering, hoveredID == id { hoveredID = nil }
            return
        }
        hoveredID = hovering ? id : nil
        visible?.countdown?.paused = hovering
    }

    /// VoiceOver started (true) or stopped (false) running.
    public mutating func voiceOver(running: Bool) {
        voiceOverRunning = running
    }

    public var drawn: MeetingCardState? {
        guard voiceOverRunning, var card = visible else { return visible }
        let scale = MeetingCardCopy.voiceOverTimeScale(for: card.kind)
        card.countdown?.total *= scale
        card.countdown?.remaining *= scale
        if voiceOverPausesOffer { card.countdown?.paused = true }
        return card
    }

    private var voiceOverPausesOffer: Bool {
        if voiceOverRunning, case .offer? = visible?.kind { return true }
        return false
    }

    /// The visible card's countdown runs, so time must be reported.
    public var countdownRunning: Bool {
        !held && !voiceOverPausesOffer && visible?.countdown.map { !$0.paused } == true
    }

    /// A dictation take began (true) or ended (false).
    public mutating func hold(_ held: Bool) {
        guard held != self.held else { return }
        self.held = held
        if held {
            if let current = visible { enqueue(leaving(current), first: true) }
            visible = nil
        } else {
            promote()
        }
    }

    /// Runs the visible card's countdown by `seconds`. Returns the IDs whose countdown ran out; those cards are
    /// gone and the next one shows with its countdown untouched.
    public mutating func advance(by seconds: TimeInterval) -> [UUID] {
        guard countdownRunning, seconds > 0, var card = visible, var countdown = card.countdown else { return [] }
        let scale = voiceOverRunning ? MeetingCardCopy.voiceOverTimeScale(for: card.kind) : 1
        countdown.remaining = max(0, countdown.remaining - seconds / scale)
        guard countdown.remaining <= Self.tolerance else {
            card.countdown = countdown
            visible = card
            return []
        }
        visible = nil
        hoveredID = nil
        promote()
        return [card.id]
    }

    // MARK: Helpers

    /// Replaces the card with the same ID, wherever it is. A new priority puts it where that priority belongs.
    private mutating func replace(_ card: MeetingCardState, keepingCountdown: Bool) -> Bool {
        if let current = visible, current.id == card.id {
            var next = card
            if keepingCountdown, current.countdown != nil { next.countdown = current.countdown }
            next.countdown?.paused = hoveredID == card.id
            if next.kind.priority < current.kind.priority, let first = waiting.first,
               first.kind.priority > next.kind.priority {
                visible = nil
                hoveredID = nil
                enqueue(leaving(next), first: true)
                promote()
            } else {
                visible = next
            }
            return true
        }
        guard let index = waiting.firstIndex(where: { $0.id == card.id }) else { return false }
        var next = card
        if keepingCountdown, waiting[index].countdown != nil { next.countdown = waiting[index].countdown }
        next.countdown?.paused = false
        if next.kind.priority == waiting[index].kind.priority {
            waiting[index] = next
        } else {
            waiting.remove(at: index)
            if !held, let current = visible, next.kind.priority > current.kind.priority {
                enqueue(leaving(current), first: true)
                visible = next
            } else {
                enqueue(next)
            }
        }
        return true
    }

    /// A card leaving the screen stops being hovered.
    private mutating func leaving(_ card: MeetingCardState) -> MeetingCardState {
        if hoveredID == card.id { hoveredID = nil }
        var card = card
        card.countdown?.paused = false
        return card
    }

    /// Adds a waiting card after the others of its priority, or before them (`first`) when it was showing.
    private mutating func enqueue(_ card: MeetingCardState, first: Bool = false) {
        let priority = card.kind.priority
        let index = waiting.firstIndex { first ? $0.kind.priority <= priority : $0.kind.priority < priority } ?? waiting.endIndex
        waiting.insert(card, at: index)
    }

    private mutating func promote() {
        guard !held, visible == nil, !waiting.isEmpty else { return }
        visible = waiting.removeFirst()
    }
}

/// What VoiceOver hears as cards come and go (SPEC 14.5): a card's title and message when it shows, again when it
/// comes back after a take or another card, or turns into another card (Call ended? becoming Back in {App}), and
/// never for a countdown tick or Copied.
public struct MeetingCardAnnouncer: Sendable, Equatable {
    private var lastID: UUID?
    private var lastKind: MeetingCardKind?

    public init() {}

    /// The words to announce for the card now visible, or nil when nothing new shows.
    public mutating func announcement(for card: MeetingCardState?) -> String? {
        guard let card else {
            lastID = nil
            lastKind = nil
            return nil
        }
        let repeatConsent: Bool = if case .consent? = lastKind, case .consent = card.kind { true } else { false }
        guard card.id != lastID || (card.kind != lastKind && !repeatConsent) else { return nil }
        lastID = card.id
        lastKind = card.kind
        return MeetingCardCopy.announcement(for: card.kind, countdown: card.countdown)
    }
}
