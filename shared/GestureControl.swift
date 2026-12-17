import Foundation

/// A ready revision is a lease for the current idle pipeline, never a timer estimate.
public struct LinkGestureLease {
    public private(set) var revision = 0
    public private(set) var ready = false
    public init() {}
    public mutating func update(ready: Bool) {
        revision += 1
        self.ready = ready
    }
    public func permits(_ revision: Int?) -> Bool { ready && revision == self.revision }
}

/// Upward movement keeps the normal delete feel, then progressively extends to the top.
public struct StringClearStretch {
    public let distance: CGFloat
    public let depth: CGFloat
    public init(distance: CGFloat, depth: CGFloat) {
        self.distance = max(100, distance)
        self.depth = max(0, depth)
    }
    public func pull(normal: CGFloat, translation: CGFloat, limit: CGFloat, origin: CGFloat = 0) -> CGFloat {
        guard translation < 0 else { return normal }
        let free = min(distance * 0.35, limit / 0.72)
        let p = min(1, max(0, (-translation - free) / max(1, distance - free)))
        let blend = p * p * (3 - 2 * p)
        return normal + (-depth - origin - normal) * blend
    }
}

/// Contact, dissolve, then a finite elastic return. Sampled on the existing display clock.
public struct StringClearFeedback {
    public struct Frame {
        public let pull: CGFloat
        public let opacity: Double
        public let zone: Double
        public let finished: Bool
    }
    public let initialPull: CGFloat
    public let depth: CGFloat
    public init(initialPull: CGFloat, depth: CGFloat) {
        self.initialPull = initialPull
        self.depth = max(0, depth)
    }
    public func frame(at elapsed: Double, reducedMotion: Bool) -> Frame {
        let t = max(0, elapsed)
        func smooth(_ p: Double) -> Double {
            let p = min(1, max(0, p))
            return p * p * (3 - 2 * p)
        }
        if t < 0.22 {
            let arrival = CGFloat(smooth(t / 0.065))
            let shake = reducedMotion ? 0 : CGFloat(sin(t * 95) * 3 * exp(-t * 24))
            return Frame(pull: initialPull + (-depth - initialPull) * arrival + shake,
                         opacity: 1 - smooth((t - 0.08) / 0.14),
                         zone: 1 - smooth((t - 0.08) / 0.18), finished: false)
        }
        guard t < 0.70 else { return Frame(pull: 0, opacity: 1, zone: 0, finished: true) }
        let r = t - 0.22
        let response = reducedMotion ? (1 + 22 * r) * exp(-22 * r)
            : exp(-16 * r) * (cos(28 * r) + 16 / 28 * sin(28 * r))
        return Frame(pull: -depth * CGFloat(response), opacity: smooth(r / 0.055),
                     zone: 1 - smooth((t - 0.08) / 0.18), finished: false)
    }
}

/// Outward-only teeth: one pulse per new distance notch, no catch-up buzz or jitter replay.
public struct StringPullRatchet {
    private var highest = 0
    private var lastPulse = -Double.infinity
    public init() {}
    public mutating func advance(distance: CGFloat, now: Double) -> Bool {
        let notch = max(0, Int((distance - 24) / 22))
        guard notch > highest else { return false }
        highest = notch
        guard now - lastPulse >= 0.045 else { return false }
        lastPulse = now
        return true
    }
}

/// Accumulates visual characters on the string across consecutive utterances until
/// the user explicitly launches (`fire`) or clears (`reset`). Separates tentative
/// live-preview characters of the active utterance from committed (pasted) load so
/// cancelled, failed, or unpasted recordings roll back cleanly without clearing
/// earlier unlaunched utterances or falsely arming Return.
public struct ReceiverLoadBuffer: Equatable {
    public static let maximumVisualLoad = 512

    public private(set) var previous = ""
    public private(set) var previousCount = 0
    public private(set) var queued: [Character] = []
    public private(set) var head = 0
    public private(set) var currentUtteranceID: UInt64 = 0
    public private(set) var hasActiveUtterance = false
    public private(set) var activeUtteranceCommitted = false
    public private(set) var currentUtteranceDeposited = 0
    public private(set) var committedDeposited = 0
    public private(set) var committedUtteranceCount = 0
    public private(set) var suspended = false

    public var hasPending: Bool { head < queued.count }
    public var pendingCount: Int { queued.count - head }
    public var totalDeposited: Int { min(Self.maximumVisualLoad, committedDeposited + currentUtteranceDeposited) }
    /// True only when at least one utterance has been confirmed pasted on Mac and not yet launched/cleared.
    public var hasCommittedLoad: Bool { committedUtteranceCount > 0 || committedDeposited > 0 }
    public var hasUnlaunchedLoad: Bool { hasCommittedLoad }

    public init() {}

    /// Start a new tentative utterance without wiping committed characters already on the string.
    @discardableResult
    public mutating func beginUtterance() -> UInt64 {
        currentUtteranceID &+= 1
        hasActiveUtterance = true
        activeUtteranceCommitted = false
        currentUtteranceDeposited = 0
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        suspended = false
        return currentUtteranceID
    }

    /// Confirm the active utterance was actually delivered to Mac; its dots become committed load.
    public mutating func commitUtterance() {
        guard hasActiveUtterance, !activeUtteranceCommitted else { return }
        committedDeposited = min(Self.maximumVisualLoad, committedDeposited + currentUtteranceDeposited)
        currentUtteranceDeposited = 0
        committedUtteranceCount += 1
        activeUtteranceCommitted = true
    }

    /// Roll back an uncommitted utterance (cancelled, too short, failed, or not pasted on Mac).
    /// Returns the rolled-back utteranceID so the surface can remove only that utterance's dots,
    /// leaving all previously committed unlaunched dots intact.
    @discardableResult
    public mutating func rollbackUtterance() -> UInt64? {
        guard hasActiveUtterance, !activeUtteranceCommitted else { return nil }
        let rolledBackID = currentUtteranceID
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        currentUtteranceDeposited = 0
        hasActiveUtterance = false
        activeUtteranceCommitted = false
        suspended = true
        return rolledBackID
    }

    /// Resume ingestion after a transient UI or lifecycle pause while preserving settled dots.
    public mutating func resume() {
        suspended = false
    }

    @discardableResult
    public mutating func update(text: String) -> [Character] {
        guard hasActiveUtterance, !suspended, text != previous else { return [] }
        let revision = TextRevision(from: previous, to: text)
        let count = previousCount - revision.deleteCount + revision.insertion.count
        let appended = max(0, count - previousCount)
        var added: [Character] = []
        if appended > 0 {
            if head == queued.count {
                queued.removeAll(keepingCapacity: true)
                head = 0
            } else if head > 512, head > queued.count / 2 {
                queued.removeFirst(head)
                head = 0
            }
            for character in revision.insertion.suffix(appended)
                where !character.isWhitespace && !character.isPunctuation {
                queued.append(character)
                added.append(character)
            }
            // Keep pending queue bounded so bursty transcripts cannot grow unboundedly.
            let overflow = (queued.count - head) - Self.maximumVisualLoad
            if overflow > 0 {
                head += overflow
            }
        }
        previous = text
        previousCount = count
        return added
    }

    public func peek(offset: Int = 0) -> Character? {
        let index = head + offset
        return index < queued.count ? queued[index] : nil
    }

    @discardableResult
    public mutating func consume() -> Character? {
        guard head < queued.count else { return nil }
        let character = queued[head]
        head += 1
        if hasActiveUtterance && activeUtteranceCommitted {
            committedDeposited = min(Self.maximumVisualLoad, committedDeposited + 1)
        } else if hasActiveUtterance {
            currentUtteranceDeposited = min(Self.maximumVisualLoad, currentUtteranceDeposited + 1)
        }
        return character
    }

    /// Launch (`return` gesture) shoots and clears all accumulated load.
    public mutating func fire() {
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        committedDeposited = 0
        committedUtteranceCount = 0
        currentUtteranceDeposited = 0
        hasActiveUtterance = false
        activeUtteranceCommitted = false
        suspended = true
    }

    /// Pause ingestion and drop unconsumed transient queue without wiping settled load.
    public mutating func suspendInFlight() {
        if head < queued.count {
            let dropped = queued.count - head
            previousCount = max(0, previousCount - dropped)
        }
        queued.removeAll(keepingCapacity: true)
        head = 0
        suspended = true
    }

    /// Explicit clear (`clear` gesture, target Mac switch, or full reset).
    public mutating func reset() {
        previous = ""
        previousCount = 0
        queued.removeAll(keepingCapacity: true)
        head = 0
        hasActiveUtterance = false
        activeUtteranceCommitted = false
        currentUtteranceDeposited = 0
        committedDeposited = 0
        committedUtteranceCount = 0
        suspended = false
    }
}
